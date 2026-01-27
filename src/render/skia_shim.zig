pub const SkiaGLCtx = opaque {};

pub extern fn swen_skia_gl_create(width: i32, height: i32) ?*SkiaGLCtx;
pub extern fn swen_skia_gl_destroy(ctx: *SkiaGLCtx) void;
pub extern fn swen_skia_gl_resize(ctx: *SkiaGLCtx, width: i32, height: i32) void;

pub extern fn swen_skia_gl_begin_frame(ctx: *SkiaGLCtx, r: u8, g: u8, b: u8, a: u8) void;
pub extern fn swen_skia_gl_end_frame(ctx: *SkiaGLCtx) void;

pub extern fn swen_skia_gl_save(ctx: *SkiaGLCtx) void;
pub extern fn swen_skia_gl_restore(ctx: *SkiaGLCtx) void;
pub extern fn swen_skia_gl_concat(ctx: *SkiaGLCtx, a: f32, b: f32, c: f32, d: f32, e: f32, f: f32) void;
pub extern fn swen_skia_gl_clip_rect(ctx: *SkiaGLCtx, x: i32, y: i32, w: i32, h: i32) void;
pub extern fn swen_skia_gl_save_layer(ctx: *SkiaGLCtx, x: i32, y: i32, w: i32, h: i32) void;

pub extern fn swen_skia_gl_draw_rect(ctx: *SkiaGLCtx, x: i32, y: i32, w: i32, h: i32, r: u8, g: u8, b: u8, a: u8, corner_radius: u16) void;
pub extern fn swen_skia_gl_draw_text(ctx: *SkiaGLCtx, x: i32, y: i32, text_ptr: [*]const u8, text_len: usize, r: u8, g: u8, b: u8, a: u8, text_size: u16) void;

