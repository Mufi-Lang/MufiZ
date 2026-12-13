const std = @import("std");
const system = @import("system.zig");
const chunk_h = @import("chunk.zig");
const value_h = @import("value.zig");
const debug_h = @import("debug.zig");

/// Instruction frequency entry
const InstructionFreq = struct {
    opcode: u8,
    count: usize,
};

/// Instruction pair frequency entry
const PairFreq = struct {
    pair: [2]u8,
    count: usize,
};

/// Statistics for bytecode analysis
pub const BytecodeStats = struct {
    total_instructions: usize = 0,
    total_bytes: usize = 0,

    // Instruction frequency counters
    instruction_counts: [256]usize = @splat(0),
    instruction_bytes: [256]usize = @splat(0),

    instruction_pairs: std.AutoHashMap([2]u8, usize) = undefined,

    allocator: std.mem.Allocator,

    pub fn init(allocator: std.mem.Allocator) !BytecodeStats {
        const stats = BytecodeStats{
            .allocator = allocator,
            .instruction_pairs = std.AutoHashMap([2]u8, usize).init(allocator),
        };
        return stats;
    }

    pub fn deinit(self: *BytecodeStats) void {
        self.instruction_pairs.deinit();
    }
};

/// Get the length of an instruction at a given offset
pub fn getInstructionLength(chunk: *chunk_h.Chunk, offset: usize) usize {
    if (offset >= @as(usize, @intCast(chunk.count))) return 0;

    const instruction = chunk.code.?[offset];

    return switch (instruction) {
        // Simple instructions (1 byte)
        1,
        2,
        3,
        4, // OP_NIL, OP_TRUE, OP_FALSE, OP_POP
        16,
        17,
        18,
        19, // Comparisons
        20,
        21,
        22,
        23,
        24,
        25, // Arithmetic
        26,
        27,
        28, // OP_NOT, OP_NEGATE, OP_PRINT
        37, // OP_CLOSE_UPVALUE
        38, // OP_RETURN
        42,
        43,
        44,
        45,
        46,
        47,
        48,
        49, // Array/Range operations
        50,
        51,
        52,
        53,
        54,
        55, // More operations
        56,
        57,
        58,
        61, // OP_TO_STRING, OP_BREAK, OP_CONTINUE, OP_GET_MATRIX_FLAT
        => 1,

        // Byte instructions (2 bytes: opcode + operand)
        5,
        6, // OP_GET_LOCAL, OP_SET_LOCAL
        11,
        12, // OP_GET_UPVALUE, OP_SET_UPVALUE
        32, // OP_CALL
        33, // OP_TAIL_CALL
        59, // OP_FVECTOR
        => 2,

        // Constant instructions (2 bytes: opcode + constant index)
        0, // OP_CONSTANT
        7,
        8,
        9,
        10, // Global operations
        13,
        14,
        15, // Property operations
        39, // OP_CLASS
        40, // OP_INHERIT
        41, // OP_METHOD
        62,
        63,
        65,
        66, // Class/Import operations
        94,
        95, // OP_DEFINE_PUBLIC_GLOBAL, OP_DEFINE_PUBLIC_CONST_GLOBAL
        => 2,

        // Jump instructions (3 bytes: opcode + 2-byte offset)
        29,
        30,
        31, // OP_JUMP, OP_JUMP_IF_FALSE, OP_LOOP
        => 3,

        // File import visibility opcodes (3 bytes: opcode + 2 constant indices)
        96, // OP_IMPORT_FILE_AS
        97, // OP_FROM_IMPORT_FILE
        => 3,

        // Invoke instructions (2 bytes for name + arg count handled separately)
        34,
        35, // OP_INVOKE, OP_SUPER_INVOKE
        => 3,

        // Two-byte operand instructions
        60, // OP_MATRIX (opcode + rows + cols)
        => 3,

        // OP_IMPORT_SPECIFIC (special case: 3 bytes)
        64 => 3,

        // OP_CLOSURE (variable length)
        36 => blk: {
            if (offset + 1 >= @as(usize, @intCast(chunk.count))) break :blk 2;
            const constant_idx = chunk.code.?[offset + 1];
            if (constant_idx >= @as(u8, @intCast(chunk.constants.count))) break :blk 2;

            const function_value = chunk.constants.values[constant_idx];
            if (!function_value.is_obj()) break :blk 2;

            // Each upvalue takes 2 bytes (isLocal + index)
            // We need to know upvalue count, but that requires object access
            // For now, estimate based on next instruction
            var len: usize = 2; // opcode + constant
            var pos = offset + 2;

            // Scan ahead for upvalue pairs (heuristic)
            while (pos + 1 < @as(usize, @intCast(chunk.count)) and len < 50) : (pos += 2) {
                // Upvalue bytes are typically small values
                const b1 = chunk.code.?[pos];
                const b2 = chunk.code.?[pos + 1];
                if (b1 > 1 or b2 > 255) break; // Not an upvalue pair
                len += 2;
            }

            break :blk len;
        },

        else => 1, // Unknown, assume 1 byte
    };
}

/// Analyze a chunk of bytecode
pub fn analyzeChunk(chunk: *chunk_h.Chunk, stats: *BytecodeStats) !void {
    var offset: usize = 0;
    var prev_instruction: ?u8 = null;

    while (offset < @as(usize, @intCast(chunk.count))) {
        const instruction = chunk.code.?[offset];
        const length = getInstructionLength(chunk, offset);

        // Update basic stats
        stats.total_instructions += 1;
        stats.total_bytes += length;
        stats.instruction_counts[instruction] += 1;
        stats.instruction_bytes[instruction] += length;

        // Track consecutive instructions
        if (prev_instruction) |prev| {
            const pair = [2]u8{ prev, instruction };
            const count = stats.instruction_pairs.get(pair) orelse 0;
            try stats.instruction_pairs.put(pair, count + 1);
        }

        prev_instruction = instruction;
        offset += length;
    }
}

fn getOpcodeName(opcode: u8) []const u8 {
    const instruction = std.enums.fromInt(chunk_h.OpCode, opcode) orelse return "UNKNOWN";
    return @tagName(instruction);
}

/// Print detailed bytecode analysis report
pub fn printReport(stats: *BytecodeStats, writer: anytype) !void {
    writer.print("\n", .{});
    writer.print("═══════════════════════════════════════════════════════════\n", .{});
    writer.print("         MufiZ Bytecode Analysis Report\n", .{});
    writer.print("═══════════════════════════════════════════════════════════\n", .{});
    writer.print("\n", .{});

    // Basic statistics
    writer.print("📊 Basic Statistics:\n", .{});
    writer.print("───────────────────────────────────────────────────────────\n", .{});
    writer.print("  Total instructions:  {d}\n", .{stats.total_instructions});
    writer.print("  Total bytes:         {d}\n", .{stats.total_bytes});
    writer.print("  Average inst size:   {d:.2} bytes\n", .{@as(f64, @floatFromInt(stats.total_bytes)) / @as(f64, @floatFromInt(stats.total_instructions))});
    writer.print("\n", .{});

    // Top 15 most frequent instructions
    writer.print("🔥 Most Frequent Instructions:\n", .{});
    writer.print("───────────────────────────────────────────────────────────\n", .{});

    // Collect instructions that were used
    var instruction_list = try stats.allocator.alloc(InstructionFreq, 256);
    defer stats.allocator.free(instruction_list);
    var instruction_count: usize = 0;

    for (0..256) |i| {
        if (stats.instruction_counts[i] > 0) {
            instruction_list[instruction_count] = .{ .opcode = @intCast(i), .count = stats.instruction_counts[i] };
            instruction_count += 1;
        }
    }

    const sorted_instructions = instruction_list[0..instruction_count];
    std.sort.heap(InstructionFreq, sorted_instructions, {}, struct {
        fn lessThan(_: void, a: InstructionFreq, b: InstructionFreq) bool {
            return a.count > b.count;
        }
    }.lessThan);

    const top_n = @min(15, sorted_instructions.len);
    for (sorted_instructions[0..top_n]) |item| {
        const percentage = @as(f64, @floatFromInt(item.count)) / @as(f64, @floatFromInt(stats.total_instructions)) * 100.0;
        const bytes = stats.instruction_bytes[item.opcode];
        writer.print("  {s: <25} {d: >6} ({d:5.1}%)  - {d} bytes\n", .{
            getOpcodeName(item.opcode),
            item.count,
            percentage,
            bytes,
        });
    }
    writer.print("\n", .{});

    writer.print("🔗 Top Instruction Pairs:\n", .{});
    writer.print("───────────────────────────────────────────────────────────\n", .{});

    // Collect all pairs
    const max_pairs = stats.instruction_pairs.count();
    if (max_pairs == 0) {
        writer.print("  (No instruction pairs recorded)\n", .{});
    } else {
        var pair_list = try stats.allocator.alloc(PairFreq, max_pairs);
        defer stats.allocator.free(pair_list);
        var pair_count: usize = 0;

        var pair_iter = stats.instruction_pairs.iterator();
        while (pair_iter.next()) |entry| {
            pair_list[pair_count] = .{ .pair = entry.key_ptr.*, .count = entry.value_ptr.* };
            pair_count += 1;
        }

        const sorted_pairs = pair_list[0..pair_count];
        std.sort.heap(PairFreq, sorted_pairs, {}, struct {
            fn lessThan(_: void, a: PairFreq, b: PairFreq) bool {
                return a.count > b.count;
            }
        }.lessThan);

        const top_pairs = @min(10, sorted_pairs.len);
        for (sorted_pairs[0..top_pairs]) |item| {
            writer.print("  {s: <20} → {s: <20}  {d: >6}×\n", .{
                getOpcodeName(item.pair[0]),
                getOpcodeName(item.pair[1]),
                item.count,
            });
        }
    }

    writer.print("\n", .{});
    writer.print("═══════════════════════════════════════════════════════════\n", .{});
}

/// Convenience function to analyze and print report
pub fn analyzeAndReport(chunk: *chunk_h.Chunk, allocator: std.mem.Allocator) !void {
    var stats = try BytecodeStats.init(allocator);
    defer stats.deinit();

    try analyzeChunk(chunk, &stats);

    try printReport(&stats, @import("output.zig"));
}
