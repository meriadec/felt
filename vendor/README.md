# Vendored dependencies

All third-party code and data live here. Update a file only in its own commit.

| File | Source | Version | License |
|---|---|---|---|
| `stb/stb_image.h` | https://raw.githubusercontent.com/nothings/stb/master/stb_image.h | v2.34, stb commit `6b5799bae8a1fe3792691ef4b72ae26434c3e799` | Public domain / MIT |
| `stb/stb_image_write.h` | https://raw.githubusercontent.com/nothings/stb/master/stb_image_write.h | v1.19, same commit | Public domain / MIT |
| `stb/stb_truetype.h` | https://raw.githubusercontent.com/nothings/stb/master/stb_truetype.h | v1.28, same commit | Public domain / MIT |
| `stb/stb_impl.c` | ours: compiles stb, routes big stb buffers to huge pages | - | - |
| `libdeflate/` | https://github.com/ebiggers/libdeflate/archive/refs/tags/v1.26.tar.gz: `lib/` (without `gzip_*`), `common_defs.h`, `libdeflate.h`, `COPYING` | v1.26 | MIT, see `libdeflate/COPYING` |
| `fonts/DejaVuSans-Bold.ttf` | Debian `fonts-dejavu-core` (`/usr/share/fonts/truetype/dejavu/`), DejaVu 2.37 | 2.37 | Bitstream Vera, see `fonts/LICENSE-DejaVu.txt` |

build.zig compiles only the libdeflate files that zlib (de)compression needs.

To update stb: download the three headers from the URLs above, record the new
commit (`curl -s https://api.github.com/repos/nothings/stb/commits/master | grep -m1 sha`),
then run `zig build test`.

## Wayland protocols

`wayland-protocols/xml/<name>.xml` is the source; `<name>-client-protocol.h` and
`<name>-protocol.c` are generated from it by `wayland-scanner client-header` and
`public-code` (1.24.0, in the dev image), under the XML's own licence. The XML
comes from https://gitlab.freedesktop.org/wayland/wayland-protocols
(`raw/1.45/{stable,staging,unstable}/...`, MIT-style, notice in each file) unless
the row says wlr-protocols (https://gitlab.freedesktop.org/wlroots/wlr-protocols,
commit `1106a4a1c57562ddd438c547da4c0d6dc150d624`, `unstable/`, MIT). Why each one
is here:

| Protocol | Source | Used for |
| --- | --- | --- |
| `xdg-shell` | wayland-protocols | The installed felt: layer-shell refers to its popup types, so its header must be there |
| `xdg-output-unstable-v1` | wayland-protocols | The installed felt: the logical position and size of each output |
| `viewporter` | wayland-protocols | The installed felt: an overlay buffer of another size than its output (scale) |
| `cursor-shape-v1` | wayland-protocols | The installed felt: the picker's crosshair |
| `tablet-v2` | wayland-protocols | Binding only: cursor-shape's request for a tablet tool names its types |
| `ext-image-capture-source-v1` | wayland-protocols | The installed felt: the source of an output copy |
| `ext-image-copy-capture-v1` | wayland-protocols | The installed felt: the copy itself (no `wlr-screencopy`: sway 1.11 offers this one) |
| `ext-foreign-toplevel-list-v1` | wayland-protocols | Binding only: ext-image-capture-source's toplevel source names its types |
| `wlr-layer-shell-unstable-v1` | wlr-protocols | The installed felt: one overlay per output (also `tools/wl-watch`) |
| `wlr-virtual-pointer-unstable-v1` | wlr-protocols | Test pilot only (`tools/wl-pointer`): compiled into the tools, not into the installed felt |

To regenerate the C and headers (after a new XML or a scanner update):
`mise run wl-protocols-docker`. An XML and the files generated from it change in
the same commit (the one exception to "own commit" above: they are one change).
`zig build check` runs `wl-protocols-check`, which regenerates every file and
fails if one differs from the committed one, so a hand edit or a stale file
cannot get in. They are marked `linguist-generated` in `.gitattributes`: skip
them in a review.
