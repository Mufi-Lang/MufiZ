const std = @import("std");
const print = @import("output.zig").print;

const chunk_h = @import("chunk.zig");
const object_h = @import("object.zig");
const ObjFunction = object_h.ObjFunction;
const printValue = @import("value.zig").printValue;
const value_h = @import("value.zig");

// Helper function to get line at a specific offset
fn getLine(c: *chunk_h.Chunk, pos: i32) i32 {
    const idx: usize = @intCast(if (pos >= 0) pos else unreachable);
    if (c.*.lines) |lines| {
        return lines[idx];
    }
    return 0;
}

// Helper function to get byte at a specific offset
fn getByte(chunk: *chunk_h.Chunk, pos: i32) u8 {
    const idx: usize = @intCast(if (pos >= 0) pos else unreachable);
    if (chunk.*.code) |code| {
        return code[idx];
    }
    return 0;
}

pub fn disassembleChunk(chunk: *chunk_h.Chunk, name: [*]const u8) void {
    // Create a slice from the pointer to handle string formatting properly
    const nameSlice = std.mem.span(@as([*:0]const u8, @ptrCast(name)));
    print("== {s} ==\n", .{nameSlice});

    var offset: i32 = 0;

    while (offset < chunk.*.count) {
        offset = disassembleInstruction(chunk, offset);
    }
}

pub fn disassembleInstruction(chunk: *chunk_h.Chunk, offset: i32) i32 {
    print("{d:0>4} ", .{offset});

    // Check if we're on the same line as the previous instruction
    if (offset > 0 and getLine(chunk, offset) == getLine(chunk, offset - 1)) {
        print("   | ", .{});
    } else {
        print("{d:4} ", .{getLine(chunk, offset)});
    }

    // Get the instruction
    const instruction: u8 = getByte(chunk, offset);

    // Dispatch based on opcode
    switch (instruction) {
        0 => return constantInstruction("OP_CONSTANT", chunk, offset),
        1 => return simpleInstruction("OP_NIL", offset),
        2 => return simpleInstruction("OP_TRUE", offset),
        3 => return simpleInstruction("OP_FALSE", offset),
        4 => return simpleInstruction("OP_POP", offset),
        5 => return byteInstruction("OP_GET_LOCAL", chunk, offset),
        6 => return byteInstruction("OP_SET_LOCAL", chunk, offset),
        7 => return constantInstruction("OP_GET_GLOBAL", chunk, offset),
        8 => return constantInstruction("OP_DEFINE_GLOBAL", chunk, offset),
        9 => return constantInstruction("OP_DEFINE_CONST_GLOBAL", chunk, offset),
        10 => return constantInstruction("OP_SET_GLOBAL", chunk, offset),
        11 => return byteInstruction("OP_GET_UPVALUE", chunk, offset),
        12 => return byteInstruction("OP_SET_UPVALUE", chunk, offset),
        13 => return constantInstruction("OP_GET_PROPERTY", chunk, offset),
        14 => return constantInstruction("OP_SET_PROPERTY", chunk, offset),
        15 => return constantInstruction("OP_GET_SUPER", chunk, offset),
        16 => return simpleInstruction("OP_EQUAL", offset),
        17 => return simpleInstruction("OP_GREATER", offset),
        18 => return simpleInstruction("OP_LESS", offset),
        19 => return simpleInstruction("OP_GREATER_EQUAL", offset),
        20 => return simpleInstruction("OP_ADD", offset),
        21 => return simpleInstruction("OP_SUBTRACT", offset),
        22 => return simpleInstruction("OP_MULTIPLY", offset),
        23 => return simpleInstruction("OP_DIVIDE", offset),
        24 => return simpleInstruction("OP_MODULO", offset),
        25 => return simpleInstruction("OP_EXPONENT", offset),
        26 => return simpleInstruction("OP_NOT", offset),
        27 => return simpleInstruction("OP_NEGATE", offset),
        28 => return simpleInstruction("OP_PRINT", offset),
        29 => return jumpInstruction("OP_JUMP", 1, chunk, offset),
        30 => return jumpInstruction("OP_JUMP_IF_FALSE", 1, chunk, offset),
        31 => return jumpInstruction("OP_LOOP", -1, chunk, offset),
        32 => return byteInstruction("OP_CALL", chunk, offset),
        33 => return byteInstruction("OP_TAIL_CALL", chunk, offset),
        34 => return invokeInstruction("OP_INVOKE", chunk, offset),
        35 => return invokeInstruction("OP_SUPER_INVOKE", chunk, offset),
        36 => {
            var offset_: i32 = offset + 1;
            const constant: u8 = chunk.*.code.?[@as(c_uint, @intCast(offset_))];
            offset_ += 1;
            print("{s:<16} {d:4} ", .{ "OP_CLOSURE", constant });
            value_h.printValue(chunk.*.constants.values[constant]);
            print("\n", .{});

            const function: *object_h.ObjFunction = @as(*object_h.ObjFunction, @ptrCast(@alignCast(chunk.*.constants.values[constant].as.obj)));
            {
                var j: i32 = 0;
                _ = &j;
                while (j < function.*.upvalueCount) : (j += 1) {
                    var isLocal: i32 = @as(i32, chunk.*.code.?[@as(c_uint, @intCast((offset_) + 1))]);
                    _ = &isLocal;
                    offset_ += 1;
                    var index: i32 = @as(i32, chunk.*.code.?[@as(c_uint, @intCast((offset_) + 1))]);
                    _ = &index;
                    offset_ += 1;
                    print("{d:04}      |                     {s} {d}\n", .{ offset_ - 2, if (isLocal != 0) "local" else "upvalue", index });
                }
            }

            return offset_;
        },
        37 => return byteInstruction("OP_CLOSE_UPVALUE", chunk, offset),
        38 => return simpleInstruction("OP_RETURN", offset),
        39 => return constantInstruction("OP_CLASS", chunk, offset),
        40 => return simpleInstruction("OP_INHERIT", offset),
        41 => return constantInstruction("OP_METHOD", chunk, offset),
        42 => return simpleInstruction("OP_LENGTH", offset),
        43 => return simpleInstruction("OP_GET_INDEX", offset),
        44 => return simpleInstruction("OP_SLICE", offset),
        45 => return simpleInstruction("OP_RANGE", offset),
        46 => return simpleInstruction("OP_RANGE_INCLUSIVE", offset),
        47 => return simpleInstruction("OP_PAIR", offset),
        48 => return simpleInstruction("OP_CHECK_RANGE", offset),
        49 => return simpleInstruction("OP_IS_RANGE", offset),
        50 => return simpleInstruction("OP_GET_RANGE_LENGTH", offset),
        51 => return simpleInstruction("OP_SET_INDEX", offset),
        52 => return simpleInstruction("OP_DUP", offset),
        53 => return simpleInstruction("OP_INT", offset),
        54 => return simpleInstruction("OP_HASH_TABLE", offset),
        55 => return simpleInstruction("OP_ADD_ENTRY", offset),
        56 => return simpleInstruction("OP_TO_STRING", offset),
        57 => return simpleInstruction("OP_BREAK", offset),
        58 => return simpleInstruction("OP_CONTINUE", offset),
        59 => return byteInstruction("OP_FVECTOR", chunk, offset),
        60 => return twoByteInstruction("OP_MATRIX", chunk, offset),
        61 => return simpleInstruction("OP_GET_MATRIX_FLAT", offset),
        // Import opcodes (62-65 in OpCode enum)
        62 => return constantInstruction("OP_IMPORT_MODULE", chunk, offset),
        63 => return constantInstruction("OP_IMPORT_FILE", chunk, offset),
        64 => {
            // OP_IMPORT_SPECIFIC has 2 constant indices
            const nameSlice = "OP_IMPORT_SPECIFIC";
            const moduleConstant: u8 = getByte(chunk, offset + 1);
            const funcConstant: u8 = getByte(chunk, offset + 2);
            print("{s: <16} {d:4} {d:4}\n", .{ nameSlice, moduleConstant, funcConstant });
            return offset + 3;
        },
        65 => return constantInstruction("OP_IMPORT_MODULE_AS", chunk, offset),
        66 => return constantInstruction("OP_GET_MODULE_MEMBER", chunk, offset),

        // Visibility opcodes (94-97)
        94 => return constantInstruction("OP_DEFINE_PUBLIC_GLOBAL", chunk, offset),
        95 => return constantInstruction("OP_DEFINE_PUBLIC_CONST_GLOBAL", chunk, offset),
        96 => {
            // OP_IMPORT_FILE_AS has 2 constant indices (path + alias)
            const pathConst: u8 = getByte(chunk, offset + 1);
            const aliasConst: u8 = getByte(chunk, offset + 2);
            print("{s: <16} {d:4} {d:4}\n", .{ "OP_IMPORT_FILE_AS", pathConst, aliasConst });
            return offset + 3;
        },
        97 => {
            // OP_FROM_IMPORT_FILE has 2 constant indices (path + func name)
            const pathConst: u8 = getByte(chunk, offset + 1);
            const funcConst: u8 = getByte(chunk, offset + 2);
            print("{s: <16} {d:4} {d:4}\n", .{ "OP_FROM_IMPORT_FILE", pathConst, funcConst });
            return offset + 3;
        },

        196 => return byteInstruction("OP_GET_GLOBAL_SLOT", chunk, offset),
        197 => return byteInstruction("OP_SET_GLOBAL_SLOT", chunk, offset),
        198 => return byteInstruction("OP_SET_GLOBAL_SLOT_KEEP", chunk, offset),
        212 => return byteInstruction("OP_PREPARE_MULTI_INDEX", chunk, offset),
        213 => return byteInstruction("OP_GET_MULTI_INDEX", chunk, offset),
        214 => return byteInstruction("OP_SET_MULTI_INDEX", chunk, offset),
        215 => return simpleInstruction("OP_FOREACH_ITEM", offset),
        216 => return simpleInstruction("OP_LESS_EQUAL", offset),
        217 => return simpleInstruction("OP_NOT_EQUAL", offset),
        218 => return simpleInstruction("OP_COMPARE_EQUAL", offset),
        else => {
            print("Unknown opcode {d}\n", .{instruction});
            return offset + 1;
        },
    }
}

fn constantInstruction(name: []const u8, chunk: *chunk_h.Chunk, offset: i32) i32 {
    const constant: u8 = getByte(chunk, offset + 1);
    print("{s: <16} {d:4} '", .{ name, constant });
    value_h.printValue(chunk.*.constants.values[constant]);
    print("'\n", .{});
    return offset + 2;
}

fn invokeInstruction(name: [*]const u8, chunk: *chunk_h.Chunk, offset: i32) i32 {
    const nameSlice = std.mem.span(@as([*:0]const u8, @ptrCast(name)));
    const constant: u8 = getByte(chunk, offset + 1);
    const argCount: u8 = getByte(chunk, offset + 2);
    print("{s: <16} ({d} args) {d:4} '", .{ nameSlice, argCount, constant });
    printValue(chunk.*.constants.values[constant]);
    print("'\n", .{});
    return offset + 3;
}
fn simpleInstruction(name: [*]const u8, offset: i32) i32 {
    // Convert to a proper slice for string formatting
    const nameSlice = std.mem.span(@as([*:0]const u8, @ptrCast(name)));
    print("{s}\n", .{nameSlice});
    return offset + 1;
}

fn byteInstruction(name: [*]const u8, chunk: *chunk_h.Chunk, offset: i32) i32 {
    const nameSlice = std.mem.span(@as([*:0]const u8, @ptrCast(name)));
    const slot: u8 = getByte(chunk, offset + 1);
    print("{s: <16} {d:4}", .{ nameSlice, slot });
    return offset + 2;
}

fn jumpInstruction(name: [*]const u8, sign: i32, chunk: *chunk_h.Chunk, offset: i32) i32 {
    const nameSlice = std.mem.span(@as([*:0]const u8, @ptrCast(name)));
    const byte1: u8 = getByte(chunk, offset + 1);
    const byte2: u8 = getByte(chunk, offset + 2);
    const jump: u16 = (@as(u16, byte1) << 8) | byte2;

    const jumpTarget = (offset + 3) + (sign * @as(i32, jump));
    print("{s: <16} {d:4} -> {d}\n", .{ nameSlice, offset, jumpTarget });
    return offset + 3;
}

fn twoByteInstruction(name: [*]const u8, chunk: *chunk_h.Chunk, offset: i32) i32 {
    const nameSlice = std.mem.span(@as([*:0]const u8, @ptrCast(name)));
    const byte1: u8 = getByte(chunk, offset + 1);
    const byte2: u8 = getByte(chunk, offset + 2);
    print("{s: <16} {d:4} {d:4}\n", .{ nameSlice, byte1, byte2 });
    return offset + 3;
}
