const std = @import("std");
const mem_utils = @import("mem_utils.zig");
const value_h = @import("value.zig");
const vm_h = @import("vm.zig");

pub const OpCode = enum(u8) {
    OP_CONSTANT = 0,
    OP_NIL = 1,
    OP_TRUE = 2,
    OP_FALSE = 3,
    OP_POP = 4,
    OP_GET_LOCAL = 5,
    OP_SET_LOCAL = 6,
    OP_GET_GLOBAL = 7,
    OP_DEFINE_GLOBAL = 8,
    OP_DEFINE_CONST_GLOBAL = 9,
    OP_SET_GLOBAL = 10,
    OP_GET_UPVALUE = 11,
    OP_SET_UPVALUE = 12,
    OP_GET_PROPERTY = 13,
    OP_SET_PROPERTY = 14,
    OP_GET_SUPER = 15,
    OP_EQUAL = 16,
    OP_GREATER = 17,
    OP_LESS = 18,
    OP_GREATER_EQUAL = 19,
    OP_ADD = 20,
    OP_SUBTRACT = 21,
    OP_MULTIPLY = 22,
    OP_DIVIDE = 23,
    OP_MODULO = 24,
    OP_EXPONENT = 25,
    OP_NOT = 26,
    OP_NEGATE = 27,
    OP_PRINT = 28,
    OP_JUMP = 29,
    OP_JUMP_IF_FALSE = 30,
    OP_LOOP = 31,
    OP_CALL = 32,
    OP_TAIL_CALL = 33,
    OP_INVOKE = 34,
    OP_SUPER_INVOKE = 35,
    OP_CLOSURE = 36,
    OP_CLOSE_UPVALUE = 37,
    OP_RETURN = 38,
    OP_CLASS = 39,
    OP_INHERIT = 40,
    OP_METHOD = 41,
    OP_LENGTH = 42,
    OP_GET_INDEX = 43,
    OP_SLICE = 44,
    OP_RANGE = 45,
    OP_RANGE_INCLUSIVE = 46,
    OP_PAIR = 47,
    OP_CHECK_RANGE = 48,
    OP_IS_RANGE = 49,
    OP_GET_RANGE_LENGTH = 50,
    OP_SET_INDEX = 51,
    OP_DUP = 52,
    OP_INT = 53,
    OP_HASH_TABLE = 54,
    OP_ADD_ENTRY = 55,
    OP_TO_STRING = 56,
    OP_BREAK = 57,
    OP_CONTINUE = 58,
    OP_FVECTOR = 59,
    OP_MATRIX = 60,
    OP_GET_MATRIX_FLAT = 61,
    // Import opcodes
    OP_IMPORT_MODULE = 62,
    OP_IMPORT_FILE = 63,
    OP_IMPORT_SPECIFIC = 64,
    OP_IMPORT_MODULE_AS = 65,
    OP_GET_MODULE_MEMBER = 66,

    // Slot-based globals (Phase 1 Optimization)
    OP_GET_GLOBAL_SLOT = 196,
    OP_SET_GLOBAL_SLOT = 197, // Pops
    OP_SET_GLOBAL_SLOT_KEEP = 198, // Keeps on stack (for assignment expressions)

    // Bitwise operations (Phase 2)
    OP_BAND = 201,      // bitwise AND
    OP_BOR = 202,       // bitwise OR
    OP_BXOR = 203,      // bitwise XOR
    OP_BNOT = 204,      // bitwise NOT
    OP_SHL = 205,       // shift left
    OP_SHR = 206,       // shift right

    // ============================================================
    // VISIBILITY OPCODES (94-95)
    // ============================================================
    // Public global definitions for pub/private scoping with imports
    // Same as OP_DEFINE_GLOBAL/OP_DEFINE_CONST_GLOBAL but also marks
    // the global as public (exported) in vm.publicGlobals
    OP_DEFINE_PUBLIC_GLOBAL = 94,
    OP_DEFINE_PUBLIC_CONST_GLOBAL = 95,

    // FILE IMPORT VISIBILITY OPCODES (96-97)
    // ============================================================
    // File import with alias: import "file.mufi" as helpers;
    // Creates a module object with only pub members from the file
    // Format: [opcode] [path_const:u8] [alias_const:u8]
    OP_IMPORT_FILE_AS = 96,
    // From-file import: from "file.mufi" import func1;
    // Validates that the imported name is pub in the file
    // Format: [opcode] [path_const:u8] [func_const:u8]
    OP_FROM_IMPORT_FILE = 97,

    // Element-wise operators for matrices
    OP_ELEMENT_WISE_MULTIPLY = 207,  // .*
    OP_ELEMENT_WISE_DIVIDE = 208,    // ./
    OP_ELEMENT_WISE_POWER = 209,     // .^

    // Matrix slicing for 2D range indexing
    OP_MATRIX_SLICE = 210,           // m[r1:r2, c1:c2]

    // Symbolic expressions
    OP_SYMBOL = 211,                 // Create a symbolic variable

    OP_PREPARE_MULTI_INDEX = 212,
    OP_GET_MULTI_INDEX = 213,
    OP_SET_MULTI_INDEX = 214,
    OP_FOREACH_ITEM = 215,
    OP_LESS_EQUAL = 216,
    OP_NOT_EQUAL = 217,
    OP_COMPARE_EQUAL = 218,

    // Reserved for future register architecture
    // ... (218-255 reserved)
};

/// Inline cache for property and method lookups
pub const InlineCache = struct {
    klass: ?*const anyopaque = null, // Cached ObjClass
    offset: usize = 0,               // Cached field index or method slot
};

/// Chunk structure containing bytecode and metadata
pub const NameHint = struct {
    offset: usize,
    span: @import("execution.zig").ByteSpan,
    line: u32,
    column: u32,
    distance: usize,
    candidate: ?[]const u8,
};

pub const Chunk = struct {
    count: i32,
    capacity: i32,
    code: ?[*]u8,
    lines: ?[*]i32,
    constants: value_h.ValueArray,
    name_hints: std.ArrayList(NameHint) = .empty,
    
    // Phase 2: Inline caches (one per instruction offset)
    // Using a map for sparse storage
    inline_caches: ?std.AutoHashMap(usize, InlineCache) = null,
};

/// Get the length of an instruction at a given offset
/// This is essential for traversing variable-length bytecode
pub fn getInstructionLength(chunk: *Chunk, offset: usize) usize {
    const analyzer = @import("bytecode_analyzer.zig");
    return analyzer.getInstructionLength(chunk, offset);
}

pub fn initChunk(chunk: *Chunk) void {
    chunk.*.count = 0;
    chunk.*.capacity = 0;
    chunk.*.code = null;
    chunk.*.lines = null;
    chunk.*.inline_caches = null;
    chunk.*.name_hints = .empty;
    value_h.initValueArray(&chunk.*.constants);
}

pub fn freeChunk(chunk: *Chunk) void {
    const allocator = mem_utils.getAllocator();
    if (chunk.*.code) |code| {
        const code_slice = code[0..@intCast(chunk.*.capacity)];
        mem_utils.free(allocator, code_slice);
    }
    if (chunk.*.lines) |lines| {
        const lines_slice = lines[0..@intCast(chunk.*.capacity)];
        mem_utils.free(allocator, lines_slice);
    }
    if (chunk.*.inline_caches) |*caches| {
        caches.deinit();
    }
    for (chunk.name_hints.items) |hint| {
        if (hint.candidate) |candidate| allocator.free(candidate);
    }
    chunk.name_hints.deinit(allocator);
    value_h.freeValueArray(&chunk.*.constants);
    initChunk(chunk);
}

pub fn addNameHint(chunk: *Chunk, hint: NameHint) !void {
    const allocator = mem_utils.getAllocator();
    var owned = hint;
    if (hint.candidate) |candidate| owned.candidate = try allocator.dupe(u8, candidate);
    errdefer if (owned.candidate) |candidate| allocator.free(candidate);
    try chunk.name_hints.append(allocator, owned);
}

pub fn writeChunk(chunk: *Chunk, byte: u8, line: i32) void {
    if (chunk.*.capacity < (chunk.*.count + 1)) {
        const oldCapacity: i32 = chunk.*.capacity;
        chunk.*.capacity = if (oldCapacity < 8) 8 else oldCapacity * 2;
        const allocator = mem_utils.getAllocator();

        // Reallocate code array
        if (chunk.*.code) |old_code| {
            const old_code_slice = old_code[0..@intCast(oldCapacity)];
            const new_code_slice = mem_utils.realloc(allocator, old_code_slice, @intCast(chunk.*.capacity)) catch {
                // Handle allocation failure - could implement fallback or error handling
                return;
            };
            chunk.*.code = new_code_slice.ptr;
        } else {
            const new_code_slice = mem_utils.alloc(allocator, u8, @intCast(chunk.*.capacity)) catch {
                return;
            };
            chunk.*.code = new_code_slice.ptr;
        }

        // Reallocate lines array
        if (chunk.*.lines) |old_lines| {
            const old_lines_slice = old_lines[0..@intCast(oldCapacity)];
            const new_lines_slice = mem_utils.realloc(allocator, old_lines_slice, @intCast(chunk.*.capacity)) catch {
                return;
            };
            chunk.*.lines = new_lines_slice.ptr;
        } else {
            const new_lines_slice = mem_utils.alloc(allocator, i32, @intCast(chunk.*.capacity)) catch {
                return;
            };
            chunk.*.lines = new_lines_slice.ptr;
        }
    }
    if (chunk.*.code) |code| {
        code[@intCast(chunk.*.count)] = byte;
    }
    if (chunk.*.lines) |lines| {
        lines[@intCast(chunk.*.count)] = line;
    }
    chunk.*.count += 1;
}

pub fn addConstant(chunk: *Chunk, value: value_h.Value) i32 {
    vm_h.push(value);
    value_h.writeValueArray(&chunk.*.constants, value);
    _ = vm_h.pop();
    return chunk.*.constants.count - 1;
}
