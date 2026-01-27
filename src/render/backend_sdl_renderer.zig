const types = @import("../core/types.zig");
const reporter = @import("../utils/reporter.zig");

const sdl = @import("sdl");
const c = sdl.c;

const Instruction = types.Instruction;
const Color = types.Color;

pub const Backend = struct {
    renderer: *c.SDL_Renderer,

    pub fn init(window: *c.SDL_Window) !Backend {
        const renderer = c.SDL_CreateRenderer(window, -1, c.SDL_RENDERER_ACCELERATED) orelse {
            return reporter.throwRuntimeError("failed to create SDL renderer", reporter.Error.RendererCreateFailed);
        };
        errdefer c.SDL_DestroyRenderer(renderer);

        _ = c.SDL_SetRenderDrawBlendMode(renderer, c.SDL_BLENDMODE_BLEND);

        return .{ .renderer = renderer };
    }

    pub fn deinit(self: *Backend) void {
        c.SDL_DestroyRenderer(self.renderer);
    }

    pub fn resize(self: *Backend, width: i32, height: i32) void {
        _ = self;
        _ = width;
        _ = height;
    }

    pub fn renderIRFrame(self: *Backend, clear: Color, ir: []const Instruction) void {
        _ = c.SDL_SetRenderDrawColor(self.renderer, clear.r, clear.g, clear.b, clear.a);
        _ = c.SDL_RenderClear(self.renderer);

        for (ir) |inst| {
            switch (inst) {
                .draw_rect => |dr| self.drawRectFilled(dr.bounds.x, dr.bounds.y, dr.bounds.width, dr.bounds.height, dr.color),
                .draw_text => |dt| {
                    const text_slice = switch (dt.text) {
                        .inline_text => |inline_text| inline_text.data[0..inline_text.len],
                        .interned => |_| @as([]const u8, &[_]u8{}),
                    };
                    self.drawText(dt.bounds.x, dt.bounds.y, dt.color, text_slice, dt.text_size);
                },
                else => {},
            }
        }

        c.SDL_RenderPresent(self.renderer);
    }

    fn drawRectFilled(self: *Backend, x: i32, y: i32, w: i32, h: i32, color: Color) void {
        _ = c.SDL_SetRenderDrawColor(self.renderer, color.r, color.g, color.b, color.a);
        const sdl_rect = c.SDL_Rect{ .x = x, .y = y, .w = w, .h = h };
        _ = c.SDL_RenderFillRect(self.renderer, &sdl_rect);
    }

    const Glyph = struct { data: [7]u8 };

    fn glyphForChar(ch: u8) ?Glyph {
        return switch (ch) {
            ' ' => .{ .data = .{ 0b00000, 0b00000, 0b00000, 0b00000, 0b00000, 0b00000, 0b00000 } },
            'h' => .{ .data = .{ 0b10000, 0b10000, 0b11110, 0b10010, 0b10010, 0b10010, 0b00000 } },
            'e' => .{ .data = .{ 0b01110, 0b10000, 0b11110, 0b10000, 0b10000, 0b01110, 0b00000 } },
            'l' => .{ .data = .{ 0b01000, 0b01000, 0b01000, 0b01000, 0b01000, 0b00100, 0b00000 } },
            'o' => .{ .data = .{ 0b01100, 0b10010, 0b10010, 0b10010, 0b10010, 0b01100, 0b00000 } },
            'w' => .{ .data = .{ 0b10001, 0b10001, 0b10101, 0b10101, 0b01010, 0b01010, 0b00000 } },
            'r' => .{ .data = .{ 0b10110, 0b11001, 0b10000, 0b10000, 0b10000, 0b10000, 0b00000 } },
            'd' => .{ .data = .{ 0b00010, 0b00010, 0b01110, 0b10010, 0b10010, 0b01110, 0b00000 } },
            else => null,
        };
    }

    fn drawGlyph(self: *Backend, x: i32, y: i32, color: Color, glyph: Glyph, scale: i32) void {
        var row: usize = 0;
        while (row < glyph.data.len) : (row += 1) {
            const bits: u8 = glyph.data[row];
            var col: usize = 0;
            while (col < 5) : (col += 1) {
                const shift: u3 = @intCast(4 - col);
                const mask: u8 = @as(u8, 1) << shift;
                if ((bits & mask) != 0) {
                    const px = x + @as(i32, @intCast(col)) * scale;
                    const py = y + @as(i32, @intCast(row)) * scale;
                    self.drawRectFilled(px, py, scale, scale, color);
                }
            }
        }
    }

    fn drawText(self: *Backend, x: i32, y: i32, color: Color, text: []const u8, text_size: u16) void {
        const scale: i32 = if (text_size <= 8) 1 else @as(i32, @intCast(text_size / 8));

        var cursor_x = x;
        for (text) |ch| {
            if (glyphForChar(ch)) |glyph| {
                self.drawGlyph(cursor_x, y, color, glyph, scale);
            }
            cursor_x += (5 * scale) + scale;
        }
    }
};
