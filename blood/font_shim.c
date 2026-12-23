// C side of core/font.blood: stb_truetype behind an opaque handle.
//
// A handle owns one stbtt_fontinfo. The font bytes stay in C memory too: either the
// embedded DejaVu Sans Bold (`#embed`, no copy) or a copy of the caller's bytes, so the
// Blood side never has to keep a buffer alive. All results match stbtt_* exactly.
#include <stdlib.h>
#include <string.h>
#include "stb_truetype.h"

static const unsigned char embedded_ttf[] = {
#embed "fonts/DejaVuSans-Bold.ttf"
};

typedef struct {
    stbtt_fontinfo info;
    unsigned char *own; // copy of the caller's bytes, NULL for the embedded font
} felt_font;

static felt_font *font_init(const unsigned char *data, unsigned char *own) {
    felt_font *f = malloc(sizeof *f);
    if (!f) return NULL;
    int off = stbtt_GetFontOffsetForIndex(data, 0);
    if (off < 0 || stbtt_InitFont(&f->info, data, off) == 0) {
        free(f);
        return NULL;
    }
    f->own = own;
    return f;
}

// A font from `len` bytes (copied); NULL when the bytes are no font.
// The caller checked len >= 12 (stb_truetype trusts its input).
felt_font *felt_font_new(const unsigned char *ttf, size_t len) {
    unsigned char *copy = malloc(len);
    if (!copy) return NULL;
    memcpy(copy, ttf, len);
    felt_font *f = font_init(copy, copy);
    if (!f) free(copy);
    return f;
}

// The embedded font; NULL on failure (never).
felt_font *felt_font_embedded(void) {
    return font_init(embedded_ttf, NULL);
}

size_t felt_font_embedded_len(void) {
    return sizeof embedded_ttf;
}

void felt_font_free(felt_font *f) {
    if (!f) return;
    free(f->own);
    free(f);
}

// out3 = ascent, descent, line gap (font units).
void felt_font_vmetrics(const felt_font *f, int *out3) {
    stbtt_GetFontVMetrics(&f->info, &out3[0], &out3[1], &out3[2]);
}

float felt_font_scale_pixel(const felt_font *f, float px) {
    return stbtt_ScaleForPixelHeight(&f->info, px);
}

float felt_font_scale_em(const felt_font *f, float px) {
    return stbtt_ScaleForMappingEmToPixels(&f->info, px);
}

// out2 = advance, left side bearing (font units).
void felt_font_hmetrics(const felt_font *f, int cp, int *out2) {
    stbtt_GetCodepointHMetrics(&f->info, cp, &out2[0], &out2[1]);
}

int felt_font_kern(const felt_font *f, int a, int b) {
    return stbtt_GetCodepointKernAdvance(&f->info, a, b);
}

// out4 = x0, y0, x1, y1 of the glyph bitmap box.
void felt_font_box(const felt_font *f, int cp, float sx, float sy, float shift_x, int *out4) {
    stbtt_GetCodepointBitmapBoxSubpixel(&f->info, cp, sx, sy, shift_x, 0, &out4[0], &out4[1], &out4[2], &out4[3]);
}

void felt_font_make(const felt_font *f, unsigned char *out, int w, int h, int stride,
                    float sx, float sy, float shift_x, int cp) {
    stbtt_MakeCodepointBitmapSubpixel(&f->info, out, w, h, stride, sx, sy, shift_x, 0, cp);
}
