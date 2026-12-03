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

| `wayland-protocols/xml/{xdg-shell,viewporter,tablet-v2,cursor-shape-v1,ext-image-capture-source-v1,ext-image-copy-capture-v1,ext-foreign-toplevel-list-v1,xdg-output-unstable-v1}.xml` | https://gitlab.freedesktop.org/wayland/wayland-protocols, `raw/1.45/{stable,staging,unstable}/...` | wayland-protocols 1.45 | MIT-style, notice in each file |
| `wayland-protocols/xml/wlr-{layer-shell,virtual-pointer}-unstable-v1.xml` | https://gitlab.freedesktop.org/wlroots/wlr-protocols, commit `1106a4a1c57562ddd438c547da4c0d6dc150d624` (`unstable/`) | same commit | MIT, notice in each file |
| `wayland-protocols/*-client-protocol.h`, `*-protocol.c` | generated from the XML above by `wayland-scanner client-header` / `public-code` (1.24.0, in the dev image) | - | as the XML |

build.zig compiles only the libdeflate files that zlib (de)compression needs.

To update stb: download the three headers from the URLs above, record the new
commit (`curl -s https://api.github.com/repos/nothings/stb/commits/master | grep -m1 sha`),
then run `zig build test`.

To regenerate the Wayland C and headers (after a new XML or a scanner update):
`mise run wl-protocols-docker`, then commit the XML and the generated files
together. They are marked `linguist-generated` in `.gitattributes`: skip them
in a review. No `wlr-screencopy`: sway 1.11 offers `ext-image-copy-capture`.
