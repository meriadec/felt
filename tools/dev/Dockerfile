# Dev image for felt: everything `zig build check`, the smokes, the bench and the
# install need, so the host needs no -dev packages. Built by `mise run dev-image`
# (scripts/dev-docker.sh image); the tag hashes this file and the zig pin.
FROM ubuntu:26.04@sha256:a8417def3fc37c2d8cf513fe69ef871d415a45a27847779fae461c5047710edd

ARG ZIG_VERSION
ARG ZIG_SHA256

ENV DEBIAN_FRONTEND=noninteractive
RUN apt-get update \
 && apt-get install -y --no-install-recommends \
    ca-certificates curl xz-utils git libc6-dev pkg-config binutils \
    libx11-dev libxext-dev libwayland-dev \
    xvfb xdotool imagemagick xclip i3 \
    sway swaybg xwayland foot fonts-dejavu-core wtype wl-clipboard libnotify-bin \
 && apt-get clean \
 && find /var/lib/apt/lists -type f -delete

# The vendored protocol code is wayland-scanner 1.24.0's output (`zig build wl-protocols-check`
# compares it): an image whose scanner is another version fails here, not in the check.
RUN test "$(wayland-scanner --version 2>&1)" = "wayland-scanner 1.24.0"

# Official archive, checked against tools/dev/zig.sha256 (passed as ZIG_SHA256).
RUN test -n "$ZIG_VERSION" && test -n "$ZIG_SHA256" \
 && curl -fsSL -o /tmp/zig.tar.xz "https://ziglang.org/download/${ZIG_VERSION}/zig-x86_64-linux-${ZIG_VERSION}.tar.xz" \
 && echo "${ZIG_SHA256}  /tmp/zig.tar.xz" | sha256sum -c - \
 && mkdir /opt/zig && tar -xJf /tmp/zig.tar.xz --strip-components=1 -C /opt/zig \
 && unlink /tmp/zig.tar.xz \
 && ln -s /opt/zig/zig /usr/local/bin/zig
