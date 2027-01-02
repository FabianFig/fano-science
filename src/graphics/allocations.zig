//! L03 requested-allocation admission limit; foreign allocations separately bounded.
const std = @import("std");
pub const Allocations = struct {
    child: std.mem.Allocator,
    maximum: usize = 128 * 1024 * 1024,
    requests: usize = 0,
    requested_bytes: usize = 0,
    live_bytes: usize = 0,
    peak_bytes: usize = 0,
    last_alloc_exceeded_limit: bool = false,
    pub fn allocator(self: *Allocations) std.mem.Allocator {
        return .{ .ptr = self, .vtable = &.{ .alloc = alloc, .resize = resize, .remap = remap, .free = free } };
    }
    fn growth(self: *Allocations, old: usize, new: usize) void {
        self.live_bytes = self.live_bytes - old + new;
        self.peak_bytes = @max(self.peak_bytes, self.live_bytes);
        if (new > old) self.requested_bytes += new - old;
    }
    fn alloc(ctx: *anyopaque, len: usize, alignment: std.mem.Alignment, ret: usize) ?[*]u8 {
        const self: *Allocations = @ptrCast(@alignCast(ctx));
        self.last_alloc_exceeded_limit = len > self.maximum - self.live_bytes;
        if (self.last_alloc_exceeded_limit) return null;
        const p = self.child.rawAlloc(len, alignment, ret) orelse return null;
        self.requests += 1;
        self.growth(0, len);
        return p;
    }
    fn resize(ctx: *anyopaque, bytes: []u8, alignment: std.mem.Alignment, len: usize, ret: usize) bool {
        const self: *Allocations = @ptrCast(@alignCast(ctx));
        if (len > bytes.len and len - bytes.len > self.maximum - self.live_bytes) return false;
        if (!self.child.rawResize(bytes, alignment, len, ret)) return false;
        self.growth(bytes.len, len);
        return true;
    }
    fn remap(ctx: *anyopaque, bytes: []u8, alignment: std.mem.Alignment, len: usize, ret: usize) ?[*]u8 {
        const self: *Allocations = @ptrCast(@alignCast(ctx));
        if (len > bytes.len and len - bytes.len > self.maximum - self.live_bytes) return null;
        const p = self.child.rawRemap(bytes, alignment, len, ret) orelse return null;
        self.growth(bytes.len, len);
        return p;
    }
    fn free(ctx: *anyopaque, bytes: []u8, alignment: std.mem.Alignment, ret: usize) void {
        const self: *Allocations = @ptrCast(@alignCast(ctx));
        self.child.rawFree(bytes, alignment, ret);
        self.growth(bytes.len, 0);
    }
};
