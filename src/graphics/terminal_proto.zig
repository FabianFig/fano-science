//! L09 Native Inline Terminal Graphics Protocol Bridge (Zero External Dependencies).
//! Emits deterministic Kitty Graphics Protocol (APC: ESC_G ... ESC\) and
//! iTerm2 / WezTerm Inline Image Protocol (OSC 1337: ESC]1337;File=...BEL)
//! directly from PNG bytes produced by Blend2D from scene.Value.
//! Eliminates any runtime dependency on shelling out to `wezterm imgcat`.
const std = @import("std");

pub const max_chunk_bytes: usize = 4096;
pub const max_reserved_rows: u32 = 500;
pub const default_max_terminal_image_bytes: usize = 8 * 1024 * 1024;

pub const Protocol = enum { kitty, iterm2 };

/// Cursor movement policy for Kitty Graphics Protocol placements.
/// `.default` omits `C=` (legacy S03 framing, host-owned cursor movement).
/// `.preserve` emits `C=1` (explicit no-move; caller owns any reservation).
pub const KittyCursorPolicy = enum { default, preserve };

/// Protocol-aware CLI cursor synchronization policy (S04.3).
/// - `legacy`: S03/S04.2 default (Kitty omits `C=`, iTerm2 omits `doNotMoveCursor=1`, single `\n`).
/// - `preserve`: Kitty emits `C=1` with no extra newline (caller owns cursor). Rejected on `iterm2`.
/// - `reserve_before`: Kitty emits `\r\n`*rows + `CSI rows A` + image(`C=1`) + `CSI rows B` (no extra `\n`).
///   Safe at bottom-of-viewport. Requires `--fit-viewport`. Rejected on `iterm2`.
/// - `wezterm_reserve`: Explicit WezTerm-only OSC 1337 opt-in (`doNotMoveCursor=1` + reserve-before).
///   Never enabled automatically. Rejected on `kitty`.
/// - `conpty_reserve`: Explicit experimental Fano ConPTY OSC 1337 opt-in (`doNotMoveCursor=1` +
///   reserve-before). Keeps inbox/preview ConPTY and terminal cursors synchronized when
///   `box_rows < viewport_rows`. Never enabled automatically. Rejected on `kitty`.
pub const CursorMode = enum {
    legacy,
    preserve,
    reserve_before,
    wezterm_reserve,
    conpty_reserve,
};

pub const KittyOptions = struct {
    image_id: u32 = 1,
    placement_id: u32 = 1,
    cols: ?u32 = null,
    rows: ?u32 = null,
    cursor_policy: KittyCursorPolicy = .default,
    quiet: u8 = 2,
    max_bytes: usize = default_max_terminal_image_bytes,
};

pub const Iterm2Options = struct {
    width_px: ?u32 = null,
    cols: ?u32 = null,
    height_px: ?u32 = null,
    rows: ?u32 = null,
    preserve_aspect: bool = true,
    /// WezTerm extension only; never enabled automatically.
    do_not_move_cursor: bool = false,
    max_bytes: usize = default_max_terminal_image_bytes,
};

/// Emit Kitty Graphics Protocol delete sequence for in-place replacement or cleanup.
/// Format: ESC _ G a=d,d=I,i=<id>,q=<quiet> ESC \
pub fn emitKittyDelete(a: std.mem.Allocator, image_id: u32, quiet: u8) ![]u8 {
    if (image_id == 0 or quiet > 2) return error.InvalidGraphics;
    return std.fmt.allocPrint(a, "\x1b_Ga=d,d=I,i={d},q={d}\x1b\\", .{ image_id, quiet });
}

/// Emit Kitty Graphics Protocol placement delete sequence (`d=i` keeps image data;
/// `d=I` also frees the image definition when no placements remain).
/// Matches the Kitty Graphics Protocol spec and Fano terminal's `store.zig`.
pub fn emitKittyDeletePlacement(a: std.mem.Allocator, image_id: u32, placement_id: ?u32, free_unreferenced: bool, quiet: u8) ![]u8 {
    if (image_id == 0 or quiet > 2) return error.InvalidGraphics;
    if (placement_id) |pid| {
        if (pid == 0) return error.InvalidGraphics;
        return std.fmt.allocPrint(a, "\x1b_Ga=d,d={c},i={d},p={d},q={d}\x1b\\", .{
            if (free_unreferenced) @as(u8, 'I') else @as(u8, 'i'),
            image_id,
            pid,
            quiet,
        });
    }
    return std.fmt.allocPrint(a, "\x1b_Ga=d,d={c},i={d},q={d}\x1b\\", .{
        if (free_unreferenced) @as(u8, 'I') else @as(u8, 'i'),
        image_id,
        quiet,
    });
}

/// Emit Kitty Graphics Protocol delete-all sequence (`d=a` hides placements on the
/// active screen; `d=A` also frees unreferenced image definitions).
pub fn emitKittyDeleteAll(a: std.mem.Allocator, free_unreferenced: bool, quiet: u8) ![]u8 {
    if (quiet > 2) return error.InvalidGraphics;
    return std.fmt.allocPrint(a, "\x1b_Ga=d,d={c},q={d}\x1b\\", .{
        if (free_unreferenced) @as(u8, 'A') else @as(u8, 'a'),
        quiet,
    });
}

fn wrapReserveBefore(a: std.mem.Allocator, payload: []const u8, rows: u32) ![]u8 {
    if (rows == 0 or rows > max_reserved_rows) return error.InvalidGraphics;
    var aw: std.Io.Writer.Allocating = .init(a);
    errdefer aw.deinit();
    const w = &aw.writer;
    for (0..rows) |_| {
        w.writeAll("\r\n") catch return error.OutOfMemory;
    }
    w.print("\x1b[{d}A", .{rows}) catch return error.OutOfMemory;
    w.writeAll(payload) catch return error.OutOfMemory;
    w.print("\x1b[{d}B\r", .{rows}) catch return error.OutOfMemory;
    return aw.toOwnedSlice() catch return error.OutOfMemory;
}

/// Emit deterministic chunked Kitty APC transmit+display sequences (<= 4096 base64 bytes/chunk).
pub fn emitKittyPng(a: std.mem.Allocator, png_bytes: []const u8, opts: KittyOptions) ![]u8 {
    if (png_bytes.len == 0) return error.InvalidImage;
    if (png_bytes.len > opts.max_bytes) return error.LimitTerminalImage;
    if (opts.image_id == 0 or opts.quiet > 2) return error.InvalidGraphics;
    if (opts.cols) |c| {
        if (c == 0) return error.InvalidGraphics;
    }
    if (opts.rows) |r| {
        if (r == 0) return error.InvalidGraphics;
    }

    const b64_len = std.base64.standard.Encoder.calcSize(png_bytes.len);
    const b64 = try a.alloc(u8, b64_len);
    defer a.free(b64);
    _ = std.base64.standard.Encoder.encode(b64, png_bytes);

    var aw: std.Io.Writer.Allocating = .init(a);
    errdefer aw.deinit();
    const w = &aw.writer;

    var off: usize = 0;
    var first = true;
    while (off < b64.len or first) {
        const take = @min(max_chunk_bytes, b64.len - off);
        const chunk = b64[off .. off + take];
        const more: u8 = if (off + take < b64.len) 1 else 0;
        if (first) {
            w.print("\x1b_Ga=T,f=100,i={d},p={d},q={d}", .{ opts.image_id, opts.placement_id, opts.quiet }) catch return error.OutOfMemory;
            if (opts.cols) |c| {
                w.print(",c={d}", .{c}) catch return error.OutOfMemory;
            }
            if (opts.rows) |r| {
                w.print(",r={d}", .{r}) catch return error.OutOfMemory;
            }
            if (opts.cursor_policy == .preserve) {
                w.writeAll(",C=1") catch return error.OutOfMemory;
            }
            w.print(",m={d};{s}\x1b\\", .{ more, chunk }) catch return error.OutOfMemory;
            first = false;
        } else {
            w.print("\x1b_Gm={d};{s}\x1b\\", .{ more, chunk }) catch return error.OutOfMemory;
        }
        off += take;
        if (b64.len == 0) break;
    }
    return aw.toOwnedSlice() catch return error.OutOfMemory;
}

/// Emit Kitty APC transmit+display with producer-owned reserve-before-place cursor sync (S04.3).
/// Forces scrolling before placement so bottom-of-viewport images never overlap prompts.
pub fn emitKittyReservedPng(a: std.mem.Allocator, png_bytes: []const u8, opts: KittyOptions) ![]u8 {
    const rows = opts.rows orelse return error.InvalidGraphics;
    var ropts = opts;
    ropts.cursor_policy = .preserve;
    const raw = try emitKittyPng(a, png_bytes, ropts);
    defer a.free(raw);
    return wrapReserveBefore(a, raw, rows);
}

/// Emit deterministic iTerm2 / WezTerm OSC 1337 inline image escape sequence.
/// Format: ESC ] 1337 ; File=inline=1;size=<bytes>;preserveAspectRatio=<0|1>[;width=<w>][;height=<h>][;doNotMoveCursor=1]:<base64> BEL
pub fn emitIterm2Png(a: std.mem.Allocator, png_bytes: []const u8, opts: Iterm2Options) ![]u8 {
    if (png_bytes.len == 0) return error.InvalidImage;
    if (png_bytes.len > opts.max_bytes) return error.LimitTerminalImage;
    if (opts.width_px) |wp| {
        if (wp == 0) return error.InvalidGraphics;
    }
    if (opts.cols) |c| {
        if (c == 0) return error.InvalidGraphics;
    }
    if (opts.height_px) |hp| {
        if (hp == 0) return error.InvalidGraphics;
    }
    if (opts.rows) |r| {
        if (r == 0) return error.InvalidGraphics;
    }

    const b64_len = std.base64.standard.Encoder.calcSize(png_bytes.len);
    const b64 = try a.alloc(u8, b64_len);
    defer a.free(b64);
    _ = std.base64.standard.Encoder.encode(b64, png_bytes);

    var aw: std.Io.Writer.Allocating = .init(a);
    errdefer aw.deinit();
    const w = &aw.writer;

    w.print("\x1b]1337;File=inline=1;size={d};preserveAspectRatio={d}", .{
        png_bytes.len,
        @intFromBool(opts.preserve_aspect),
    }) catch return error.OutOfMemory;
    if (opts.width_px) |wp| {
        w.print(";width={d}px", .{wp}) catch return error.OutOfMemory;
    } else if (opts.cols) |c| {
        w.print(";width={d}", .{c}) catch return error.OutOfMemory;
    }
    if (opts.height_px) |hp| {
        w.print(";height={d}px", .{hp}) catch return error.OutOfMemory;
    } else if (opts.rows) |r| {
        w.print(";height={d}", .{r}) catch return error.OutOfMemory;
    }
    if (opts.do_not_move_cursor) {
        w.writeAll(";doNotMoveCursor=1") catch return error.OutOfMemory;
    }
    w.print(":{s}\x07", .{b64}) catch return error.OutOfMemory;
    return aw.toOwnedSlice() catch return error.OutOfMemory;
}

/// Emit WezTerm-only OSC 1337 inline image with `doNotMoveCursor=1` and reserve-before-place.
/// MUST NOT be enabled automatically on non-WezTerm hosts.
pub fn emitIterm2ReservedPng(a: std.mem.Allocator, png_bytes: []const u8, opts: Iterm2Options) ![]u8 {
    const rows = opts.rows orelse return error.InvalidGraphics;
    var ropts = opts;
    ropts.do_not_move_cursor = true;
    const raw = try emitIterm2Png(a, png_bytes, ropts);
    defer a.free(raw);
    return wrapReserveBefore(a, raw, rows);
}

/// Emit experimental Fano ConPTY OSC 1337 inline image with `doNotMoveCursor=1` and
/// reserve-before-place (`\r\n`*rows + `CSI rows A` + OSC 1337 + `CSI rows B\r`).
/// Requires `rows < viewport_rows` (enforced by caller via `--fit-viewport` margin)
/// because ConPTY clamps `CSI rows B` to the bottom viewport row.
/// Distinct from `emitIterm2ReservedPng` so WezTerm policy stays isolated.
pub fn emitIterm2ConptyReservedPng(a: std.mem.Allocator, png_bytes: []const u8, opts: Iterm2Options) ![]u8 {
    return emitIterm2ReservedPng(a, png_bytes, opts);
}
