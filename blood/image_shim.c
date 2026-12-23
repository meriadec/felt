// C side of core/image_io: stb_image decode (PNG, JPEG, BMP), stb_image_write PNG encode, header
// info. stb itself is compiled once in stb/stb_impl.c, with its mmap allocator for big blocks
// (stbi_image_free goes through the same allocator). Blood cannot read C memory, so every result
// is copied out through `felt_img_take`.
#include <stddef.h>
#include <stdlib.h>
#include <string.h>
#include <limits.h>
#include "stb_image.h"
#include "stb_image_write.h"

/* Decode to RGBA8 (4 channels). wh[0] = width, wh[1] = height. NULL when stb refuses. */
void *felt_img_load(const unsigned char *buf, size_t len, int *wh) {
    int n = 0;
    return stbi_load_from_memory(buf, (int)len, &wh[0], &wh[1], &n, 4);
}

/* Copy `n` bytes of a stb result into `dst`, then free it. */
void felt_img_take(void *data, unsigned char *dst, size_t n) {
    memcpy(dst, data, n);
    stbi_image_free(data);
}

/* Width and height from the file header (no decode). 1 on success. */
int felt_img_info(const unsigned char *path, size_t len, int *wh) {
    char z[PATH_MAX];
    int n = 0;
    if (len >= sizeof z) return 0;
    memcpy(z, path, len);
    z[len] = 0;
    return stbi_info(z, &wh[0], &wh[1], &n);
}

typedef struct { unsigned char *p; size_t len, cap; int failed; } Sink;

static void sink_write(void *ctx, void *data, int size) {
    Sink *s = ctx;
    if (s->failed) return;
    if (s->len + (size_t)size > s->cap) {
        size_t cap = s->cap ? s->cap * 2 : 4096;
        while (cap < s->len + (size_t)size) cap *= 2;
        unsigned char *q = realloc(s->p, cap);
        if (!q) { s->failed = 1; return; }
        s->p = q;
        s->cap = cap;
    }
    memcpy(s->p + s->len, data, (size_t)size);
    s->len += (size_t)size;
}

/* Encode packed RGB8 as a PNG with the given stb compression level. Returns a handle that
   `felt_img_take_png` copies out (and frees); out_len[0] is its size. NULL on failure. */
void *felt_img_encode_png(const unsigned char *rgb, size_t len, int w, int h, int level, unsigned long long *out_len) {
    Sink *s = calloc(1, sizeof *s);
    (void)len;
    if (!s) return NULL;
    stbi_write_png_compression_level = level;
    int ok = stbi_write_png_to_func(sink_write, s, w, h, 3, rgb, w * 3);
    if (!ok || s->failed) { free(s->p); free(s); return NULL; }
    out_len[0] = s->len;
    return s;
}

void felt_img_take_png(void *handle, unsigned char *dst, size_t n) {
    Sink *s = handle;
    memcpy(dst, s->p, n < s->len ? n : s->len);
    free(s->p);
    free(s);
}
