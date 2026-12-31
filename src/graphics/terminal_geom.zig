//! Platform-independent terminal geometry representation, passive OS discovery,
//! and pure bounded VT response parser.
//!
//! Design constraints (established in S04.1):
//! - Per-component provenance distinguishes explicit, measured, derived, assumed,
//!   and unavailable values. Fallback dimensions are never marked measured.
//! - Passive discovery never emits VT queries, never reads stdin, never mutates
//!   console modes or global codepages, and never trusts environment variables
//!   (`TERM_PROGRAM`, `WT_SESSION`, `COLUMNS`, `LINES`) as authoritative.
//! - Multiplexer hints (`TMUX`, `STY`, `ZELLIJ`) only downgrade trust in
//!   `TIOCGWINSZ` pixel sizes (`pixel_trusted = false`) because detached/nested
//!   multiplexers can synthesize fake pixel dimensions (e.g. tmux 3.4: 16x32).
//! - Windows `GetCurrentConsoleFont` reports `dwFontSize.X == 0` under ConPTY and
//!   is rejected rather than treated as usable cell pixel width.
//! - `VtStreamDecoder` is parser-only in S04.2: interactive active probing and
//!   DA1-free timeout loops are intentionally deferred to a later milestone.
const std = @import("std");
const builtin = @import("builtin");

pub const min_cols: u32 = 1;
pub const max_cols: u32 = 1000;
pub const min_rows: u32 = 1;
pub const max_rows: u32 = 500;
pub const min_text_area_px: u32 = 1;
pub const max_text_area_px: u32 = 32_768;
pub const min_cell_px_w: f64 = 2.0;
pub const max_cell_px_w: f64 = 128.0;
pub const min_cell_px_h: f64 = 4.0;
pub const max_cell_px_h: f64 = 256.0;

pub const fallback_cols: u32 = 80;
pub const fallback_rows: u32 = 24;
pub const fallback_cell_px_w: f64 = 9.0;
pub const fallback_cell_px_h: f64 = 18.0;

pub const max_reply_bytes: usize = 256;
pub const max_reply_param_value: u32 = 100_000;

pub const Provenance = enum {
    unavailable,
    assumed,
    derived,
    measured,
    explicit,
};

pub const CellBounds = struct {
    cols: u32,
    rows: u32,
    source: Provenance = .unavailable,

    pub fn isValid(self: CellBounds) bool {
        return self.cols >= min_cols and self.cols <= max_cols and
            self.rows >= min_rows and self.rows <= max_rows;
    }
};

pub const PixelSize = struct {
    width: u32,
    height: u32,
    source: Provenance = .unavailable,

    pub fn isValid(self: PixelSize) bool {
        return self.width >= min_text_area_px and self.width <= max_text_area_px and
            self.height >= min_text_area_px and self.height <= max_text_area_px;
    }
};

pub const CellPixelSize = struct {
    width: f64,
    height: f64,
    source: Provenance = .unavailable,

    pub fn isValid(self: CellPixelSize) bool {
        return std.math.isFinite(self.width) and std.math.isFinite(self.height) and
            self.width >= min_cell_px_w and self.width <= max_cell_px_w and
            self.height >= min_cell_px_h and self.height <= max_cell_px_h;
    }
};

pub const Geometry = struct {
    viewport: ?CellBounds = null,
    text_area_px: ?PixelSize = null,
    cell_px: ?CellPixelSize = null,
    pixel_trusted: bool = false,
    multiplexer_detected: bool = false,

    /// Return the resolved viewport dimensions. If unavailable or invalid,
    /// returns the deterministic fallback explicitly tagged `.assumed`.
    pub fn effectiveViewport(self: Geometry) CellBounds {
        if (self.viewport) |vp| {
            if (vp.isValid() and vp.source != .unavailable) return vp;
        }
        return .{
            .cols = fallback_cols,
            .rows = fallback_rows,
            .source = .assumed,
        };
    }

    /// Return the resolved cell pixel dimensions. Untrusted or unavailable
    /// measurements never leak through: fallback is explicitly tagged `.assumed`.
    pub fn effectiveCellPx(self: Geometry, require_trusted: bool) CellPixelSize {
        if (self.cell_px) |cp| {
            if (cp.isValid() and cp.source != .unavailable and (!require_trusted or self.pixel_trusted or cp.source == .explicit)) {
                return cp;
            }
        }
        return .{
            .width = fallback_cell_px_w,
            .height = fallback_cell_px_h,
            .source = .assumed,
        };
    }
};

/// Apply explicit caller/CLI overrides to a base geometry while preserving
/// independent per-component provenance. Invalid overrides fail explicitly.
/// Clears derived/measured `text_area_px` whenever an override changes either
/// viewport or cell dimensions so stale pixel totals never contradict them.
pub fn resolve(base: Geometry, override_viewport: ?CellBounds, override_cell_px: ?CellPixelSize) error{InvalidGeometry}!Geometry {
    var out = base;
    if (override_viewport) |vp| {
        if (!vp.isValid()) return error.InvalidGeometry;
        out.viewport = .{
            .cols = vp.cols,
            .rows = vp.rows,
            .source = .explicit,
        };
        out.text_area_px = null;
    }
    if (override_cell_px) |cp| {
        if (!cp.isValid()) return error.InvalidGeometry;
        out.cell_px = .{
            .width = cp.width,
            .height = cp.height,
            .source = .explicit,
        };
        out.pixel_trusted = true;
        out.text_area_px = null;
    }
    return out;
}

/// Strictly parse `COLSxROWS` (or `COLSXROWS`) into explicit validated viewport bounds.
pub fn parseColsRows(text: []const u8) error{InvalidGeometry}!CellBounds {
    const sep = std.mem.indexOfAny(u8, text, "xX") orelse return error.InvalidGeometry;
    if (std.mem.indexOfAnyPos(u8, text, sep + 1, "xX") != null) return error.InvalidGeometry;
    const cols_s = text[0..sep];
    const rows_s = text[sep + 1 ..];
    if (cols_s.len == 0 or rows_s.len == 0) return error.InvalidGeometry;
    if (!isAsciiDigits(cols_s) or !isAsciiDigits(rows_s)) return error.InvalidGeometry;
    const cols = std.fmt.parseInt(u32, cols_s, 10) catch return error.InvalidGeometry;
    const rows = std.fmt.parseInt(u32, rows_s, 10) catch return error.InvalidGeometry;
    const vp: CellBounds = .{ .cols = cols, .rows = rows, .source = .explicit };
    if (!vp.isValid()) return error.InvalidGeometry;
    return vp;
}

/// Strictly parse `WxH` (or `WXH`) into explicit validated cell pixel dimensions.
pub fn parseCellPx(text: []const u8) error{InvalidGeometry}!CellPixelSize {
    const sep = std.mem.indexOfAny(u8, text, "xX") orelse return error.InvalidGeometry;
    if (std.mem.indexOfAnyPos(u8, text, sep + 1, "xX") != null) return error.InvalidGeometry;
    const w_s = text[0..sep];
    const h_s = text[sep + 1 ..];
    if (w_s.len == 0 or h_s.len == 0) return error.InvalidGeometry;
    if (!isAsciiDecimal(w_s) or !isAsciiDecimal(h_s)) return error.InvalidGeometry;
    const w = std.fmt.parseFloat(f64, w_s) catch return error.InvalidGeometry;
    const h = std.fmt.parseFloat(f64, h_s) catch return error.InvalidGeometry;
    const cp: CellPixelSize = .{ .width = w, .height = h, .source = .explicit };
    if (!cp.isValid()) return error.InvalidGeometry;
    return cp;
}

fn isAsciiDigits(s: []const u8) bool {
    if (s.len == 0) return false;
    for (s) |ch| if (ch < '0' or ch > '9') return false;
    return true;
}

fn isAsciiDecimal(s: []const u8) bool {
    if (s.len == 0) return false;
    var dots: usize = 0;
    var digits: usize = 0;
    for (s) |ch| {
        if (ch >= '0' and ch <= '9') {
            digits += 1;
        } else if (ch == '.') {
            dots += 1;
            if (dots > 1) return false;
        } else {
            return false;
        }
    }
    return digits > 0;
}

fn hasMultiplexerHint(env_map: ?*const std.process.Environ.Map) bool {
    const map = env_map orelse return false;
    for ([_][]const u8{ "TMUX", "STY", "ZELLIJ" }) |key| {
        if (map.get(key)) |v| {
            if (v.len > 0) return true;
        }
    }
    return false;
}

const win = struct {
    pub const HANDLE = std.os.windows.HANDLE;
    pub const DWORD = u32;
    pub const BOOL = i32;
    pub const WORD = u16;
    pub const SHORT = i16;
    pub const COORD = extern struct { X: SHORT, Y: SHORT };
    pub const SMALL_RECT = extern struct { Left: SHORT, Top: SHORT, Right: SHORT, Bottom: SHORT };
    pub const CONSOLE_SCREEN_BUFFER_INFO = extern struct {
        dwSize: COORD,
        dwCursorPosition: COORD,
        wAttributes: WORD,
        srWindow: SMALL_RECT,
        dwMaximumWindowSize: COORD,
    };
    pub const CONSOLE_FONT_INFO = extern struct {
        nFont: DWORD,
        dwFontSize: COORD,
    };
    pub extern "kernel32" fn GetConsoleMode(hConsoleHandle: HANDLE, lpMode: *DWORD) callconv(.winapi) BOOL;
    pub extern "kernel32" fn GetConsoleScreenBufferInfo(hConsoleOutput: HANDLE, info: *CONSOLE_SCREEN_BUFFER_INFO) callconv(.winapi) BOOL;
    pub extern "kernel32" fn GetCurrentConsoleFont(hConsoleOutput: HANDLE, bMaximumWindow: BOOL, info: *CONSOLE_FONT_INFO) callconv(.winapi) BOOL;
};

/// Build a `Geometry` from raw Windows viewport/font metrics (pure helper for unit tests).
pub fn fromWindowsMetrics(
    win_left: i16,
    win_top: i16,
    win_right: i16,
    win_bottom: i16,
    font_w: i16,
    font_h: i16,
) Geometry {
    var g: Geometry = .{};
    const raw_cols: i32 = @as(i32, win_right) - @as(i32, win_left) + 1;
    const raw_rows: i32 = @as(i32, win_bottom) - @as(i32, win_top) + 1;
    if (raw_cols > 0 and raw_rows > 0) {
        const vp: CellBounds = .{
            .cols = @intCast(raw_cols),
            .rows = @intCast(raw_rows),
            .source = .measured,
        };
        if (vp.isValid()) g.viewport = vp;
    }
    // ConPTY reports dwFontSize.X == 0 (unusable for cell pixel width).
    if (font_w > 0 and font_h > 0) {
        const cp: CellPixelSize = .{
            .width = @floatFromInt(font_w),
            .height = @floatFromInt(font_h),
            .source = .measured,
        };
        if (cp.isValid()) {
            g.cell_px = cp;
            g.pixel_trusted = true;
            if (g.viewport) |vp| {
                const pw = std.math.mul(u32, vp.cols, @intCast(font_w)) catch null;
                const ph = std.math.mul(u32, vp.rows, @intCast(font_h)) catch null;
                if (pw != null and ph != null) {
                    const px: PixelSize = .{ .width = pw.?, .height = ph.?, .source = .derived };
                    if (px.isValid()) g.text_area_px = px;
                }
            }
        }
    }
    return g;
}

/// Build a `Geometry` from raw POSIX `TIOCGWINSZ` values (pure helper for unit tests).
pub fn fromWinsize(
    ws_col: u16,
    ws_row: u16,
    ws_xpixel: u16,
    ws_ypixel: u16,
    multiplexer_detected: bool,
) Geometry {
    var g: Geometry = .{ .multiplexer_detected = multiplexer_detected };
    if (ws_col > 0 and ws_row > 0) {
        const vp: CellBounds = .{
            .cols = ws_col,
            .rows = ws_row,
            .source = .measured,
        };
        if (vp.isValid()) g.viewport = vp;
    }
    if (g.viewport != null and ws_xpixel > 0 and ws_ypixel > 0) {
        const px: PixelSize = .{
            .width = ws_xpixel,
            .height = ws_ypixel,
            .source = .measured,
        };
        if (px.isValid()) {
            g.text_area_px = px;
            const cw = @as(f64, @floatFromInt(ws_xpixel)) / @as(f64, @floatFromInt(ws_col));
            const ch = @as(f64, @floatFromInt(ws_ypixel)) / @as(f64, @floatFromInt(ws_row));
            const cp: CellPixelSize = .{ .width = cw, .height = ch, .source = .derived };
            if (cp.isValid()) {
                g.cell_px = cp;
                // Multiplexers (e.g. tmux 3.4) can synthesize fake pixel sizes on detached PTYs.
                g.pixel_trusted = !multiplexer_detected;
            }
        }
    }
    return g;
}

/// Passively inspect terminal geometry for `stdout` without emitting escape
/// queries, reading stdin, or changing any console mode/codepage.
pub fn detectPassive(io: std.Io, stdout: std.Io.File, env_map: ?*const std.process.Environ.Map) Geometry {
    const mux = hasMultiplexerHint(env_map);
    const is_tty = stdout.isTty(io) catch false;
    if (!is_tty) return .{ .multiplexer_detected = mux };

    if (comptime builtin.os.tag == .windows) {
        var mode: win.DWORD = 0;
        if (win.GetConsoleMode(stdout.handle, &mode) == 0) return .{ .multiplexer_detected = mux };
        var csbi: win.CONSOLE_SCREEN_BUFFER_INFO = std.mem.zeroes(win.CONSOLE_SCREEN_BUFFER_INFO);
        if (win.GetConsoleScreenBufferInfo(stdout.handle, &csbi) == 0) return .{ .multiplexer_detected = mux };
        var fi: win.CONSOLE_FONT_INFO = std.mem.zeroes(win.CONSOLE_FONT_INFO);
        const font_ok = win.GetCurrentConsoleFont(stdout.handle, 0, &fi) != 0;
        var g = fromWindowsMetrics(
            csbi.srWindow.Left,
            csbi.srWindow.Top,
            csbi.srWindow.Right,
            csbi.srWindow.Bottom,
            if (font_ok) fi.dwFontSize.X else 0,
            if (font_ok) fi.dwFontSize.Y else 0,
        );
        g.multiplexer_detected = mux;
        return g;
    } else if (comptime builtin.os.tag == .linux) {
        var ws: std.posix.winsize = .{ .row = 0, .col = 0, .xpixel = 0, .ypixel = 0 };
        const res = io.operate(.{ .device_io_control = .{
            .file = stdout,
            .code = std.posix.T.IOCGWINSZ,
            .arg = &ws,
        } }) catch return .{ .multiplexer_detected = mux };
        if (res.device_io_control < 0) return .{ .multiplexer_detected = mux };
        return fromWinsize(ws.col, ws.row, ws.xpixel, ws.ypixel, mux);
    }
    return .{ .multiplexer_detected = mux };
}

// --- Pure bounded VT reply parser (NO I/O, NO active querying in S04.2) ---

pub const VtReplyKind = enum {
    none,
    text_area_px, // CSI 4 ; height ; width t   (reply to CSI 14t)
    cell_px, // CSI 6 ; height ; width t        (reply to CSI 16t)
    text_area_cells, // CSI 8 ; rows ; cols t   (reply to CSI 18t)
    screen_cells, // CSI 9 ; rows ; cols t      (reply to CSI 19t — not viewport/monitor)
    inband_resize, // CSI 48 ; rows ; cols ; hpx ; wpx t
    decrqm_2048, // CSI ? 2048 ; <pm> $ y
    da1, // CSI ? ... c
    malformed,
};

pub const VtParsedReply = struct {
    kind: VtReplyKind = .none,
    a: u32 = 0,
    b: u32 = 0,
    c: u32 = 0,
    d: u32 = 0,
    consumed: usize = 0,
};

pub const VtQueryState = struct {
    text_area_px_h: ?u32 = null,
    text_area_px_w: ?u32 = null,
    cell_px_h: ?u32 = null,
    cell_px_w: ?u32 = null,
    text_area_rows: ?u32 = null,
    text_area_cols: ?u32 = null,
    screen_rows: ?u32 = null,
    screen_cols: ?u32 = null,
    mode_2048_status: ?u32 = null,
    mode_2048_rows: ?u32 = null,
    mode_2048_cols: ?u32 = null,
    mode_2048_hpx: ?u32 = null,
    mode_2048_wpx: ?u32 = null,
    saw_da1: bool = false,
    malformed_count: u32 = 0,
    unmatched_input_bytes: u32 = 0,
    overflow_truncated: bool = false,
};

pub fn parseOneVtReply(buf: []const u8) ?VtParsedReply {
    if (buf.len == 0) return null;
    if (buf[0] != 0x1b) return .{ .kind = .none, .consumed = 1 };
    if (buf.len == 1) return null;
    // Consume only the stray ESC so `\x1b\x1b[...` can still parse the CSI that follows.
    if (buf[1] != '[') return .{ .kind = .none, .consumed = 1 };

    const max_seq = @min(buf.len, max_reply_bytes);
    var i: usize = 2;
    while (i < max_seq) : (i += 1) {
        const ch = buf[i];
        // A new ESC aborts an unterminated CSI prefix; leave the new ESC to parse next.
        if (ch == 0x1b) return .{ .kind = .none, .consumed = i };
        if (ch >= 0x40 and ch <= 0x7e) {
            return classifyCsi(buf[2..i], ch, i + 1);
        }
    }
    if (buf.len >= max_reply_bytes) {
        return .{ .kind = .malformed, .consumed = max_reply_bytes };
    }
    return null;
}

fn parseVtParams(body: []const u8, out: []u32) ?usize {
    if (body.len == 0) return 0;
    var count: usize = 0;
    var val: u64 = 0;
    var has_digit = false;
    for (body) |ch| {
        if (ch >= '0' and ch <= '9') {
            has_digit = true;
            val = val * 10 + (ch - '0');
            if (val > max_reply_param_value) return null;
        } else if (ch == ';') {
            if (count >= out.len) return null;
            out[count] = if (has_digit) @intCast(val) else 0;
            count += 1;
            val = 0;
            has_digit = false;
        } else {
            return null;
        }
    }
    if (count >= out.len) return null;
    out[count] = if (has_digit) @intCast(val) else 0;
    return count + 1;
}

fn classifyCsi(body: []const u8, final: u8, consumed: usize) VtParsedReply {
    if (final == 'c' and body.len > 0 and body[0] == '?') {
        var params: [8]u32 = .{ 0, 0, 0, 0, 0, 0, 0, 0 };
        _ = parseVtParams(body[1..], &params) orelse return .{ .kind = .malformed, .consumed = consumed };
        return .{ .kind = .da1, .consumed = consumed };
    }
    if (final == 'y' and body.len >= 3 and body[0] == '?' and body[body.len - 1] == '$') {
        var params: [4]u32 = .{ 0, 0, 0, 0 };
        const n = parseVtParams(body[1 .. body.len - 1], &params) orelse return .{ .kind = .malformed, .consumed = consumed };
        if (n == 2 and params[0] == 2048 and params[1] <= 4) {
            return .{ .kind = .decrqm_2048, .a = params[1], .consumed = consumed };
        }
        return .{ .kind = .malformed, .consumed = consumed };
    }
    if (final == 't') {
        var params: [6]u32 = .{ 0, 0, 0, 0, 0, 0 };
        const n = parseVtParams(body, &params) orelse return .{ .kind = .malformed, .consumed = consumed };
        if (n == 3 and params[0] == 4) return .{ .kind = .text_area_px, .a = params[1], .b = params[2], .consumed = consumed };
        if (n == 3 and params[0] == 6) return .{ .kind = .cell_px, .a = params[1], .b = params[2], .consumed = consumed };
        if (n == 3 and params[0] == 8) return .{ .kind = .text_area_cells, .a = params[1], .b = params[2], .consumed = consumed };
        if (n == 3 and params[0] == 9) return .{ .kind = .screen_cells, .a = params[1], .b = params[2], .consumed = consumed };
        if (n == 5 and params[0] == 48) return .{ .kind = .inband_resize, .a = params[1], .b = params[2], .c = params[3], .d = params[4], .consumed = consumed };
        return .{ .kind = .malformed, .consumed = consumed };
    }
    return .{ .kind = .none, .consumed = consumed };
}

/// Bounded incremental decoder for terminal geometry replies.
/// Preserves non-reply input bytes in `unmatched` so callers never silently
/// discard unrelated bytes when feeding captured streams.
pub const VtStreamDecoder = struct {
    buf: [max_reply_bytes]u8 = undefined,
    len: usize = 0,
    unmatched: [max_reply_bytes]u8 = undefined,
    unmatched_len: usize = 0,
    state: VtQueryState = .{},

    pub fn reset(self: *VtStreamDecoder) void {
        self.len = 0;
        self.unmatched_len = 0;
        self.state = .{};
    }

    pub fn feed(self: *VtStreamDecoder, bytes: []const u8) void {
        for (bytes) |b| {
            if (self.len >= self.buf.len) {
                self.state.overflow_truncated = true;
                self.drain(true);
            }
            self.buf[self.len] = b;
            self.len += 1;
            self.drain(false);
        }
    }

    pub fn finish(self: *VtStreamDecoder) void {
        self.drain(true);
    }

    pub fn unmatchedSlice(self: *const VtStreamDecoder) []const u8 {
        return self.unmatched[0..self.unmatched_len];
    }

    fn recordUnmatched(self: *VtStreamDecoder, slice: []const u8) void {
        self.state.unmatched_input_bytes +|= @intCast(slice.len);
        const take = @min(slice.len, self.unmatched.len - self.unmatched_len);
        if (take > 0) {
            @memcpy(self.unmatched[self.unmatched_len .. self.unmatched_len + take], slice[0..take]);
            self.unmatched_len += take;
        }
    }

    fn consumePrefix(self: *VtStreamDecoder, n: usize) void {
        const rem = self.len - n;
        if (rem > 0) std.mem.copyForwards(u8, self.buf[0..rem], self.buf[n..self.len]);
        self.len = rem;
    }

    fn drain(self: *VtStreamDecoder, force_flush: bool) void {
        while (self.len > 0) {
            const maybe = parseOneVtReply(self.buf[0..self.len]);
            if (maybe == null) {
                if (!force_flush) return;
                self.recordUnmatched(self.buf[0..self.len]);
                self.len = 0;
                return;
            }
            const p = maybe.?;
            if (p.kind == .malformed and p.consumed == max_reply_bytes) {
                self.state.overflow_truncated = true;
            }
            switch (p.kind) {
                .none => self.recordUnmatched(self.buf[0..p.consumed]),
                .text_area_px => {
                    self.state.text_area_px_h = p.a;
                    self.state.text_area_px_w = p.b;
                },
                .cell_px => {
                    self.state.cell_px_h = p.a;
                    self.state.cell_px_w = p.b;
                },
                .text_area_cells => {
                    self.state.text_area_rows = p.a;
                    self.state.text_area_cols = p.b;
                },
                .screen_cells => {
                    self.state.screen_rows = p.a;
                    self.state.screen_cols = p.b;
                },
                .inband_resize => {
                    self.state.mode_2048_rows = p.a;
                    self.state.mode_2048_cols = p.b;
                    self.state.mode_2048_hpx = p.c;
                    self.state.mode_2048_wpx = p.d;
                },
                .decrqm_2048 => self.state.mode_2048_status = p.a,
                .da1 => self.state.saw_da1 = true,
                .malformed => self.state.malformed_count +|= 1,
            }
            self.consumePrefix(p.consumed);
        }
    }
};
