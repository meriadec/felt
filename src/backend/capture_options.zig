//! What both capture pickers (x11_capture.zig, wl_capture.zig) take, and the
//! settle time they share, so that neither imports the other.

pub const Options = struct {
    /// Initial delay before the live grab, ms (Tab toggles it).
    delay_ms: u32 = 0,
    timing: bool = false,
    /// Config file: only its UI font settings count here.
    config_path: ?[]const u8 = null,
};

/// After the overlay is gone, wait at least this long for the screen to
/// repaint (a compositor may lag a frame or two).
pub const min_settle_ms = 100;
