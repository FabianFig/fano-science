//! Bounded local regular-file reader shared by library and CLI modules.
//! Extracted from `main.zig` so `fano_sci` has no dependency on executable entry points.
const std = @import("std");
const builtin = @import("builtin");
const csv = @import("input/csv.zig");

extern "kernel32" fn GetDriveTypeW(root: ?[*:0]const u16) callconv(.winapi) u32;
extern "kernel32" fn GetConsoleMode(handle: std.os.windows.HANDLE, mode: *u32) callconv(.winapi) i32;
extern "kernel32" fn WriteConsoleW(
    handle: std.os.windows.HANDLE,
    buffer: [*]const u16,
    chars_to_write: u32,
    chars_written: ?*u32,
    reserved: ?*anyopaque,
) callconv(.winapi) i32;

pub const Utf16Chunk = struct {
    in_used: usize,
    out_len: usize,
};

/// Transcode a prefix of validated UTF-8 bytes into UTF-16LE code units
/// without splitting multi-byte UTF-8 sequences or UTF-16 surrogate pairs.
pub fn encodeUtf16Chunk(utf8: []const u8, out: []u16) Utf16Chunk {
    var i: usize = 0;
    var o: usize = 0;
    while (i < utf8.len) {
        const seq_len = std.unicode.utf8ByteSequenceLength(utf8[i]) catch break;
        if (seq_len > utf8.len - i) break;
        const cp = std.unicode.utf8Decode(utf8[i .. i + seq_len]) catch break;
        const needed: usize = if (cp <= 0xFFFF) 1 else 2;
        if (needed > out.len - o) break;
        if (cp <= 0xFFFF) {
            out[o] = @intCast(cp);
            o += 1;
        } else {
            const u = cp - 0x10000;
            out[o] = @intCast(0xD800 + (u >> 10));
            out[o + 1] = @intCast(0xDC00 + (u & 0x3FF));
            o += 2;
        }
        i += seq_len;
    }
    return .{ .in_used = i, .out_len = o };
}

/// Stream validated UTF-8 bytes as UTF-16LE chunks through `write_fn`.
/// Returns `true` when the entire input was written.
/// Returns `false` only for conversion with no progress or a successful zero-unit
/// write before any output, allowing safe raw fallback. API failures and invalid
/// counts always return `error.WriteFailed`; zero progress after output does too.
pub fn writeUtf16Stream(
    bytes: []const u8,
    buf: []u16,
    ctx: anytype,
    write_fn: fn (@TypeOf(ctx), []const u16) error{WriteFailed}!usize,
) error{WriteFailed}!bool {
    var off: usize = 0;
    var any_written = false;
    while (off < bytes.len) {
        const chunk = encodeUtf16Chunk(bytes[off..], buf);
        if (chunk.in_used == 0 or chunk.out_len == 0) {
            return if (any_written) error.WriteFailed else false;
        }
        var written_total: usize = 0;
        while (written_total < chunk.out_len) {
            const rem = buf[written_total..chunk.out_len];
            // An API failure or impossible count does not prove that nothing was
            // emitted. Propagate it rather than risk replaying bytes as fallback.
            const written = try write_fn(ctx, rem);
            if (written > rem.len) return error.WriteFailed;
            if (written == 0) {
                return if (any_written) error.WriteFailed else false;
            }
            any_written = true;
            written_total += written;
        }
        off += chunk.in_used;
    }
    return true;
}

fn winWriteConsoleSlice(handle: std.os.windows.HANDLE, chunk: []const u16) error{WriteFailed}!usize {
    var written: u32 = 0;
    if (WriteConsoleW(handle, chunk.ptr, @intCast(chunk.len), &written, null) == 0) return error.WriteFailed;
    return written;
}

/// Write UTF-8 human-readable text to `file`.
/// - On interactive Windows console handles (`isTty()` + `GetConsoleMode`), writes
///   UTF-16 via `WriteConsoleW` without changing the user's global console codepage.
///   Never falls back to raw UTF-8 after partial UTF-16 output has already been written.
/// - On redirected pipes/files, non-Windows targets, or invalid UTF-8, writes raw bytes
///   verbatim via `writeStreamingAll`.
/// Never use this for binary output or graphics protocol payloads.
pub fn writeText(io: std.Io, file: std.Io.File, bytes: []const u8) !void {
    if (bytes.len == 0) return;
    if (comptime builtin.os.tag == .windows) {
        const is_tty = file.isTty(io) catch false;
        if (is_tty and std.unicode.utf8ValidateSlice(bytes)) {
            var mode: u32 = 0;
            if (GetConsoleMode(file.handle, &mode) != 0) {
                var buf: [4096]u16 = undefined;
                if (try writeUtf16Stream(bytes, &buf, file.handle, winWriteConsoleSlice)) return;
            }
        }
    }
    return file.writeStreamingAll(io, bytes);
}

pub fn readLocal(a: std.mem.Allocator, io: std.Io, path: []const u8, maximum: usize) ![]u8 {
    try validatePath(a, io, path);
    if ((try std.Io.Dir.cwd().statFile(io, path, .{})).kind != .file) return error.RegularFileRequired;
    const file = try std.Io.Dir.cwd().openFile(io, path, .{});
    defer file.close(io);
    if ((try file.stat(io)).kind != .file) return error.RegularFileRequired;
    return csv.readInputBytes(a, io, file, maximum);
}

pub fn validatePath(a: std.mem.Allocator, io: std.Io, input: []const u8) !void {
    if (std.mem.startsWith(u8, input, "\\\\") or std.mem.startsWith(u8, input, "//") or
        std.mem.indexOf(u8, input, "://") != null) return error.LocalPathRequired;
    var parts = std.mem.tokenizeAny(u8, input, "\\/");
    while (parts.next()) |part| {
        const name = std.mem.trimEnd(u8, part, " .");
        const stem = name[0..(std.mem.indexOfScalar(u8, name, '.') orelse name.len)];
        for ([_][]const u8{ "CON", "NUL", "PRN", "AUX", "CONIN$", "CONOUT$" }) |reserved| {
            if (std.ascii.eqlIgnoreCase(stem, reserved)) return error.LocalPathRequired;
        }
        if (stem.len == 4 and stem[3] >= '1' and stem[3] <= '9' and
            (std.ascii.eqlIgnoreCase(stem[0..3], "COM") or std.ascii.eqlIgnoreCase(stem[0..3], "LPT"))) return error.LocalPathRequired;
    }
    if (builtin.os.tag == .windows) {
        for (input, 0..) |c, i| {
            if (c == ':' and i != 1) return error.LocalPathRequired;
        }
        const cwd = try std.process.currentPathAlloc(io, a);
        defer a.free(cwd);
        const absolute = try std.fs.path.resolveAlloc(a, &.{ cwd, input });
        defer a.free(absolute);
        if (absolute.len < 3 or absolute[1] != ':') return error.LocalPathRequired;
        const root: [3:0]u16 = .{ absolute[0], ':', '\\' };
        if (GetDriveTypeW(&root) == 4) return error.LocalPathRequired;
    }
}
