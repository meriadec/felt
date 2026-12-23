// Small C helpers for the Blood port.
#include <stddef.h>
#include <stdint.h>
#include <sys/mman.h>
/* Hint transparent huge pages for the 2 MB aligned middle of a big untouched buffer (a 4K frame
   has 8 thousand 4 KB pages: page faults cost milliseconds). Bytes outside are left alone. */
void felt_advise_huge(void *p, size_t len) {
    uintptr_t a = ((uintptr_t)p + (2u << 20) - 1) & ~(uintptr_t)((2u << 20) - 1);
    uintptr_t e = ((uintptr_t)p + len) & ~(uintptr_t)((2u << 20) - 1);
    if (e > a) madvise((void *)a, e - a, MADV_HUGEPAGE);
}
