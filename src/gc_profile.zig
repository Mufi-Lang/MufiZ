//! Opt-in GC diagnostics and requested-byte accounting for the VM allocator.
const std = @import("std");
const builtin = @import("builtin");
const Allocator = std.mem.Allocator;
const Alignment = std.mem.Alignment;

const Counter = std.atomic.Value(usize);

const Tracker = struct {
    backing: Allocator = undefined,
    current: Counter = .init(0),
    peak: Counter = .init(0),
    allocated: Counter = .init(0),
    freed: Counter = .init(0),

    const Counts = struct { current: usize, peak: usize, allocated: usize, freed: usize };

    fn counts(self: *const Tracker) Counts {
        return .{
            .current = self.current.load(.monotonic),
            .peak = self.peak.load(.monotonic),
            .allocated = self.allocated.load(.monotonic),
            .freed = self.freed.load(.monotonic),
        };
    }

    fn change(self: *Tracker, old_size: usize, new_size: usize) void {
        if (new_size > old_size) {
            const increase = new_size - old_size;
            const previous = self.current.fetchAdd(increase, .monotonic);
            _ = self.peak.fetchMax(previous + increase, .monotonic);
            _ = self.allocated.fetchAdd(increase, .monotonic);
        } else {
            const decrease = old_size - new_size;
            const previous = self.current.fetchSub(decrease, .monotonic);
            std.debug.assert(previous >= decrease);
            _ = self.freed.fetchAdd(decrease, .monotonic);
        }
    }

    fn alloc(context: *anyopaque, len: usize, alignment: Alignment, address: usize) ?[*]u8 {
        const self: *Tracker = @ptrCast(@alignCast(context));
        const result = self.backing.rawAlloc(len, alignment, address) orelse return null;
        self.change(0, len);
        return result;
    }

    fn resize(context: *anyopaque, buffer: []u8, alignment: Alignment, length: usize, address: usize) bool {
        const self: *Tracker = @ptrCast(@alignCast(context));
        if (!self.backing.rawResize(buffer, alignment, length, address)) return false;
        self.change(buffer.len, length);
        return true;
    }

    fn remap(context: *anyopaque, buffer: []u8, alignment: Alignment, length: usize, address: usize) ?[*]u8 {
        const self: *Tracker = @ptrCast(@alignCast(context));
        const result = self.backing.rawRemap(buffer, alignment, length, address) orelse return null;
        self.change(buffer.len, length);
        return result;
    }

    fn free(context: *anyopaque, buffer: []u8, alignment: Alignment, address: usize) void {
        const self: *Tracker = @ptrCast(@alignCast(context));
        self.backing.rawFree(buffer, alignment, address);
        self.change(buffer.len, 0);
    }

    const vtable: Allocator.VTable = .{ .alloc = alloc, .resize = resize, .remap = remap, .free = free };

    fn allocator(self: *Tracker) Allocator {
        return .{ .ptr = self, .vtable = &vtable };
    }
};

var runtime: Tracker = .{};
var arena: Tracker = .{};
var writer: ?*std.Io.Writer = null;
var io: std.Io = undefined;
var write_failed = false;

pub fn start(out: *std.Io.Writer, clock_io: std.Io, backing: Allocator) void {
    runtime = .{ .backing = backing };
    arena = .{ .backing = backing };
    writer = out;
    io = clock_io;
    write_failed = false;
    write(.{ .kind = "header", .schema_version = 1 });
}

pub fn active() bool {
    return writer != null;
}

pub fn allocator(backing: Allocator) Allocator {
    return if (active()) runtime.allocator() else backing;
}

pub fn arenaAllocator(backing: Allocator) Allocator {
    return if (active()) arena.allocator() else backing;
}

pub fn now() i96 {
    return std.Io.Clock.awake.now(io).nanoseconds;
}

pub fn elapsed(started: i96, ended: i96) u64 {
    return @intCast(@min(std.math.maxInt(u64), @max(0, ended - started)));
}

pub fn memory() struct {
    runtime: Tracker.Counts,
    vm_arena: Tracker.Counts,
    wasm_pages: ?usize,
} {
    return .{
        .runtime = runtime.counts(),
        .vm_arena = arena.counts(),
        .wasm_pages = if (builtin.target.cpu.arch.isWasm()) @wasmMemorySize(0) else null,
    };
}

pub fn write(event: anytype) void {
    const out = writer orelse return;
    if (write_failed) return;
    std.json.Stringify.value(event, .{}, out) catch {
        write_failed = true;
        return;
    };
    out.writeByte('\n') catch {
        write_failed = true;
    };
}

pub fn stop() void {
    write(.{ .kind = "allocator_after_shutdown", .memory = memory() });
    writer = null;
    if (write_failed) std.debug.print("Could not write the GC profile.\n", .{});
}

test "allocator accounting tracks resize and fixed-length frees" {
    var tracker: Tracker = .{ .backing = std.testing.allocator };
    const tracked = tracker.allocator();
    var allocation = try tracked.alloc(u8, 32);
    allocation = try tracked.realloc(allocation, 48);
    const fixed: *[48]u8 = allocation[0..48];
    @import("mem_utils.zig").free(tracked, fixed);
    const result = tracker.counts();
    try std.testing.expectEqual(@as(usize, 0), result.current);
    try std.testing.expect(result.peak >= 48);
    try std.testing.expectEqual(result.allocated, result.freed);
}
