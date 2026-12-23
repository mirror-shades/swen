//! The edge of the program: Cairo for pixels and text, SDL for a window and
//! input. Doxa calls C through Zig, so this file is Zig; it knows nothing about
//! scenes. Only scalars and borrowed strings cross, and no Doxa memory is kept.

const std = @import("std");
const c = @cImport({
    @cInclude("cairo/cairo.h");
    @cInclude("SDL2/SDL.h");
    @cInclude("SDL2/SDL_syswm.h");
});

var surface: ?*c.cairo_surface_t = null;
var cr: ?*c.cairo_t = null;
/// A 1x1 canvas for measuring text before there is anything to draw on.
var ruler_surface: ?*c.cairo_surface_t = null;
var ruler: ?*c.cairo_t = null;

var window: ?*c.SDL_Window = null;
/// The canvas's pixels as SDL sees them; it owns none of them.
var picture: ?*c.SDL_Surface = null;
/// The parts of the window that differ from what is on the screen.
var stale: [64]c.SDL_Rect = undefined;
var stale_count: usize = 0;
/// The whole window does: it is new, resized or was covered.
var stale_all = true;
var shown_w: c_int = 0;
var shown_h: c_int = 0;
var event_x: i64 = 0;
var event_y: i64 = 0;
/// The mouse button, or the key by its place on the keyboard and by its meaning.
var event_code: i64 = 0;
var event_symbol: i64 = 0;
/// 0 let go, 1 pressed, 2 pressed long enough to repeat.
var event_state: i64 = 0;
/// Which modifiers were held at the last key event.
var event_mods: c_int = 0;
var event_text: [64]u8 = undefined;
var event_text_len: usize = 0;
/// Where the pointer is, whether it moved and how far the wheel turned since
/// `settlePointer`. A mouse reports up to 1,000 times a second, so only the sum counts.
var pointer_x: i64 = 0;
var pointer_y: i64 = 0;
var pointer_moved = false;
var wheel_x: f64 = 0;
var wheel_y: f64 = 0;
var on_wayland = false;

// ---- canvas

pub fn canvasOpen(w: i64, h: i64) bool {
    canvasClose();
    if (w < 1 or h < 1 or w > 16384 or h > 16384) return false;
    const s = c.cairo_image_surface_create(c.CAIRO_FORMAT_ARGB32, @intCast(w), @intCast(h));
    if (c.cairo_surface_status(s) != c.CAIRO_STATUS_SUCCESS) {
        c.cairo_surface_destroy(s);
        return false;
    }
    surface = s;
    cr = c.cairo_create(s);
    picture = c.SDL_CreateRGBSurfaceWithFormatFrom(
        c.cairo_image_surface_get_data(s),
        @intCast(w),
        @intCast(h),
        32,
        c.cairo_image_surface_get_stride(s),
        c.SDL_PIXELFORMAT_ARGB8888,
    );
    if (picture == null) return false;
    _ = c.SDL_SetSurfaceBlendMode(picture, c.SDL_BLENDMODE_NONE);
    stale_all = true;
    return true;
}

fn canvasClose() void {
    if (picture) |p| c.SDL_FreeSurface(p);
    if (cr) |x| c.cairo_destroy(x);
    if (surface) |s| c.cairo_surface_destroy(s);
    picture = null;
    cr = null;
    surface = null;
}

/// Starts repainting one rectangle: restricts drawing to it, and clears it unless
/// what comes first fills it anyway.
pub fn paintBegin(x0: f64, y0: f64, x1: f64, y1: f64, clear: bool) void {
    c.cairo_reset_clip(cr);
    c.cairo_identity_matrix(cr);
    c.cairo_new_path(cr);
    c.cairo_rectangle(cr, x0, y0, x1 - x0, y1 - y0);
    c.cairo_clip(cr);
    if (!clear) return;
    c.cairo_set_source_rgb(cr, 0, 0, 0);
    c.cairo_paint(cr);
}

pub fn setMatrix(a: f64, b: f64, cc: f64, d: f64, e: f64, f: f64) bool {
    // A singular matrix would put the context in an error state for good.
    const det = a * d - b * cc;
    if (det == 0 or !std.math.isFinite(det)) return false;
    var m: c.cairo_matrix_t = undefined;
    c.cairo_matrix_init(&m, a, b, cc, d, e, f);
    c.cairo_set_matrix(cr, &m);
    return true;
}

fn boxPath(w: f64, h: f64, radius: f64) void {
    const r = @min(radius, @min(w, h) / 2);
    c.cairo_new_path(cr);
    if (r <= 0) {
        c.cairo_rectangle(cr, 0, 0, w, h);
        return;
    }
    const q = std.math.pi / 2.0;
    c.cairo_arc(cr, w - r, r, r, -q, 0);
    c.cairo_arc(cr, w - r, h - r, r, 0, q);
    c.cairo_arc(cr, r, h - r, r, q, 2 * q);
    c.cairo_arc(cr, r, r, r, 2 * q, 3 * q);
    c.cairo_close_path(cr);
}

fn setColor(rgba: i64, opacity: f64) void {
    const v: u32 = @truncate(@as(u64, @bitCast(rgba)));
    c.cairo_set_source_rgba(
        cr,
        @as(f64, @floatFromInt(v >> 24)) / 255,
        @as(f64, @floatFromInt((v >> 16) & 255)) / 255,
        @as(f64, @floatFromInt((v >> 8) & 255)) / 255,
        @as(f64, @floatFromInt(v & 255)) / 255 * opacity,
    );
}

pub fn fillBox(w: f64, h: f64, radius: f64, rgba: i64, opacity: f64) void {
    setColor(rgba, opacity);
    boxPath(w, h, radius);
    c.cairo_fill(cr);
}

pub fn clipBegin() void {
    c.cairo_save(cr);
}

pub fn clipBox(w: f64, h: f64, radius: f64) void {
    boxPath(w, h, radius);
    c.cairo_clip(cr);
}

pub fn clipEnd() void {
    c.cairo_restore(cr);
}

/// Starts a layer for what will be drawn inside a box, in canvas pixels. Cairo
/// makes a layer as big as the current clip, so without the box every layer
/// would cost as much as the whole area being repainted.
pub fn layerBegin(x0: f64, y0: f64, x1: f64, y1: f64) void {
    c.cairo_save(cr);
    c.cairo_identity_matrix(cr);
    c.cairo_new_path(cr);
    // Whole pixels, and one more on each side for antialiasing.
    const left = @floor(x0) - 1;
    const top = @floor(y0) - 1;
    c.cairo_rectangle(cr, left, top, @ceil(x1) + 1 - left, @ceil(y1) + 1 - top);
    c.cairo_clip(cr);
    c.cairo_push_group(cr);
}

pub fn layerEnd(opacity: f64) void {
    c.cairo_pop_group_to_source(cr);
    c.cairo_paint_with_alpha(cr, opacity);
    c.cairo_restore(cr);
}

// ---- text

/// Cairo works out a font again for each draw unless it is handed one already
/// scaled, which costs over ten times the drawing. A scaled font is tied to a
/// size and to the transform's linear part, so those are the key.
const ScaledFont = struct {
    key: [5]f64,
    font: *c.cairo_scaled_font_t,
    ascent: f64,
    descent: f64,
};

var fonts: [32]?ScaledFont = @splat(null);
/// The entry to replace next, oldest first. This bounds what animated sizes
/// and rotations can hold on to.
var oldest_font: usize = 0;

/// The font for a size under the context's transform, or null if there is none.
fn fontFor(x: ?*c.cairo_t, size: f64) ?ScaledFont {
    var m: c.cairo_matrix_t = undefined;
    c.cairo_get_matrix(x, &m);
    const key = [5]f64{ size, m.xx, m.yx, m.xy, m.yy };
    for (fonts) |entry| {
        if (entry) |f| if (std.mem.eql(f64, &f.key, &key)) return f;
    }

    c.cairo_select_font_face(x, "sans-serif", c.CAIRO_FONT_SLANT_NORMAL, c.CAIRO_FONT_WEIGHT_NORMAL);
    c.cairo_set_font_size(x, size);
    const font = c.cairo_get_scaled_font(x) orelse return null;
    if (c.cairo_scaled_font_status(font) != c.CAIRO_STATUS_SUCCESS) return null;
    var extents: c.cairo_font_extents_t = undefined;
    c.cairo_scaled_font_extents(font, &extents);
    if (fonts[oldest_font]) |old| c.cairo_scaled_font_destroy(old.font);
    const made: ScaledFont = .{
        .key = key,
        .font = c.cairo_scaled_font_reference(font).?,
        .ascent = extents.ascent,
        .descent = extents.descent,
    };
    fonts[oldest_font] = made;
    oldest_font = (oldest_font + 1) % fonts.len;
    return made;
}

/// A zero-terminated copy, or null if the text cannot be drawn: Cairo stays in
/// an error state after invalid UTF-8.
fn cText(text: []const u8) ?[:0]u8 {
    if (!std.unicode.utf8ValidateSlice(text)) return null;
    return std.heap.c_allocator.dupeZ(u8, text) catch null;
}

/// The font for a size as text is measured: untransformed.
fn rulerFor(size: f64) ?ScaledFont {
    if (ruler == null) {
        ruler_surface = c.cairo_image_surface_create(c.CAIRO_FORMAT_ARGB32, 1, 1);
        ruler = c.cairo_create(ruler_surface);
    }
    return fontFor(ruler, size);
}

pub fn textWidth(text: []const u8, size: f64) f64 {
    const font = rulerFor(size) orelse return 0;
    const z = cText(text) orelse return 0;
    defer std.heap.c_allocator.free(z);
    var extents: c.cairo_text_extents_t = undefined;
    c.cairo_scaled_font_text_extents(font.font, z.ptr, &extents);
    return extents.x_advance;
}

pub fn textHeight(size: f64) f64 {
    const font = rulerFor(size) orelse return 0;
    return font.ascent + font.descent;
}

/// Draws one line with its top left corner at the origin.
pub fn drawText(text: []const u8, size: f64, rgba: i64, opacity: f64) void {
    const font = fontFor(cr, size) orelse return;
    const z = cText(text) orelse return;
    defer std.heap.c_allocator.free(z);
    c.cairo_set_scaled_font(cr, font.font);
    setColor(rgba, opacity);
    var x: f64 = 0;
    var y: f64 = font.ascent;
    // Upright text sits on a whole pixel. Between two, Cairo loses the faint
    // edge of a glyph when only part of it is repainted.
    if (font.key[2] == 0 and font.key[3] == 0) {
        c.cairo_user_to_device(cr, &x, &y);
        y = @round(y);
        c.cairo_device_to_user(cr, &x, &y);
    }
    c.cairo_move_to(cr, x, y);
    c.cairo_show_text(cr, z.ptr);
}

// ---- results

/// 0xAARRGGBB at a pixel, or -1 outside the canvas.
pub fn pixel(x: i64, y: i64) i64 {
    const s = surface orelse return -1;
    c.cairo_surface_flush(s);
    if (x < 0 or y < 0 or x >= c.cairo_image_surface_get_width(s) or y >= c.cairo_image_surface_get_height(s)) return -1;
    const stride: usize = @intCast(c.cairo_image_surface_get_stride(s));
    const at = @as(usize, @intCast(y)) * stride + @as(usize, @intCast(x)) * 4;
    return std.mem.readInt(u32, c.cairo_image_surface_get_data(s)[at..][0..4], .little);
}

/// False once any drawing call has failed.
pub fn canvasOk() bool {
    return cr != null and c.cairo_status(cr) == c.CAIRO_STATUS_SUCCESS;
}

pub fn savePng(path: []const u8) bool {
    const s = surface orelse return false;
    const z = std.heap.c_allocator.dupeZ(u8, path) catch return false;
    defer std.heap.c_allocator.free(z);
    c.cairo_surface_flush(s);
    return c.cairo_surface_write_to_png(s, z.ptr) == c.CAIRO_STATUS_SUCCESS;
}

// ---- window

pub fn displayOpen() bool {
    return c.SDL_Init(c.SDL_INIT_VIDEO) == 0;
}

pub fn displayError() []const u8 {
    return std.mem.span(c.SDL_GetError());
}

fn displayMode() ?c.SDL_DisplayMode {
    var mode: c.SDL_DisplayMode = undefined;
    if (c.SDL_GetCurrentDisplayMode(0, &mode) != 0) return null;
    return mode;
}

pub fn displayWidth() i64 {
    return if (displayMode()) |m| m.w else 0;
}

pub fn displayHeight() i64 {
    return if (displayMode()) |m| m.h else 0;
}

/// How often the screen shows a new picture, in a second.
pub fn displayRate() i64 {
    const m = displayMode() orelse return 60;
    return if (m.refresh_rate > 0) m.refresh_rate else 60;
}

pub fn windowOpen(w: i64, h: i64) bool {
    if (w < 1 or h < 1 or w > 16384 or h > 16384) return false;
    const centered = c.SDL_WINDOWPOS_CENTERED;
    window = c.SDL_CreateWindow("swen", centered, centered, @intCast(w), @intCast(h), c.SDL_WINDOW_RESIZABLE);
    if (window == null) return false;
    stale_all = true;
    c.SDL_StartTextInput();
    const driver = c.SDL_GetCurrentVideoDriver();
    on_wayland = driver != null and std.mem.eql(u8, std.mem.span(driver), "wayland");
    return c.SDL_GetWindowSurface(window) != null;
}

/// Marks a repainted part of the canvas, in whole pixels, for the next `present`.
pub fn upload(x0: f64, y0: f64, x1: f64, y1: f64) void {
    if (stale_count == stale.len) {
        stale_all = true;
        return;
    }
    stale[stale_count] = .{
        .x = @intFromFloat(x0),
        .y = @intFromFloat(y0),
        .w = @intFromFloat(x1 - x0),
        .h = @intFromFloat(y1 - y0),
    };
    stale_count += 1;
}

/// Puts the marked parts on the screen, and only those: copying the whole window
/// for one changed word costs far more than drawing the word.
pub fn present() void {
    // SDL makes a new, empty surface after a resize.
    const target = c.SDL_GetWindowSurface(window) orelse return;
    if (target.*.w != shown_w or target.*.h != shown_h) stale_all = true;
    if (surface) |s| c.cairo_surface_flush(s);

    if (stale_all) {
        _ = c.SDL_FillRect(target, null, c.SDL_MapRGB(target.*.format, 0, 0, 0));
        _ = c.SDL_BlitSurface(picture, null, target, null);
        _ = c.SDL_UpdateWindowSurface(window);
    } else {
        // A blit reports the part that was inside the window, maybe none.
        var sent: [stale.len]c.SDL_Rect = undefined;
        var count: usize = 0;
        for (stale[0..stale_count]) |part| {
            var from = part;
            var to = part;
            _ = c.SDL_BlitSurface(picture, &from, target, &to);
            if (to.w <= 0 or to.h <= 0) continue;
            sent[count] = to;
            count += 1;
        }
        if (count > 0) _ = c.SDL_UpdateWindowSurfaceRects(window, &sent, @intCast(count));
    }
    stale_all = false;
    stale_count = 0;
    shown_w = target.*.w;
    shown_h = target.*.h;
}

/// Puts the whole window on the screen again, as after it was covered.
pub fn presentAll() void {
    stale_all = true;
    present();
}

extern "c" fn XConnectionNumber(*anyopaque) c_int;
extern "c" fn wl_display_get_fd(*anyopaque) c_int;

/// The connection to wait on for the display's events, or -1 if SDL has none.
pub fn displayConnection() i64 {
    var info: c.SDL_SysWMinfo = undefined;
    info.version = .{ .major = c.SDL_MAJOR_VERSION, .minor = c.SDL_MINOR_VERSION, .patch = c.SDL_PATCHLEVEL };
    if (c.SDL_GetWindowWMInfo(window, &info) == 0) return -1;
    if (info.subsystem == c.SDL_SYSWM_X11) return XConnectionNumber(@ptrCast(info.info.x11.display orelse return -1));
    if (info.subsystem == c.SDL_SYSWM_WAYLAND) return wl_display_get_fd(@ptrCast(info.info.wl.display orelse return -1));
    return -1;
}

/// The next thing that happened that the compositor cares about, or 0.
/// 1 quit, 2 button pressed, 3 resized, 4 needs presenting again, 6 button let go,
/// 7 key, 8 text. Movement and scrolling only show in `pointerNews`.
pub fn takeEvent() i64 {
    var e: c.SDL_Event = undefined;
    while (c.SDL_PollEvent(&e) != 0) {
        switch (e.type) {
            c.SDL_QUIT => return 1,
            c.SDL_MOUSEBUTTONDOWN, c.SDL_MOUSEBUTTONUP => {
                event_x = e.button.x;
                event_y = e.button.y;
                event_code = e.button.button;
                pointer_x = event_x;
                pointer_y = event_y;
                return if (e.type == c.SDL_MOUSEBUTTONDOWN) 2 else 6;
            },
            c.SDL_MOUSEMOTION => {
                pointer_x = e.motion.x;
                pointer_y = e.motion.y;
                pointer_moved = true;
            },
            c.SDL_MOUSEWHEEL => {
                const way: f64 = if (e.wheel.direction == c.SDL_MOUSEWHEEL_FLIPPED) -1 else 1;
                wheel_x = std.math.clamp(wheel_x + way * wheelSteps(e.wheel.preciseX), -1000, 1000);
                wheel_y = std.math.clamp(wheel_y - way * wheelSteps(e.wheel.preciseY), -1000, 1000);
            },
            c.SDL_KEYDOWN, c.SDL_KEYUP => {
                event_code = @intCast(e.key.keysym.scancode);
                event_symbol = e.key.keysym.sym;
                event_mods = e.key.keysym.mod;
                event_state = if (e.type == c.SDL_KEYUP) 0 else if (e.key.repeat != 0) 2 else 1;
                return 7;
            },
            c.SDL_TEXTINPUT => {
                keepText(std.mem.sliceTo(&e.text.text, 0));
                if (event_text_len > 0) return 8;
            },
            c.SDL_WINDOWEVENT => switch (e.window.event) {
                c.SDL_WINDOWEVENT_SIZE_CHANGED => {
                    event_x = e.window.data1;
                    event_y = e.window.data2;
                    return 3;
                },
                c.SDL_WINDOWEVENT_EXPOSED => return 4,
                else => {},
            },
            else => {},
        }
    }
    return 0;
}

fn wheelSteps(v: f32) f64 {
    return if (std.math.isFinite(v)) v else 0;
}

/// Keeps typed text if it is UTF-8, and leaves out control characters: Enter and
/// the like are keys, and nothing else has a reason to be in there.
fn keepText(raw: []const u8) void {
    event_text_len = 0;
    const view = std.unicode.Utf8View.init(raw) catch return;
    var all = view.iterator();
    while (all.nextCodepointSlice()) |part| {
        const point = std.unicode.utf8Decode(part) catch return;
        if (point < 0x20 or (point >= 0x7f and point < 0xa0)) continue;
        if (event_text_len + part.len > event_text.len) return;
        @memcpy(event_text[event_text_len..][0..part.len], part);
        event_text_len += part.len;
    }
}

pub fn eventText() []const u8 {
    return event_text[0..event_text_len];
}

pub fn eventCode() i64 {
    return event_code;
}

pub fn eventSymbol() i64 {
    return event_symbol;
}

pub fn eventState() i64 {
    return event_state;
}

/// The keys held with others: 1 shift, 2 control, 4 alt, 8 super, added up. As they
/// were at the event that was taken last: SDL's own answer is about the latest it
/// has read, and would let a shortcut that was tapped quickly pass for a plain key.
pub fn modifiers() i64 {
    const m = event_mods;
    var sum: i64 = 0;
    if (m & c.KMOD_SHIFT != 0) sum += 1;
    if (m & c.KMOD_CTRL != 0) sum += 2;
    if (m & c.KMOD_ALT != 0) sum += 4;
    if (m & c.KMOD_GUI != 0) sum += 8;
    return sum;
}

pub fn pointerNews() bool {
    return pointer_moved or wheel_x != 0 or wheel_y != 0;
}

pub fn pointerMoved() bool {
    return pointer_moved;
}

pub fn pointerX() i64 {
    return pointer_x;
}

pub fn pointerY() i64 {
    return pointer_y;
}

/// Steps of the wheel, positive to the right and down.
pub fn wheelX() f64 {
    return wheel_x;
}

pub fn wheelY() f64 {
    return wheel_y;
}

pub fn settlePointer() void {
    pointer_moved = false;
    wheel_x = 0;
    wheel_y = 0;
}

extern "c" fn XEventsQueued(*anyopaque, c_int) c_int;

/// Whether an event has been read from the display's connection and not been taken:
/// `poll` would not see it. Presenting reads them along the way, and SDL says once
/// in a while that there are none only to end a round of asking.
pub fn holdsEvents() bool {
    if (c.SDL_PeepEvents(null, 0, c.SDL_PEEKEVENT, c.SDL_FIRSTEVENT, c.SDL_LASTEVENT) > 0) return true;
    var info: c.SDL_SysWMinfo = undefined;
    info.version = .{ .major = c.SDL_MAJOR_VERSION, .minor = c.SDL_MINOR_VERSION, .patch = c.SDL_PATCHLEVEL };
    if (c.SDL_GetWindowWMInfo(window, &info) == 0 or info.subsystem != c.SDL_SYSWM_X11) return false;
    return XEventsQueued(@ptrCast(info.info.x11.display orelse return false), 0) > 0;
}

/// Whether a key is held that SDL repeats by its own clock, unseen by `poll`.
pub fn repeats() bool {
    if (!on_wayland) return false;
    var n: c_int = 0;
    const keys = c.SDL_GetKeyboardState(&n) orelse return false;
    for (keys[0..@intCast(n)]) |k| if (k != 0) return true;
    return false;
}

pub fn eventX() i64 {
    return event_x;
}

pub fn eventY() i64 {
    return event_y;
}

pub fn close() void {
    canvasClose();
    if (window) |w| c.SDL_DestroyWindow(w);
    window = null;
    c.SDL_Quit();
}
