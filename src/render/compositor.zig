const std = @import("std");
const types = @import("../core/types.zig");
const reporter = @import("../utils/reporter.zig");

const sdl = @import("sdl");
const c = sdl.c;

const Instruction = types.Instruction;
const Vector = types.Vector;
const Color = types.Color;

const backend_skia_gl = @import("./backend_skia_gl.zig");

pub const Compositor = struct {
    window: *c.SDL_Window,
    backend: backend_skia_gl.Backend,
    clear_color: Color,
    running: bool = true,

    pub fn init(size: Vector, desktop_background: ?Color) !Compositor {
        const clear_color = desktop_background orelse Color{ .r = 0, .g = 0, .b = 0, .a = 255 };

        const window_flags: u32 = c.SDL_WINDOW_SHOWN | c.SDL_WINDOW_OPENGL | c.SDL_WINDOW_RESIZABLE;

        // Skia Ganesh + OpenGL: require an OpenGL 3.3 core profile context.
        _ = c.SDL_GL_SetAttribute(c.SDL_GL_CONTEXT_MAJOR_VERSION, 3);
        _ = c.SDL_GL_SetAttribute(c.SDL_GL_CONTEXT_MINOR_VERSION, 3);
        _ = c.SDL_GL_SetAttribute(c.SDL_GL_CONTEXT_PROFILE_MASK, c.SDL_GL_CONTEXT_PROFILE_CORE);
        _ = c.SDL_GL_SetAttribute(c.SDL_GL_DOUBLEBUFFER, 1);
        _ = c.SDL_GL_SetAttribute(c.SDL_GL_STENCIL_SIZE, 8);
        _ = c.SDL_GL_SetAttribute(c.SDL_GL_FRAMEBUFFER_SRGB_CAPABLE, 1);

        const window = c.SDL_CreateWindow(
            "swen compositor",
            c.SDL_WINDOWPOS_CENTERED,
            c.SDL_WINDOWPOS_CENTERED,
            size.x,
            size.y,
            window_flags,
        ) orelse {
            return reporter.throwRuntimeError("failed to create SDL window", reporter.Error.WindowCreateFailed);
        };
        errdefer c.SDL_DestroyWindow(window);

        var backend = try backend_skia_gl.Backend.init(window, size);
        errdefer backend.deinit();

        return .{
            .window = window,
            .backend = backend,
            .clear_color = clear_color,
        };
    }

    pub fn deinit(self: *Compositor) void {
        self.backend.deinit();
        c.SDL_DestroyWindow(self.window);
    }

    pub fn pumpEvents(self: *Compositor) void {
        var event: c.SDL_Event = undefined;
        while (c.SDL_PollEvent(&event) != 0) {
            switch (event.type) {
                c.SDL_QUIT => self.running = false,
                c.SDL_WINDOWEVENT => {
                    if (event.window.event == c.SDL_WINDOWEVENT_SIZE_CHANGED) {
                        self.backend.resize(self.window, event.window.data1, event.window.data2);
                    }
                },
                else => {},
            }
        }
    }

    pub fn renderIRFrame(self: *Compositor, ir: []const Instruction) void {
        self.backend.renderIRFrame(self.window, self.clear_color, ir);
    }
};
