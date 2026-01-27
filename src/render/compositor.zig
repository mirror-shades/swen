const std = @import("std");
const types = @import("../core/types.zig");
const reporter = @import("../utils/reporter.zig");

const backend_sdl = @import("./backend_sdl_renderer.zig");

const sdl = @import("sdl");
const c = sdl.c;

const Instruction = types.Instruction;
const Vector = types.Vector;
const Color = types.Color;

const build_options = @import("build_options");

const use_skia_gl = std.mem.eql(u8, build_options.backend, "skia_gl");
const backend_skia_gl = if (use_skia_gl) @import("./backend_skia_gl.zig") else struct {};

const Backend = if (use_skia_gl) union(enum) {
    skia_gl: backend_skia_gl.Backend,

    fn deinit(self: *Backend) void {
        switch (self.*) {
            .skia_gl => |*b| b.deinit(),
        }
    }

    fn resize(self: *Backend, window: *c.SDL_Window, width: i32, height: i32) void {
        switch (self.*) {
            .skia_gl => |*b| b.resize(window, width, height),
        }
    }

    fn renderIRFrame(self: *Backend, window: *c.SDL_Window, clear: Color, ir: []const Instruction) void {
        switch (self.*) {
            .skia_gl => |*b| b.renderIRFrame(window, clear, ir),
        }
    }
} else union(enum) {
    sdl_renderer: backend_sdl.Backend,

    fn deinit(self: *Backend) void {
        switch (self.*) {
            .sdl_renderer => |*b| b.deinit(),
        }
    }

    fn resize(self: *Backend, window: *c.SDL_Window, width: i32, height: i32) void {
        _ = window;
        switch (self.*) {
            .sdl_renderer => |*b| b.resize(width, height),
        }
    }

    fn renderIRFrame(self: *Backend, window: *c.SDL_Window, clear: Color, ir: []const Instruction) void {
        _ = window;
        switch (self.*) {
            .sdl_renderer => |*b| b.renderIRFrame(clear, ir),
        }
    }
};

pub const Compositor = struct {
    window: *c.SDL_Window,
    backend: Backend,
    clear_color: Color,
    running: bool = true,

    pub fn init(size: Vector, desktop_background: ?Color) !Compositor {
        const clear_color = desktop_background orelse Color{ .r = 0, .g = 0, .b = 0, .a = 255 };

        const window_flags: u32 = if (use_skia_gl)
            c.SDL_WINDOW_SHOWN | c.SDL_WINDOW_OPENGL | c.SDL_WINDOW_RESIZABLE
        else
            c.SDL_WINDOW_SHOWN | c.SDL_WINDOW_RESIZABLE;

        if (use_skia_gl) {
            _ = c.SDL_GL_SetAttribute(c.SDL_GL_CONTEXT_MAJOR_VERSION, 3);
            _ = c.SDL_GL_SetAttribute(c.SDL_GL_CONTEXT_MINOR_VERSION, 3);
            _ = c.SDL_GL_SetAttribute(c.SDL_GL_CONTEXT_PROFILE_MASK, c.SDL_GL_CONTEXT_PROFILE_CORE);
            _ = c.SDL_GL_SetAttribute(c.SDL_GL_DOUBLEBUFFER, 1);
            _ = c.SDL_GL_SetAttribute(c.SDL_GL_STENCIL_SIZE, 8);
            _ = c.SDL_GL_SetAttribute(c.SDL_GL_FRAMEBUFFER_SRGB_CAPABLE, 1);
        }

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

        var backend: Backend = undefined;
        if (use_skia_gl) {
            backend = .{ .skia_gl = try backend_skia_gl.Backend.init(window, size) };
        } else {
            backend = .{ .sdl_renderer = try backend_sdl.Backend.init(window) };
        }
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
