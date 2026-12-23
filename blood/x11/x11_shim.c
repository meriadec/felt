// C helpers of the Blood X11 layer (blood/x11/*.blood). Only what Blood cannot say:
// a C callback (the Xlib error trap), memcpy between a Blood slice and foreign
// memory, and a lazy dlopen of libXcursor (no link time dependency, as in the Zig tree).
#include <X11/Xlib.h>
#include <dlfcn.h>
#include <stddef.h>
#include <stdint.h>
#include <string.h>
#include <X11/Xutil.h>
#include <X11/extensions/XShm.h>

static int felt_x11_error = 0;
static XErrorHandler felt_x11_previous = NULL;

static int felt_x11_record(Display *d, XErrorEvent *e) {
    (void)d;
    if (e != NULL) felt_x11_error = e->error_code;
    return 0;
}

/// Start recording X errors instead of letting Xlib abort the process.
void felt_x11_trap_begin(Display *d) {
    XSync(d, False);
    felt_x11_previous = XSetErrorHandler(felt_x11_record);
    felt_x11_error = 0;
}

/// The last X error code seen since `trap_begin` or `trap_clear` (0: none).
int felt_x11_trap_error(void) { return felt_x11_error; }

/// Forget the recorded error.
void felt_x11_trap_clear(void) { felt_x11_error = 0; }

/// Restore the previous handler.
void felt_x11_trap_end(Display *d) {
    XSync(d, False);
    XSetErrorHandler(felt_x11_previous);
}

/// Foreign memory is handled as plain addresses (`uint64_t`): Blood code that reads or writes it
/// goes through these functions, so no `std.Unsafe` is needed (a `main` cannot hold it).

/// Copy `count` pixels from a Blood buffer (at pixel `src_off`) to foreign memory (at pixel `dst_off`).
void felt_x11_put_pixels(uint64_t dst, uint64_t dst_off, const uint32_t *src, uint64_t src_off, uint64_t count) {
    memcpy((uint32_t *)dst + dst_off, src + src_off, count * 4);
}

/// Copy `count` pixels from foreign memory (at pixel `src_off`) to a Blood buffer (at pixel `dst_off`).
void felt_x11_get_pixels(uint64_t src, uint64_t src_off, uint32_t *dst, uint64_t dst_off, uint64_t count) {
    memcpy(dst + dst_off, (const uint32_t *)src + src_off, count * 4);
}

/// Copy `count` pixels between two blocks of foreign memory (an XImage into a shared segment).
void felt_x11_move_pixels(uint64_t dst, uint64_t dst_off, uint64_t src, uint64_t src_off, uint64_t count) {
    memcpy((uint32_t *)dst + dst_off, (const uint32_t *)src + src_off, count * 4);
}

/// Read pixel `index` of foreign memory.
uint32_t felt_x11_peek32(uint64_t addr, uint64_t index) { return ((const uint32_t *)addr)[index]; }

/// Write pixel `index` of foreign memory.
void felt_x11_poke32(uint64_t addr, uint64_t index, uint32_t value) { ((uint32_t *)addr)[index] = value; }

/// Set `count` pixels of foreign memory to `value`.
void felt_x11_fill32(uint64_t addr, uint64_t count, uint32_t value) {
    uint32_t *p = (uint32_t *)addr;
    for (uint64_t i = 0; i < count; i++) p[i] = value;
}

/// 1 if the visual is 24 or 32 bit TrueColor with the masks 0xff0000, 0xff00 and 0xff (X byte, R, G, B).
int felt_x11_visual_is_xrgb(const Visual *v) {
    return v->red_mask == 0xff0000 && v->green_mask == 0xff00 && v->blue_mask == 0xff;
}

/// The pixel memory of an XImage, as an address.
uint64_t felt_x11_image_data(const XImage *img) { return (uint64_t)img->data; }

/// Point an XImage at other pixel memory (a shared segment).
void felt_x11_image_set_data(XImage *img, uint64_t addr) { img->data = (char *)addr; }

/// `bytes_per_line` of an XImage.
uint32_t felt_x11_image_bytes_per_line(const XImage *img) { return (uint32_t)img->bytes_per_line; }

/// `bits_per_pixel` of an XImage.
uint32_t felt_x11_image_bits_per_pixel(const XImage *img) { return (uint32_t)img->bits_per_pixel; }

/// `width` of an XImage.
uint32_t felt_x11_image_width(const XImage *img) { return (uint32_t)img->width; }

/// `height` of an XImage.
uint32_t felt_x11_image_height(const XImage *img) { return (uint32_t)img->height; }

/// Fill an XShmSegmentInfo: segment id, address, read-write.
void felt_x11_shm_info_set(XShmSegmentInfo *info, int shmid, uint64_t addr) {
    info->shmid = shmid;
    info->shmaddr = (char *)addr;
    info->readOnly = False;
}

/// The address of the segment of an XShmSegmentInfo.
uint64_t felt_x11_shm_info_addr(const XShmSegmentInfo *info) { return (uint64_t)info->shmaddr; }

/// One 32 bit value of a window property: 1 and `*out` if the property has type `type`, format 32
/// and exactly one value, else 0.
int felt_x11_get_property32(Display *d, Window w, Atom prop, Atom type, uint64_t *out) {
    Atom actual = 0;
    int format = 0;
    unsigned long n = 0, after = 0;
    unsigned char *data = NULL;
    if (XGetWindowProperty(d, w, prop, 0, 1, False, type, &actual, &format, &n, &after, &data) != Success) return 0;
    int ok = data != NULL && n == 1 && format == 32;
    if (ok) *out = *(unsigned long *)data;
    if (data != NULL) XFree(data);
    return ok;
}

/// The children of `w` (bottom to top): copies up to `cap` ids to `out`, returns how many there
/// are in all (more than `cap`: call again with a bigger buffer), or -1 if XQueryTree fails.
int64_t felt_x11_children(Display *d, Window w, uint64_t *out, uint64_t cap) {
    Window root, parent, *kids = NULL;
    unsigned int n = 0;
    if (XQueryTree(d, w, &root, &parent, &kids, &n) == 0) return -1;
    for (unsigned int i = 0; i < n && i < cap; i++) out[i] = kids[i];
    if (kids != NULL) XFree(kids);
    return (int64_t)n;
}

/// XcursorLibraryLoadCursor from libXcursor.so.1, loaded on first use; 0 when the library or the name is missing.
unsigned long felt_x11_xcursor_load(Display *d, const char *name) {
    typedef unsigned long (*load_fn)(Display *, const char *);
    static load_fn load = NULL;
    static int tried = 0;
    if (!tried) {
        tried = 1;
        void *lib = dlopen("libXcursor.so.1", RTLD_NOW);
        if (lib != NULL) load = (load_fn)dlsym(lib, "XcursorLibraryLoadCursor");
    }
    return load != NULL ? load(d, name) : 0;
}

