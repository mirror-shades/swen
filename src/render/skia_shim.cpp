#include <cstddef>
#include <cstdint>

#include "include/core/SkCanvas.h"
#include "include/core/SkColor.h"
#include "include/core/SkColorSpace.h"
#include "include/core/SkFont.h"
#include "include/core/SkMatrix.h"
#include "include/core/SkPaint.h"
#include "include/core/SkRect.h"
#include "include/core/SkSurface.h"
#include "include/core/SkTypeface.h"
#include "include/gpu/ganesh/GrBackendSurface.h"
#include "include/gpu/ganesh/GrDirectContext.h"
#include "include/gpu/ganesh/gl/GrGLDirectContext.h"
#include "include/gpu/ganesh/gl/GrGLInterface.h"

#if defined(__APPLE__)
#include <OpenGL/gl3.h>
#else
#include <GL/gl.h>
#endif

struct SwenSkiaGLCtx {
  sk_sp<GrDirectContext> gr;
  sk_sp<SkSurface> surface;
  sk_sp<const GrGLInterface> gl;
  int width = 0;
  int height = 0;
  int base_save_count = 1;
};

static sk_sp<SkSurface> make_surface(SwenSkiaGLCtx* ctx) {
  if (!ctx || !ctx->gr) return nullptr;

  GLint stencilBits = 8;
  GLint sampleCount = 0;
  glGetIntegerv(GL_STENCIL_BITS, &stencilBits);
  glGetIntegerv(GL_SAMPLES, &sampleCount);

  GrGLFramebufferInfo fbInfo;
  fbInfo.fFBOID = 0;
  fbInfo.fFormat = GL_RGBA8;

  GrBackendRenderTarget backendRT(ctx->width, ctx->height, sampleCount, stencilBits, fbInfo);

  SkSurfaceProps props(0, kUnknown_SkPixelGeometry);
  auto cs = SkColorSpace::MakeSRGB();

  auto surface = SkSurface::MakeFromBackendRenderTarget(
      ctx->gr.get(),
      backendRT,
      kBottomLeft_GrSurfaceOrigin,
      kRGBA_8888_SkColorType,
      cs,
      &props);

  if (surface) {
    ctx->base_save_count = surface->getCanvas()->getSaveCount();
  }

  return surface;
}

extern "C" {

SwenSkiaGLCtx* swen_skia_gl_create(int width, int height) {
  auto ctx = new SwenSkiaGLCtx();
  ctx->width = width;
  ctx->height = height;

  ctx->gl = GrGLMakeNativeInterface();
  if (!ctx->gl) {
    delete ctx;
    return nullptr;
  }

  ctx->gr = GrDirectContext::MakeGL(ctx->gl);
  if (!ctx->gr) {
    delete ctx;
    return nullptr;
  }

  glViewport(0, 0, width, height);
  ctx->surface = make_surface(ctx);
  if (!ctx->surface) {
    delete ctx;
    return nullptr;
  }

  return ctx;
}

void swen_skia_gl_destroy(SwenSkiaGLCtx* ctx) {
  if (!ctx) return;
  ctx->surface.reset();
  if (ctx->gr) {
    ctx->gr->submit();
    ctx->gr.reset();
  }
  delete ctx;
}

void swen_skia_gl_resize(SwenSkiaGLCtx* ctx, int width, int height) {
  if (!ctx) return;
  ctx->width = width;
  ctx->height = height;
  glViewport(0, 0, width, height);
  ctx->surface = make_surface(ctx);
}

void swen_skia_gl_begin_frame(SwenSkiaGLCtx* ctx, uint8_t r, uint8_t g, uint8_t b, uint8_t a) {
  if (!ctx || !ctx->surface) return;
  SkCanvas* canvas = ctx->surface->getCanvas();
  canvas->restoreToCount(ctx->base_save_count);
  canvas->clear(SkColorSetARGB(a, r, g, b));
}

void swen_skia_gl_end_frame(SwenSkiaGLCtx* ctx) {
  if (!ctx || !ctx->surface || !ctx->gr) return;
  ctx->surface->flush();
  ctx->gr->submit();
}

void swen_skia_gl_save(SwenSkiaGLCtx* ctx) {
  if (!ctx || !ctx->surface) return;
  ctx->surface->getCanvas()->save();
}

void swen_skia_gl_restore(SwenSkiaGLCtx* ctx) {
  if (!ctx || !ctx->surface) return;
  ctx->surface->getCanvas()->restore();
}

void swen_skia_gl_concat(SwenSkiaGLCtx* ctx, float a, float b, float c, float d, float e, float f) {
  if (!ctx || !ctx->surface) return;
  SkMatrix m;
  m.setAll(a, c, e, b, d, f, 0, 0, 1);
  ctx->surface->getCanvas()->concat(m);
}

void swen_skia_gl_clip_rect(SwenSkiaGLCtx* ctx, int x, int y, int w, int h) {
  if (!ctx || !ctx->surface) return;
  ctx->surface->getCanvas()->clipRect(SkRect::MakeXYWH((SkScalar)x, (SkScalar)y, (SkScalar)w, (SkScalar)h), true);
}

void swen_skia_gl_save_layer(SwenSkiaGLCtx* ctx, int x, int y, int w, int h) {
  if (!ctx || !ctx->surface) return;
  SkRect bounds = SkRect::MakeXYWH((SkScalar)x, (SkScalar)y, (SkScalar)w, (SkScalar)h);
  ctx->surface->getCanvas()->saveLayer(&bounds, nullptr);
}

void swen_skia_gl_draw_rect(SwenSkiaGLCtx* ctx,
                            int x,
                            int y,
                            int w,
                            int h,
                            uint8_t r,
                            uint8_t g,
                            uint8_t b,
                            uint8_t a,
                            uint16_t corner_radius) {
  if (!ctx || !ctx->surface) return;

  SkPaint paint;
  paint.setAntiAlias(true);
  paint.setColor(SkColorSetARGB(a, r, g, b));

  SkRect rect = SkRect::MakeXYWH((SkScalar)x, (SkScalar)y, (SkScalar)w, (SkScalar)h);
  if (corner_radius > 0) {
    SkScalar cr = (SkScalar)corner_radius;
    ctx->surface->getCanvas()->drawRoundRect(rect, cr, cr, paint);
  } else {
    ctx->surface->getCanvas()->drawRect(rect, paint);
  }
}

void swen_skia_gl_draw_text(SwenSkiaGLCtx* ctx,
                            int x,
                            int y,
                            const uint8_t* text_ptr,
                            size_t text_len,
                            uint8_t r,
                            uint8_t g,
                            uint8_t b,
                            uint8_t a,
                            uint16_t text_size) {
  if (!ctx || !ctx->surface || !text_ptr) return;

  SkPaint paint;
  paint.setAntiAlias(true);
  paint.setColor(SkColorSetARGB(a, r, g, b));

  sk_sp<SkTypeface> typeface = SkTypeface::MakeDefault();
  SkFont font(typeface, (SkScalar)text_size);

  // Swen's current IR uses top-left y; Skia's drawString uses baseline y.
  SkScalar baseline_y = (SkScalar)y + (SkScalar)text_size;

  ctx->surface->getCanvas()->drawString((const char*)text_ptr, (SkScalar)x, baseline_y, font, paint);
}

}  // extern "C"
