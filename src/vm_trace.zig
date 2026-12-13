const output = @import("output.zig");
const system = @import("system.zig");

/// VM Tracing and Instrumentation Module
///
/// This module provides runtime tracing capabilities to capture instruction
/// sequences, operand values, and stack states for optimization analysis.
///
/// Features:
/// - Instruction sequence tracking (pairs, triples, etc.)
/// - Frequency counting for pattern identification
/// - Stack state capture before/after instructions
/// - Operand value recording
/// - Export to analysis-friendly format
///
/// Usage:
///   1. Enable tracing: vm_trace.enable()
///   2. Run code normally
///   3. Get results: vm_trace.getReport()
///   4. Disable: vm_trace.disable()
const std = @import("std");
const chunk_h = @import("chunk.zig");
const OpCode = chunk_h.OpCode;
const value_h = @import("value.zig");
const Value = value_h.Value;

/// Maximum number of instruction sequences to track
const MAX_SEQUENCES: usize = 10000;

/// Maximum sequence length (for N-gram tracking)
const MAX_SEQUENCE_LENGTH: usize = 3;

/// Instruction trace entry
pub const TraceEntry = struct {
    opcode: u8,
    operand1: u8 = 0,
    operand2: u8 = 0,
    has_operand1: bool = false,
    has_operand2: bool = false,
    stack_depth_before: usize = 0,
    stack_depth_after: usize = 0,
    line: i32 = 0,
};

/// Instruction pair for pattern analysis
pub const InstructionPair = struct {
    first: u8,
    second: u8,
    first_operand: u8 = 0,
    second_operand: u8 = 0,
    count: usize = 0,

    pub fn hash(self: InstructionPair) u64 {
        var h: u64 = @as(u64, self.first);
        h = h * 31 + @as(u64, self.second);
        h = h * 31 + @as(u64, self.first_operand);
        h = h * 31 + @as(u64, self.second_operand);
        return h;
    }

    pub fn eql(self: InstructionPair, other: InstructionPair) bool {
        return self.first == other.first and
            self.second == other.second and
            self.first_operand == other.first_operand and
            self.second_operand == other.second_operand;
    }
};

/// Instruction triple for advanced pattern analysis
pub const InstructionTriple = struct {
    first: u8,
    second: u8,
    third: u8,
    count: usize = 0,
};

/// Trace statistics
pub const TraceStats = struct {
    total_instructions: usize = 0,
    unique_pairs: usize = 0,
    unique_triples: usize = 0,
    max_stack_depth: usize = 0,
};

/// Global tracing state
var enabled: bool = false;
var trace_buffer: [4096]TraceEntry = undefined;
var trace_index: usize = 0;
var pair_map: std.AutoHashMap(u64, InstructionPair) = undefined;
var pair_map_initialized: bool = false;
var stats: TraceStats = .{};

/// Initialize the tracing system
pub fn init(allocator: std.mem.Allocator) !void {
    if (!pair_map_initialized) {
        pair_map = std.AutoHashMap(u64, InstructionPair).init(allocator);
        pair_map_initialized = true;
    }
    reset();
}

/// Deinitialize and free resources
pub fn deinit() void {
    if (pair_map_initialized) {
        pair_map.deinit();
        pair_map_initialized = false;
    }
}

/// Enable instruction tracing
pub fn enable() void {
    enabled = true;
}

/// Disable instruction tracing
pub fn disable() void {
    enabled = false;
}

/// Check if tracing is enabled
pub fn isEnabled() bool {
    return enabled;
}

/// Reset all trace data
pub fn reset() void {
    trace_index = 0;
    if (pair_map_initialized) {
        pair_map.clearRetainingCapacity();
    }
    stats = .{};
}

/// Record an instruction execution
pub fn recordInstruction(
    opcode: u8,
    operand1: u8,
    operand2: u8,
    has_operand1: bool,
    has_operand2: bool,
    stack_depth_before: usize,
    stack_depth_after: usize,
    line: i32,
) void {
    if (!enabled) return;

    // Record in trace buffer
    if (trace_index < trace_buffer.len) {
        trace_buffer[trace_index] = TraceEntry{
            .opcode = opcode,
            .operand1 = operand1,
            .operand2 = operand2,
            .has_operand1 = has_operand1,
            .has_operand2 = has_operand2,
            .stack_depth_before = stack_depth_before,
            .stack_depth_after = stack_depth_after,
            .line = line,
        };
        trace_index += 1;
    }

    // Update statistics
    stats.total_instructions += 1;
    if (stack_depth_after > stats.max_stack_depth) {
        stats.max_stack_depth = stack_depth_after;
    }

    // Record instruction pair if we have a previous instruction
    if (trace_index >= 2 and pair_map_initialized) {
        const prev = trace_buffer[trace_index - 2];
        const curr = trace_buffer[trace_index - 1];

        const pair = InstructionPair{
            .first = prev.opcode,
            .second = curr.opcode,
            .first_operand = if (prev.has_operand1) prev.operand1 else 0,
            .second_operand = if (curr.has_operand1) curr.operand1 else 0,
            .count = 1,
        };

        const pair_hash = pair.hash();
        if (pair_map.getPtr(pair_hash)) |existing| {
            existing.count += 1;
        } else {
            pair_map.put(pair_hash, pair) catch {};
        }
    }
}

/// Quick record (for hot path) - minimal overhead
pub fn recordQuick(opcode: u8, stack_depth: usize) void {
    if (!enabled) return;
    recordInstruction(opcode, 0, 0, false, false, stack_depth, stack_depth, 0);
}

/// Get opcode name string
fn getOpcodeName(opcode: u8) []const u8 {
    const instruction = std.enums.fromInt(chunk_h.OpCode, opcode) orelse return "UNKNOWN";
    return @tagName(instruction);
}

/// Print trace report to stdout
pub fn printReport() void {
    if (!pair_map_initialized) return;

    output.print("\n", .{});
    output.print("═══════════════════════════════════════════════════════════\n", .{});
    output.print("         VM Instruction Trace Report\n", .{});
    output.print("═══════════════════════════════════════════════════════════\n", .{});
    output.print("\n", .{});

    output.print("📊 Trace Statistics:\n", .{});
    output.print("───────────────────────────────────────────────────────────\n", .{});
    output.print("  Total instructions:      {d}\n", .{stats.total_instructions});
    output.print("  Unique pairs:            {d}\n", .{pair_map.count()});
    output.print("  Max stack depth:         {d}\n", .{stats.max_stack_depth});
    output.print("  Trace buffer usage:      {d} / {d}\n", .{ trace_index, trace_buffer.len });
    output.print("\n", .{});

    // Convert map to sorted list
    const allocator = std.heap.page_allocator;
    var pairs = std.ArrayList(InstructionPair).initCapacity(allocator, 0) catch unreachable;
    defer pairs.deinit(allocator);

    var it = pair_map.valueIterator();
    while (it.next()) |pair| {
        pairs.append(allocator, pair.*) catch continue;
    }

    // Sort by count (descending)
    std.mem.sort(InstructionPair, pairs.items, {}, struct {
        fn lessThan(_: void, a: InstructionPair, b: InstructionPair) bool {
            return a.count > b.count;
        }
    }.lessThan);

    // Print top instruction pairs
    output.print("🔥 Top Instruction Pairs:\n", .{});
    output.print("───────────────────────────────────────────────────────────\n", .{});

    const max_pairs = @min(30, pairs.items.len);
    for (pairs.items[0..max_pairs]) |pair| {
        const first_name = getOpcodeName(pair.first);
        const second_name = getOpcodeName(pair.second);

        if (pair.first_operand != 0 or pair.second_operand != 0) {
            output.print("  {s: <24} → {s: <24} ({d:2}, {d:2})  {d:4}×\n", .{
                first_name,
                second_name,
                pair.first_operand,
                pair.second_operand,
                pair.count,
            });
        } else {
            output.print("  {s: <24} → {s: <24}         {d:4}×\n", .{
                first_name,
                second_name,
                pair.count,
            });
        }
    }

    output.print("\n", .{});
    output.print("═══════════════════════════════════════════════════════════\n", .{});
    output.print("\n", .{});
}

/// Get statistics
pub fn getStats() TraceStats {
    return stats;
}

/// Export trace data to file for offline analysis
pub fn exportToFile(filename: []const u8) !void {
    const allocator = std.heap.page_allocator;
    const file = try std.Io.Dir.cwd().createFile(system.global_io, filename, .{});
    defer file.close(system.global_io);

    // Write header using simple string formatting
    const header = try std.fmt.allocPrint(allocator, "# MufiZ VM Instruction Trace\n# Total instructions: {d}\n# Unique pairs: {d}\n\n", .{ stats.total_instructions, pair_map.count() });
    defer allocator.free(header);
    try file.writeStreamingAll(system.global_io, header);

    // Write instruction pairs header
    try file.writeStreamingAll(system.global_io, "# Instruction Pairs (first, second, first_op, second_op, count)\n");

    var pairs = std.ArrayList(InstructionPair).initCapacity(allocator, 0) catch unreachable;
    defer pairs.deinit(allocator);

    var it = pair_map.valueIterator();
    while (it.next()) |pair| {
        try pairs.append(allocator, pair.*);
    }

    // Sort by count
    std.mem.sort(InstructionPair, pairs.items, {}, struct {
        fn lessThan(_: void, a: InstructionPair, b: InstructionPair) bool {
            return a.count > b.count;
        }
    }.lessThan);

    for (pairs.items) |pair| {
        const line = try std.fmt.allocPrint(allocator, "{d},{d},{d},{d},{d}\n", .{
            pair.first,
            pair.second,
            pair.first_operand,
            pair.second_operand,
            pair.count,
        });
        defer allocator.free(line);
        try file.writeStreamingAll(system.global_io, line);
    }
}
