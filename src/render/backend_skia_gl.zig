const types = @import("../core/types.zig");
const reporter = @import("../utils/reporter.zig");
const shim = @import("./skia_shim.zig");

const sdl = @import("sdl");
const c = sdl.c;

const Instruction = types.Instruction;
const Vector = types.Vector;
const Color = types.Color;

pub const Backend = struct {
    gl_context: c.SDL_GLContext,
    skia: *shim.SkiaGLCtx,

    pub fn init(window: *c.SDL_Window, size: Vector) !Backend {
        const gl_ctx = c.SDL_GL_CreateContext(window) orelse {
            return reporter.throwRuntimeError("failed to create OpenGL context", reporter.Error.GLContextCreateFailed);
        };
        errdefer c.SDL_GL_DeleteContext(gl_ctx);

        if (c.SDL_GL_MakeCurrent(window, gl_ctx) != 0) {
            return reporter.throwRuntimeError("failed to make OpenGL context current", reporter.Error.GLContextMakeCurrentFailed);
        }

        // Prefer vsync; if unsupported this is harmless.
        _ = c.SDL_GL_SetSwapInterval(1);

        const skia_ctx = shim.swen_skia_gl_create(size.x, size.y) orelse {
            return reporter.throwRuntimeError("failed to create Skia GL context", reporter.Error.SceneCreateFailed);
        };
        errdefer shim.swen_skia_gl_destroy(skia_ctx);

        return .{
            .gl_context = gl_ctx,
            .skia = skia_ctx,
        };
    }

    pub fn deinit(self: *Backend) void {
        shim.swen_skia_gl_destroy(self.skia);
        c.SDL_GL_DeleteContext(self.gl_context);
    }

    pub fn resize(self: *Backend, window: *c.SDL_Window, width: i32, height: i32) void {
        if (c.SDL_GL_MakeCurrent(window, self.gl_context) != 0) return;
        shim.swen_skia_gl_resize(self.skia, width, height);
    }

    pub fn renderIRFrame(self: *Backend, window: *c.SDL_Window, clear: Color, ir: []const Instruction) void {
        if (c.SDL_GL_MakeCurrent(window, self.gl_context) != 0) return;

        shim.swen_skia_gl_begin_frame(self.skia, clear.r, clear.g, clear.b, clear.a);

        for (ir) |inst| {
            switch (inst) {
                .draw_rect => |dr| {
                    shim.swen_skia_gl_draw_rect(
                        self.skia,
                        dr.bounds.x,
                        dr.bounds.y,
                        dr.bounds.width,
                        dr.bounds.height,
                        dr.color.r,
                        dr.color.g,
                        dr.color.b,
                        dr.color.a,
                        dr.corner_radius,
                    );
                },
                .draw_text => |dt| {
                    const text_slice = switch (dt.text) {
                        .inline_text => |inline_text| inline_text.data[0..inline_text.len],
                        .interned => |_| @as([]const u8, &[_]u8{}),
                    };
                    shim.swen_skia_gl_draw_text(
                        self.skia,
                        dt.bounds.x,
                        dt.bounds.y,
                        text_slice.ptr,
                        text_slice.len,
                        dt.color.r,
                        dt.color.g,
                        dt.color.b,
                        dt.color.a,
                        dt.text_size,
                    );
                },
                .push_state => shim.swen_skia_gl_save(self.skia),
                .pop_state => shim.swen_skia_gl_restore(self.skia),
                .set_transform => |st| shim.swen_skia_gl_concat(self.skia, st.matrix.a, st.matrix.b, st.matrix.c, st.matrix.d, st.matrix.e, st.matrix.f),
                .begin_clip => |bc| {
                    shim.swen_skia_gl_save(self.skia);
                    shim.swen_skia_gl_clip_rect(self.skia, bc.bounds.x, bc.bounds.y, bc.bounds.width, bc.bounds.height);
                },
                .end_clip => shim.swen_skia_gl_restore(self.skia),
                .begin_cache_group => |bg| shim.swen_skia_gl_save_layer(self.skia, bg.bounds.x, bg.bounds.y, bg.bounds.width, bg.bounds.height),
                .end_cache_group => shim.swen_skia_gl_restore(self.skia),
                else => {},
            }
        }

        shim.swen_skia_gl_end_frame(self.skia);
        c.SDL_GL_SwapWindow(window);
    }
};
