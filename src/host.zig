//! The edge of the program: what is drawn, and SDL for a window and input. Boxes,
//! rounded corners, clips and letters on whole pixels are drawn here. Cairo does
//! what is turned, scaled or between pixels, and other scripts. Doxa calls C
//! through Zig, so this file is Zig; it knows nothing about scenes. Only scalars and
//! borrowed strings cross, and no Doxa memory is kept.

const std = @import("std");
const c = @cImport({
    @cInclude("time.h");
    @cInclude("cairo/cairo.h");
    @cInclude("SDL2/SDL.h");
    // First, or the names in SDL's header hide what it declares.
    @cInclude("wayland-client.h");
    @cInclude("SDL2/SDL_syswm.h");
});

var surface: ?*c.cairo_surface_t = null;
var cr: ?*c.cairo_t = null;
/// Pixels to a unit of the scene, whose lengths all come in here unscaled.
var scale: f64 = 1;
/// The canvas, in pixels.
var canvas_w: i32 = 0;
var canvas_h: i32 = 0;
/// A 1x1 canvas for fonts, which are needed before there is anything to draw on.
var ruler_surface: ?*c.cairo_surface_t = null;
var ruler: ?*c.cairo_t = null;

var window: ?*c.SDL_Window = null;
/// The canvas's pixels as SDL sees them, if they are not the window's own; it owns
/// none of them.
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

/// Beyond this size a corner or a font is left to Cairo, so that what is kept stays
/// small whatever an app asks for.
const MAX_CORNER = 64;
const MAX_KEPT_FONT = 72;
/// All letters kept, in bytes. When there are more, they are all forgotten.
const MAX_LETTERS = 2 << 20;
/// How many times the canvas clips and layers inside each other may hold. Those
/// beyond it are left out: only their edges or their fading are lost.
const MAX_HELD = 8;

const Area = struct {
    x0: i32,
    y0: i32,
    x1: i32,
    y1: i32,

    fn meet(a: Area, b: Area) Area {
        const x0 = @max(a.x0, b.x0);
        const y0 = @max(a.y0, b.y0);
        return .{ .x0 = x0, .y0 = y0, .x1 = @max(x0, @min(a.x1, b.x1)), .y1 = @max(y0, @min(a.y1, b.y1)) };
    }

    fn empty(a: Area) bool {
        return a.x1 <= a.x0 or a.y1 <= a.y0;
    }

    fn size(a: Area) usize {
        return @as(usize, @intCast(a.x1 - a.x0)) * @as(usize, @intCast(a.y1 - a.y0));
    }
};

/// Pixels to draw on, the canvas or a layer. `x` and `y` are where on the canvas
/// the first one is.
const Target = struct {
    surface: *c.cairo_surface_t,
    px: [*]u32,
    stride: usize,
    x: i32 = 0,
    y: i32 = 0,

    fn of(s: *c.cairo_surface_t) Target {
        return .{
            .surface = s,
            .px = @ptrCast(@alignCast(c.cairo_image_surface_get_data(s))),
            .stride = @intCast(@divExact(c.cairo_image_surface_get_stride(s), 4)),
        };
    }

    /// Part of a line, which must be inside.
    fn run(t: Target, y: i32, x0: i32, x1: i32) []u32 {
        const line = t.px + @as(usize, @intCast(y - t.y)) * t.stride;
        return line[@intCast(x0 - t.x)..@intCast(x1 - t.x)];
    }
};

var target: Target = undefined;
/// For tests: Cairo draws everything, to compare with.
var cairo_only = false;
/// Whether the canvas is the window's own memory, so that nothing need be copied.
var straight = false;
/// Marks the window's memory as the canvas. SDL makes new memory without the mark
/// when the window changes, and the old is gone then.
var mark: u8 = 0;

/// All that is being painted.
var painted: Area = undefined;
/// What of it lies inside every clip. Edges of clips that are not on whole pixels
/// are put right when the clip ends.
var area: Area = undefined;
/// Nothing is cleared until something is drawn, as the first box may cover it all.
var uncleared = false;
var matrix: [6]f64 = .{ 1, 0, 0, 1, 0, 0 };

/// Cairo draws on the same pixels. It must be told before and after that somebody
/// else does, and gets the clip and the matrix only when it is needed.
var cairo_turn = false;
var cairo_clip = false;
var cairo_matrix = false;

/// A clip or layer that is entered, and how to get back out.
const Entered = struct {
    area: Area,
    edges: usize,
    held: usize,
    layer: bool = false,
    target: Target,
    cr: ?*c.cairo_t,
};
var entered: std.ArrayList(Entered) = .empty;
/// Pixels to mix back in when a clip ends, and how much each is covered.
const Edge = struct { area: Area, held: usize };
var edges: std.ArrayList(Edge) = .empty;
/// What the edges hold: the pixels of each, then their coverage.
var held: std.ArrayList(u32) = .empty;
/// Pixels in layers.
var layered: usize = 0;

const memory = std.heap.c_allocator;

/// Opens a canvas for this many units.
pub fn canvasOpen(wide: i64, high: i64) bool {
    forgetLines();
    canvasClose();
    const w = toPixels(wide) orelse return false;
    const h = toPixels(high) orelse return false;
    if (shm != null) {
        const p = pageMake(@intCast(w), @intCast(h)) orelse return false;
        canvas_w = @intCast(w);
        canvas_h = @intCast(h);
        pageTurn(p);
        stale_all = true;
        return true;
    }
    const own = windowPixels(w, h);
    const s = (if (own) |p|
        c.cairo_image_surface_create_for_data(@ptrCast(p.pixels), c.CAIRO_FORMAT_ARGB32, @intCast(w), @intCast(h), p.pitch)
    else
        c.cairo_image_surface_create(c.CAIRO_FORMAT_ARGB32, @intCast(w), @intCast(h))) orelse return false;
    if (c.cairo_surface_status(s) != c.CAIRO_STATUS_SUCCESS) {
        c.cairo_surface_destroy(s);
        return false;
    }
    surface = s;
    cr = c.cairo_create(s);
    canvas_w = @intCast(w);
    canvas_h = @intCast(h);
    target = .of(s);
    cairo_turn = false;
    stale_all = true;
    if (own) |p| {
        p.userdata = &mark;
        straight = true;
        return true;
    }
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
    return true;
}

fn toPixels(units: i64) ?i64 {
    if (units < 1 or units > 16384) return null;
    const n = @round(@as(f64, @floatFromInt(units)) * scale);
    return if (n < 1 or n > 16384) null else @intFromFloat(n);
}

pub fn scaleNow() f64 {
    return scale;
}

/// Sets how many pixels a unit has. The canvas must be opened again after it, and
/// all text measured.
pub fn setScale(to: f64) bool {
    if (!(to >= 0.5 and to <= 8)) return false;
    scale = to;
    return true;
}

/// The last place at or before this one, in units, where a pixel begins.
pub fn pixelBefore(v: f64) f64 {
    return @floor(v * scale) / scale;
}

/// The first at or after it where one ends.
pub fn pixelAfter(v: f64) f64 {
    return @ceil(v * scale) / scale;
}

/// The number in a text, or 0.
pub fn numberOf(text: []const u8) f64 {
    return std.fmt.parseFloat(f64, text) catch 0;
}

/// Takes on the scale of the window's screen. True if it was another.
pub fn followScale() bool {
    const now = windowScale();
    return now != scale and setScale(now);
}

fn windowScale() f64 {
    if (window == null) return scale;
    var w: c_int = 0;
    var h: c_int = 0;
    var pw: c_int = 0;
    var ph: c_int = 0;
    c.SDL_GetWindowSize(window, &w, &h);
    c.SDL_GetWindowSizeInPixels(window, &pw, &ph);
    if (w < 1 or h < 1 or pw < 1 or ph < 1) return scale;
    // Pixels are whole and Wayland counts scales in 120ths, so the longer side tells.
    const ratio = if (w > h) @as(f64, @floatFromInt(pw)) / @as(f64, @floatFromInt(w)) else @as(f64, @floatFromInt(ph)) / @as(f64, @floatFromInt(h));
    const to = @round(ratio * 120) / 120;
    return if (to >= 0.5 and to <= 8) to else scale;
}

/// The window's memory, if it is as large as the canvas and has Cairo's pixels.
fn windowPixels(w: i64, h: i64) ?*c.SDL_Surface {
    if (window == null) return null;
    const p: *c.SDL_Surface = c.SDL_GetWindowSurface(window) orelse return null;
    const f = p.format;
    const alike = f.*.BytesPerPixel == 4 and f.*.Rmask == 0xff0000 and f.*.Gmask == 0xff00 and f.*.Bmask == 0xff;
    if (p.w != w or p.h != h or !alike or @mod(p.pitch, 4) != 0 or p.pixels == null) return null;
    return p;
}

/// False if the window took its memory back or has another scale. The canvas must be
/// opened again then, and all of it painted. Asks the window, so it holds until the
/// next event is taken.
pub fn canvasKept() bool {
    if (windowScale() != scale) return false;
    if (!straight) return true;
    const p: *c.SDL_Surface = c.SDL_GetWindowSurface(window) orelse return false;
    return p.userdata == @as(?*anyopaque, &mark) and p.w == canvas_w and p.h == canvas_h;
}

fn canvasClose() void {
    if (page != null) {
        for (&pages) |*p| pageDrop(p);
        page = null;
        cr = null;
        surface = null;
        return;
    }
    if (picture) |p| c.SDL_FreeSurface(p);
    if (cr) |x| c.cairo_destroy(x);
    if (surface) |s| c.cairo_surface_destroy(s);
    picture = null;
    cr = null;
    surface = null;
    straight = false;
}

pub fn drawWithCairo(only: bool) void {
    cairo_only = only;
}

// ---- pages: the canvas on Wayland

// SDL would send the whole window through the GPU for one changed word. Here the
// canvas is memory that the display server reads as well, and it is told which part
// changed. While it may still be reading, the next frame goes to another page.
//
// After every frame SDL marks all of the window as changed, and the server would take
// in the whole picture again. It does so when the server says that a frame was shown,
// so that is sent to a queue that nobody reads (`shm_unread`). A surface of our own
// above the window avoids it too, but Hyprland takes twice as long for large changes.

/// A buffer that begins this far into a page. It is asked for with `params`, and there
/// once the server has answered.
const View = struct {
    of: ?*Page = null,
    offset: usize = 0,
    params: ?*c.struct_wl_proxy = null,
    buffer: ?*c.struct_wl_buffer = null,
    refused: bool = false,

    fn drop(v: *View) void {
        if (v.params) |x| paramsDrop(x);
        if (v.buffer) |b| c.wl_buffer_destroy(b);
        v.* = .{};
    }
};

const Page = struct {
    buffer: ?*c.struct_wl_buffer = null,
    pixels: []align(4096) u8 = &.{},
    /// Makes buffers at other offsets, for a page that the server copies.
    pool: ?*c.struct_wl_shm_pool = null,
    /// The same for a page that the GPU reads in place: its file, and the buffers made
    /// so far. The first begins at 0.
    fd: c_int = -1,
    views: [10]View = @splat(.{}),
    /// Where in `pixels` the canvas begins.
    offset: usize = 0,
    surface: *c.cairo_surface_t = undefined,
    cr: *c.cairo_t = undefined,
    w: i32 = 0,
    h: i32 = 0,
    /// Bytes from one line to the next.
    pitch: i32 = 0,
    /// Handed over, and not given back yet.
    busy: bool = false,
    /// Where it is behind the page that is drawn on.
    behind: [64]Area = undefined,
    behind_count: usize = 0,
    behind_all: bool = false,
};
var pages: [4]Page = .{ .{}, .{}, .{}, .{} };
/// The page that is drawn on. It is never behind.
var page: ?*Page = null;
/// It was handed over since something was drawn.
var handed = false;
var shm: ?*c.struct_wl_shm = null;
var shm_display: ?*c.struct_wl_display = null;
/// Our objects have a queue of their own, so that SDL never sees their events.
var shm_queue: ?*c.struct_wl_event_queue = null;
var shm_registry: ?*c.struct_wl_registry = null;
var shm_surface: ?*c.struct_wl_surface = null;
/// Takes what the server says about SDL's surface. That is little, and SDL needs only
/// the first of it, which comes the usual way.
var shm_unread: ?*c.struct_wl_event_queue = null;

// With `udmabuf` the kernel lets the GPU read a page where it is, and the server need
// not copy it. libwayland has no code for this protocol, so its messages are described
// here: those of version 3 of linux-dmabuf, in the order of their numbers.

const Face = c.struct_wl_interface;
const Message = c.struct_wl_message;

fn wireMessage(name: [*:0]const u8, signature: [*:0]const u8, types: []const ?*const Face) Message {
    return .{ .name = name, .signature = signature, .types = @ptrCast(@constCast(types.ptr)) };
}
const plain_types = [_]?*const Face{null} ** 6;
const params_types = [_]?*const Face{&params_face};
const made_types = [_]?*const Face{ &c.wl_buffer_interface, null, null, null, null };
const params_requests = [_]Message{
    wireMessage("destroy", "", &plain_types),
    wireMessage("add", "huuuuu", &plain_types),
    wireMessage("create", "iiuu", &plain_types),
    wireMessage("create_immed", "2niiuu", &made_types),
};
const params_events = [_]Message{ wireMessage("created", "n", &made_types), wireMessage("failed", "", &plain_types) };
const params_face: Face = .{ .name = "zwp_linux_buffer_params_v1", .version = 3, .method_count = 4, .methods = &params_requests, .event_count = 2, .events = &params_events };
const direct_requests = [_]Message{ wireMessage("destroy", "", &plain_types), wireMessage("create_params", "n", &params_types) };
const direct_events = [_]Message{ wireMessage("format", "u", &plain_types), wireMessage("modifier", "3uuu", &plain_types) };
const direct_face: Face = .{ .name = "zwp_linux_dmabuf_v1", .version = 3, .method_count = 2, .methods = &direct_requests, .event_count = 2, .events = &direct_events };

/// "XR24": the pixels as they are here. A modifier of 0 says that lines follow each other.
const XRGB = 0x34325258;
/// The GPU wants lines to begin at such a multiple.
const LINE = 256;

/// What makes such buffers, or null if the server, the kernel or the GPU will not.
var direct: ?*c.struct_wl_proxy = null;
/// The server takes our kind of pixels.
var direct_fits = false;

fn directFormat(_: ?*anyopaque, _: ?*c.struct_wl_proxy, _: u32) callconv(.c) void {}
fn directModifier(_: ?*anyopaque, _: ?*c.struct_wl_proxy, format: u32, high: u32, low: u32) callconv(.c) void {
    if (format == XRGB and high == 0 and low == 0) direct_fits = true;
}
const DirectListener = extern struct { format: *const @TypeOf(directFormat), modifier: *const @TypeOf(directModifier) };
const direct_listener: DirectListener = .{ .format = directFormat, .modifier = directModifier };

fn directMade(data: ?*anyopaque, _: ?*c.struct_wl_proxy, buffer: ?*c.struct_wl_buffer) callconv(.c) void {
    const to: *?*c.struct_wl_buffer = @ptrCast(@alignCast(data));
    to.* = buffer;
}
fn directRefused(_: ?*anyopaque, _: ?*c.struct_wl_proxy) callconv(.c) void {}
const ParamsListener = extern struct { created: *const @TypeOf(directMade), failed: *const @TypeOf(directRefused) };
const params_listener: ParamsListener = .{ .created = directMade, .failed = directRefused };

extern "c" fn ioctl(c_int, c_ulong, ...) c_int;

/// The memory of a file as something that the GPU can read, or null.
fn gpuMemory(fd: c_int, size: usize) ?c_int {
    const F_ADD_SEALS = 1033;
    const SEAL_SHRINK = 2;
    if (std.c.fcntl(fd, F_ADD_SEALS, @as(c_int, SEAL_SHRINK)) != 0) return null;
    const device = std.c.open("/dev/udmabuf", .{ .ACCMODE = .RDWR, .CLOEXEC = true });
    if (device < 0) return null;
    defer _ = std.c.close(device);
    const Ask = extern struct { file: u32, flags: u32, offset: u64, size: u64 };
    const UDMABUF_CREATE = 0x40187542;
    const CLOEXEC = 1;
    var ask: Ask = .{ .file = @intCast(fd), .flags = CLOEXEC, .offset = 0, .size = size };
    const made = ioctl(device, UDMABUF_CREATE, &ask);
    return if (made < 0) null else made;
}

/// Asks the server for a buffer that the GPU reads in place. The listener hears of it.
fn directAsk(fd: c_int, size: usize, offset: usize, w: i32, h: i32, pitch: i32, listener: *const ParamsListener, data: ?*anyopaque) ?*c.struct_wl_proxy {
    const makes = direct orelse return null;
    const shared = gpuMemory(fd, size) orelse return null;
    defer _ = std.c.close(shared);
    const none: ?*anyopaque = null;
    const params = c.wl_proxy_marshal_flags(makes, 1, &params_face, 3, 0, none) orelse return null;
    _ = c.wl_proxy_add_listener(params, @ptrCast(@constCast(listener)), data);
    const zero: u32 = 0;
    _ = c.wl_proxy_marshal_flags(params, 1, null, 3, 0, shared, zero, @as(u32, @intCast(offset)), @as(u32, @intCast(pitch)), zero, zero);
    _ = c.wl_proxy_marshal_flags(params, 2, null, 3, 0, w, h, @as(u32, XRGB), zero);
    return params;
}

fn paramsDrop(params: *c.struct_wl_proxy) void {
    _ = c.wl_proxy_marshal_flags(params, 0, null, 3, c.WL_MARSHAL_FLAG_DESTROY);
}

/// Such a buffer, or null. Waits for the answer: the way without waiting ends the
/// connection if it is refused.
fn directBuffer(fd: c_int, size: usize, w: i32, h: i32, pitch: i32) ?*c.struct_wl_buffer {
    var made: ?*c.struct_wl_buffer = null;
    const params = directAsk(fd, size, 0, w, h, pitch, &params_listener, @ptrCast(&made)) orelse return null;
    defer paramsDrop(params);
    _ = c.wl_display_roundtrip_queue(shm_display, shm_queue);
    return made;
}

fn viewMade(data: ?*anyopaque, params: ?*c.struct_wl_proxy, buffer: ?*c.struct_wl_buffer) callconv(.c) void {
    const v: *View = @ptrCast(@alignCast(data));
    _ = c.wl_buffer_add_listener(buffer, &page_listener, v.of);
    v.buffer = buffer;
    v.params = null;
    paramsDrop(params.?);
}
fn viewRefused(data: ?*anyopaque, params: ?*c.struct_wl_proxy) callconv(.c) void {
    const v: *View = @ptrCast(@alignCast(data));
    v.refused = true;
    v.params = null;
    paramsDrop(params.?);
}
const view_listener: ParamsListener = .{ .created = viewMade, .failed = viewRefused };

fn directClose() void {
    if (direct) |x| _ = c.wl_proxy_marshal_flags(x, 0, null, 3, c.WL_MARSHAL_FLAG_DESTROY);
    direct = null;
    direct_fits = false;
}

fn globalCame(_: ?*anyopaque, registry: ?*c.struct_wl_registry, name: u32, kind: [*c]const u8, version: u32) callconv(.c) void {
    const what = std.mem.span(kind);
    if (shm == null and std.mem.eql(u8, what, "wl_shm")) {
        shm = @ptrCast(c.wl_registry_bind(registry, name, &c.wl_shm_interface, 1));
    } else if (direct == null and version >= 3 and std.mem.eql(u8, what, "zwp_linux_dmabuf_v1")) {
        direct = @ptrCast(c.wl_registry_bind(registry, name, &direct_face, 3));
        if (direct) |x| _ = c.wl_proxy_add_listener(x, @ptrCast(@constCast(&direct_listener)), null);
    }
}
fn globalWent(_: ?*anyopaque, _: ?*c.struct_wl_registry, _: u32) callconv(.c) void {}
const registry_listener: c.struct_wl_registry_listener = .{ .global = globalCame, .global_remove = globalWent };

fn pageBack(data: ?*anyopaque, _: ?*c.struct_wl_buffer) callconv(.c) void {
    const p: *Page = @ptrCast(@alignCast(data));
    p.busy = false;
}
const page_listener: c.struct_wl_buffer_listener = .{ .release = pageBack };

/// False if the display cannot do it; SDL shows the canvas then.
fn shmOpen() bool {
    var info: c.SDL_SysWMinfo = undefined;
    info.version = .{ .major = c.SDL_MAJOR_VERSION, .minor = c.SDL_MINOR_VERSION, .patch = c.SDL_PATCHLEVEL };
    if (c.SDL_GetWindowWMInfo(window, &info) == 0 or info.subsystem != c.SDL_SYSWM_WAYLAND) return false;
    shm_display = info.info.wl.display;
    shm_surface = info.info.wl.surface;
    // Before version 4 a surface takes no damage in pixels.
    if (shm_display == null or shm_surface == null or c.wl_surface_get_version(shm_surface) < 4) return false;
    shm_queue = c.wl_display_create_queue(shm_display) orelse return false;
    const ours = c.wl_proxy_create_wrapper(shm_display) orelse return false;
    c.wl_proxy_set_queue(@ptrCast(ours), shm_queue);
    shm_registry = c.wl_display_get_registry(@ptrCast(ours));
    c.wl_proxy_wrapper_destroy(ours);
    if (shm_registry != null) {
        _ = c.wl_registry_add_listener(shm_registry, &registry_listener, null);
        _ = c.wl_display_roundtrip_queue(shm_display, shm_queue);
        // Once more, for what it takes.
        if (direct != null) _ = c.wl_display_roundtrip_queue(shm_display, shm_queue);
        if (!direct_fits) directClose();
    }
    if (shm != null) shm_unread = c.wl_display_create_queue(shm_display);
    if (shm_unread == null) {
        shmClose();
        return false;
    }
    // What SDL asks of the surface from now on is answered there.
    c.wl_proxy_set_queue(@ptrCast(shm_surface), shm_unread);
    return true;
}

/// After the window is gone, which still has the queue.
fn shmClose() void {
    directClose();
    if (shm) |x| c.wl_shm_destroy(x);
    if (shm_registry) |x| c.wl_registry_destroy(x);
    if (shm_queue) |x| c.wl_event_queue_destroy(x);
    if (shm_unread) |x| c.wl_event_queue_destroy(x);
    shm_surface = null;
    shm_unread = null;
    shm = null;
    shm_registry = null;
    shm_queue = null;
}

/// A new page in the first free place, black and behind in everything.
fn pageMake(w: i32, h: i32) ?*Page {
    const p = for (&pages) |*p| {
        if (p.buffer == null) break p;
    } else return null;
    const pitch = std.mem.alignForward(i32, w * 4, LINE);
    const size = std.mem.alignForward(usize, @as(usize, @intCast(pitch)) * @as(usize, @intCast(h)), std.heap.pageSize());
    // A pool counts its bytes in 31 bits.
    if (size > std.math.maxInt(i32)) return null;
    // Room for a released page to slide by up to 128 lines, and more where a unit has
    // more pixels (`slidePage`). It takes no memory until then: the first buffer for the
    // GPU leaves it out.
    const dense: usize = @intFromFloat(@ceil(scale));
    const extra = @min(@as(usize, @intCast(pitch)) * 128 * dense, 512 * 1024 * dense * dense);
    const capacity = if (size + extra <= std.math.maxInt(i32)) size + extra else size;
    const fd = std.c.memfd_create("swen", std.os.linux.MFD.CLOEXEC | std.os.linux.MFD.ALLOW_SEALING);
    if (fd < 0) return null;
    var keep_fd = false;
    defer if (!keep_fd) {
        _ = std.c.close(fd);
    };
    if (std.c.ftruncate(fd, @intCast(capacity)) != 0) return null;
    const at = std.c.mmap(null, capacity, .{ .READ = true, .WRITE = true }, .{ .TYPE = .SHARED }, fd, 0);
    if (at == std.c.MAP_FAILED) return null;
    const bytes = @as([*]align(4096) u8, @ptrCast(@alignCast(at)))[0..capacity];
    var pool: ?*c.struct_wl_shm_pool = null;
    const buffer = directBuffer(fd, size, w, h, pitch) orelse other: {
        // Refused once, it is not asked for again.
        directClose();
        pool = c.wl_shm_create_pool(shm, fd, @intCast(capacity)) orelse break :other null;
        break :other c.wl_shm_pool_create_buffer(pool, 0, w, h, pitch, c.WL_SHM_FORMAT_XRGB8888);
    };
    const s = c.cairo_image_surface_create_for_data(bytes.ptr, c.CAIRO_FORMAT_ARGB32, w, h, pitch);
    const x = c.cairo_create(s);
    p.* = .{ .buffer = buffer, .pixels = bytes, .pool = pool, .surface = s.?, .cr = x.?, .w = w, .h = h, .pitch = pitch, .behind_all = true };
    if (buffer == null or c.cairo_status(x) != c.CAIRO_STATUS_SUCCESS) {
        pageDrop(p);
        return null;
    }
    _ = c.wl_buffer_add_listener(buffer, &page_listener, p);
    if (pool == null) {
        p.views[0].buffer = buffer;
        p.fd = fd;
        keep_fd = true;
    }
    return p;
}

fn pageDrop(p: *Page) void {
    if (p.pixels.len == 0) return;
    c.cairo_destroy(p.cr);
    c.cairo_surface_destroy(p.surface);
    if (p.fd >= 0) {
        for (&p.views) |*v| v.drop();
        _ = std.c.close(p.fd);
    } else if (p.buffer) |b| c.wl_buffer_destroy(b);
    if (p.pool) |pool| c.wl_shm_pool_destroy(pool);
    _ = std.c.munmap(p.pixels.ptr, p.pixels.len);
    p.* = .{};
}

/// A buffer that begins this far into a released page, or null if there is none yet.
/// The GPU's are kept, since the server has work with each new one. They are asked for
/// without waiting, and there the next time around.
fn pageView(p: *Page, offset: usize) ?*c.struct_wl_buffer {
    if (p.pool) |pool| {
        const made = c.wl_shm_pool_create_buffer(pool, @intCast(offset), p.w, p.h, p.pitch, c.WL_SHM_FORMAT_XRGB8888) orelse return null;
        _ = c.wl_buffer_add_listener(made, &page_listener, p);
        return made;
    }
    if (p.fd < 0) return null;
    var free: ?*View = null;
    for (&p.views, 0..) |*v, i| {
        const used = v.buffer != null or v.params != null or v.refused;
        if (used and v.offset == offset) return v.buffer;
        // With no place left, one from another line height makes room.
        if (!used) {
            if (free == null or free.?.buffer != null) free = v;
        } else if (free == null and i != 0 and v.buffer != null and v.offset != p.offset) free = v;
    }
    const v = free orelse return null;
    v.drop();
    v.offset = offset;
    v.of = p;
    v.params = directAsk(p.fd, p.pixels.len, offset, p.w, p.h, p.pitch, &view_listener, v);
    v.refused = v.params == null;
    return null;
}

/// Moves the start of a released page down by this many lines, which moves its picture
/// up. False if the lines are not there afterwards and have to be copied: at the end of
/// the page it goes back to the start, and without a buffer it stays as it is.
fn slidePage(p: *Page, rows: i32) bool {
    const pitch: usize = @intCast(p.pitch);
    const next = p.offset + pitch * @as(usize, @intCast(rows));
    const offset = if (next + pitch * @as(usize, @intCast(p.h)) <= p.pixels.len) next else 0;
    if (offset == p.offset) return false;
    const s = c.cairo_image_surface_create_for_data(p.pixels.ptr + offset, c.CAIRO_FORMAT_ARGB32, p.w, p.h, p.pitch) orelse return false;
    const x = c.cairo_create(s);
    const buffer = if (c.cairo_status(x) == c.CAIRO_STATUS_SUCCESS) pageView(p, offset) else null;
    if (buffer == null) {
        c.cairo_destroy(x);
        c.cairo_surface_destroy(s);
        return false;
    }
    if (p.pool != null) c.wl_buffer_destroy(p.buffer);
    c.cairo_destroy(p.cr);
    c.cairo_surface_destroy(p.surface);
    p.offset = offset;
    p.buffer = buffer;
    p.surface = s;
    p.cr = x.?;
    pageTurn(p);
    return offset == next;
}

/// Draws on this page from now on.
fn pageTurn(p: *Page) void {
    page = p;
    p.behind_all = false;
    p.behind_count = 0;
    handed = false;
    surface = p.surface;
    cr = p.cr;
    target = .of(p.surface);
    cairo_turn = false;
    cairo_clip = false;
    cairo_matrix = false;
}

/// Whether there is a page to draw on that the display is not reading. If not, the
/// frame should wait: the display is behind anyway, and will say when it gives one back.
pub fn canvasFree() bool {
    const now = page orelse return true;
    if (!handed) return true;
    _ = c.wl_display_dispatch_queue_pending(shm_display, shm_queue);
    if (!now.busy) return true;
    for (&pages) |*p| if (p.buffer == null or !p.busy) return true;
    return false;
}

/// Sees to it that the display is not reading what is about to be drawn on. All of
/// `painted` is about to be, so that much need not be brought up to date.
fn pageFree() void {
    const now = page orelse return;
    if (!handed) return;
    handed = false;
    // What has arrived: SDL reads the connection for every queue.
    _ = c.wl_display_dispatch_queue_pending(shm_display, shm_queue);
    if (!now.busy) return;
    const next = for (&pages) |*p| {
        if (p.buffer != null and !p.busy) break p;
        // With all of them out for long, or a click that needs the canvas as the scene
        // is, a torn picture is better than none.
    } else pageMake(canvas_w, canvas_h) orelse return;
    if (next.behind_all) {
        const all: Area = .{ .x0 = 0, .y0 = 0, .x1 = canvas_w, .y1 = canvas_h };
        pageCopy(next, now, all);
    } else for (next.behind[0..next.behind_count]) |a| pageCopy(next, now, a);
    pageTurn(next);
}

/// Copies an area but for what of it is about to be painted. While something scrolls
/// two frames differ by a few lines, and only those are copied.
fn pageCopy(to: *Page, from: *Page, a: Area) void {
    const gone = a.meet(painted);
    if (gone.empty()) return pageCopyAll(to, from, a);
    pageCopyAll(to, from, .{ .x0 = a.x0, .y0 = a.y0, .x1 = a.x1, .y1 = gone.y0 });
    pageCopyAll(to, from, .{ .x0 = a.x0, .y0 = gone.y1, .x1 = a.x1, .y1 = a.y1 });
    pageCopyAll(to, from, .{ .x0 = a.x0, .y0 = gone.y0, .x1 = gone.x0, .y1 = gone.y1 });
    pageCopyAll(to, from, .{ .x0 = gone.x1, .y0 = gone.y0, .x1 = a.x1, .y1 = gone.y1 });
}

fn pageCopyAll(to: *Page, from: *Page, a: Area) void {
    if (a.empty()) return;
    const pitch: usize = @intCast(to.pitch);
    const n: usize = @intCast((a.x1 - a.x0) * 4);
    var at = @as(usize, @intCast(a.y0)) * pitch + @as(usize, @intCast(a.x0)) * 4;
    var y = a.y0;
    while (y < a.y1) : (y += 1) {
        @memcpy(to.pixels[to.offset + at ..][0..n], from.pixels[from.offset + at ..][0..n]);
        at += pitch;
    }
}

fn pagePresent() void {
    const start = if (profiling) timestamp() else 0;
    const now = page.?;
    c.cairo_surface_flush(now.surface);
    const all: Area = .{ .x0 = 0, .y0 = 0, .x1 = canvas_w, .y1 = canvas_h };
    if (stale_all) {
        c.wl_surface_damage(shm_surface, 0, 0, std.math.maxInt(i32), std.math.maxInt(i32));
        for (&pages) |*p| p.behind_all = p != now;
    } else {
        if (stale_count == 0) return;
        for (stale[0..stale_count]) |s| {
            const a = all.meet(.{ .x0 = s.x, .y0 = s.y, .x1 = s.x + s.w, .y1 = s.y + s.h });
            if (a.empty()) continue;
            c.wl_surface_damage_buffer(shm_surface, a.x0, a.y0, a.x1 - a.x0, a.y1 - a.y0);
            for (&pages) |*p| {
                if (p == now or p.buffer == null) continue;
                if (p.behind_count == p.behind.len) p.behind_all = true;
                if (p.behind_all) continue;
                p.behind[p.behind_count] = a;
                p.behind_count += 1;
            }
        }
    }
    c.wl_surface_attach(shm_surface, now.buffer, 0, 0);
    c.wl_surface_commit(shm_surface);
    _ = c.wl_display_flush(shm_display);
    if (profiling) submit_ns = timestamp() - start;
    now.busy = true;
    handed = true;
    stale_all = false;
    stale_count = 0;
}

// The last opaque page of evenly spaced text. Keep exact bytes, never a
// borrowed scene string or a hash that could match the wrong pixels.
const Line = struct {
    bytes: [256]u8 = undefined,
    len: usize = 0,
};
var lines: [128]Line = undefined;
var line_count: usize = 0;
/// From one line to the next, in pixels and in units.
var line_pitch: i32 = 0;
var line_units: f64 = 0;
var line_paper: i64 = 0;
var line_size: f64 = 0;
var line_color: i64 = 0;
var line_overlay = false;
// After a verified scroll, this page holds the preceding frame. Only
// the first previous_keep scanlines survived that scroll unchanged.
var previous_page: ?*Page = null;
var previous_keep: i32 = 0;
/// Bit k: every line so far is the one that was k lines further down.
var shifts: u128 = 0;
/// By how many lines the picture moved from `previous_page` to the one after it.
var previous_shift: i32 = 0;
var recorded: usize = 0;
var scrolls: i64 = 0;
var copy_lines = true;

// Optional per-frame wall times. Submission ends at wl_display_flush,
// before the compositor necessarily reads the buffer.
var profiling = false;
var move_ns: i64 = 0;
var moved_bytes: i64 = 0;
var submit_ns: i64 = 0;

fn timestamp() i64 {
    var t: c.struct_timespec = undefined;
    _ = c.clock_gettime(c.CLOCK_MONOTONIC, &t);
    return t.tv_sec * 1_000_000_000 + t.tv_nsec;
}

pub fn profileFrame() void {
    profiling = true;
    move_ns = 0;
    moved_bytes = 0;
    submit_ns = 0;
}

pub fn moveTime() i64 {
    return move_ns;
}

pub fn moveBytes() i64 {
    return moved_bytes;
}

pub fn submitTime() i64 {
    return submit_ns;
}

/// Compare the same scene with the usual damage repaint.
pub fn disableScrollCopy() void {
    copy_lines = false;
}

pub fn scrollCount() i64 {
    return scrolls;
}

pub fn forgetLines() void {
    line_count = 0;
    previous_page = null;
}

/// The caller has checked that the background fills the canvas.
pub fn beginLines(pitch: f64, paper: i64, size: f64, color: i64) bool {
    if (!copy_lines or cairo_only) return false;
    // A line that is not a whole number of pixels high has another picture further up.
    const step = whole(pitch * scale) orelse return false;
    if (step < 1 or step > canvas_h) return false;
    if (@mod(canvas_h, step) != 0 or @divExact(canvas_h, step) > @as(i32, lines.len)) return false;
    const same = line_count != 0 and step == line_pitch and paper == line_paper and size == line_size and color == line_color;
    // Bits 1 to line_count - 1.
    shifts = if (same) (@as(u128, std.math.maxInt(u128)) >> @intCast(128 - line_count)) & ~@as(u128, 1) else 0;
    line_pitch = step;
    line_units = pitch;
    line_paper = paper;
    line_size = size;
    line_color = color;
    recorded = 0;
    return true;
}

/// Compare with the next old row before overwriting this one. Require
/// the actual ink, including descenders, to fit within the line.
pub fn recordLine(text: []const u8) bool {
    if (recorded >= lines.len or text.len > lines[0].bytes.len) return false;
    const font = fontFor(line_size * scale, .{ 1, 0, 0, 1 }) orelse return false;
    const all = lettersFor(font, text) orelse return false;
    const baseline = whole(@round(font.ascent)) orelse return false;
    // Letters stand on whole pixels, which must be as far apart as the lines are.
    const n: i32 = @intCast(recorded);
    const place = @as(f64, @floatFromInt(n)) * line_units * scale;
    if (@round(place + font.ascent) != @as(f64, @floatFromInt(n * line_pitch + baseline))) return false;
    for (text) |b| {
        const l = &all[b];
        if (l.h != 0 and (baseline + l.top < 0 or baseline + l.top + l.h > line_pitch)) return false;
    }
    var left = shifts;
    while (left != 0) : (left &= left - 1) {
        const k: usize = @ctz(left);
        if (recorded + k >= line_count) break;
        const old = &lines[recorded + k];
        if (!std.mem.eql(u8, old.bytes[0..old.len], text)) shifts &= ~(@as(u128, 1) << @intCast(k));
    }
    const row = &lines[recorded];
    @memcpy(row.bytes[0..text.len], text);
    row.len = text.len;
    recorded += 1;
    return true;
}

/// Return the first scanline still needing paint. A cursor in the old
/// bottom row must not be copied along with it. `changed` is how many lines
/// would be painted otherwise.
pub fn endLines(overlay: bool, changed: i64) i64 {
    if (recorded < 4 or recorded != @as(usize, @intCast(@divExact(canvas_h, line_pitch)))) {
        forgetLines();
        return 0;
    }
    // The smallest shift that fits keeps the most lines.
    const shift: i32 = if (shifts == 0) 0 else @ctz(shifts);
    const keep = canvas_h - line_pitch * (shift + @as(i32, if (line_overlay) 1 else 0));
    line_count = recorded;
    line_overlay = overlay;
    // On a page that is mostly blank a far shift may fit where few lines changed.
    if (shift == 0 or shift >= changed or keep <= 0) {
        previous_page = null;
        return 0;
    }

    // The entire canvas is being replaced. On Wayland copy straight from
    // the last submitted page, skipping the usual catch-up copy.
    ownTurn();
    const start = if (profiling) timestamp() else 0;
    const source = target;
    const source_page = page;
    const older = previous_page;
    previous_page = null;
    painted = .{ .x0 = 0, .y0 = 0, .x1 = canvas_w, .y1 = canvas_h };
    pageFree();
    // If all pages are held or allocation failed, leave the original
    // pixels untouched and let the normal damage path handle the frame.
    var retained: i32 = 0;
    if (page) |p| {
        if (p.busy) return 0;
        if (p == source_page) {
            // Only by one line: every other step would need its own buffers.
            if (shift == 1 and slidePage(p, line_pitch)) retained = keep;
        } else {
            // Sway commonly holds the last page until the next commit.
            // Slide the released page by two lines and copy just the gap.
            // previous_keep excludes any old cursor that needed repainting.
            if (p == older and shift == 1 and previous_shift == 1 and slidePage(p, 2 * line_pitch))
                retained = @min(keep, previous_keep - line_pitch);
            previous_page = source_page;
            previous_keep = keep;
            previous_shift = shift;
        }
    }
    const width = @as(usize, @intCast(canvas_w));
    if (retained < keep) {
        if (page != null or (source.stride == width and target.stride == width)) {
            // Wayland pages have the same pitch and own their row padding.
            const n = target.stride * @as(usize, @intCast(keep - retained));
            const dst = target.stride * @as(usize, @intCast(retained));
            const src = source.stride * @as(usize, @intCast(retained + shift * line_pitch));
            @memmove(target.px[dst..][0..n], source.px[src..][0..n]);
        } else {
            var y: i32 = 0;
            while (y < keep) : (y += 1) {
                @memcpy(target.run(y, 0, canvas_w), source.run(y + shift * line_pitch, 0, canvas_w));
            }
        }
    }
    if (profiling) {
        move_ns = timestamp() - start;
        moved_bytes = @as(i64, keep - retained) * (if (page) |p| p.pitch else canvas_w * 4);
    }
    scrolls += 1;
    return keep;
}

/// Starts repainting one rectangle: restricts drawing to it, and clears it unless
/// what comes first fills it anyway. `paintEnd` must follow.
pub fn paintBegin(x0: f64, y0: f64, x1: f64, y1: f64, clear: bool) void {
    painted = pixelsOf(x0, y0, x1, y1);
    uncleared = clear;
    pageFree();
    narrowTo(painted);
}

pub fn paintEnd() void {
    clearNow();
}

/// The pixels of a rectangle in units. `paint.doxa` has put its edges between
/// pixels, but dividing and multiplying may have moved them by a hair.
fn pixelsOf(x0: f64, y0: f64, x1: f64, y1: f64) Area {
    const hair = 1.0 / 512.0;
    const all: Area = .{ .x0 = 0, .y0 = 0, .x1 = canvas_w, .y1 = canvas_h };
    return around(x0 * scale + hair, y0 * scale + hair, x1 * scale - hair, y1 * scale - hair, all);
}

/// Where the next box or text goes, and how it is turned. Only the place is scaled
/// here: what is drawn scales its own size, so that upright things stay simple.
pub fn setMatrix(a: f64, b: f64, cc: f64, d: f64, tx: f64, ty: f64) bool {
    const e = tx * scale;
    const f = ty * scale;
    // A singular matrix would put the context in an error state for good.
    const det = a * d - b * cc;
    if (det == 0 or !std.math.isFinite(det) or !std.math.isFinite(e) or !std.math.isFinite(f)) return false;
    matrix = .{ a, b, cc, d, e, f };
    cairo_matrix = false;
    return true;
}

fn narrowTo(a: Area) void {
    area = a;
    cairo_clip = false;
}

fn clearNow() void {
    if (!uncleared) return;
    uncleared = false;
    if (painted.empty()) return;
    ownTurn();
    tint(painted, 0xff000000);
}

/// Before drawing without Cairo.
fn ownTurn() void {
    clearNow();
    if (!cairo_turn) return;
    c.cairo_surface_flush(target.surface);
    cairo_turn = false;
}

/// Before drawing with it.
fn cairoTurn() void {
    clearNow();
    if (!cairo_turn) {
        // It would otherwise take a new surface for empty.
        c.cairo_surface_flush(target.surface);
        c.cairo_surface_mark_dirty(target.surface);
        cairo_turn = true;
    }
    if (!cairo_clip) {
        c.cairo_reset_clip(cr);
        c.cairo_identity_matrix(cr);
        c.cairo_new_path(cr);
        c.cairo_rectangle(cr, @floatFromInt(area.x0), @floatFromInt(area.y0), @floatFromInt(area.x1 - area.x0), @floatFromInt(area.y1 - area.y0));
        c.cairo_clip(cr);
        cairo_clip = true;
        cairo_matrix = false;
    }
    if (!cairo_matrix) {
        c.cairo_identity_matrix(cr);
        applyMatrix(cr.?);
        cairo_matrix = true;
    }
}

fn applyMatrix(x: *c.cairo_t) void {
    var m: c.cairo_matrix_t = undefined;
    c.cairo_matrix_init(&m, matrix[0], matrix[1], matrix[2], matrix[3], matrix[4], matrix[5]);
    c.cairo_transform(x, &m);
}

/// A number that is as good as whole, or null. Cairo counts in 256ths of a pixel.
fn whole(v: f64) ?i32 {
    const n = @round(v);
    // Written so that NaN is not whole either.
    if (!(@abs(v - n) < 1.0 / 512.0 and @abs(n) < 1e6)) return null;
    return @intFromFloat(n);
}

/// The whole pixels that a rectangle touches, inside another.
fn around(x0: f64, y0: f64, x1: f64, y1: f64, inside: Area) Area {
    return Area.meet(inside, .{
        .x0 = within(@floor(x0), inside.x0, inside.x1),
        .y0 = within(@floor(y0), inside.y0, inside.y1),
        .x1 = within(@ceil(x1), inside.x0, inside.x1),
        .y1 = within(@ceil(y1), inside.y0, inside.y1),
    });
}

fn within(v: f64, least: i32, most: i32) i32 {
    if (!(v > @as(f64, @floatFromInt(least)))) return least;
    if (v >= @as(f64, @floatFromInt(most))) return most;
    return @intFromFloat(v);
}

/// Where a box is if it lies on whole pixels, or null if Cairo must draw it.
fn plain(w: f64, h: f64) ?Area {
    if (cairo_only or matrix[0] != 1 or matrix[1] != 0 or matrix[2] != 0 or matrix[3] != 1) return null;
    return .{
        .x0 = whole(matrix[4]) orelse return null,
        .y0 = whole(matrix[5]) orelse return null,
        .x1 = whole(matrix[4] + w) orelse return null,
        .y1 = whole(matrix[5] + h) orelse return null,
    };
}

/// One color over an area, which must lie inside the target.
fn tint(a: Area, ink: u32) void {
    if (a.empty()) return;
    var y = a.y0;
    while (y < a.y1) : (y += 1) pixels.veil(target.run(y, a.x0, a.x1), ink);
}

/// How much of each pixel a rounded box covers. Only the corners differ from box to
/// box, so this is of the smallest box with the same ones, drawn by Cairo once.
const Corners = struct {
    radius: f64 = 0,
    /// The size of that box, and how many pixels at each end belong to the corners.
    w: i32 = 0,
    h: i32 = 0,
    reach: i32 = 0,
    cover: []u8 = &.{},

    fn line(k: *const Corners, y: i32, x: i32, n: usize) []const u8 {
        return k.cover[@intCast(y * k.w + x)..][0..n];
    }
};
var corners: [16]Corners = @splat(.{});
var oldest_corners: usize = 0;

fn cornersFor(b: Area, radius: f64) ?*const Corners {
    if (!(radius <= MAX_CORNER)) return null;
    const reach: i32 = @intFromFloat(@ceil(radius));
    const w = @min(b.x1 - b.x0, 2 * reach);
    const h = @min(b.y1 - b.y0, 2 * reach);
    for (&corners) |*k| if (k.radius == radius and k.w == w and k.h == h) return k;

    const cover = memory.alloc(u8, @intCast(w * h)) catch return null;
    if (!coverOf(cover, .{ .x0 = 0, .y0 = 0, .x1 = w, .y1 = h }, false, @floatFromInt(w), @floatFromInt(h), radius)) {
        memory.free(cover);
        return null;
    }
    const k = &corners[oldest_corners];
    oldest_corners = (oldest_corners + 1) % corners.len;
    if (k.cover.len > 0) memory.free(k.cover);
    k.* = .{ .radius = radius, .w = w, .h = h, .reach = reach, .cover = cover };
    return k;
}

/// Has Cairo work out how much of each pixel in `a` a box covers, `turned` by the
/// matrix or at the origin.
fn coverOf(out: []u8, a: Area, turned: bool, w: f64, h: f64, radius: f64) bool {
    const wide: usize = @intCast(a.x1 - a.x0);
    const s = c.cairo_image_surface_create(c.CAIRO_FORMAT_A8, a.x1 - a.x0, a.y1 - a.y0);
    defer c.cairo_surface_destroy(s);
    const x = c.cairo_create(s) orelse return false;
    defer c.cairo_destroy(x);
    c.cairo_translate(x, @floatFromInt(-a.x0), @floatFromInt(-a.y0));
    if (turned) applyMatrix(x);
    boxPath(x, w, h, radius);
    c.cairo_fill(x);
    c.cairo_surface_flush(s);
    if (c.cairo_status(x) != c.CAIRO_STATUS_SUCCESS) return false;
    const from = c.cairo_image_surface_get_data(s);
    const stride: usize = @intCast(c.cairo_image_surface_get_stride(s));
    for (0..out.len / wide) |y| @memcpy(out[y * wide ..][0..wide], from[y * stride ..][0..wide]);
    return true;
}

fn boxPath(x: *c.cairo_t, w: f64, h: f64, r: f64) void {
    c.cairo_new_path(x);
    if (r <= 0) {
        c.cairo_rectangle(x, 0, 0, w, h);
        return;
    }
    const q = std.math.pi / 2.0;
    c.cairo_arc(x, w - r, r, r, -q, 0);
    c.cairo_arc(x, w - r, h - r, r, 0, q);
    c.cairo_arc(x, r, h - r, r, q, 2 * q);
    c.cairo_arc(x, r, r, r, 2 * q, 3 * q);
    c.cairo_close_path(x);
}

fn fillRounded(b: Area, k: *const Corners, ink: u32) void {
    const seen = area.meet(b);
    const left = @min(k.reach, k.w);
    const right = k.w - left;
    // Between the rounded ends there are only whole lines.
    const top = b.y0 + @min(k.reach, k.h);
    const end = b.y1 - (k.h - @min(k.reach, k.h));
    tint(seen.meet(.{ .x0 = b.x0, .y0 = top, .x1 = b.x1, .y1 = end }), ink);
    var y = seen.y0;
    while (y < seen.y1) : (y += 1) {
        if (y >= top and y < end) {
            y = end - 1;
            continue;
        }
        const line = if (y < top) y - b.y0 else k.h - (b.y1 - y);
        cornerLine(y, b.x0, b.x0 + left, k, line, 0, ink);
        const x0 = @max(seen.x0, b.x0 + left);
        const x1 = @min(seen.x1, b.x1 - right);
        if (x1 > x0) pixels.veil(target.run(y, x0, x1), ink);
        cornerLine(y, b.x1 - right, b.x1, k, line, left, ink);
    }
}

/// Part of a line through the corners' coverage, which begins at `column`.
fn cornerLine(y: i32, from: i32, to: i32, k: *const Corners, line: i32, column: i32, ink: u32) void {
    const x0 = @max(from, area.x0);
    const x1 = @min(to, area.x1);
    if (x1 > x0) pixels.blend(target.run(y, x0, x1), ink, k.line(line, column + x0 - from, @intCast(x1 - x0)));
}

fn setColor(x: ?*c.cairo_t, rgba: i64, opacity: f64) void {
    const v: u32 = @truncate(@as(u64, @bitCast(rgba)));
    c.cairo_set_source_rgba(
        x,
        @as(f64, @floatFromInt(v >> 24)) / 255,
        @as(f64, @floatFromInt((v >> 16) & 255)) / 255,
        @as(f64, @floatFromInt((v >> 8) & 255)) / 255,
        @as(f64, @floatFromInt(v & 255)) / 255 * opacity,
    );
}

/// No corner reaches past the middle of the box.
fn fitted(w: f64, h: f64, radius: f64) f64 {
    return @max(0, @min(radius, @min(w, h) / 2));
}

pub fn fillBox(wide: f64, high: f64, round: f64, rgba: i64, opacity: f64) void {
    const w = wide * scale;
    const h = high * scale;
    const radius = round * scale;
    const ink = pixels.inkOf(rgba, opacity);
    if (ink >> 24 == 0 or area.empty()) return;
    const r = fitted(w, h, radius);
    if (plain(w, h)) |b| {
        const seen = area.meet(b);
        if (seen.empty()) return;
        if (r == 0) {
            if (ink >> 24 == 255 and std.meta.eql(seen, painted)) uncleared = false;
            ownTurn();
            return tint(seen, ink);
        }
        if (cornersFor(b, r)) |k| {
            ownTurn();
            return fillRounded(b, k, ink);
        }
    }
    cairoTurn();
    setColor(cr, rgba, opacity);
    boxPath(cr.?, w, h, r);
    c.cairo_fill(cr);
}

fn enter() void {
    // Without memory for a few numbers there is nothing left to do.
    entered.append(memory, .{ .area = area, .edges = edges.items.len, .held = held.items.len, .target = target, .cr = cr }) catch @panic("no memory");
}

pub fn clipBegin() void {
    enter();
}

/// Restricts what follows to a box. Straight edges narrow the area. Where an edge
/// goes through pixels they are held, drawn on as if there were no clip, and mixed
/// with what they were at the end. So Cairo never has to clip to a shape.
pub fn clipBox(wide: f64, high: f64, round: f64) void {
    const w = wide * scale;
    const h = high * scale;
    const radius = round * scale;
    if (!(w > 0 and h > 0)) return narrowTo(area.meet(.{ .x0 = 0, .y0 = 0, .x1 = 0, .y1 = 0 }));
    const r = fitted(w, h, radius);
    if (plain(w, h)) |b| {
        narrowTo(area.meet(b));
        if (r == 0 or area.empty()) return;
        if (cornersFor(b, r)) |k| {
            const left = @min(k.reach, k.w);
            const top = @min(k.reach, k.h);
            const right = k.w - left;
            const under = k.h - top;
            for ([4]Area{
                .{ .x0 = b.x0, .y0 = b.y0, .x1 = b.x0 + left, .y1 = b.y0 + top },
                .{ .x0 = b.x1 - right, .y0 = b.y0, .x1 = b.x1, .y1 = b.y0 + top },
                .{ .x0 = b.x0, .y0 = b.y1 - under, .x1 = b.x0 + left, .y1 = b.y1 },
                .{ .x0 = b.x1 - right, .y0 = b.y1 - under, .x1 = b.x1, .y1 = b.y1 },
            }, 0..) |corner, i| {
                const seen = area.meet(corner);
                const cover = hold(seen) orelse continue;
                const n: usize = @intCast(seen.x1 - seen.x0);
                const x = seen.x0 - corner.x0 + if (i % 2 == 1) left else 0;
                const y = seen.y0 - corner.y0 + if (i >= 2) top else 0;
                for (0..cover.len / n) |line| @memcpy(cover[line * n ..][0..n], k.line(y + @as(i32, @intCast(line)), x, n));
            }
            return;
        }
    }
    // All of the turned box's corners.
    var least: [2]f64 = .{ matrix[4], matrix[5] };
    var most = least;
    for ([3][2]f64{ .{ w, 0 }, .{ 0, h }, .{ w, h } }) |p| {
        for (0..2) |i| {
            const v = matrix[i] * p[0] + matrix[2 + i] * p[1] + matrix[4 + i];
            least[i] = @min(least[i], v);
            most[i] = @max(most[i], v);
        }
    }
    narrowTo(around(least[0], least[1], most[0], most[1], area));
    const cover = hold(area) orelse return;
    if (!coverOf(cover, area, true, w, h, r)) @memset(cover, 255);
}

fn roomFor(count: usize) bool {
    return held.items.len + layered + count <= MAX_HELD * @as(usize, @intCast(canvas_w)) * @as(usize, @intCast(canvas_h));
}

/// Keeps the pixels of an area until the clip ends. Gives the coverage to fill in, or
/// null if there is nothing to keep or no room.
fn hold(a: Area) ?[]u8 {
    if (a.empty()) return null;
    const n = a.size();
    const all = n + (n + 3) / 4;
    if (!roomFor(all)) return null;
    ownTurn();
    const start = held.items.len;
    edges.ensureUnusedCapacity(memory, 1) catch return null;
    const room = held.addManyAsSlice(memory, all) catch return null;
    edges.appendAssumeCapacity(.{ .area = a, .held = start });
    const wide: usize = @intCast(a.x1 - a.x0);
    var y = a.y0;
    var i: usize = 0;
    while (y < a.y1) : (y += 1) {
        @memcpy(room[i..][0..wide], target.run(y, a.x0, a.x1));
        i += wide;
    }
    return std.mem.sliceAsBytes(room[n..])[0..n];
}

pub fn clipEnd() void {
    const e = entered.pop().?;
    while (edges.items.len > e.edges) {
        const edge = edges.pop().?;
        const a = edge.area;
        const n = a.size();
        const was = held.items[edge.held..][0..n];
        const cover = std.mem.sliceAsBytes(held.items[edge.held + n ..])[0..n];
        const wide: usize = @intCast(a.x1 - a.x0);
        ownTurn();
        var y = a.y0;
        var i: usize = 0;
        while (y < a.y1) : (y += 1) {
            pixels.mix(target.run(y, a.x0, a.x1), was[i..][0..wide], cover[i..][0..wide]);
            i += wide;
        }
    }
    held.shrinkRetainingCapacity(e.held);
    // Corners take little. A large turned clip should not stay.
    if (held.items.len == 0 and held.capacity > 1 << 16) held.clearAndFree(memory);
    if (!std.meta.eql(area, e.area)) narrowTo(e.area);
}

/// Starts a layer for what will be drawn inside a box, seen from the canvas's
/// corner. It is only as big as what can be seen of the box.
pub fn layerBegin(x0: f64, y0: f64, x1: f64, y1: f64) void {
    enter();
    // One more pixel on each side for antialiasing.
    narrowTo(around(x0 * scale - 1, y0 * scale - 1, x1 * scale + 1, y1 * scale + 1, area));
    if (area.empty()) return;
    if (!roomFor(area.size())) return;
    // A surface of its own and not a group of Cairo's: if there is none to be had, only
    // the fading is lost, and the canvas is still good.
    const s = c.cairo_image_surface_create(c.CAIRO_FORMAT_ARGB32, area.x1 - area.x0, area.y1 - area.y0);
    c.cairo_surface_set_device_offset(s, @floatFromInt(-area.x0), @floatFromInt(-area.y0));
    const x = c.cairo_create(s);
    if (c.cairo_status(x) != c.CAIRO_STATUS_SUCCESS) {
        c.cairo_destroy(x);
        c.cairo_surface_destroy(s);
        return;
    }
    ownTurn();
    cr = x;
    target = .of(s.?);
    target.x = area.x0;
    target.y = area.y0;
    cairo_clip = false;
    layered += area.size();
    entered.items[entered.items.len - 1].layer = true;
}

pub fn layerEnd(opacity: f64) void {
    const e = entered.pop().?;
    if (e.layer) {
        layered -= area.size();
        // So that Cairo sees what others drew on it.
        cairoTurn();
        const s = target.surface;
        c.cairo_destroy(cr);
        cr = e.cr;
        target = e.target;
        cairo_turn = false;
        cairo_clip = false;
        cairoTurn();
        c.cairo_identity_matrix(cr);
        c.cairo_set_source_surface(cr, s, 0, 0);
        c.cairo_paint_with_alpha(cr, opacity);
        // The canvas would hold on to it as its color.
        c.cairo_set_source_rgb(cr, 0, 0, 0);
        c.cairo_surface_destroy(s);
    }
    narrowTo(e.area);
    cairo_matrix = false;
}

// ---- pixels

/// Runs of pixels, without Cairo. A pixel is 0xAARRGGBB with the color already
/// multiplied by its alpha, and everything rounds as Cairo does. These are in this
/// file because Doxa builds each Zig file by itself.
const pixels = struct {
    const Bytes = @Vector(16, u8);
    const Wide = @Vector(16, u16);
    const four = 4;

    /// A color as it is written into pixels.
    pub fn inkOf(rgba: i64, opacity: f64) u32 {
        const v: u32 = @truncate(@as(u64, @bitCast(rgba)));
        const alpha = std.math.clamp(@as(f64, @floatFromInt(v & 255)) / 255 * opacity, 0, 1);
        if (alpha == 1) return 0xff000000 | v >> 8;
        var out: u32 = short(alpha) >> 8 << 24;
        inline for (.{ 24, 16, 8 }, .{ 16, 8, 0 }) |from, to| out |= short(@as(f64, @floatFromInt(v >> from & 255)) / 255 * alpha) >> 8 << to;
        return out;
    }

    fn short(v: f64) u32 {
        return @intFromFloat(v * 65535 + 0.5);
    }

    /// Puts one value everywhere. Written out, as the compiler leaves the plain loop at
    /// one pixel a time.
    pub fn fill(to: []u32, v: u32) void {
        const Eight = @Vector(8, u32);
        const eight: Eight = @splat(v);
        if (to.len < 8) {
            for (to) |*p| p.* = v;
            return;
        }
        var i: usize = 0;
        while (i + 8 <= to.len) : (i += 8) to[i..][0..8].* = eight;
        to[to.len - 8 ..][0..8].* = eight;
    }

    /// One color over what is there.
    pub fn veil(to: []u32, ink: u32) void {
        if (ink >> 24 == 255) return fill(to, ink);
        const color = spread(ink);
        const rest: Wide = @splat(@intCast(255 - (ink >> 24)));
        var i: usize = 0;
        while (i + four <= to.len) : (i += four) to[i..][0..four].* = narrow(color +% over255(widen(to[i..][0..four].*) *% rest));
        if (i == to.len) return;
        var last = ends(to[i..]);
        last = narrow(color +% over255(widen(last) *% rest));
        @memcpy(to[i..], last[0 .. to.len - i]);
    }

    /// One color over what is there, through a coverage for each pixel.
    pub fn blend(to: []u32, ink: u32, cover: []const u8) void {
        const color = spread(ink);
        const solid = ink >> 24 == 255;
        var i: usize = 0;
        while (i + four <= to.len) : (i += four) {
            const k = std.mem.readInt(u32, cover[i..][0..four], .little);
            if (k == 0) continue;
            if (k == 0xffffffff and solid) {
                to[i..][0..four].* = @splat(ink);
                continue;
            }
            to[i..][0..four].* = through(to[i..][0..four].*, color, k);
        }
        if (i == to.len) return;
        const last = through(ends(to[i..]), color, tail(cover[i..to.len]));
        @memcpy(to[i..], last[0 .. to.len - i]);
    }

    /// As `blend`, with the coverage spread to the channels already.
    pub inline fn stamp(to: []u32, color: Wide, cover: []const u32) void {
        var i: usize = 0;
        while (i + four <= to.len) : (i += four) to[i..][0..four].* = press(to[i..][0..four].*, color, cover[i..][0..four].*);
        // One pixel at a time for the rest: at most three.
        while (i < to.len) : (i += 1) {
            if (cover[i] == 0) continue;
            to[i] = press(@splat(to[i]), color, @splat(cover[i]))[0];
        }
    }

    inline fn press(there: [four]u32, color: Wide, k: [four]u32) [four]u32 {
        const s = over255(color *% widen(k));
        const alpha: Wide = @shuffle(u16, s, undefined, [16]i32{ 3, 3, 3, 3, 7, 7, 7, 7, 11, 11, 11, 11, 15, 15, 15, 15 });
        return narrow(s +% over255(widen(there) *% (@as(Wide, @splat(255)) -% alpha)));
    }

    /// Keeps what is there only as far as it is covered, and brings back what `was`
    /// there for the rest.
    pub fn mix(to: []u32, was: []const u32, cover: []const u8) void {
        var i: usize = 0;
        while (i + four <= to.len) : (i += four) {
            const k = std.mem.readInt(u32, cover[i..][0..four], .little);
            if (k == 0xffffffff) continue;
            to[i..][0..four].* = between(to[i..][0..four].*, was[i..][0..four].*, k);
        }
        if (i == to.len) return;
        const last = between(ends(to[i..]), ends(was[i..to.len]), tail(cover[i..to.len]));
        @memcpy(to[i..], last[0 .. to.len - i]);
    }

    inline fn through(there: [four]u32, color: Wide, k: u32) [four]u32 {
        const s = over255(color *% each(k));
        const alpha: Wide = @shuffle(u16, s, undefined, [16]i32{ 3, 3, 3, 3, 7, 7, 7, 7, 11, 11, 11, 11, 15, 15, 15, 15 });
        return narrow(s +% over255(widen(there) *% (@as(Wide, @splat(255)) -% alpha)));
    }

    inline fn between(new: [four]u32, old: [four]u32, k: u32) [four]u32 {
        const part = each(k);
        return narrow(over255(widen(new) *% part +% widen(old) *% (@as(Wide, @splat(255)) -% part)));
    }

    /// Divides by 255, rounded.
    inline fn over255(v: Wide) Wide {
        const eight: @Vector(16, u4) = @splat(8);
        const x = v +% @as(Wide, @splat(128));
        return (x +% (x >> eight)) >> eight;
    }

    inline fn widen(v: [four]u32) Wide {
        return @as(Bytes, @bitCast(v));
    }

    inline fn narrow(v: Wide) [four]u32 {
        return @bitCast(@as(Bytes, @truncate(v)));
    }

    inline fn spread(v: u32) Wide {
        return widen(@splat(v));
    }

    /// The coverage of four pixels, for each of their four channels.
    inline fn each(k: u32) Wide {
        const v: @Vector(4, u8) = @bitCast(k);
        return @shuffle(u8, v, undefined, [16]i32{ 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2, 3, 3, 3, 3 });
    }

    /// Fewer than four pixels, filled up with nothing.
    fn ends(from: []const u32) [four]u32 {
        var out: [four]u32 = @splat(0);
        for (from, 0..) |v, i| out[i] = v;
        return out;
    }

    fn tail(from: []const u8) u32 {
        var out: [four]u8 = @splat(0);
        for (from, 0..) |v, i| out[i] = v;
        return std.mem.readInt(u32, &out, .little);
    }
};

// ---- text

/// Cairo works out a font again for each draw unless it is handed one already
/// scaled, which costs over ten times the drawing. A scaled font is tied to a
/// size and to the transform's linear part, so those are the key.
const ScaledFont = struct {
    key: [5]f64,
    font: *c.cairo_scaled_font_t,
    ascent: f64,
    descent: f64,
    letters: ?*[128]Letter = null,

    fn forget(f: *ScaledFont) void {
        const all = f.letters orelse return;
        for (all) |l| if (l.cover.len > 0) memory.free(l.cover);
        memory.destroy(all);
        f.letters = null;
    }
};

/// An ASCII letter of an upright font, drawn by Cairo once. The place is that of
/// the coverage's first pixel, seen from where the letter stands on the line.
const Letter = struct {
    state: enum { unknown, usable, unusable } = .unknown,
    advance: i32 = 0,
    left: i32 = 0,
    top: i32 = 0,
    w: i32 = 0,
    h: i32 = 0,
    /// The coverage of each pixel four times over, once for each channel: spreading it
    /// was most of the work of drawing a letter.
    cover: []u32 = &.{},
};
/// Bytes in all letters.
var letter_bytes: usize = 0;

var fonts: [32]?ScaledFont = @splat(null);
/// The entry to replace next, oldest first. This bounds what animated sizes
/// and rotations can hold on to.
var oldest_font: usize = 0;
/// The one used last, which is most often the next.
var last_font: usize = 0;

/// The font for a size under a transform's linear part, or null if there is none.
fn fontFor(size: f64, linear: [4]f64) ?*ScaledFont {
    const key = [5]f64{ size, linear[0], linear[1], linear[2], linear[3] };
    if (fonts[last_font]) |*f| if (std.mem.eql(f64, &f.key, &key)) return f;
    for (&fonts, 0..) |*entry, i| {
        if (entry.*) |*f| if (std.mem.eql(f64, &f.key, &key)) {
            last_font = i;
            return f;
        };
    }

    if (ruler == null) {
        ruler_surface = c.cairo_image_surface_create(c.CAIRO_FORMAT_ARGB32, 1, 1);
        ruler = c.cairo_create(ruler_surface);
        c.cairo_select_font_face(ruler, "sans-serif", c.CAIRO_FONT_SLANT_NORMAL, c.CAIRO_FONT_WEIGHT_NORMAL);
    }
    var m: c.cairo_matrix_t = undefined;
    c.cairo_matrix_init(&m, linear[0], linear[1], linear[2], linear[3], 0, 0);
    c.cairo_set_matrix(ruler, &m);
    c.cairo_set_font_size(ruler, size);
    const font = c.cairo_get_scaled_font(ruler) orelse return null;
    if (c.cairo_scaled_font_status(font) != c.CAIRO_STATUS_SUCCESS) return null;
    var extents: c.cairo_font_extents_t = undefined;
    c.cairo_scaled_font_extents(font, &extents);
    if (fonts[oldest_font]) |*old| {
        c.cairo_scaled_font_destroy(old.font);
        old.forget();
    }
    fonts[oldest_font] = .{
        .key = key,
        .font = c.cairo_scaled_font_reference(font).?,
        .ascent = extents.ascent,
        .descent = extents.descent,
    };
    last_font = oldest_font;
    oldest_font = (oldest_font + 1) % fonts.len;
    return &fonts[last_font].?;
}

/// The font's letters if every byte of the text is one that is kept, else null.
fn lettersFor(f: *ScaledFont, text: []const u8) ?*const [128]Letter {
    if (f.key[1] != 1 or f.key[2] != 0 or f.key[3] != 0 or f.key[4] != 1 or !(f.key[0] <= MAX_KEPT_FONT)) return null;
    if (letter_bytes > MAX_LETTERS) {
        for (&fonts) |*entry| if (entry.*) |*other| other.forget();
        letter_bytes = 0;
    }
    if (f.letters == null) {
        const all = memory.create([128]Letter) catch return null;
        all.* = @splat(.{});
        f.letters = all;
        letter_bytes += @sizeOf([128]Letter);
    }
    const all = f.letters.?;
    for (text) |b| {
        if (b < 32 or b > 126) return null;
        if (all[b].state == .unknown) all[b] = drawLetter(f, b);
        if (all[b].state == .unusable) return null;
    }
    return all;
}

fn drawLetter(f: *ScaledFont, letter: u8) Letter {
    const text = [2]u8{ letter, 0 };
    var e: c.cairo_text_extents_t = undefined;
    c.cairo_scaled_font_text_extents(f.font, &text, &e);
    // Without hinting letters stand between pixels, and look different at each place.
    var l: Letter = .{ .state = .unusable, .advance = whole(e.x_advance) orelse return .{ .state = .unusable } };
    if (l.advance < 0) return l;
    if (e.width > 0 and e.height > 0) {
        const near: Area = .{ .x0 = -1024, .y0 = -1024, .x1 = 1024, .y1 = 1024 };
        const a = around(e.x_bearing - 1, e.y_bearing - 1, e.x_bearing + e.width + 1, e.y_bearing + e.height + 1, near);
        l.left = a.x0;
        l.top = a.y0;
        l.w = a.x1 - a.x0;
        l.h = a.y1 - a.y0;
        const s = c.cairo_image_surface_create(c.CAIRO_FORMAT_A8, l.w, l.h);
        defer c.cairo_surface_destroy(s);
        const x = c.cairo_create(s);
        defer c.cairo_destroy(x);
        c.cairo_set_scaled_font(x, f.font);
        c.cairo_move_to(x, @floatFromInt(-l.left), @floatFromInt(-l.top));
        c.cairo_show_text(x, &text);
        c.cairo_surface_flush(s);
        if (c.cairo_status(x) != c.CAIRO_STATUS_SUCCESS) return l;
        // Without the empty lines and columns around it.
        const stride: usize = @intCast(c.cairo_image_surface_get_stride(s));
        const from = c.cairo_image_surface_get_data(s)[0 .. stride * @as(usize, @intCast(l.h))];
        var ink: Area = .{ .x0 = l.w, .y0 = l.h, .x1 = 0, .y1 = 0 };
        var y: i32 = 0;
        while (y < l.h) : (y += 1) {
            for (from[@as(usize, @intCast(y)) * stride ..][0..@intCast(l.w)], 0..) |v, i| {
                if (v == 0) continue;
                const at: i32 = @intCast(i);
                ink = .{ .x0 = @min(ink.x0, at), .y0 = @min(ink.y0, y), .x1 = @max(ink.x1, at + 1), .y1 = y + 1 };
            }
        }
        l.w = @max(0, ink.x1 - ink.x0);
        l.h = @max(0, ink.y1 - ink.y0);
        if (l.w > 0) {
            l.left += ink.x0;
            l.top += ink.y0;
            const wide: usize = @intCast(l.w);
            const high: usize = @intCast(l.h);
            l.cover = memory.alloc(u32, wide * high) catch return l;
            letter_bytes += l.cover.len * @sizeOf(u32);
            const first = @as(usize, @intCast(ink.y0)) * stride + @as(usize, @intCast(ink.x0));
            for (0..high) |i| {
                for (l.cover[i * wide ..][0..wide], from[first + i * stride ..][0..wide]) |*to, v| to.* = @as(u32, v) * 0x01010101;
            }
        }
    }
    l.state = .usable;
    return l;
}

/// A zero-terminated copy, or null if the text cannot be drawn: Cairo stays in
/// an error state after invalid UTF-8.
fn cText(text: []const u8) ?[:0]u8 {
    if (!std.unicode.utf8ValidateSlice(text)) return null;
    return memory.dupeZ(u8, text) catch null;
}

pub fn textWidth(text: []const u8, size: f64) f64 {
    // Measured untransformed, but as large as it will be drawn: letters stand on
    // whole pixels, so twice the size is not twice the width.
    const font = fontFor(size * scale, .{ 1, 0, 0, 1 }) orelse return 0;
    if (lettersFor(font, text)) |all| {
        var sum: i64 = 0;
        for (text) |b| sum += all[b].advance;
        return @as(f64, @floatFromInt(sum)) / scale;
    }
    const z = cText(text) orelse return 0;
    defer memory.free(z);
    var extents: c.cairo_text_extents_t = undefined;
    c.cairo_scaled_font_text_extents(font.font, z.ptr, &extents);
    return extents.x_advance / scale;
}

pub fn textHeight(size: f64) f64 {
    const font = fontFor(size * scale, .{ 1, 0, 0, 1 }) orelse return 0;
    return (font.ascent + font.descent) / scale;
}

/// Draws one line with its top left corner at the origin.
pub fn drawText(text: []const u8, size: f64, rgba: i64, opacity: f64) void {
    const ink = pixels.inkOf(rgba, opacity);
    if (ink >> 24 == 0 or area.empty()) return;
    const font = fontFor(size * scale, matrix[0..4].*) orelse return;
    if (drawLetters(font, text, ink)) return;
    const z = cText(text) orelse return;
    defer memory.free(z);
    ownTurn();
    const cairo = textContext(font, rgba, opacity) orelse return;
    defer c.cairo_destroy(cairo);
    var x: f64 = 0;
    var y: f64 = font.ascent;
    // Upright text sits on a whole pixel. Between two, Cairo loses the faint
    // edge of a glyph when only part of it is repainted. It also has to stand still
    // on a screen where a unit is a pixel and a half.
    if (font.key[2] == 0 and font.key[3] == 0) {
        c.cairo_user_to_device(cairo, &x, &y);
        x = @round(x);
        y = @round(y);
        c.cairo_device_to_user(cairo, &x, &y);
    }
    c.cairo_move_to(cairo, x, y);
    c.cairo_show_text(cairo, z.ptr);
    if (c.cairo_status(cairo) != c.CAIRO_STATUS_SUCCESS) drawOneByOne(font, z, x, y, rgba, opacity);
}

/// Cairo for one text, on the pixels of the area. FreeType fails to draw some letters that
/// are squeezed nearly flat, and Cairo then refuses to use the context and the surface ever
/// again. So the canvas's own must not be used for text.
fn textContext(font: *const ScaledFont, rgba: i64, opacity: f64) ?*c.cairo_t {
    const s = c.cairo_image_surface_create_for_data(
        @ptrCast(target.run(area.y0, area.x0, area.x1).ptr),
        c.CAIRO_FORMAT_ARGB32,
        area.x1 - area.x0,
        area.y1 - area.y0,
        @intCast(target.stride * 4),
    );
    defer c.cairo_surface_destroy(s);
    c.cairo_surface_set_device_offset(s, @floatFromInt(-area.x0), @floatFromInt(-area.y0));
    const x = c.cairo_create(s) orelse return null;
    applyMatrix(x);
    c.cairo_set_scaled_font(x, font.font);
    setColor(x, rgba, opacity);
    if (c.cairo_status(x) == c.CAIRO_STATUS_SUCCESS) return x;
    c.cairo_destroy(x);
    return null;
}

/// Draws a text of which Cairo has drawn nothing, as it failed at some letter. Those that
/// fail are filled as outlines. The others are drawn as ever, so that they look the same
/// when only a part without the failing ones is painted again.
fn drawOneByOne(font: *const ScaledFont, z: [:0]const u8, x: f64, y: f64, rgba: i64, opacity: f64) void {
    var glyphs: ?[*]c.cairo_glyph_t = null;
    var count: c_int = 0;
    if (c.cairo_scaled_font_text_to_glyphs(font.font, x, y, z.ptr, @intCast(z.len), @ptrCast(&glyphs), &count, null, null, null) != c.CAIRO_STATUS_SUCCESS) return;
    defer c.cairo_glyph_free(glyphs);
    var cairo = textContext(font, rgba, opacity) orelse return;
    defer c.cairo_destroy(cairo);
    for (0..@intCast(count)) |i| {
        const glyph = &glyphs.?[i];
        c.cairo_show_glyphs(cairo, glyph, 1);
        if (c.cairo_status(cairo) == c.CAIRO_STATUS_SUCCESS) continue;
        const fresh = textContext(font, rgba, opacity) orelse return;
        c.cairo_destroy(cairo);
        cairo = fresh;
        c.cairo_glyph_path(cairo, glyph, 1);
        c.cairo_fill(cairo);
    }
}

/// False if Cairo must do it.
fn drawLetters(f: *ScaledFont, text: []const u8, ink: u32) bool {
    if (cairo_only) return false;
    var x: i64 = whole(@round(matrix[4])) orelse return false;
    const y: i32 = whole(@round(matrix[5] + f.ascent)) orelse return false;
    const all = lettersFor(f, text) orelse return false;
    ownTurn();
    const color = pixels.spread(ink);
    for (text) |b| {
        const l = &all[b];
        const left = x + l.left;
        x += l.advance;
        if (left >= area.x1 or left + l.w <= area.x0) continue;
        const from: Area = .{ .x0 = @intCast(left), .y0 = y + l.top, .x1 = @intCast(left + l.w), .y1 = y + l.top + l.h };
        const seen = area.meet(from);
        if (seen.empty()) continue;
        const wide: usize = @intCast(seen.x1 - seen.x0);
        var at = seen.y0;
        while (at < seen.y1) : (at += 1) {
            const start: usize = @intCast((at - from.y0) * l.w + seen.x0 - from.x0);
            pixels.stamp(target.run(at, seen.x0, seen.x1), color, l.cover[start..][0..wide]);
        }
    }
    return true;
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
    // It may never have drawn on it itself, and would store an alpha that is not needed.
    c.cairo_surface_mark_dirty(s);
    return c.cairo_surface_write_to_png(s, z.ptr) == c.CAIRO_STATUS_SUCCESS;
}

// ---- window

pub fn displayOpen() bool {
    // SDL's version 2 on top of 3 counts a window in pixels on Wayland, and says so
    // only after the first frame. Without this it tells units and pixels apart.
    _ = c.SDL_SetHint("SDL_VIDEO_WAYLAND_SCALE_TO_DISPLAY", "0");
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
    window = c.SDL_CreateWindow("swen", centered, centered, @intCast(w), @intCast(h), c.SDL_WINDOW_RESIZABLE | c.SDL_WINDOW_ALLOW_HIGHDPI);
    if (window == null) return false;
    stale_all = true;
    c.SDL_StartTextInput();
    const driver = c.SDL_GetCurrentVideoDriver();
    on_wayland = driver != null and std.mem.eql(u8, std.mem.span(driver), "wayland");
    if (on_wayland and shmOpen()) return true;
    return c.SDL_GetWindowSurface(window) != null;
}

/// Marks a repainted part of the canvas for the next `present`.
pub fn upload(x0: f64, y0: f64, x1: f64, y1: f64) void {
    if (stale_count == stale.len) {
        stale_all = true;
        return;
    }
    const a = pixelsOf(x0, y0, x1, y1);
    stale[stale_count] = .{
        .x = a.x0,
        .y = a.y0,
        .w = a.x1 - a.x0,
        .h = a.y1 - a.y0,
    };
    stale_count += 1;
}

/// Puts the marked parts on the screen, and only those: copying the whole window
/// for one changed word costs far more than drawing the word.
pub fn present() void {
    if (page != null) return pagePresent();
    if (straight) {
        if (!canvasKept()) return; // about to be opened again
        if (surface) |s| c.cairo_surface_flush(s);
        if (stale_all) {
            _ = c.SDL_UpdateWindowSurface(window);
        } else if (stale_count > 0) {
            _ = c.SDL_UpdateWindowSurfaceRects(window, &stale, @intCast(stale_count));
        }
        stale_all = false;
        stale_count = 0;
        return;
    }
    // SDL makes a new, empty surface after a resize.
    const onto = c.SDL_GetWindowSurface(window) orelse return;
    if (onto.*.w != shown_w or onto.*.h != shown_h) stale_all = true;
    if (surface) |s| c.cairo_surface_flush(s);

    if (stale_all) {
        _ = c.SDL_FillRect(onto, null, c.SDL_MapRGB(onto.*.format, 0, 0, 0));
        _ = c.SDL_BlitSurface(picture, null, onto, null);
        _ = c.SDL_UpdateWindowSurface(window);
    } else {
        // A blit reports the part that was inside the window, maybe none.
        var sent: [stale.len]c.SDL_Rect = undefined;
        var count: usize = 0;
        for (stale[0..stale_count]) |part| {
            var from = part;
            var to = part;
            _ = c.SDL_BlitSurface(picture, &from, onto, &to);
            if (to.w <= 0 or to.h <= 0) continue;
            sent[count] = to;
            count += 1;
        }
        if (count > 0) _ = c.SDL_UpdateWindowSurfaceRects(window, &sent, @intCast(count));
    }
    stale_all = false;
    stale_count = 0;
    shown_w = onto.*.w;
    shown_h = onto.*.h;
}

/// Puts the whole window on the screen again, as after it was covered.
pub fn presentAll() void {
    stale_all = true;
    present();
}

extern "c" fn XConnectionNumber(*anyopaque) c_int;

/// The connection to wait on for the display's events, or -1 if SDL has none.
pub fn displayConnection() i64 {
    var info: c.SDL_SysWMinfo = undefined;
    info.version = .{ .major = c.SDL_MAJOR_VERSION, .minor = c.SDL_MINOR_VERSION, .patch = c.SDL_PATCHLEVEL };
    if (c.SDL_GetWindowWMInfo(window, &info) == 0) return -1;
    if (info.subsystem == c.SDL_SYSWM_X11) return XConnectionNumber(@ptrCast(info.info.x11.display orelse return -1));
    if (info.subsystem == c.SDL_SYSWM_WAYLAND) return c.wl_display_get_fd(@ptrCast(info.info.wl.display orelse return -1));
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
fn holdsEvents() bool {
    if (c.SDL_PeepEvents(null, 0, c.SDL_PEEKEVENT, c.SDL_FIRSTEVENT, c.SDL_LASTEVENT) > 0) return true;
    var info: c.SDL_SysWMinfo = undefined;
    info.version = .{ .major = c.SDL_MAJOR_VERSION, .minor = c.SDL_MINOR_VERSION, .patch = c.SDL_PATCHLEVEL };
    if (c.SDL_GetWindowWMInfo(window, &info) == 0 or info.subsystem != c.SDL_SYSWM_X11) return false;
    return XEventsQueued(@ptrCast(info.info.x11.display orelse return false), 0) > 0;
}

/// The connection that was announced to be waited on.
var awaited: ?*c.struct_wl_display = null;

/// To be asked right before sleeping: false if something is here already. `waitEnd`
/// must follow. On Wayland SDL has a second thread, for moving cursors, that reads the
/// same connection. What it read for us stayed in libwayland, unseen by `poll`, until
/// something else came. Once a wait is announced no other thread can read.
pub fn waitBegin() bool {
    if (holdsEvents()) return false;
    if (!on_wayland) return true;
    var info: c.SDL_SysWMinfo = undefined;
    info.version = .{ .major = c.SDL_MAJOR_VERSION, .minor = c.SDL_MINOR_VERSION, .patch = c.SDL_PATCHLEVEL };
    if (c.SDL_GetWindowWMInfo(window, &info) == 0) return true;
    const display = info.info.wl.display orelse return true;
    if (c.wl_display_prepare_read(display) != 0) return false;
    _ = c.wl_display_flush(display);
    awaited = display;
    return true;
}

pub fn waitEnd() void {
    if (awaited) |display| c.wl_display_cancel_read(display);
    awaited = null;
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
    shmClose();
    c.SDL_Quit();
}
