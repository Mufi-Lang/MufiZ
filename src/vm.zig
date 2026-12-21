const execution = @import("execution.zig");
/// MufiZ Virtual Machine Module
/// This module implements the bytecode interpreter for the MufiZ language.
/// It executes compiled bytecode using a stack-based virtual machine architecture.
/// Features include:
/// - Stack-based execution model
/// - Garbage collection with generational GC
/// - Native function integration
/// - REPL mode with echo control
/// - Complex number support
const std = @import("std");
const global_capacity = 1024;
const system = @import("system.zig");
const print = @import("output.zig").print;
const sqrt = std.math.sqrt;
const atan2 = std.math.atan2;
const cos = std.math.cos;
const sin = std.math.sin;
const tan = std.math.tan;

const debug_opts = @import("debug");

const chunk_h = @import("chunk.zig");
const Chunk = chunk_h.Chunk;
const OpCode = chunk_h.OpCode;
const compiler_h = @import("compiler.zig");
const debug_h = @import("debug.zig");
const errors = @import("errors.zig");
const mem_utils = @import("mem_utils.zig");
const memcpy = mem_utils.memcpyFast;
const strlen = mem_utils.strlen;
const memory_h = @import("memory.zig");
const freeObjects = memory_h.freeObjects;
const object_h = @import("object.zig");
const ObjClosure = object_h.ObjClosure;
const ObjString = object_h.ObjString;
const ObjUpvalue = object_h.ObjUpvalue;
const ObjFunction = object_h.ObjFunction;
const ObjNative = object_h.ObjNative;
const isObjType = object_h.isObjType;
const newUpvalue = object_h.newUpvalue;
const newBoundMethod = object_h.newBoundMethod;
const String = @import("objects/string.zig").String;
const conv = @import("conv.zig");
const ObjInstance = object_h.ObjInstance;
const Instance = object_h.Instance;
const takeString = object_h.takeString;
const ObjLinkedList = object_h.LinkedList;
const equalLinkedList = object_h.equalLinkedList;
const Obj = object_h.Obj;
const NativeFn = object_h.NativeFn;
const ObjBoundMethod = object_h.ObjBoundMethod;
const ObjClass = object_h.ObjClass;
const copyString = object_h.copyString;
const fvec = @import("objects/fvec.zig");
const FloatVector = fvec.FloatVector;
const Matrix = object_h.Matrix;
const obj_range = @import("objects/range.zig");
const ObjRange = obj_range.ObjRange;
const utils = @import("stdlib/utils.zig");
const table_h = @import("table.zig");
const tableGet = table_h.tableGet;
const tableSet = table_h.tableSet;
const tableSetProtected = table_h.tableSetProtected;
const tableDelete = table_h.tableDelete;
const Table = table_h.Table;
const initTable = table_h.initTable;
const freeTable = table_h.freeTable;
const value_h = @import("value.zig");
const printValue = value_h.printValue;
const valuesEqual = value_h.valuesEqual;
const Value = value_h.Value;
const Complex = value_h.Complex;

var echo_enabled: bool = false; // Disable echo in REPL by default
var suppress_output: bool = false; // Don't suppress output - we want to see results
var repl_mode: bool = false; // Auto-detect REPL mode
pub const FRAMES_MAX = @as(i32, 64);
pub const STACK_MAX = FRAMES_MAX * UINT8_COUNT;
pub const UINT8_COUNT = UINT8_MAX + 1;
pub const UINT8_MAX: i32 = @intCast(std.math.maxInt(u8));

pub const CallFrame = struct {
    closure: *ObjClosure,
    ip: [*]u8,
    slots: [*]Value,
};

pub const VM = struct {
    frames: []CallFrame,
    frameCapacity: i32 = 64,
    frameCount: i32 = 0,
    currentFrame: ?*CallFrame = null,
    chunk: ?*Chunk = null,
    ip: [*]u8,
    stack: [16384]Value,
    stackTop: usize = 0,
    globals: Table,
    globalConstants: Table,
    publicGlobals: Table,

    // Slot-based globals (Phase 1 Optimization)
    globalValues: []Value,
    initializedGlobals: std.StaticBitSet(global_capacity) = .empty,
    globalNames: Table, // Mapping from name string to index (Value.num_int)
    globalCount: u32 = 0,

    strings: Table,
    initString: ?*ObjString = null,
    openUpvalues: ?*ObjUpvalue = null,
    bytesAllocated: u128 = 0,
    nextGC: u128 = 1024 * 1024,
    objects: ?*Obj = null,
    grayCount: i32 = 0,
    grayCapacity: i32 = 0,
    grayStack: ?[*][*]Obj = null,
    source_code: []const u8 = "",
    source_file: []const u8 = "script",
};

pub fn initVM() void {
    // Clear the entire VM structure to avoid undefined behavior
    @memset(@as([*]u8, @ptrCast(&vm))[0..@sizeOf(VM)], 0);

    // Initialize dynamic frame stack
    const allocator = mem_utils.getAllocator();
    vm.frames = allocator.alloc(CallFrame, 64) catch {
        @panic("Failed to allocate initial frame stack");
    };
    vm.frameCapacity = 64;

    resetStack();
    vm.objects = null;
    vm.bytesAllocated = 0;
    vm.nextGC = 1024 * 1024;

    vm.grayCount = 0;
    vm.grayCapacity = 0;
    vm.grayStack = null;

    initTable(&vm.globals);
    initTable(&vm.globalConstants);
    initTable(&vm.publicGlobals);
    initTable(&vm.globalNames);
    initTable(&vm.strings);

    // Allocate global value slots
    vm.globalValues = allocator.alloc(Value, global_capacity) catch @panic("Failed to allocate global slots");
    @memset(vm.globalValues, Value.init_nil());
    vm.globalCount = 0;
    vm.initializedGlobals = .empty;

    vm.initString = copyString(@ptrCast("init"), 4);
    if (vm.initString == null) {
        @panic("Failed to create initString during VM initialization");
    }

    // Define SIMD-optimized native functions
    defineSIMDNatives();
}

pub const InterpretResult = enum(u8) {
    INTERPRET_OK = 0,
    INTERPRET_COMPILE_ERROR = 1,
    INTERPRET_RUNTIME_ERROR = 2,
    INTERPRET_FINISHED,
};

inline fn pow(a: f64, b: f64) f64 {
    return std.math.pow(f64, a, b);
}

pub var vm: VM = undefined;

inline fn next_frame_count() i32 {
    const ref = &vm.frameCount;
    const tmp = ref.*;
    ref.* += 1;
    return tmp;
}

/// Create a snapshot of currently defined global variable names
pub fn snapshotGlobals(allocator: std.mem.Allocator) !std.StringHashMap(void) {
    var snapshot = std.StringHashMap(void).init(allocator);
    if (vm.globals.entries) |entries| {
        var i: usize = 0;
        while (i < vm.globals.capacity) : (i += 1) {
            if (entries[i].key) |key| {
                if (!entries[i].deleted) {
                    const name = key.chars[0..key.length];
                    try snapshot.put(name, {});
                }
            }
        }
    }
    return snapshot;
}

/// Get all globals defined since the given snapshot
pub fn getGlobalsSince(allocator: std.mem.Allocator, snapshot: std.StringHashMap(void)) !std.StringHashMap(Value) {
    var new_globals = std.StringHashMap(Value).init(allocator);
    if (vm.globals.entries) |entries| {
        var i: usize = 0;
        while (i < vm.globals.capacity) : (i += 1) {
            if (entries[i].key) |key| {
                if (!entries[i].deleted) {
                    const name = key.chars[0..key.length];
                    if (!snapshot.contains(name)) {
                        try new_globals.put(name, entries[i].value);
                    }
                }
            }
        }
    }
    return new_globals;
}

/// Collect a runtime failure before its frames are reset.
pub fn captureRuntimeDiagnostic(failure: execution.InterpretError, code: []const u8, message: []const u8) bool {
    return captureRuntimeDiagnosticWithSuggestions(failure, code, message, &.{});
}

fn captureRuntimeDiagnosticWithSuggestions(
    failure: execution.InterpretError,
    code: []const u8,
    message: []const u8,
    suggestions: []const execution.Suggestion,
) bool {
    return captureRuntimeDiagnosticAt(failure, code, message, suggestions, null);
}

fn captureRuntimeDiagnosticAt(
    failure: execution.InterpretError,
    code: []const u8,
    message: []const u8,
    suggestions: []const execution.Suggestion,
    hint: ?chunk_h.NameHint,
) bool {
    const context = execution.active orelse return false;
    var storage: [32]execution.StackFrame = undefined;
    const depth: usize = @intCast(vm.frameCount);
    const frames = storage[0..@min(depth, storage.len)];
    for (frames, 0..) |*record, index| {
        const frame = &vm.frames[depth - 1 - index];
        const function = frame.closure.function;
        record.* = .{
            .function = if (function.name) |name| zstr(name) else null,
            .path = if (function.source_file) |file| zstr(file) else null,
        };
        const ip = @intFromPtr(frame.ip);
        const start = @intFromPtr(function.chunk.code);
        if (ip > start and ip - start <= @as(usize, @intCast(function.chunk.count))) {
            if (function.chunk.lines) |lines| record.line = @intCast(lines[ip - start - 1]);
        }
    }
    const primary = if (frames.len > 0) frames[0] else execution.StackFrame{};
    context.report(failure, .{
        .code = code,
        .phase = .runtime,
        .message = message,
        .path = primary.path orelse vm.source_file,
        .line = if (hint) |location| location.line else primary.line,
        .column = if (hint) |location| location.column else null,
        .byte_span = if (hint) |location| location.span else null,
        .stack = frames,
        .suggestions = suggestions,
        .stack_truncated = depth > frames.len,
    });
    return true;
}


fn missingModuleMember(module: *object_h.ObjModule, member: []const u8) void {
    const format = "Module '{s}' has no member '{s}'.";
    const args = .{ zstr(module.name), member };
    if (execution.active != null) {
        var best = errors.NameMatch.init(member);
        var names = module.members.keyIterator();
        while (names.next()) |candidate| best.consider(candidate.*);
        if (best.closest) |candidate| {
            var buffer: [1024]u8 = undefined;
            const message = std.fmt.bufPrint(&buffer, format, args) catch "Module member not found.";
            const suggestion: execution.Suggestion = .{ .message = "Did you mean this module member?", .fix = candidate };
            _ = captureRuntimeDiagnosticWithSuggestions(error.ModuleMemberNotFound, "MODULE_MEMBER_NOT_FOUND", message, &.{suggestion});
            resetStack();
            return;
        }
    }
    typedRuntimeError(error.ModuleMemberNotFound, "MODULE_MEMBER_NOT_FOUND", format, args);
}

fn typedRuntimeError(failure: execution.InterpretError, code: []const u8, comptime format: []const u8, args: anytype) void {
    if (execution.active != null) {
        var buffer: [1024]u8 = undefined;
        const message = std.fmt.bufPrint(&buffer, format, args) catch "Runtime error.";
        _ = captureRuntimeDiagnostic(failure, code, message);
        resetStack();
    } else {
        runtimeError(format, args);
    }
}

fn reportModuleLoadFailure(err: anyerror, comptime format: []const u8, args: anytype) void {
    if (execution.active) |context| {
        if (context.failure != null) {
            resetStack();
            return;
        }
        const failure: execution.InterpretError, const code: []const u8 = switch (err) {
            error.ModuleNotFound, error.FileNotFound => .{ error.ModuleNotFound, "MODULE_NOT_FOUND" },
            error.ModuleMemberNotFound => .{ error.ModuleMemberNotFound, "MODULE_MEMBER_NOT_FOUND" },
            error.StreamTooLong => .{ error.SourceTooLarge, "SOURCE_TOO_LARGE" },
            error.OutOfMemory => .{ error.OutOfMemory, "OUT_OF_MEMORY" },
            error.CompileError => .{ error.CompileError, "MODULE_COMPILE_FAILED" },
            error.InterpretError => .{ error.RuntimeError, "MODULE_EXECUTION_FAILED" },
            else => .{ error.ModuleReadFailed, "MODULE_READ_FAILED" },
        };
        typedRuntimeError(failure, code, format ++ " ({s})", args ++ .{@errorName(err)});
    } else {
        runtimeError(format, args);
    }
}

fn indexBoundsError(length: usize) void {
    const message = "Index out of bounds.";
    if (execution.active == null) {
        runtimeError(message, .{});
        return;
    }

    var buffer: [96]u8 = undefined;
    const help = if (length == 0)
        "Check that the collection is non-empty before indexing it."
    else
        std.fmt.bufPrint(&buffer, "Use a zero-based index from 0 to {d}.", .{length - 1}) catch unreachable;
    _ = captureRuntimeDiagnosticWithSuggestions(error.IndexOutOfBounds, "INDEX_OUT_OF_BOUNDS", message, &.{.{ .message = help }});
    resetStack();
}

pub fn runtimeError(comptime format: []const u8, args: anytype) void {
    if (execution.active) |context| {
        if (context.failure == null) {
            var buffer: [1024]u8 = undefined;
            const message = std.fmt.bufPrint(&buffer, format, args) catch "Runtime error.";
            _ = captureRuntimeDiagnostic(error.RuntimeError, "RUNTIME_ERROR", message);
        }
        resetStack();
        return;
    }

    std.debug.print(format, args);
    std.debug.print("\n", .{});

    var i: i32 = @intCast(vm.frameCount - 1);
    while (i >= 0) : (i -= 1) {
        const frame = &vm.frames[@intCast(i)];
        const function = frame.*.closure.*.function;
        const instruction: usize = @intFromPtr(frame.ip) - @intFromPtr(function.*.chunk.code) - 1;

        std.debug.print("[line {d}] in ", .{function.*.chunk.lines.?[instruction]});
        if (function.*.name) |fn_name| {
            std.debug.print("{s}()\n", .{zstr(fn_name)});
        } else {
            std.debug.print("script\n", .{});
        }
    }

    resetStack();
}

pub fn runtimeErrorEnhanced(var_name: []const u8, line: u32, source: []const u8, file: []const u8) void {
    if (execution.active != null) {
        typedRuntimeError(error.UndefinedVariable, "UNDEFINED_VARIABLE", "Undefined variable '{s}'.", .{var_name});
        return;
    }

    const base_allocator = mem_utils.getAllocator();

    // Use arena allocator for all error-related allocations
    var arena = std.heap.ArenaAllocator.init(base_allocator);
    defer arena.deinit();
    const allocator = arena.allocator();

    // Collect available global variables
    var available_vars: std.ArrayList([]const u8) = .empty;
    defer available_vars.deinit(allocator);

    if (vm.globals.entries) |entries| {
        var idx: usize = 0;
        while (idx < vm.globals.capacity) : (idx += 1) {
            if (entries[idx].key) |key| {
                const name = key.chars[0..key.length];
                available_vars.append(allocator, name) catch {};
            }
        }
    }

    // Create enhanced error
    const error_info = errors.EnhancedTemplates.undefinedVariable(
        var_name,
        line,
        1,
        @intCast(var_name.len),
        available_vars.items,
        source,
        file,
        allocator,
    ) catch {
        // Fallback to simple error
        std.debug.print("Undefined variable '{s}'.\n[line {d}] in script\n", .{ var_name, line });
        return;
    };
    // No need to call deinit - arena will free everything

    var printer = errors.EnhancedErrorPrinter.init(allocator);
    printer.printError(error_info);

    resetStack();
}

pub fn defineNative(name: []const u8, function: NativeFn) void {
    const nameString = object_h.copyNativeFunctionName(name.ptr, name.len);
    push(Value{
        .type = .VAL_OBJ,
        .as = .{ .obj = @ptrCast(@alignCast(nameString)) },
    });
    const native = object_h.newNative(function);
    const nativeValue = Value{
        .type = .VAL_OBJ,
        .as = .{ .obj = @ptrCast(@alignCast(native)) },
    };
    push(nativeValue);

    // Store in hash table for OP_GET_GLOBAL
    _ = tableSetProtected(&vm.globals, nameString, nativeValue, true);

    // ALSO store in globalValues array for OP_GET_GLOBAL_SLOT
    const slot = getGlobalSlot(nameString);
    writeGlobalSlot(slot, nativeValue);

    _ = pop();
    _ = pop();
}

pub fn freeVM() void {
    freeTable(&vm.globals);
    freeTable(&vm.globalConstants);
    freeTable(&vm.publicGlobals);
    freeTable(&vm.globalNames);
    freeTable(&vm.strings);
    vm.initString = null;
    freeObjects();
    const allocator = mem_utils.getAllocator();
    allocator.free(vm.frames);
    allocator.free(vm.globalValues);
}

/// Get a pointer to the VM for external modules
pub fn getVM() *VM {
    return &vm;
}

pub fn ZSTR(s: ?*ObjString) []const u8 {
    if (s) |str| {
        return str.chars[0..str.length];
    }
    return "";
}

pub fn zstr(s: ?*ObjString) []const u8 {
    return ZSTR(s);
}

pub fn setSourceFile(file_path: []const u8) void {
    vm.source_file = file_path;
}

pub fn interpret(source: [*]const u8) InterpretResult {
    // Store source code for error reporting
    var i: usize = 0;
    while (source[i] != 0) : (i += 1) {}
    vm.source_code = source[0..i];

    const function: ?*ObjFunction = compiler_h.compile(source, vm.source_file);
    if (function == null) {
        return .INTERPRET_COMPILE_ERROR;
    }

    // Only echo source in non-REPL mode when explicitly enabled
    if (echo_enabled and !repl_mode) {
        if (debug_opts.trace_exec) {
            print("Executing: {s}\n", .{source[0..i]});
        }
    }

    push(Value{
        .type = .VAL_OBJ,
        .as = .{ .obj = @ptrCast(@alignCast(function)) },
    });
    const closure: *ObjClosure = object_h.newClosure(@ptrCast(function));
    _ = pop();
    push(Value{
        .type = .VAL_OBJ,
        .as = .{ .obj = @ptrCast(@alignCast(closure)) },
    });
    if (!call(closure, 0)) {
        return .INTERPRET_RUNTIME_ERROR;
    }
    return run();
}
pub inline fn push(value: Value) void {
    vm.stack[vm.stackTop] = value;
    vm.stackTop += 1;
}

pub inline fn pop() Value {
    vm.stackTop -= 1;
    return vm.stack[vm.stackTop];
}

fn get_slot(frame: *CallFrame) u8 {
    const result = frame.*.ip[0];
    frame.*.ip += 1;
    return result;
}

inline fn next_ip(frame: *CallFrame) void {
    frame.*.ip += 1;
}

pub fn resetStack() void {
    // A closure published before an error can still refer to a local on this stack.
    closeUpvalues(@ptrCast(&vm.stack[0]));
    vm.stackTop = 0;
    vm.frameCount = 0;
    vm.currentFrame = null;
}

fn growFrameStack() error{ StackOverflow, OutOfMemory }!void {
    const newCapacity = vm.frameCapacity * 2;
    if (newCapacity > 1024) { // Reasonable upper limit
        return error.StackOverflow;
    }

    const allocator = mem_utils.getAllocator();
    const newFrames = try allocator.realloc(vm.frames, @intCast(newCapacity));

    vm.frames = newFrames;
    vm.frameCapacity = newCapacity;

    // Update current frame pointer if it exists
    if (vm.frameCount > 0) {
        vm.currentFrame = &vm.frames[@intCast(vm.frameCount - 1)];
    }

}

pub fn call(closure: *ObjClosure, argCount: i32) bool {
    if (argCount != closure.*.function.*.arity) {
        typedRuntimeError(error.WrongArgumentCount, "WRONG_ARGUMENT_COUNT", "Expected {d} arguments but got {d}.", .{ closure.*.function.*.arity, argCount });
        return false;
    }
    if (vm.frameCount >= vm.frameCapacity) {
        growFrameStack() catch |err| {
            switch (err) {
                error.StackOverflow => typedRuntimeError(error.StackOverflow, "STACK_OVERFLOW", "Stack overflow.", .{}),
                error.OutOfMemory => if (execution.active != null)
                    typedRuntimeError(error.OutOfMemory, "OUT_OF_MEMORY", "Could not grow the call stack.", .{})
                else
                    runtimeError("Stack overflow.", .{}),
            }
            return false;
        };
    }
    const frame: *CallFrame = &vm.frames[@intCast(next_frame_count())];

    frame.*.closure = closure;
    frame.*.ip = closure.*.function.*.chunk.code.?;

    // The slots pointer should point to the first argument, which is 'self' for methods
    frame.*.slots = @ptrCast(&vm.stack[vm.stackTop - @as(usize, @intCast(argCount + 1))]);

    return true;
}

pub fn callValue(callee: Value, argCount: i32) bool {
    if (callee.type == .VAL_OBJ) {
        switch (callee.as.obj.?.type) {
            .OBJ_BOUND_METHOD => {
                const bound: *ObjBoundMethod = @as(*ObjBoundMethod, @ptrCast(@alignCast(callee.as.obj)));
                // Replace the receiver with the bound instance
                vm.stack[vm.stackTop - @as(usize, @intCast(argCount + 1))] = bound.*.receiver;
                return switch (bound.method) {
                    .closure => |closure| call(closure, argCount),
                    .native => |native| callNative(native, argCount, true),
                };
            },
            .OBJ_CLASS => {
                const klass: *ObjClass = @as(*ObjClass, @ptrCast(@alignCast(callee.as.obj)));
                vm.stack[vm.stackTop - @as(usize, @intCast(argCount + 1))] = Value.init_obj(@ptrCast(@alignCast(object_h.newInstance(klass))));
                var initializer: Value = undefined;
                if (tableGet(&klass.*.methods, vm.initString.?, &initializer)) {
                    return call(@as(*ObjClosure, @ptrCast(@alignCast(initializer.as.obj))), argCount);
                } else if (argCount != 0) {
                    typedRuntimeError(error.WrongArgumentCount, "WRONG_ARGUMENT_COUNT", "Expected 0 arguments but got {d}.", .{argCount});
                    return false;
                }
                return true;
            },
            .OBJ_CLOSURE => return call(@as(*ObjClosure, @ptrCast(@alignCast(callee.as.obj))), argCount),
            .OBJ_FUNCTION => {
                const function: *ObjFunction = @as(*ObjFunction, @ptrCast(@alignCast(callee.as.obj)));
                const closure: *ObjClosure = object_h.newClosure(function);
                return call(closure, argCount);
            },
            .OBJ_NATIVE => {
                const native: NativeFn = (@as(*ObjNative, @ptrCast(@alignCast(callee.as.obj)))).*.function;
                return callNative(native, argCount, false);
            },
            else => {}, // Non-callable object type
        }
    }
    typedRuntimeError(error.NotCallable, "NOT_CALLABLE", "Can only call functions and classes.", .{});
    return false;
}

fn captureUpvalue(local: [*]Value) *ObjUpvalue {
    var prevUpvalue: ?*ObjUpvalue = null;
    var upvalue: ?*ObjUpvalue = vm.openUpvalues;

    while (upvalue != null and @intFromPtr(upvalue.?.*.location) > @intFromPtr(local)) {
        prevUpvalue = upvalue;
        upvalue = upvalue.?.*.next;
    }

    if (upvalue != null and upvalue.?.*.location == local) {
        return upvalue.?;
    }

    const createdUpvalue: *ObjUpvalue = newUpvalue(local);
    createdUpvalue.*.next = upvalue;

    if (prevUpvalue == null) {
        vm.openUpvalues = createdUpvalue;
    } else {
        prevUpvalue.?.*.next = createdUpvalue;
    }

    return createdUpvalue;
}

fn closeUpvalues(last: [*]Value) void {
    while (vm.openUpvalues != null and @intFromPtr(vm.openUpvalues.?.*.location) >= @intFromPtr(last)) {
        const upvalue: *ObjUpvalue = vm.openUpvalues.?;
        upvalue.*.closed = upvalue.*.location[0];
        upvalue.*.location = @ptrCast(&upvalue.*.closed);
        vm.openUpvalues = upvalue.*.next;
    }
}

fn defineMethod(name: *ObjString) void {
    const method: Value = peek(0);
    const klass: *ObjClass = @as(*ObjClass, @ptrCast(@alignCast(peek(1).as.obj)));
    _ = tableSet(&klass.*.methods, name, method);
    _ = pop();
}

fn bindMethod(klass: *ObjClass, name: *ObjString) bool {
    var method: Value = undefined;
    if (!tableGet(&klass.*.methods, name, &method)) {
        typedRuntimeError(error.UndefinedProperty, "UNDEFINED_PROPERTY", "Undefined property '{s}'.", .{zstr(name)});
        return false;
    }

    const bound: *ObjBoundMethod = newBoundMethod(peek(0), @as(*ObjClosure, @ptrCast(@alignCast(method.as.obj))));
    _ = pop();
    push(Value.init_obj(@ptrCast(@alignCast(bound))));
    return true;
}

fn callNative(native: NativeFn, argCount: i32, include_receiver: bool) bool {
    const pop_count: usize = @intCast(argCount + 1);
    const offset: usize = @intFromBool(!include_receiver);
    const args = vm.stack[vm.stackTop - pop_count ..].ptr + offset;
    const result = native.?(argCount + @as(i32, @intFromBool(include_receiver)), args);
    if (execution.active) |context| {
        if (context.failure != null) {
            resetStack();
            return false;
        }
    }
    if (vm.stackTop < pop_count) {
        typedRuntimeError(error.VmInvariant, "VM_INVARIANT", "Stack underflow in native function call. StackTop: {d}, PopCount: {d}", .{ vm.stackTop, pop_count });
        return false;
    }
    vm.stackTop -= pop_count;
    push(result);
    return true;
}

const collections = @import("stdlib/collections.zig");

fn invoke(name: *ObjString, argCount: i32) bool {
    const receiver: Value = peek(@intCast(argCount));
    if (collections.supportsMethods(receiver)) {
        if (collections.method(receiver, zstr(name))) |native| return callNative(native, argCount, true);
        typedRuntimeError(error.UndefinedMethod, "UNDEFINED_METHOD", "Undefined collection method '{s}'.", .{zstr(name)});
        return false;
    }


    // Handle module method invocation: module.func(args)
    if (isObjType(receiver, .OBJ_MODULE)) {
        const module = @as(*object_h.ObjModule, @ptrCast(@alignCast(receiver.as.obj)));
        const member_name = name.chars[0..@intCast(name.length)];

        if (module.getMember(member_name)) |member_value| {
            // Replace the module on the stack with the callable value
            vm.stack[vm.stackTop - @as(usize, @intCast(argCount + 1))] = member_value;
            return callValue(member_value, argCount);
        }

        missingModuleMember(module, member_name);
        return false;
    }

    if (!isObjType(receiver, .OBJ_INSTANCE)) {
        typedRuntimeError(error.TypeMismatch, "TYPE_MISMATCH", "Only instances have methods.", .{});
        return false;
    }

    const instance: *ObjInstance = @as(*ObjInstance, @ptrCast(@alignCast(receiver.as.obj)));

    var value: Value = undefined;
    if (tableGet(&instance.*.fields, name, &value)) {
        vm.stack[vm.stackTop - @as(usize, @intCast(argCount + 1))] = value;
        return callValue(value, argCount);
    }

    return invokeFromClass(instance.*.klass, name, argCount);
}

fn invokeFromClass(klass: ?*ObjClass, name: *ObjString, argCount: i32) bool {
    var method: Value = undefined;
    if (!tableGet(&klass.?.methods, name, &method)) {
        typedRuntimeError(error.UndefinedMethod, "UNDEFINED_METHOD", "Undefined method '{s}'.", .{zstr(name)});
        return false;
    }
    return call(@as(*ObjClosure, @ptrCast(@alignCast(method.as.obj))), argCount);
}

fn isFalsey(value: Value) bool {
    return value.type == .VAL_NIL or (value.type == .VAL_BOOL and !value.as.boolean);
}

inline fn getConstant(frame: *CallFrame, index: u8) ?Value {
    if (index >= frame.*.closure.*.function.*.chunk.constants.count) {
        return null;
    }
    return frame.*.closure.*.function.*.chunk.constants.values[index];
}

fn readOffset(frame: *CallFrame) u16 {
    const byte1: u8 = frame.*.ip[0];
    frame.*.ip += 1;
    const byte2: u8 = frame.*.ip[0];
    frame.*.ip += 1;
    return (@as(u16, byte1) << 8) | byte2;
}

// Set REPL mode for better user experience
pub fn setReplMode(enabled: bool) void {
    repl_mode = enabled;
    // In REPL mode, suppress echo and provide cleaner output
    if (enabled) {
        echo_enabled = false;
        suppress_output = false;
    }
}

// Enable or disable debug echo
pub fn setEcho(enabled: bool) void {
    echo_enabled = enabled;
}

// SIMD-optimized native function definitions (replacing regular versions)
pub fn defineSIMDNatives() void {
    // String functions use SIMD by default
    defineNative("find", simdFindNative);
    defineNative("equals", simdEqualsNative);
    defineNative("compare", simdCompareNative);

    // Vector math functions use SIMD by default
    defineNative("sin", vecSinNative);
    defineNative("cos", vecCosNative);
    defineNative("sqrt", vecSqrtNative);
    defineNative("abs", vecAbsNative);

    // Keep explicit SIMD names for advanced users
    defineNative("simd_find", simdFindNative);
    defineNative("simd_equals", simdEqualsNative);
    defineNative("simd_compare", simdCompareNative);
    defineNative("vec_sin", vecSinNative);
    defineNative("vec_cos", vecCosNative);
    defineNative("vec_sqrt", vecSqrtNative);
    defineNative("vec_abs", vecAbsNative);
}

// Native function wrappers for SIMD operations
pub fn simdMemcpyNative(argCount: i32, args: [*]Value) Value {
    _ = args;
    if (argCount != 2) {
        typedRuntimeError(error.WrongArgumentCount, "WRONG_ARGUMENT_COUNT", "simd_memcpy() takes exactly 2 arguments.", .{});
        return Value.init_nil();
    }

    // NOTE: Stub implementation - always returns true
    // Full implementation requires:
    // 1. Validating both arguments are appropriate types (arrays/vectors)
    // 2. Checking length compatibility
    // 3. Performing SIMD-accelerated memory copy
    // 4. Handling alignment and edge cases
    return Value.init_bool(true);
}

pub fn simdFindNative(argCount: i32, args: [*]Value) Value {
    if (argCount != 2) {
        typedRuntimeError(error.WrongArgumentCount, "WRONG_ARGUMENT_COUNT", "find() takes exactly 2 arguments.", .{});
        return Value.init_nil();
    }

    if (!args[0].is_string() or !args[1].is_string()) {
        typedRuntimeError(error.TypeMismatch, "TYPE_MISMATCH", "find() requires string arguments.", .{});
        return Value.init_nil();
    }

    const haystack_str = args[0].as_string();
    const needle_str = args[1].as_string();

    const haystack = haystack_str.chars[0..haystack_str.length];
    const needle = needle_str.chars[0..needle_str.length];

    if (ObjString.findSIMD(haystack, needle)) |pos| {
        return Value.init_int(@intCast(pos));
    } else {
        return Value.init_int(-1);
    }
}

pub fn simdEqualsNative(argCount: i32, args: [*]Value) Value {
    if (argCount != 2) {
        typedRuntimeError(error.WrongArgumentCount, "WRONG_ARGUMENT_COUNT", "equals() takes exactly 2 arguments.", .{});
        return Value.init_nil();
    }

    if (!args[0].is_string() or !args[1].is_string()) {
        typedRuntimeError(error.TypeMismatch, "TYPE_MISMATCH", "equals() requires string arguments.", .{});
        return Value.init_nil();
    }

    const str1 = args[0].as_string();
    const str2 = args[1].as_string();

    const s1 = str1.chars[0..str1.length];
    const s2 = str2.chars[0..str2.length];

    return Value.init_bool(ObjString.equalsSIMD(s1, s2));
}

pub fn simdCompareNative(argCount: i32, args: [*]Value) Value {
    if (argCount != 2) {
        typedRuntimeError(error.WrongArgumentCount, "WRONG_ARGUMENT_COUNT", "compare() takes exactly 2 arguments.", .{});
        return Value.init_nil();
    }

    if (!args[0].is_string() or !args[1].is_string()) {
        typedRuntimeError(error.TypeMismatch, "TYPE_MISMATCH", "compare() requires string arguments.", .{});
        return Value.init_nil();
    }

    const str1 = args[0].as_string();
    const str2 = args[1].as_string();

    const s1 = str1.chars[0..str1.length];
    const s2 = str2.chars[0..str2.length];

    const result = ObjString.compareSIMD(s1, s2);
    return Value.init_int(result);
}

pub fn vecSinNative(argCount: i32, args: [*]Value) Value {
    if (argCount != 1) {
        typedRuntimeError(error.WrongArgumentCount, "WRONG_ARGUMENT_COUNT", "sin() takes exactly 1 argument.", .{});
        return Value.init_nil();
    }

    if (!args[0].is_fvec()) {
        typedRuntimeError(error.TypeMismatch, "TYPE_MISMATCH", "sin() requires a FloatVector argument.", .{});
        return Value.init_nil();
    }

    const input_vec = args[0].as_fvec();
    const result = input_vec.sin_vec();
    return Value.init_obj(@ptrCast(result));
}

pub fn vecCosNative(argCount: i32, args: [*]Value) Value {
    if (argCount != 1) {
        typedRuntimeError(error.WrongArgumentCount, "WRONG_ARGUMENT_COUNT", "cos() takes exactly 1 argument.", .{});
        return Value.init_nil();
    }

    if (!args[0].is_fvec()) {
        typedRuntimeError(error.TypeMismatch, "TYPE_MISMATCH", "cos() requires a FloatVector argument.", .{});
        return Value.init_nil();
    }

    const input_vec = args[0].as_fvec();
    const result = input_vec.cos_vec();
    return Value.init_obj(@ptrCast(result));
}

pub fn vecSqrtNative(argCount: i32, args: [*]Value) Value {
    if (argCount != 1) {
        typedRuntimeError(error.WrongArgumentCount, "WRONG_ARGUMENT_COUNT", "sqrt() takes exactly 1 argument.", .{});
        return Value.init_nil();
    }

    if (!args[0].is_fvec()) {
        typedRuntimeError(error.TypeMismatch, "TYPE_MISMATCH", "sqrt() requires a FloatVector argument.", .{});
        return Value.init_nil();
    }

    const input_vec = args[0].as_fvec();
    const result = input_vec.sqrt_vec();
    return Value.init_obj(@ptrCast(result));
}

pub fn vecAbsNative(argCount: i32, args: [*]Value) Value {
    if (argCount != 1) {
        typedRuntimeError(error.WrongArgumentCount, "WRONG_ARGUMENT_COUNT", "abs() takes exactly 1 argument.", .{});
        return Value.init_nil();
    }

    if (!args[0].is_fvec()) {
        typedRuntimeError(error.TypeMismatch, "TYPE_MISMATCH", "abs() requires a FloatVector argument.", .{});
        return Value.init_nil();
    }

    const input_vec = args[0].as_fvec();
    const result = input_vec.abs_vec();
    return Value.init_obj(@ptrCast(result));
}

const OpHandler = *const fn () InterpretResult;

fn opConstant() InterpretResult {
    const frame = vm.currentFrame.?;
    const constant_index = frame.ip[0];
    frame.ip += 1;
    const constant = getConstant(frame, constant_index) orelse {
        typedRuntimeError(error.InvalidBytecode, "INVALID_BYTECODE", "Invalid constant index.", .{});
        return .INTERPRET_RUNTIME_ERROR;
    };
    push(constant);
    return .INTERPRET_OK;
}

fn opNil() InterpretResult {
    push(Value.init_nil());
    return .INTERPRET_OK;
}

fn opTrue() InterpretResult {
    push(Value.init_bool(true));
    return .INTERPRET_OK;
}

fn opFalse() InterpretResult {
    push(Value.init_bool(false));
    return .INTERPRET_OK;
}

fn opPop() InterpretResult {
    _ = pop();
    return .INTERPRET_OK;
}

fn opGetLocal() InterpretResult {
    const frame = vm.currentFrame.?;
    const slot = frame.ip[0];
    frame.ip += 1;

    push(frame.slots[slot]);
    return .INTERPRET_OK;
}

fn opSetLocal() InterpretResult {
    const frame = vm.currentFrame.?;
    const slot = frame.ip[0];
    frame.ip += 1;

    frame.slots[slot] = peek(0);

    return .INTERPRET_OK;
}

fn opGetGlobal() InterpretResult {
    const frame = vm.currentFrame.?;
    const constant_index = frame.ip[0];
    frame.ip += 1;
    const constant = getConstant(frame, constant_index) orelse {
        typedRuntimeError(error.InvalidBytecode, "INVALID_BYTECODE", "Invalid constant index.", .{});
        return .INTERPRET_RUNTIME_ERROR;
    };
    const name = constant.as_string();
    var value: Value = undefined;
    if (!tableGet(&vm.globals, name, &value)) {
        // Get current source and file info
        const instruction: usize = @intFromPtr(frame.ip) - @intFromPtr(frame.closure.function.chunk.code) - 1;
        const line = frame.closure.function.chunk.lines.?[instruction];
        const var_name = name.chars[0..name.length];

        // Use enhanced error reporting with stored source
        runtimeErrorEnhanced(var_name, @intCast(line), vm.source_code, vm.source_file);
        return .INTERPRET_RUNTIME_ERROR;
    }
    push(value);
    return .INTERPRET_OK;
}

fn opDefineGlobal() InterpretResult {
    const frame = vm.currentFrame.?;
    const constant_index = frame.ip[0];
    frame.ip += 1;
    const constant = getConstant(frame, constant_index) orelse {
        typedRuntimeError(error.InvalidBytecode, "INVALID_BYTECODE", "Invalid constant index.", .{});
        return .INTERPRET_RUNTIME_ERROR;
    };
    const name = constant.as_string();
    const value = peek(0);
    _ = tableSet(&vm.globals, name, value);

    // Sync to slot
    const slot = getGlobalSlot(name);
    writeGlobalSlot(slot, value);

    _ = pop();
    return .INTERPRET_OK;
}

fn opDefineConstGlobal() InterpretResult {
    const frame = vm.currentFrame.?;
    const constant_index = frame.ip[0];
    frame.ip += 1;
    const constant = getConstant(frame, constant_index) orelse {
        typedRuntimeError(error.InvalidBytecode, "INVALID_BYTECODE", "Invalid constant index.", .{});
        return .INTERPRET_RUNTIME_ERROR;
    };
    const name = constant.as_string();
    const value = peek(0);
    _ = tableSet(&vm.globals, name, value);
    _ = tableSet(&vm.globalConstants, name, Value.init_bool(true));

    // Sync to slot
    const slot = getGlobalSlot(name);
    writeGlobalSlot(slot, value);

    _ = pop();
    return .INTERPRET_OK;
}

fn opDefinePublicGlobal() InterpretResult {
    const frame = vm.currentFrame.?;
    const constant_index = frame.ip[0];
    frame.ip += 1;
    const constant = getConstant(frame, constant_index) orelse {
        typedRuntimeError(error.InvalidBytecode, "INVALID_BYTECODE", "Invalid constant index.", .{});
        return .INTERPRET_RUNTIME_ERROR;
    };
    const name = constant.as_string();
    const value = peek(0);
    _ = tableSet(&vm.globals, name, value);
    _ = tableSet(&vm.publicGlobals, name, Value.init_bool(true));

    // Sync to slot
    const slot = getGlobalSlot(name);
    writeGlobalSlot(slot, value);

    _ = pop();
    return .INTERPRET_OK;
}

fn opDefinePublicConstGlobal() InterpretResult {
    const frame = vm.currentFrame.?;
    const constant_index = frame.ip[0];
    frame.ip += 1;
    const constant = getConstant(frame, constant_index) orelse {
        typedRuntimeError(error.InvalidBytecode, "INVALID_BYTECODE", "Invalid constant index.", .{});
        return .INTERPRET_RUNTIME_ERROR;
    };
    const name = constant.as_string();
    const value = peek(0);
    _ = tableSet(&vm.globals, name, value);
    _ = tableSet(&vm.globalConstants, name, Value.init_bool(true));
    _ = tableSet(&vm.publicGlobals, name, Value.init_bool(true));

    // Sync to slot
    const slot = getGlobalSlot(name);
    writeGlobalSlot(slot, value);

    _ = pop();
    return .INTERPRET_OK;
}

/// Check if a global variable is marked as public
pub fn isPublicGlobal(name: *ObjString) bool {
    var value: Value = undefined;
    return tableGet(&vm.publicGlobals, name, &value);
}

/// Get or allocate a slot for a global variable by name
pub fn getGlobalSlot(name: *ObjString) u32 {
    var slot_val: Value = undefined;
    if (tableGet(&vm.globalNames, name, &slot_val)) {
        return @intCast(slot_val.as.num_int);
    }

    const slot = vm.globalCount;
    vm.globalCount += 1;
    _ = tableSet(&vm.globalNames, name, Value.init_int(@intCast(slot)));
    return slot;
}

fn writeGlobalSlot(slot: u32, value: Value) void {
    vm.globalValues[slot] = value;
    vm.initializedGlobals.set(slot);
}

/// Reset global slot mappings
pub fn resetGlobals() void {
    freeTable(&vm.globalNames);
    initTable(&vm.globalNames);
    vm.globalCount = 0;
    vm.initializedGlobals = .empty;
    @memset(vm.globalValues, Value.init_nil());
}

fn opSetGlobal() InterpretResult {
    const frame = vm.currentFrame.?;
    const constant_index = frame.ip[0];
    frame.ip += 1;
    const constant = getConstant(frame, constant_index) orelse {
        typedRuntimeError(error.InvalidBytecode, "INVALID_BYTECODE", "Invalid constant index.", .{});
        return .INTERPRET_RUNTIME_ERROR;
    };
    const name = constant.as_string();

    // Check if this is a constant (read-only) variable
    var unused_value: Value = undefined;
    if (tableGet(&vm.globalConstants, name, &unused_value)) {
        typedRuntimeError(error.ImmutableBinding, "IMMUTABLE_BINDING", "Cannot assign to constant variable '{s}'.", .{name.chars});
        return .INTERPRET_RUNTIME_ERROR;
    }

    const value = peek(0);
    if (tableSet(&vm.globals, name, value)) {
        _ = tableDelete(&vm.globals, name);
        typedRuntimeError(error.UndefinedVariable, "UNDEFINED_VARIABLE", "Undefined variable '{s}'.", .{name.chars});
        return .INTERPRET_RUNTIME_ERROR;
    }

    // Sync to slot
    const slot = getGlobalSlot(name);
    writeGlobalSlot(slot, value);

    return .INTERPRET_OK;
}

fn opGetUpvalue() InterpretResult {
    const frame = vm.currentFrame.?;
    const slot = frame.ip[0];
    frame.ip += 1;
    push(frame.closure.upvalues.?[slot].?.location[0]);
    return .INTERPRET_OK;
}

fn opSetUpvalue() InterpretResult {
    const frame = vm.currentFrame.?;
    const slot = frame.ip[0];
    frame.ip += 1;
    frame.closure.upvalues.?[slot].?.location[0] = peek(0);
    return .INTERPRET_OK;
}

fn opGetModuleMember() InterpretResult {
    const frame = vm.currentFrame.?;
    const name_constant = frame.ip[0];
    frame.ip += 1;

    // Validate constant index
    if (name_constant >= frame.closure.function.chunk.constants.count) {
        typedRuntimeError(error.InvalidBytecode, "INVALID_BYTECODE", "Invalid constant index for member name", .{});
        return .INTERPRET_RUNTIME_ERROR;
    }

    const name_value = frame.closure.function.chunk.constants.values[@intCast(name_constant)];

    // Validate that the value is an object string
    if (name_value.type != .VAL_OBJ or !isObjType(name_value, .OBJ_STRING)) {
        typedRuntimeError(error.InvalidBytecode, "INVALID_BYTECODE", "Member name must be a string", .{});
        return .INTERPRET_RUNTIME_ERROR;
    }

    // Peek at the module on the stack
    const module_value = peek(0);
    if (!isObjType(module_value, .OBJ_MODULE)) {
        typedRuntimeError(error.TypeMismatch, "TYPE_MISMATCH", "Can only access members of modules", .{});
        return .INTERPRET_RUNTIME_ERROR;
    }

    const module = @as(*object_h.ObjModule, @ptrCast(@alignCast(module_value.as.obj)));
    const member_name_str = @as(*ObjString, @ptrCast(@alignCast(name_value.as.obj)));
    const member_name = member_name_str.chars[0..@intCast(member_name_str.length)];

    // Look up the member in the module
    if (module.getMember(member_name)) |member_value| {
        _ = pop(); // Pop the module
        push(member_value); // Push the member value
        return .INTERPRET_OK;
    }

    missingModuleMember(module, member_name);
    return .INTERPRET_RUNTIME_ERROR;
}

fn opGetProperty() InterpretResult {
    const frame = vm.currentFrame.?;
    const offset = @intFromPtr(frame.ip) - @intFromPtr(frame.closure.function.chunk.code) - 1;
    const constant_index = frame.ip[0];
    frame.ip += 1;
    const constant = getConstant(frame, constant_index) orelse {
        typedRuntimeError(error.InvalidBytecode, "INVALID_BYTECODE", "Invalid constant index.", .{});
        return .INTERPRET_RUNTIME_ERROR;
    };
    const name = constant.as_string();
    const receiver = peek(0);
    if (collections.supportsMethods(receiver)) {
        if (collections.method(receiver, zstr(name))) |native| {
            const bound = object_h.newBoundNative(receiver, native);
            _ = pop();
            push(Value.init_obj(@ptrCast(bound)));
            return .INTERPRET_OK;
        }
        typedRuntimeError(error.UndefinedMethod, "UNDEFINED_METHOD", "Undefined collection method '{s}'.", .{zstr(name)});
        return .INTERPRET_RUNTIME_ERROR;
    }


    // Handle module member access
    if (isObjType(receiver, .OBJ_MODULE)) {
        const module = @as(*object_h.ObjModule, @ptrCast(@alignCast(receiver.as.obj)));
        const member_name = name.chars[0..@intCast(name.length)];

        // Look up the member in the module
        if (module.getMember(member_name)) |member_value| {
            _ = pop(); // Pop the module
            push(member_value); // Push the member value
            return .INTERPRET_OK;
        }

        missingModuleMember(module, member_name);
        return .INTERPRET_RUNTIME_ERROR;
    }

    if (isObjType(receiver, .OBJ_INSTANCE)) {
        const instance: *ObjInstance = @ptrCast(@alignCast(receiver.as.obj));

        // Phase 2: Inline Cache lookup
        const chunk = &frame.closure.function.chunk;
        if (chunk.inline_caches) |caches| {
            if (caches.get(offset)) |cache_entry| {
                if (cache_entry.klass == @as(?*const anyopaque, @ptrCast(instance.klass))) {
                    // CACHE HIT: Fast table index access
                    const table = &instance.fields;
                    if (table.entries) |entries| {
                        if (cache_entry.offset < table.capacity) {
                            const entry = &entries[cache_entry.offset];
                            if (entry.key == name) {
                                _ = pop(); // Instance
                                push(entry.value);
                                return .INTERPRET_OK;
                            }
                        }
                    }
                }
            }
        }

        var value: Value = undefined;
        // Perform standard lookup
        if (table_h.tableGet(&instance.fields, name, &value)) {
            // Update Inline Cache on hit
            if (chunk.inline_caches == null) {
                const allocator = mem_utils.getAllocator();
                chunk.inline_caches = std.AutoHashMap(usize, chunk_h.InlineCache).init(allocator);
            }

            // Find the index in the table entries for caching
            if (instance.fields.entries) |entries| {
                var idx: usize = 0;
                while (idx < instance.fields.capacity) : (idx += 1) {
                    if (entries[idx].key == name) {
                        chunk.inline_caches.?.put(offset, .{
                            .klass = @as(?*const anyopaque, @ptrCast(instance.klass)),
                            .offset = idx,
                        }) catch {};
                        break;
                    }
                }
            }

            _ = pop(); // Instance
            push(value);
            return .INTERPRET_OK;
        }

        if (!bindMethod(instance.klass, name)) {
            return .INTERPRET_RUNTIME_ERROR;
        }
        return .INTERPRET_OK;
    }

    typedRuntimeError(error.TypeMismatch, "TYPE_MISMATCH", "Only instances have properties.", .{});
    return .INTERPRET_RUNTIME_ERROR;
}

fn opSetProperty() InterpretResult {
    const frame = vm.currentFrame.?;
    const constant_index = frame.ip[0];
    frame.ip += 1;
    const constant = getConstant(frame, constant_index) orelse {
        typedRuntimeError(error.InvalidBytecode, "INVALID_BYTECODE", "Invalid constant index.", .{});
        return .INTERPRET_RUNTIME_ERROR;
    };
    const name = constant.as_string();
    const receiver = peek(1);

    if (isObjType(receiver, .OBJ_MODULE)) {
        const module = @as(*object_h.ObjModule, @ptrCast(@alignCast(receiver.as.obj)));
        const member_name = name.chars[0..@intCast(name.length)];

        module.setMember(member_name, peek(0)) catch {
            typedRuntimeError(error.OutOfMemory, "OUT_OF_MEMORY", "Failed to set module member '{s}'", .{member_name});
            return .INTERPRET_RUNTIME_ERROR;
        };
        const value = pop();
        _ = pop(); // Module
        push(value);
        return .INTERPRET_OK;
    }

    if (isObjType(receiver, .OBJ_INSTANCE)) {
        const instance: *ObjInstance = @ptrCast(@alignCast(receiver.as.obj));
        _ = tableSet(&instance.fields, name, peek(0));
        const value = pop();
        _ = pop(); // Instance
        push(value);
        return .INTERPRET_OK;
    }

    typedRuntimeError(error.TypeMismatch, "TYPE_MISMATCH", "Only instances have fields.", .{});
    return .INTERPRET_RUNTIME_ERROR;
}

fn opGetSuper() InterpretResult {
    const frame = vm.currentFrame.?;
    const constant_index = frame.ip[0];
    frame.ip += 1;
    const constant = getConstant(frame, constant_index) orelse {
        typedRuntimeError(error.InvalidBytecode, "INVALID_BYTECODE", "Invalid constant index.", .{});
        return .INTERPRET_RUNTIME_ERROR;
    };
    const name = constant.as_string();
    const superclass: *ObjClass = @ptrCast(@alignCast(pop().as.obj));

    if (!bindMethod(superclass, name)) {
        return .INTERPRET_RUNTIME_ERROR;
    }
    return .INTERPRET_OK;
}

fn compareValues(comptime operation: object_h.Tensor.Comparison) InterpretResult {
    const b = peek(0);
    const a = peek(1);
    if (a.is_obj_type(.OBJ_TENSOR) or b.is_obj_type(.OBJ_TENSOR)) {
        const left = a.numericArrayOperand();
        const right = b.numericArrayOperand();
        if (left == null or right == null) {
            typedRuntimeError(error.TypeMismatch, "TYPE_MISMATCH", "Array comparison requires numeric arrays or real scalars.", .{});
            return .INTERPRET_RUNTIME_ERROR;
        }
        const mask = object_h.Tensor.compareChecked(operation, left.?, right.?) catch |err| {
            switch (err) {
                error.DimensionMismatch => typedRuntimeError(error.DimensionMismatch, "DIMENSION_MISMATCH", "Array shapes cannot be broadcast together.", .{}),
                error.NumberOutOfRange => typedRuntimeError(error.NumberOutOfRange, "NUMBER_OUT_OF_RANGE", "Array comparison result exceeds the addressable range.", .{}),
                error.OutOfMemory => typedRuntimeError(error.OutOfMemory, "OUT_OF_MEMORY", "Could not allocate the comparison mask.", .{}),
                else => unreachable,
            }
            return .INTERPRET_RUNTIME_ERROR;
        };
        _ = pop();
        _ = pop();
        push(Value.init_obj(@ptrCast(mask)));
        return .INTERPRET_OK;
    }
    _ = pop();
    _ = pop();
    if (operation == .equal or operation == .not_equal) {
        const equal = valuesEqual(a, b);
        push(Value.init_bool(if (operation == .equal) equal else !equal));
        return .INTERPRET_OK;
    }
    if (!a.is_prim_num() or !b.is_prim_num()) {
        typedRuntimeError(error.TypeMismatch, "TYPE_MISMATCH", "Operands must be numbers.", .{});
        return .INTERPRET_RUNTIME_ERROR;
    }
    const left = a.as_num_double();
    const right = b.as_num_double();
    push(Value.init_bool(switch (operation) {
        .less => left < right,
        .less_equal => left <= right,
        .greater => left > right,
        .greater_equal => left >= right,
        else => unreachable,
    }));
    return .INTERPRET_OK;
}

fn opEqual() InterpretResult {
    const right = pop();
    const left = pop();
    push(Value.init_bool(valuesEqual(left, right)));
    return .INTERPRET_OK;
}

fn opCompareEqual() InterpretResult {
    return compareValues(.equal);
}

fn opNotEqual() InterpretResult {
    return compareValues(.not_equal);
}

fn opGreater() InterpretResult {
    return compareValues(.greater);
}

fn opLess() InterpretResult {
    return compareValues(.less);
}

fn opGreaterEqual() InterpretResult {
    return compareValues(.greater_equal);
}

fn opLessEqual() InterpretResult {
    return compareValues(.less_equal);
}

fn stringify(value: Value) ?*ObjString {
    if (value.is_string()) return value.as_string();
    if (value.is_int()) {
        var buffer: [32]u8 = undefined;
        const slice = std.fmt.bufPrint(&buffer, "{d}", .{value.as_int()}) catch return null;
        return object_h.copyString(slice.ptr, slice.len);
    }
    if (value.is_double()) {
        var buffer: [32]u8 = undefined;
        const slice = std.fmt.bufPrint(&buffer, "{d}", .{value.as_num_double()}) catch return null;
        return object_h.copyString(slice.ptr, slice.len);
    }
    if (value.is_bool()) {
        const str = if (value.as_bool()) "true" else "false";
        return object_h.copyString(str.ptr, str.len);
    }
    if (value.is_nil()) {
        return object_h.copyString("nil", 3);
    }

    const str = value_h.valueToString(value);
    return object_h.copyString(str.ptr, str.len);
}

const ArithmeticOp = enum { Add, Sub, Mul, Div, Pow };

fn performAddString(a: Value, b: Value) !Value {
    const a_str_ptr = stringify(a);
    if (a_str_ptr == null) return error.TypeMismatch;
    push(Value.init_obj(@ptrCast(a_str_ptr.?)));

    const b_str_ptr = stringify(b);
    if (b_str_ptr == null) {
        _ = pop();
        return error.TypeMismatch;
    }
    push(Value.init_obj(@ptrCast(b_str_ptr.?)));

    const b_str = peek(0).as_string();
    const a_str = peek(1).as_string();

    const length = a_str.length + b_str.length;
    const allocator = mem_utils.getAllocator();
    const chars_slice = mem_utils.alloc(allocator, u8, length + 1) catch {
        _ = pop();
        _ = pop();
        return error.OutOfMemory;
    };
    const chars_ptr: [*]u8 = chars_slice.ptr;
    @memcpy(chars_ptr[0..a_str.length], a_str.chars[0..a_str.length]);
    @memcpy(chars_ptr[a_str.length..length], b_str.chars[0..b_str.length]);
    chars_ptr[length] = 0;

    const result = String.takeWithAllocator(chars_slice, length, allocator);
    _ = pop();
    _ = pop();
    return Value.init_obj(@ptrCast(result));
}

fn performArithmetic(comptime op: ArithmeticOp, a: Value, b: Value) !Value {
    if ((a.type == .VAL_OBJ and object_h.isObjType(a, .OBJ_SYMBOL)) or (b.type == .VAL_OBJ and object_h.isObjType(b, .OBJ_SYMBOL))) {
        const allocator = mem_utils.getAllocator();
        const SymbolExpr = object_h.SymbolExpr;
        var expr_a: *SymbolExpr = undefined;
        var expr_b: *SymbolExpr = undefined;

        if (a.type == .VAL_OBJ and object_h.isObjType(a, .OBJ_SYMBOL)) {
            expr_a = @as(*object_h.ObjSymbol, @ptrCast(@alignCast(a.as.obj))).expr.clone() catch unreachable;
        } else if (a.is_int()) {
            expr_a = SymbolExpr.constant(allocator, @floatFromInt(a.as_int())) catch unreachable;
        } else if (a.is_double()) {
            expr_a = SymbolExpr.constant(allocator, a.as_double()) catch unreachable;
        } else {
            return error.TypeMismatch;
        }

        if (b.type == .VAL_OBJ and object_h.isObjType(b, .OBJ_SYMBOL)) {
            expr_b = @as(*object_h.ObjSymbol, @ptrCast(@alignCast(b.as.obj))).expr.clone() catch unreachable;
        } else if (b.is_int()) {
            expr_b = SymbolExpr.constant(allocator, @floatFromInt(b.as_int())) catch unreachable;
        } else if (b.is_double()) {
            expr_b = SymbolExpr.constant(allocator, b.as_double()) catch unreachable;
        } else {
            return error.TypeMismatch;
        }

        var args = [_]*SymbolExpr{ expr_a, expr_b };
        const res_expr = switch (op) {
            .Add => SymbolExpr.add(allocator, &args) catch unreachable,
            .Sub => SymbolExpr.subtract(allocator, expr_a, expr_b) catch unreachable,
            .Mul => SymbolExpr.multiply(allocator, &args) catch unreachable,
            .Div => SymbolExpr.divide(allocator, expr_a, expr_b) catch unreachable,
            .Pow => SymbolExpr.power(allocator, expr_a, expr_b) catch unreachable,
        };

        const symbol_obj = @as(*object_h.ObjSymbol, @ptrCast(@alignCast(object_h.allocateObject(@sizeOf(object_h.ObjSymbol), .OBJ_SYMBOL))));
        symbol_obj.expr = res_expr;
        return Value{ .type = .VAL_OBJ, .as = .{ .obj = @ptrCast(@alignCast(symbol_obj)) } };
    }

    if (a.is_complex() or b.is_complex()) {
        const ca = if (a.is_complex()) a.as_complex() else Complex{ .r = if (a.is_int()) @floatFromInt(a.as_int()) else a.as_num_double(), .i = 0 };
        const cb = if (b.is_complex()) b.as_complex() else Complex{ .r = if (b.is_int()) @floatFromInt(b.as_int()) else b.as_num_double(), .i = 0 };

        const res = switch (op) {
            .Add => Complex{ .r = ca.r + cb.r, .i = ca.i + cb.i },
            .Sub => Complex{ .r = ca.r - cb.r, .i = ca.i - cb.i },
            .Mul => Complex{ .r = ca.r * cb.r - ca.i * cb.i, .i = ca.r * cb.i + ca.i * cb.r },
            .Div => blk: {
                const denom = cb.r * cb.r + cb.i * cb.i;
                if (denom == 0) return error.DivisionByZero;
                break :blk Complex{
                    .r = (ca.r * cb.r + ca.i * cb.i) / denom,
                    .i = (ca.i * cb.r - ca.r * cb.i) / denom,
                };
            },
            .Pow => Complex{ .r = pow(ca.r, cb.r), .i = 0 }, // Simplified for now
        };
        return Value.init_complex(res);
    }

    if (op != .Div and (a.is_matrix() or b.is_matrix())) {
        if (a.is_matrix() and b.is_matrix()) {
            const mat_a: *Matrix = @ptrCast(@alignCast(a.as.obj));
            const mat_b: *Matrix = @ptrCast(@alignCast(b.as.obj));
            const res = switch (op) {
                .Add => mat_a.add(mat_b),
                .Sub => mat_a.sub(mat_b),
                .Mul => mat_a.mul(mat_b),
                .Pow => return error.TypeMismatch, // Matrix exponentiation is unsupported
                else => unreachable,
            };
            if (res == null) return error.DimensionMismatch;
            return Value.init_obj(@ptrCast(res.?));
        } else if (a.is_matrix() and b.is_prim_num()) {
            const mat_a: *Matrix = @ptrCast(@alignCast(a.as.obj));
            const val_b = if (b.is_int()) @as(f64, @floatFromInt(b.as_int())) else b.as_num_double();
            const res = mat_a.scalarMul(1.0); // Clone
            const size = mat_a.rows * mat_a.cols;
            for (0..size) |i| {
                res.data[i] = switch (op) {
                    .Add => mat_a.data[i] + val_b,
                    .Sub => mat_a.data[i] - val_b,
                    .Mul => mat_a.data[i] * val_b,
                    .Pow => pow(mat_a.data[i], val_b),
                    else => unreachable,
                };
            }
            return Value.init_obj(@ptrCast(res));
        } else if (a.is_prim_num() and b.is_matrix()) {
            const val_a = if (a.is_int()) @as(f64, @floatFromInt(a.as_int())) else a.as_num_double();
            const mat_b: *Matrix = @ptrCast(@alignCast(b.as.obj));
            const res = mat_b.scalarMul(1.0); // Clone
            const size = mat_b.rows * mat_b.cols;
            for (0..size) |i| {
                res.data[i] = switch (op) {
                    .Add => mat_b.data[i] + val_a,
                    .Sub => val_a - mat_b.data[i],
                    .Mul => mat_b.data[i] * val_a, // Commutative
                    .Pow => pow(val_a, mat_b.data[i]),
                    else => unreachable,
                };
            }
            return Value.init_obj(@ptrCast(res));
        }
        return error.TypeMismatch;
    }

    if (a.is_fvec() or b.is_fvec()) {
        if (a.is_fvec() and b.is_fvec()) {
            const vec_a: *FloatVector = @ptrCast(@alignCast(a.as.obj));
            const vec_b: *FloatVector = @ptrCast(@alignCast(b.as.obj));
            const res = switch (op) {
                .Add => vec_a.add(vec_b),
                .Sub => vec_a.sub(vec_b),
                .Mul => vec_a.mul(vec_b),
                .Div => vec_a.div(vec_b),
                .Pow => unreachable, // Vector exponentiation not supported
            };
            return Value.init_obj(@ptrCast(res));
        } else if (a.is_fvec() and b.is_prim_num()) {
            const vec_a: *FloatVector = @ptrCast(@alignCast(a.as.obj));
            const val_b = if (b.is_int()) @as(f64, @floatFromInt(b.as_int())) else b.as_num_double();
            const res = switch (op) {
                .Add => vec_a.single_add(val_b),
                .Sub => vec_a.single_sub(val_b),
                .Mul => vec_a.scale(val_b),
                .Div => vec_a.single_div(val_b),
                .Pow => unreachable, // Vector exponentiation not supported
            };
            return Value.init_obj(@ptrCast(res));
        } else if (a.is_prim_num() and b.is_fvec()) {
            const val_a = if (a.is_int()) @as(f64, @floatFromInt(a.as_int())) else a.as_num_double();
            const vec_b: *FloatVector = @ptrCast(@alignCast(b.as.obj));
            const res = switch (op) {
                .Add => vec_b.single_add(val_a),
                .Sub => blk: {
                    const neg_b = vec_b.scale(-1.0);
                    break :blk neg_b.single_add(val_a);
                },
                .Mul => vec_b.scale(val_a),
                .Div => blk: {
                    const res = FloatVector.init(vec_b.count);
                    res.count = vec_b.count;
                    var i: usize = 0;
                    while (i < vec_b.count) : (i += 1) {
                        res.data[i] = val_a / vec_b.data[i];
                    }
                    break :blk res;
                },
                .Pow => unreachable, // Vector exponentiation not supported
            };
            return Value.init_obj(@ptrCast(res));
        }
        return error.TypeMismatch;
    }

    if (a.is_prim_num() and b.is_prim_num()) {
        if (op == .Div or a.is_double() or b.is_double()) {
            const va = a.as_num_double();
            const vb = b.as_num_double();
            return Value.init_double(switch (op) {
                .Add => va + vb,
                .Sub => va - vb,
                .Mul => va * vb,
                .Div => va / vb,
                .Pow => pow(va, vb),
            });
        } else {
            const ia = a.as_int();
            const ib = b.as_int();
            const res = switch (op) {
                .Add => ia + ib,
                .Sub => ia - ib,
                .Mul => ia * ib,
                .Pow => @as(i32, @intFromFloat(pow(@as(f64, @floatFromInt(ia)), @as(f64, @floatFromInt(ib))))),
                else => unreachable,
            };
            return Value.init_int(res);
        }
    }

    return error.TypeMismatch;
}

fn arrayArithmetic(comptime operation: object_h.Tensor.Arithmetic, a: Value, b: Value) InterpretResult {
    const left = a.numericArrayOperand();
    const right = b.numericArrayOperand();
    if (left == null or right == null) {
        typedRuntimeError(error.TypeMismatch, "TYPE_MISMATCH", "Array arithmetic requires numeric arrays or real scalars.", .{});
        return .INTERPRET_RUNTIME_ERROR;
    }

    const result = object_h.Tensor.broadcastArithmeticChecked(operation, left.?, right.?) catch |err| {
        switch (err) {
            error.DimensionMismatch => typedRuntimeError(error.DimensionMismatch, "DIMENSION_MISMATCH", "Array operand shapes cannot be broadcast together.", .{}),
            error.DivisionByZero => typedRuntimeError(error.DivisionByZero, "DIVISION_BY_ZERO", "Array division requires nonzero divisors.", .{}),
            error.NumberOutOfRange => typedRuntimeError(error.NumberOutOfRange, "NUMBER_OUT_OF_RANGE", "Array result exceeds the addressable range.", .{}),
            error.OutOfMemory => typedRuntimeError(error.OutOfMemory, "OUT_OF_MEMORY", "Could not allocate the array result.", .{}),
            error.InvalidArgument, error.TypeMismatch => unreachable,
        }
        return .INTERPRET_RUNTIME_ERROR;
    };
    push(Value.init_obj(@ptrCast(result)));
    return .INTERPRET_OK;
}

fn opAdd() InterpretResult {
    const b = pop();
    const a = pop();

    if (a.is_string() or b.is_string()) {
        const res = performAddString(a, b) catch |err| {
            switch (err) {
                error.OutOfMemory => typedRuntimeError(error.OutOfMemory, "OUT_OF_MEMORY", "Out of memory.", .{}),
                error.TypeMismatch => typedRuntimeError(error.TypeMismatch, "TYPE_MISMATCH", "Operands must be two numbers or two strings.", .{}),
            }
            return .INTERPRET_RUNTIME_ERROR;
        };
        push(res);
        return .INTERPRET_OK;
    }

    if (a.is_obj_type(.OBJ_TENSOR) or b.is_obj_type(.OBJ_TENSOR))
        return arrayArithmetic(.add, a, b);

    const res = performArithmetic(.Add, a, b) catch |err| {
        switch (err) {
            error.DimensionMismatch => typedRuntimeError(error.DimensionMismatch, "DIMENSION_MISMATCH", "Matrix dimension mismatch for addition.", .{}),
            error.TypeMismatch => typedRuntimeError(error.TypeMismatch, "TYPE_MISMATCH", "Operands must be two numbers, two strings, or involve a vector/matrix.", .{}),
        }
        return .INTERPRET_RUNTIME_ERROR;
    };
    push(res);
    return .INTERPRET_OK;
}

fn opSubtract() InterpretResult {
    const b = pop();
    const a = pop();

    if (a.is_obj_type(.OBJ_TENSOR) or b.is_obj_type(.OBJ_TENSOR))
        return arrayArithmetic(.subtract, a, b);

    const res = performArithmetic(.Sub, a, b) catch |err| {
        switch (err) {
            error.DimensionMismatch => typedRuntimeError(error.DimensionMismatch, "DIMENSION_MISMATCH", "Matrix dimension mismatch for subtraction.", .{}),
            error.TypeMismatch => typedRuntimeError(error.TypeMismatch, "TYPE_MISMATCH", "Operands must be numbers or vectors/matrices.", .{}),
        }
        return .INTERPRET_RUNTIME_ERROR;
    };
    push(res);
    return .INTERPRET_OK;
}

fn opMultiply() InterpretResult {
    const b = pop();
    const a = pop();

    if (a.is_obj_type(.OBJ_TENSOR) or b.is_obj_type(.OBJ_TENSOR))
        return arrayArithmetic(.multiply, a, b);

    const res = performArithmetic(.Mul, a, b) catch |err| {
        switch (err) {
            error.DimensionMismatch => typedRuntimeError(error.DimensionMismatch, "DIMENSION_MISMATCH", "Matrix dimension mismatch for multiplication.", .{}),
            error.TypeMismatch => typedRuntimeError(error.TypeMismatch, "TYPE_MISMATCH", "Operands must be numbers or vectors/matrices.", .{}),
        }
        return .INTERPRET_RUNTIME_ERROR;
    };
    push(res);
    return .INTERPRET_OK;
}

fn opDivide() InterpretResult {
    const b = pop();
    const a = pop();

    if (a.is_obj_type(.OBJ_TENSOR) or b.is_obj_type(.OBJ_TENSOR))
        return arrayArithmetic(.divide, a, b);

    const res = performArithmetic(.Div, a, b) catch |err| {
        switch (err) {
            error.DivisionByZero => typedRuntimeError(error.DivisionByZero, "DIVISION_BY_ZERO", "Division by zero.", .{}),
            error.TypeMismatch => typedRuntimeError(error.TypeMismatch, "TYPE_MISMATCH", "Operands must be numbers or vectors.", .{}),
        }
        return .INTERPRET_RUNTIME_ERROR;
    };
    push(res);
    return .INTERPRET_OK;
}

fn opModulo() InterpretResult {
    if (!peek(0).is_prim_num() or !peek(1).is_prim_num()) {
        typedRuntimeError(error.TypeMismatch, "TYPE_MISMATCH", "Operands must be numbers.", .{});
        return .INTERPRET_RUNTIME_ERROR;
    }

    if (peek(0).as_num_double() == 0) {
        typedRuntimeError(error.DivisionByZero, "DIVISION_BY_ZERO", "Modulo by zero.", .{});
        return .INTERPRET_RUNTIME_ERROR;
    }

    // Preserve integer type when both operands are integers
    if (peek(0).is_int() and peek(1).is_int()) {
        const b = pop().as_int();
        const a = pop().as_int();
        push(Value.init_int(@mod(a, b)));
    } else {
        const b = pop().as_num_double();
        const a = pop().as_num_double();
        push(Value.init_double(@mod(a, b)));
    }
    return .INTERPRET_OK;
}

fn opExponent() InterpretResult {
    const b = peek(0);
    const a = peek(1);
    
    // Try symbolic arithmetic first
    const result = performArithmetic(.Pow, a, b) catch |err| {
        if (err == error.TypeMismatch) {
            // Fall back to numeric exponentiation
            if (!a.is_prim_num() or !b.is_prim_num()) {
                typedRuntimeError(error.TypeMismatch, "TYPE_MISMATCH", "Operands must be numbers.", .{});
                return .INTERPRET_RUNTIME_ERROR;
            }
            const b_val = pop().as_num_double();
            const a_val = pop().as_num_double();
            push(Value.init_double(pow(a_val, b_val)));
            return .INTERPRET_OK;
        }
        typedRuntimeError(error.NumericalFailure, "NUMERICAL_FAILURE", "Runtime error in exponentiation.", .{});
        return .INTERPRET_RUNTIME_ERROR;
    };
    
    // Pop the operands and push the result
    _ = pop(); // b
    _ = pop(); // a
    push(result);
    return .INTERPRET_OK;
}

fn opBand() InterpretResult {
    if (!peek(0).is_int() or !peek(1).is_int()) {
        typedRuntimeError(error.TypeMismatch, "TYPE_MISMATCH", "Bitwise AND requires integer operands.", .{});
        return .INTERPRET_RUNTIME_ERROR;
    }
    const b = pop().as.num_int;
    const a = pop().as.num_int;
    push(Value.init_int(a & b));
    return .INTERPRET_OK;
}

fn opBor() InterpretResult {
    if (!peek(0).is_int() or !peek(1).is_int()) {
        typedRuntimeError(error.TypeMismatch, "TYPE_MISMATCH", "Bitwise OR requires integer operands.", .{});
        return .INTERPRET_RUNTIME_ERROR;
    }
    const b = pop().as.num_int;
    const a = pop().as.num_int;
    push(Value.init_int(a | b));
    return .INTERPRET_OK;
}

fn opBxor() InterpretResult {
    if (!peek(0).is_int() or !peek(1).is_int()) {
        typedRuntimeError(error.TypeMismatch, "TYPE_MISMATCH", "Bitwise XOR requires integer operands.", .{});
        return .INTERPRET_RUNTIME_ERROR;
    }
    const b = pop().as.num_int;
    const a = pop().as.num_int;
    push(Value.init_int(a ^ b));
    return .INTERPRET_OK;
}

fn opBnot() InterpretResult {
    if (!peek(0).is_int()) {
        typedRuntimeError(error.TypeMismatch, "TYPE_MISMATCH", "Bitwise NOT requires an integer operand.", .{});
        return .INTERPRET_RUNTIME_ERROR;
    }
    const a = pop().as.num_int;
    push(Value.init_int(~a));
    return .INTERPRET_OK;
}

fn opShl() InterpretResult {
    if (!peek(0).is_int() or !peek(1).is_int()) {
        typedRuntimeError(error.TypeMismatch, "TYPE_MISMATCH", "Bit shift requires integer operands.", .{});
        return .INTERPRET_RUNTIME_ERROR;
    }
    const b = pop().as.num_int;
    const a = pop().as.num_int;
    if (b < 0 or b >= 32) {
        typedRuntimeError(error.InvalidArgument, "INVALID_ARGUMENT", "Shift amount must be between 0 and 31.", .{});
        return .INTERPRET_RUNTIME_ERROR;
    }
    push(Value.init_int(a << @intCast(b)));
    return .INTERPRET_OK;
}

fn opShr() InterpretResult {
    if (!peek(0).is_int() or !peek(1).is_int()) {
        typedRuntimeError(error.TypeMismatch, "TYPE_MISMATCH", "Bit shift requires integer operands.", .{});
        return .INTERPRET_RUNTIME_ERROR;
    }
    const b = pop().as.num_int;
    const a = pop().as.num_int;
    if (b < 0 or b >= 32) {
        typedRuntimeError(error.InvalidArgument, "INVALID_ARGUMENT", "Shift amount must be between 0 and 31.", .{});
        return .INTERPRET_RUNTIME_ERROR;
    }
    push(Value.init_int(a >> @intCast(b)));
    return .INTERPRET_OK;
}

fn opElementWiseMultiply() InterpretResult {
    const b = pop();
    const a = pop();

    // Both operands must be matrices
    if ((!a.is_obj() or !object_h.isObjType(a, .OBJ_MATRIX)) or
        (!b.is_obj() or !object_h.isObjType(b, .OBJ_MATRIX)))
    {
        typedRuntimeError(error.TypeMismatch, "TYPE_MISMATCH", "Element-wise multiplication (.* ) requires matrix operands.", .{});
        return .INTERPRET_RUNTIME_ERROR;
    }

    const matrixA: *object_h.Matrix = @ptrCast(@alignCast(a.as.obj));
    const matrixB: *object_h.Matrix = @ptrCast(@alignCast(b.as.obj));

    // Dimensions must match
    if (matrixA.rows != matrixB.rows or matrixA.cols != matrixB.cols) {
        typedRuntimeError(error.DimensionMismatch, "DIMENSION_MISMATCH", "Element-wise multiplication requires matrices of the same dimensions.", .{});
        return .INTERPRET_RUNTIME_ERROR;
    }

    // Create result matrix
    const result = object_h.Matrix.init(matrixA.rows, matrixA.cols);
    for (0..matrixA.rows * matrixA.cols) |i| {
        result.data[i] = matrixA.data[i] * matrixB.data[i];
    }

    push(Value.init_obj(@ptrCast(result)));
    return .INTERPRET_OK;
}

fn opElementWiseDivide() InterpretResult {
    const b = pop();
    const a = pop();

    // Both operands must be matrices
    if ((!a.is_obj() or !object_h.isObjType(a, .OBJ_MATRIX)) or
        (!b.is_obj() or !object_h.isObjType(b, .OBJ_MATRIX)))
    {
        typedRuntimeError(error.TypeMismatch, "TYPE_MISMATCH", "Element-wise division (./ ) requires matrix operands.", .{});
        return .INTERPRET_RUNTIME_ERROR;
    }

    const matrixA: *object_h.Matrix = @ptrCast(@alignCast(a.as.obj));
    const matrixB: *object_h.Matrix = @ptrCast(@alignCast(b.as.obj));

    // Dimensions must match
    if (matrixA.rows != matrixB.rows or matrixA.cols != matrixB.cols) {
        typedRuntimeError(error.DimensionMismatch, "DIMENSION_MISMATCH", "Element-wise division requires matrices of the same dimensions.", .{});
        return .INTERPRET_RUNTIME_ERROR;
    }

    // Create result matrix
    const result = object_h.Matrix.init(matrixA.rows, matrixA.cols);
    for (0..matrixA.rows * matrixA.cols) |i| {
        if (matrixB.data[i] == 0.0) {
            typedRuntimeError(error.DivisionByZero, "DIVISION_BY_ZERO", "Division by zero in element-wise division.", .{});
            return .INTERPRET_RUNTIME_ERROR;
        }
        result.data[i] = matrixA.data[i] / matrixB.data[i];
    }

    push(Value.init_obj(@ptrCast(result)));
    return .INTERPRET_OK;
}

fn opElementWisePower() InterpretResult {
    const b = pop();
    const a = pop();

    // Both operands must be matrices
    if ((!a.is_obj() or !object_h.isObjType(a, .OBJ_MATRIX)) or
        (!b.is_obj() or !object_h.isObjType(b, .OBJ_MATRIX)))
    {
        typedRuntimeError(error.TypeMismatch, "TYPE_MISMATCH", "Element-wise power (.^ ) requires matrix operands.", .{});
        return .INTERPRET_RUNTIME_ERROR;
    }

    const matrixA: *object_h.Matrix = @ptrCast(@alignCast(a.as.obj));
    const matrixB: *object_h.Matrix = @ptrCast(@alignCast(b.as.obj));

    // Dimensions must match
    if (matrixA.rows != matrixB.rows or matrixA.cols != matrixB.cols) {
        typedRuntimeError(error.DimensionMismatch, "DIMENSION_MISMATCH", "Element-wise power requires matrices of the same dimensions.", .{});
        return .INTERPRET_RUNTIME_ERROR;
    }

    // Create result matrix
    const result = object_h.Matrix.init(matrixA.rows, matrixA.cols);
    for (0..matrixA.rows * matrixA.cols) |i| {
        result.data[i] = pow(matrixA.data[i], matrixB.data[i]);
    }

    push(Value.init_obj(@ptrCast(result)));
    return .INTERPRET_OK;
}

fn sliceArray(tensor: *object_h.Tensor, starts: []const Value, stops: []const Value) InterpretResult {
    if (starts.len > tensor.rank) {
        typedRuntimeError(error.DimensionMismatch, "DIMENSION_MISMATCH", "Cannot slice {d} axes of a rank-{d} array.", .{ starts.len, tensor.rank });
        return .INTERPRET_RUNTIME_ERROR;
    }

    var spans: [2]object_h.Tensor.SliceSpan = undefined;
    for (starts, stops, spans[0..starts.len], 0..) |start, stop, *span, axis| {
        if (!start.is_int() or !stop.is_int()) {
            typedRuntimeError(error.TypeMismatch, "TYPE_MISMATCH", "Array slice bounds for axis {d} must be integers.", .{axis});
            return .INTERPRET_RUNTIME_ERROR;
        }
        span.* = object_h.Tensor.resolveSlice(tensor.shape[axis], start.as_int(), stop.as_int(), false) catch |err| {
            switch (err) {
                error.IndexOutOfBounds => typedRuntimeError(error.IndexOutOfBounds, "INDEX_OUT_OF_BOUNDS", "Slice bounds are out of bounds for axis {d} of length {d}.", .{ axis, tensor.shape[axis] }),
                error.NumberOutOfRange => typedRuntimeError(error.NumberOutOfRange, "NUMBER_OUT_OF_RANGE", "Array dimensions exceed the addressable range.", .{}),
            }
            return .INTERPRET_RUNTIME_ERROR;
        };
    }

    const result = tensor.sliceLeadingChecked(spans[0..starts.len]) catch |err| {
        switch (err) {
            error.OutOfMemory => typedRuntimeError(error.OutOfMemory, "OUT_OF_MEMORY", "Could not allocate the array slice.", .{}),
            error.NumberOutOfRange => typedRuntimeError(error.NumberOutOfRange, "NUMBER_OUT_OF_RANGE", "Array dimensions exceed the addressable range.", .{}),
            else => unreachable,
        }
        return .INTERPRET_RUNTIME_ERROR;
    };
    push(Value.init_obj(@ptrCast(result)));
    return .INTERPRET_OK;
}

fn opMatrixSlice() InterpretResult {
    const col_end = pop();
    const col_start = pop();
    const row_end = pop();
    const row_start = pop();
    const target = pop();

    if (target.is_obj_type(.OBJ_TENSOR))
        return sliceArray(target.as_tensor(), &.{ row_start, col_start }, &.{ row_end, col_end });

    // Target must be a matrix
    if (!target.is_obj() or !object_h.isObjType(target, .OBJ_MATRIX)) {
        typedRuntimeError(error.TypeMismatch, "TYPE_MISMATCH", "Matrix slicing requires a matrix operand.", .{});
        return .INTERPRET_RUNTIME_ERROR;
    }

    const matrix: *object_h.Matrix = @ptrCast(@alignCast(target.as.obj));

    // Validate all indices are integers
    if (!row_start.is_int() or !row_end.is_int() or !col_start.is_int() or !col_end.is_int()) {
        typedRuntimeError(error.TypeMismatch, "TYPE_MISMATCH", "Matrix slice indices must be integers.", .{});
        return .INTERPRET_RUNTIME_ERROR;
    }

    // Convert to i32 and handle negative indices
    var r_start = row_start.as_int();
    var r_end = row_end.as_int();
    var c_start = col_start.as_int();
    var c_end = col_end.as_int();

    // Handle negative indices (from end)
    if (r_start < 0) r_start += @intCast(matrix.rows);
    if (r_end < 0) r_end += @intCast(matrix.rows);
    if (c_start < 0) c_start += @intCast(matrix.cols);
    if (c_end < 0) c_end += @intCast(matrix.cols);

    // Validate bounds
    if (r_start < 0 or r_end > @as(i32, @intCast(matrix.rows)) or r_start >= r_end) {
        typedRuntimeError(error.IndexOutOfBounds, "INDEX_OUT_OF_BOUNDS", "Invalid matrix row slice indices.", .{});
        return .INTERPRET_RUNTIME_ERROR;
    }
    if (c_start < 0 or c_end > @as(i32, @intCast(matrix.cols)) or c_start >= c_end) {
        typedRuntimeError(error.IndexOutOfBounds, "INDEX_OUT_OF_BOUNDS", "Invalid matrix column slice indices.", .{});
        return .INTERPRET_RUNTIME_ERROR;
    }

    // Create result matrix with sliced dimensions
    const num_rows = @as(usize, @intCast(r_end - r_start));
    const num_cols = @as(usize, @intCast(c_end - c_start));
    const result = object_h.Matrix.init(num_rows, num_cols);

    // Copy data from source matrix to result matrix
    // Matrix is in column-major order: data[col * rows + row]
    for (0..num_cols) |col| {
        for (0..num_rows) |row| {
            const src_row = @as(usize, @intCast(r_start)) + row;
            const src_col = @as(usize, @intCast(c_start)) + col;
            const src_idx = src_col * matrix.rows + src_row;
            const dst_idx = col * num_rows + row;
            result.data[dst_idx] = matrix.data[src_idx];
        }
    }

    push(Value.init_obj(@ptrCast(result)));
    return .INTERPRET_OK;
}

fn opNot() InterpretResult {
    const value = peek(0);
    if (value.is_obj_type(.OBJ_TENSOR) and value.as_tensor().dtype == .boolean) {
        const result = value.as_tensor().logicalNotChecked() catch |err| {
            switch (err) {
                error.OutOfMemory => typedRuntimeError(error.OutOfMemory, "OUT_OF_MEMORY", "Could not allocate the negated Boolean array.", .{}),
                error.NumberOutOfRange => typedRuntimeError(error.NumberOutOfRange, "NUMBER_OUT_OF_RANGE", "Boolean array exceeds the addressable range.", .{}),
                else => unreachable,
            }
            return .INTERPRET_RUNTIME_ERROR;
        };
        _ = pop();
        push(Value.init_obj(@ptrCast(result)));
        return .INTERPRET_OK;
    }
    _ = pop();
    push(Value.init_bool(isFalsey(value)));
    return .INTERPRET_OK;
}

fn opNegate() InterpretResult {
    if (peek(0).is_obj_type(.OBJ_TENSOR))
        return arrayArithmetic(.multiply, pop(), Value.init_double(-1));

    if (!peek(0).is_prim_num()) {
        typedRuntimeError(error.TypeMismatch, "TYPE_MISMATCH", "Operand must be a number.", .{});
        return .INTERPRET_RUNTIME_ERROR;
    }
    if (peek(0).is_int()) {
        push(Value.init_int(-pop().as_int()));
    } else {
        push(Value.init_double(-pop().as_num_double()));
    }
    return .INTERPRET_OK;
}

fn opPrint() InterpretResult {
    printValue(pop());
    print("\n", .{});
    return .INTERPRET_OK;
}

fn opJump() InterpretResult {
    const frame = vm.currentFrame.?;
    const offset = readOffset(frame);
    frame.ip += offset;
    return .INTERPRET_OK;
}

fn opJumpIfFalse() InterpretResult {
    const frame = vm.currentFrame.?;
    const offset = readOffset(frame);
    const condition = peek(0);
    if (condition.is_obj_type(.OBJ_TENSOR) and condition.as_tensor().dtype == .boolean) {
        typedRuntimeError(error.TypeMismatch, "TYPE_MISMATCH", "A Boolean array needs array.any() or array.all() before it can be used as a condition.", .{});
        return .INTERPRET_RUNTIME_ERROR;
    }
    if (isFalsey(condition)) {
        frame.ip += offset;
    }
    return .INTERPRET_OK;
}

fn opLoop() InterpretResult {
    const frame = vm.currentFrame.?;
    const offset = readOffset(frame);
    frame.ip -= offset;
    return .INTERPRET_OK;
}

fn opGetGlobalSlot() InterpretResult {
    const frame = vm.currentFrame.?;
    var slot: u32 = frame.ip[0];
    frame.ip += 1;
    if (slot > 127) {
        // 2-byte encoding for slots > 127
        slot = ((slot & 0x7F) << 8) | frame.ip[0];
        frame.ip += 1;
    }
    if (execution.active != null and !vm.initializedGlobals.isSet(slot)) {
        const entries = vm.globalNames.entries.?[0..@intCast(vm.globalNames.capacity)];
        var name: []const u8 = "<unknown>";
        for (entries) |entry| {
            const key = entry.key orelse continue;
            if (entry.value.as.num_int == slot) {
                name = zstr(key);
                break;
            }
        }
        const chunk = &frame.closure.function.chunk;
        const instruction_size: usize = if (slot > 127) 3 else 2;
        const offset = @intFromPtr(frame.ip) - @intFromPtr(chunk.code) - instruction_size;
        const hint = for (chunk.name_hints.items) |location| {
            if (location.offset == offset) break location;
        } else null;
        var best = errors.NameMatch.init(name);
        if (hint) |location| {
            best.closest = location.candidate;
            best.distance = location.distance;
        }
        for (entries) |entry| {
            const key = entry.key orelse continue;
            const candidate_slot: usize = @intCast(entry.value.as.num_int);
            if (candidate_slot < global_capacity and vm.initializedGlobals.isSet(candidate_slot)) best.consider(zstr(key));
        }
        var buffer: [1024]u8 = undefined;
        const message = std.fmt.bufPrint(&buffer, "Undefined variable '{s}'.", .{name}) catch "Undefined variable.";
        const suggestion: execution.Suggestion = if (best.closest) |candidate|
            .{
                .message = "Did you mean this variable?",
                .fix = candidate,
                .edit = if (hint) |location| location.span else null,
            }
        else
            .{ .message = "Check the spelling or declare the variable before reading it." };
        _ = captureRuntimeDiagnosticAt(error.UndefinedVariable, "UNDEFINED_VARIABLE", message, &.{suggestion}, hint);
        resetStack();
        return .INTERPRET_RUNTIME_ERROR;
    }
    push(vm.globalValues[slot]);
    return .INTERPRET_OK;
}

fn opSetGlobalSlot() InterpretResult {
    const frame = vm.currentFrame.?;
    var slot: u32 = frame.ip[0];
    frame.ip += 1;
    if (slot > 127) {
        // 2-byte encoding for slots > 127
        slot = ((slot & 0x7F) << 8) | frame.ip[0];
        frame.ip += 1;
    }
    writeGlobalSlot(slot, pop());
    return .INTERPRET_OK;
}

fn opSetGlobalSlotKeep() InterpretResult {
    const frame = vm.currentFrame.?;
    var slot: u32 = frame.ip[0];
    frame.ip += 1;
    if (slot > 127) {
        // 2-byte encoding for slots > 127
        slot = ((slot & 0x7F) << 8) | frame.ip[0];
        frame.ip += 1;
    }
    writeGlobalSlot(slot, peek(0));
    return .INTERPRET_OK;
}

fn opCall() InterpretResult {
    const frame = vm.currentFrame.?;
    const argCount = frame.ip[0];
    frame.ip += 1;
    if (!callValue(peek(argCount), argCount)) {
        return .INTERPRET_RUNTIME_ERROR;
    }
    vm.currentFrame = &vm.frames[@intCast(vm.frameCount - 1)];
    return .INTERPRET_OK;
}

fn opTailCall() InterpretResult {
    const frame = vm.currentFrame.?;
    const argCount = frame.ip[0];
    frame.ip += 1;

    const callee = peek(argCount);

    // For tail calls, we reuse the current frame instead of creating a new one
    if (callee.type == .VAL_OBJ and callee.as.obj.?.type == .OBJ_CLOSURE) {
        const closure: *ObjClosure = @ptrCast(@alignCast(callee.as.obj));

        // Check arity
        if (argCount != closure.function.arity) {
            typedRuntimeError(error.WrongArgumentCount, "WRONG_ARGUMENT_COUNT", "Expected {d} arguments but got {d}.", .{ closure.function.arity, argCount });
            return .INTERPRET_RUNTIME_ERROR;
        }

        // Close upvalues from the current frame
        closeUpvalues(@ptrCast(&frame.slots[0]));

        // Copy arguments to the beginning of the current frame's slot area
        // The callee function is at stack position [stackTop - argCount - 1]
        // Arguments are at positions [stackTop - argCount] through [stackTop - 1]
        const stackBase = @intFromPtr(&vm.stack[0]);
        const currentSlots = @intFromPtr(frame.slots);
        const slotsOffset = (currentSlots - stackBase) / @sizeOf(Value);

        // Move arguments to the start of the current frame
        for (0..@intCast(argCount + 1)) |i| {
            vm.stack[slotsOffset + i] = vm.stack[vm.stackTop - @as(usize, @intCast(argCount + 1)) + i];
        }

        // Update stack top to reflect the new argument layout
        vm.stackTop = slotsOffset + @as(usize, @intCast(argCount + 1));

        // Replace the current frame's closure and reset IP
        frame.closure = closure;
        frame.ip = closure.function.chunk.code.?;

        return .INTERPRET_OK;
    } else {
        // For non-closure callees, fall back to regular call
        if (!callValue(callee, argCount)) {
            return .INTERPRET_RUNTIME_ERROR;
        }
        vm.currentFrame = &vm.frames[@intCast(vm.frameCount - 1)];
        return .INTERPRET_OK;
    }
}

fn opInvoke() InterpretResult {
    const frame = vm.currentFrame.?;
    const constant_index = frame.ip[0];
    frame.ip += 1;
    const constant = getConstant(frame, constant_index) orelse {
        typedRuntimeError(error.InvalidBytecode, "INVALID_BYTECODE", "Invalid constant index.", .{});
        return .INTERPRET_RUNTIME_ERROR;
    };
    const method = constant.as_string();
    const argCount = frame.ip[0];
    frame.ip += 1;
    if (!invoke(method, argCount)) {
        return .INTERPRET_RUNTIME_ERROR;
    }
    vm.currentFrame = &vm.frames[@intCast(vm.frameCount - 1)];
    return .INTERPRET_OK;
}

fn opSuperInvoke() InterpretResult {
    const frame = vm.currentFrame.?;
    const constant_index = frame.ip[0];
    frame.ip += 1;
    const constant = getConstant(frame, constant_index) orelse {
        typedRuntimeError(error.InvalidBytecode, "INVALID_BYTECODE", "Invalid constant index.", .{});
        return .INTERPRET_RUNTIME_ERROR;
    };
    const method = constant.as_string();
    const argCount = frame.ip[0];
    frame.ip += 1;
    const superclass: *ObjClass = @ptrCast(@alignCast(pop().as.obj));
    if (!invokeFromClass(superclass, method, argCount)) {
        return .INTERPRET_RUNTIME_ERROR;
    }
    vm.currentFrame = &vm.frames[@intCast(vm.frameCount - 1)];
    return .INTERPRET_OK;
}

fn opClosure() InterpretResult {
    const frame = vm.currentFrame.?;
    const constant_index = frame.ip[0];
    frame.ip += 1;
    const constant = getConstant(frame, constant_index) orelse {
        typedRuntimeError(error.InvalidBytecode, "INVALID_BYTECODE", "Invalid constant index.", .{});
        return .INTERPRET_RUNTIME_ERROR;
    };
    const function: *ObjFunction = @ptrCast(@alignCast(constant.as.obj));
    const closure = object_h.newClosure(function);
    push(Value.init_obj(@ptrCast(closure)));

    var i: i32 = 0;
    while (i < closure.upvalueCount) : (i += 1) {
        const isLocal = frame.ip[0];
        frame.ip += 1;
        const index = frame.ip[0];
        frame.ip += 1;
        if (isLocal == 1) {
            closure.upvalues.?[@intCast(i)] = captureUpvalue(@ptrCast(&frame.slots[index]));
        } else {
            closure.upvalues.?[@intCast(i)] = frame.closure.upvalues.?[index];
        }
    }
    return .INTERPRET_OK;
}

fn opCloseUpvalue() InterpretResult {
    closeUpvalues(@ptrCast(&vm.stack[vm.stackTop - 1]));
    _ = pop();
    return .INTERPRET_OK;
}

fn opReturn() InterpretResult {
    const result = pop();
    closeUpvalues(@ptrCast(&vm.currentFrame.?.slots[0]));
    vm.frameCount -= 1;
    if (vm.frameCount == 0) {
        _ = pop();
        return .INTERPRET_FINISHED;
    }

    vm.stackTop = (@intFromPtr(vm.currentFrame.?.slots) - @intFromPtr(&vm.stack)) / @sizeOf(Value);
    push(result);
    vm.currentFrame = &vm.frames[@intCast(vm.frameCount - 1)];
    return .INTERPRET_OK;
}

fn opClass() InterpretResult {
    const frame = vm.currentFrame.?;
    const constant_index = frame.ip[0];
    frame.ip += 1;
    const constant = getConstant(frame, constant_index) orelse {
        typedRuntimeError(error.InvalidBytecode, "INVALID_BYTECODE", "Invalid constant index.", .{});
        return .INTERPRET_RUNTIME_ERROR;
    };
    const name = constant.as_string();
    const klass = object_h.newClass(name);
    push(Value.init_obj(@ptrCast(klass)));
    return .INTERPRET_OK;
}

fn opInherit() InterpretResult {
    const superclass = peek(1);
    if (!isObjType(superclass, .OBJ_CLASS)) {
        typedRuntimeError(error.TypeMismatch, "TYPE_MISMATCH", "Superclass must be a class.", .{});
        return .INTERPRET_RUNTIME_ERROR;
    }
    const subclass: *ObjClass = @ptrCast(@alignCast(peek(0).as.obj));
    const super_klass: *ObjClass = @ptrCast(@alignCast(superclass.as.obj));
    table_h.tableAddAll(&super_klass.methods, &subclass.methods);
    _ = pop(); // Subclass
    return .INTERPRET_OK;
}

fn opMethod() InterpretResult {
    const frame = vm.currentFrame.?;
    const constant_index = frame.ip[0];
    frame.ip += 1;
    const constant = getConstant(frame, constant_index) orelse {
        typedRuntimeError(error.InvalidBytecode, "INVALID_BYTECODE", "Invalid constant index.", .{});
        return .INTERPRET_RUNTIME_ERROR;
    };
    const name = constant.as_string();
    defineMethod(name);
    return .INTERPRET_OK;
}

fn opLength() InterpretResult {
    const value = pop();
    if (value.is_string()) {
        push(Value.init_int(@intCast(value.as_string().length)));
    } else if (value.is_obj()) {
        switch (value.as.obj.?.type) {
            .OBJ_RANGE => {
                const range: *ObjRange = @ptrCast(@alignCast(value.as.obj));
                push(range.get_length());
            },
            .OBJ_TENSOR => {
                const length = std.math.cast(i32, value.as_tensor().shape[0]) orelse {
                    typedRuntimeError(error.NumberOutOfRange, "NUMBER_OUT_OF_RANGE", "Array first-axis length exceeds the integer range.", .{});
                    return .INTERPRET_RUNTIME_ERROR;
                };
                push(Value.init_int(length));
            },
            .OBJ_FVECTOR => {
                const vec: *FloatVector = @ptrCast(@alignCast(value.as.obj));
                push(Value.init_int(@intCast(vec.count)));
            },
            .OBJ_HASH_TABLE => {
                const table: *object_h.ObjHashTable = @ptrCast(@alignCast(value.as.obj));
                push(Value.init_int(@intCast(table.len())));
            },
            .OBJ_LINKED_LIST => {
                const list: *ObjLinkedList = @ptrCast(@alignCast(value.as.obj));
                push(Value.init_int(@intCast(list.count)));
            },

            .OBJ_PAIR => {
                push(Value.init_int(2));
            },
            else => {
                typedRuntimeError(error.TypeMismatch, "TYPE_MISMATCH", "Object does not support length.", .{});
                return .INTERPRET_RUNTIME_ERROR;
            },
        }
    } else {
        typedRuntimeError(error.TypeMismatch, "TYPE_MISMATCH", "Operand must be a string or range.", .{});
        return .INTERPRET_RUNTIME_ERROR;
    }
    return .INTERPRET_OK;
}

fn arrayIndexOffset(tensor: *object_h.Tensor, index: Value) ?usize {
    var scalar: [1]f64 = undefined;
    const coordinates: []const f64 = if (index.is_fvec()) coords: {
        const vector = index.as_fvec();
        break :coords vector.data[0..vector.count];
    } else if (index.is_prim_num()) coords: {
        scalar[0] = index.as_num_double();
        break :coords &scalar;
    } else {
        typedRuntimeError(error.TypeMismatch, "TYPE_MISMATCH", "Array indexing needs a scalar index or a vector of coordinates.", .{});
        return null;
    };
    if (!checkArrayIndexCount(tensor, coordinates.len)) return null;
    var offset: usize = 0;
    for (coordinates, 0..) |coordinate, axis| {
        offset += arrayIndexContribution(tensor, axis, coordinate) orelse return null;
    }
    return offset;
}

fn checkArrayIndexCount(tensor: *object_h.Tensor, count: usize) bool {
    if (count == tensor.rank) return true;
    typedRuntimeError(error.DimensionMismatch, "DIMENSION_MISMATCH", "A rank-{d} array requires {d} indices, got {d}.", .{ tensor.rank, tensor.rank, count });
    return false;
}

fn arrayIndexContribution(tensor: *object_h.Tensor, axis: usize, coordinate: f64) ?usize {
    return tensor.coordinateOffset(axis, coordinate) catch |err| {
        switch (err) {
            error.InvalidArgument => typedRuntimeError(error.InvalidArgument, "INVALID_ARGUMENT", "Array index for axis {d} must be an integer.", .{axis}),
            error.IndexOutOfBounds => typedRuntimeError(error.IndexOutOfBounds, "INDEX_OUT_OF_BOUNDS", "Array index {d} is out of bounds for axis {d} of length {d}.", .{ coordinate, axis, tensor.shape[axis] }),
        }
        return null;
    };
}

fn multiIndexBase(count: usize, extra: usize) ?usize {
    const slots = count + 1 + extra;
    if (count != 0 and vm.stackTop >= slots) return vm.stackTop - slots;
    typedRuntimeError(error.InvalidBytecode, "INVALID_BYTECODE", "Invalid coordinate count for bracket operation.", .{});
    return null;
}

fn opPrepareMultiIndex() InterpretResult {
    const frame = vm.currentFrame.?;
    const count: usize = frame.ip[0];
    frame.ip += 1;
    const base = multiIndexBase(count, 0) orelse return .INTERPRET_RUNTIME_ERROR;
    const original = vm.stack[base];
    if (original.is_obj_type(.OBJ_TENSOR)) return .INTERPRET_OK;

    // Preserve the left-to-right behavior of chained legacy indexing. Keep
    // the original receiver and store the intermediate in the first slot.
    const receiver = if (count == 1) original else vm.stack[base + 1];
    const status = getIndexed(receiver, peek(0));
    if (status == .INTERPRET_OK) vm.stack[base + 1] = pop();
    return status;
}

fn finishMultiIndex(comptime assign: bool) InterpretResult {
    const frame = vm.currentFrame.?;
    const count: usize = frame.ip[0];
    frame.ip += 1;
    const base = multiIndexBase(count, @intFromBool(assign)) orelse return .INTERPRET_RUNTIME_ERROR;
    const original = vm.stack[base];
    if (original.is_obj_type(.OBJ_TENSOR)) {
        const tensor = original.as_tensor();
        if (!checkArrayIndexCount(tensor, count)) return .INTERPRET_RUNTIME_ERROR;
        var offset: usize = 0;
        for (vm.stack[base + 1 ..][0..count], 0..) |index, axis| {
            if (!index.is_prim_num()) {
                typedRuntimeError(error.TypeMismatch, "TYPE_MISMATCH", "Array index for axis {d} must be a number.", .{axis});
                return .INTERPRET_RUNTIME_ERROR;
            }
            offset += arrayIndexContribution(tensor, axis, index.as_num_double()) orelse return .INTERPRET_RUNTIME_ERROR;
        }
        const result = if (assign) peek(0) else Value.arrayElement(tensor, offset);
        if (assign and !assignArrayElement(result, tensor, offset)) return .INTERPRET_RUNTIME_ERROR;
        vm.stackTop = base;
        push(result);
        return .INTERPRET_OK;
    }

    const receiver = vm.stack[base + 1];
    const index = vm.stack[base + count];
    const status = if (assign) setIndexed(receiver, index, peek(0)) else getIndexed(receiver, index);
    if (status == .INTERPRET_OK) {
        const result = pop();
        vm.stackTop = base;
        push(result);
    }
    return status;
}

fn opGetMultiIndex() InterpretResult {
    return finishMultiIndex(false);
}

fn opSetMultiIndex() InterpretResult {
    return finishMultiIndex(true);
}

fn opForeachItem() InterpretResult {
    const index = pop();
    const collection = pop();
    if (!collection.is_obj_type(.OBJ_TENSOR) or collection.as_tensor().rank == 1)
        return getIndexed(collection, index);

    const tensor = collection.as_tensor();
    // The foreach compiler emits a zero-based integer index.
    if (!index.is_int() or index.as_int() < 0) {
        typedRuntimeError(error.InvalidBytecode, "INVALID_BYTECODE", "Invalid foreach array index.", .{});
        return .INTERPRET_RUNTIME_ERROR;
    }
    const item = tensor.leadingItemChecked(@intCast(index.as_int())) catch |err| {
        switch (err) {
            error.OutOfMemory => typedRuntimeError(error.OutOfMemory, "OUT_OF_MEMORY", "Could not allocate the array item.", .{}),
            error.NumberOutOfRange => typedRuntimeError(error.NumberOutOfRange, "NUMBER_OUT_OF_RANGE", "Array item dimensions exceed the addressable range.", .{}),
            error.IndexOutOfBounds => typedRuntimeError(error.IndexOutOfBounds, "INDEX_OUT_OF_BOUNDS", "Array foreach index is out of bounds.", .{}),
            else => unreachable,
        }
        return .INTERPRET_RUNTIME_ERROR;
    };
    push(Value.init_obj(@ptrCast(item)));
    return .INTERPRET_OK;
}

fn opGetIndex() InterpretResult {
    const index = pop();
    return getIndexed(pop(), index);
}

fn arrayMaskError(err: anyerror) InterpretResult {
    switch (err) {
        error.TypeMismatch => typedRuntimeError(error.TypeMismatch, "TYPE_MISMATCH", "Array mask indexing requires a Boolean mask and matching element types for assignment.", .{}),
        error.DimensionMismatch => typedRuntimeError(error.DimensionMismatch, "DIMENSION_MISMATCH", "Array mask must have the same shape as the indexed array.", .{}),
        error.AssignmentLengthMismatch => typedRuntimeError(error.DimensionMismatch, "DIMENSION_MISMATCH", "Mask assignment requires a rank-1 array with one element per selected position.", .{}),
        error.OutOfMemory => typedRuntimeError(error.OutOfMemory, "OUT_OF_MEMORY", "Could not allocate the masked array.", .{}),
        error.NumberOutOfRange => typedRuntimeError(error.NumberOutOfRange, "NUMBER_OUT_OF_RANGE", "Masked array exceeds the addressable range.", .{}),
        else => unreachable,
    }
    return .INTERPRET_RUNTIME_ERROR;
}

fn assignArrayMask(tensor: *object_h.Tensor, mask: *object_h.Tensor, value: Value) InterpretResult {
    const assignment: object_h.Tensor.MaskAssignment = if (value.is_obj_type(.OBJ_TENSOR))
        .{ .array = value.as_tensor() }
    else if (value.is_prim_num())
        .{ .float = value.as_num_double() }
    else if (value.is_bool())
        .{ .boolean = value.as_bool() }
    else
        return arrayMaskError(error.TypeMismatch);

    tensor.assignMaskChecked(mask, assignment) catch |err| return arrayMaskError(err);
    push(value);
    return .INTERPRET_OK;
}

fn getIndexed(target: Value, index: Value) InterpretResult {
    if (target.is_string()) {
        if (!index.is_int()) {
            typedRuntimeError(error.TypeMismatch, "TYPE_MISMATCH", "Index must be an integer.", .{});
            return .INTERPRET_RUNTIME_ERROR;
        }
        const str = target.as_string();
        const idx = index.as_int();
        if (idx < 0 or idx >= str.length) {
            indexBoundsError(@intCast(str.length));
            return .INTERPRET_RUNTIME_ERROR;
        }
        const char_str = copyString(@ptrCast(&str.chars[@intCast(idx)]), 1);
        push(Value.init_obj(@ptrCast(char_str)));
    } else if (target.is_obj()) {
        switch (target.as.obj.?.type) {
            .OBJ_TENSOR => {
                const tensor = target.as_tensor();
                if (index.is_obj_type(.OBJ_TENSOR)) {
                    const selected = tensor.selectChecked(index.as_tensor()) catch |err| return arrayMaskError(err);
                    push(Value.init_obj(@ptrCast(selected)));
                    return .INTERPRET_OK;
                }
                const offset = arrayIndexOffset(tensor, index) orelse return .INTERPRET_RUNTIME_ERROR;
                push(Value.arrayElement(tensor, offset));
            },
            .OBJ_RANGE => {
                const range: *ObjRange = @ptrCast(@alignCast(target.as.obj));
                if (!index.is_int()) {
                    typedRuntimeError(error.TypeMismatch, "TYPE_MISMATCH", "Index must be an integer.", .{});
                    return .INTERPRET_RUNTIME_ERROR;
                }
                push(range.index(@intCast(index.as_int())));
            },
            .OBJ_FVECTOR => {
                const vec: *FloatVector = @ptrCast(@alignCast(target.as.obj));
                if (!index.is_int()) {
                    typedRuntimeError(error.TypeMismatch, "TYPE_MISMATCH", "Index must be an integer.", .{});
                    return .INTERPRET_RUNTIME_ERROR;
                }
                var idx = index.as_int();
                if (idx < 0) {
                    idx += @as(i32, @intCast(vec.count));
                }
                if (idx < 0 or idx >= vec.count) {
                    indexBoundsError(@intCast(vec.count));
                    return .INTERPRET_RUNTIME_ERROR;
                }
                push(Value.init_double(vec.get(@intCast(idx))));
            },
            .OBJ_LINKED_LIST => {
                const list: *ObjLinkedList = @ptrCast(@alignCast(target.as.obj));
                if (!index.is_int()) {
                    typedRuntimeError(error.TypeMismatch, "TYPE_MISMATCH", "Linked list index must be an integer.", .{});
                    return .INTERPRET_RUNTIME_ERROR;
                }
                const idx = index.as_int();
                if (idx < 0 or idx >= list.count) {
                    indexBoundsError(@intCast(list.count));
                    return .INTERPRET_RUNTIME_ERROR;
                }
                push(list.get(@intCast(idx)));
            },
            .OBJ_PAIR => {
                const pair: *object_h.ObjPair = @ptrCast(@alignCast(target.as.obj));
                if (!index.is_int()) {
                    typedRuntimeError(error.TypeMismatch, "TYPE_MISMATCH", "Index must be an integer.", .{});
                    return .INTERPRET_RUNTIME_ERROR;
                }
                const idx = index.as_int();
                if (idx == 0) {
                    push(pair.key);
                } else if (idx == 1) {
                    push(pair.value);
                } else {
                    typedRuntimeError(error.IndexOutOfBounds, "INDEX_OUT_OF_BOUNDS", "Pair index out of bounds (must be 0 or 1).", .{});
                    return .INTERPRET_RUNTIME_ERROR;
                }
            },
            .OBJ_HASH_TABLE => {
                const table: *object_h.ObjHashTable = @ptrCast(@alignCast(target.as.obj));

                var key_str: *object_h.ObjString = undefined;
                if (index.is_string()) {
                    key_str = index.as_string();
                } else if (index.is_int()) {
                    // Convert integer index to string for JSON array-like behavior
                    var index_buf: [16]u8 = undefined;
                    const index_str_slice = std.fmt.bufPrint(&index_buf, "{d}", .{index.as_int()}) catch {
                        typedRuntimeError(error.VmInvariant, "VM_INVARIANT", "Failed to convert index to string.", .{});
                        return .INTERPRET_RUNTIME_ERROR;
                    };
                    key_str = object_h.copyString(index_str_slice.ptr, index_str_slice.len);
                } else {
                    typedRuntimeError(error.TypeMismatch, "TYPE_MISMATCH", "Hash table key must be a string or integer.", .{});
                    return .INTERPRET_RUNTIME_ERROR;
                }

                if (table.get(key_str)) |val| {
                    push(val);
                } else {
                    push(Value.init_nil());
                }
            },
            .OBJ_MATRIX => {
                const matrix: *object_h.Matrix = @ptrCast(@alignCast(target.as.obj));
                if (!index.is_int()) {
                    typedRuntimeError(error.TypeMismatch, "TYPE_MISMATCH", "Matrix row index must be an integer.", .{});
                    return .INTERPRET_RUNTIME_ERROR;
                }
                var row = index.as_int();

                // MufiZ now uses 0-based indexing (like most programming languages)
                // row is already 0-based, no conversion needed

                // Handle negative indices (from end)
                if (row < 0) row += @intCast(matrix.rows);

                if (row < 0 or row >= @as(i32, @intCast(matrix.rows))) {
                    typedRuntimeError(error.IndexOutOfBounds, "INDEX_OUT_OF_BOUNDS", "Matrix row index out of bounds.", .{});
                    return .INTERPRET_RUNTIME_ERROR;
                }

                // Create and return a matrix row object
                const matrix_row = object_h.MatrixRow.init(matrix, @intCast(row));
                push(Value.init_obj(@ptrCast(matrix_row)));
            },
            .OBJ_MATRIX_ROW => {
                const matrix_row: *object_h.MatrixRow = @ptrCast(@alignCast(target.as.obj));
                if (!index.is_int()) {
                    typedRuntimeError(error.TypeMismatch, "TYPE_MISMATCH", "Matrix column index must be an integer.", .{});
                    return .INTERPRET_RUNTIME_ERROR;
                }
                var col = index.as_int();

                // MufiZ now uses 0-based indexing (like most programming languages)
                // col is already 0-based, no conversion needed

                // Handle negative indices (from end)
                if (col < 0) col += @intCast(matrix_row.matrix.cols);

                if (col < 0 or col >= @as(i32, @intCast(matrix_row.matrix.cols))) {
                    typedRuntimeError(error.IndexOutOfBounds, "INDEX_OUT_OF_BOUNDS", "Matrix column index out of bounds.", .{});
                    return .INTERPRET_RUNTIME_ERROR;
                }

                const element = matrix_row.get(@intCast(col));
                push(Value.init_double(element));
            },
            else => {
                typedRuntimeError(error.TypeMismatch, "TYPE_MISMATCH", "Operand must be a string, range, array, linked list, pair, or matrix (got {any}).", .{target.as.obj.?.type});
                return .INTERPRET_RUNTIME_ERROR;
            },
        }
    } else {
        typedRuntimeError(error.TypeMismatch, "TYPE_MISMATCH", "Operand must be a string or range (got {any}).", .{target.type});
        return .INTERPRET_RUNTIME_ERROR;
    }
    return .INTERPRET_OK;
}

fn opSlice() InterpretResult {
    const end = pop();
    const start = pop();
    const target = pop();

    if (target.is_obj_type(.OBJ_TENSOR))
        return sliceArray(target.as_tensor(), &.{start}, &.{end});

    if (target.is_string()) {
        if (!start.is_int() or !end.is_int()) {
            typedRuntimeError(error.TypeMismatch, "TYPE_MISMATCH", "Slice indices must be integers.", .{});
            return .INTERPRET_RUNTIME_ERROR;
        }
        const str = target.as_string();
        const s = start.as_int();
        const e = end.as_int();

        if (s < 0 or e > str.length or s > e) {
            typedRuntimeError(error.IndexOutOfBounds, "INDEX_OUT_OF_BOUNDS", "Invalid slice indices.", .{});
            return .INTERPRET_RUNTIME_ERROR;
        }

        const char_str = copyString(@ptrCast(&str.chars[@intCast(s)]), @intCast(e - s));
        push(Value.init_obj(@ptrCast(char_str)));
    } else if (target.is_obj() and target.as.obj.?.type == .OBJ_FVECTOR) {
        const vec: *FloatVector = @ptrCast(@alignCast(target.as.obj));
        if (!start.is_int() or !end.is_int()) {
            typedRuntimeError(error.TypeMismatch, "TYPE_MISMATCH", "Slice indices must be integers.", .{});
            return .INTERPRET_RUNTIME_ERROR;
        }
        var s = start.as_int();
        var e = end.as_int();

        if (s < 0) s += @as(i32, @intCast(vec.count));
        if (e < 0) e += @as(i32, @intCast(vec.count));

        if (s < 0 or e >= vec.count or s > e) {
            typedRuntimeError(error.IndexOutOfBounds, "INDEX_OUT_OF_BOUNDS", "Invalid slice indices.", .{});
            return .INTERPRET_RUNTIME_ERROR;
        }
        const new_vec = vec.slice(@intCast(s), @intCast(e));
        push(Value.init_obj(@ptrCast(new_vec)));
    } else {
        typedRuntimeError(error.TypeMismatch, "TYPE_MISMATCH", "Operand must be a string or vector.", .{});
        return .INTERPRET_RUNTIME_ERROR;
    }
    return .INTERPRET_OK;
}

fn opRange() InterpretResult {
    const end = pop();
    const start = pop();

    if (!start.is_int() or !end.is_int()) {
        typedRuntimeError(error.TypeMismatch, "TYPE_MISMATCH", "Range operands must be integers.", .{});
        return .INTERPRET_RUNTIME_ERROR;
    }

    const range = ObjRange.init(@intCast(start.as_int()), @intCast(end.as_int()), false);
    push(Value.init_obj(@ptrCast(range)));
    return .INTERPRET_OK;
}

fn opRangeInclusive() InterpretResult {
    const end = pop();
    const start = pop();

    if (!start.is_int() or !end.is_int()) {
        typedRuntimeError(error.TypeMismatch, "TYPE_MISMATCH", "Range operands must be integers.", .{});
        return .INTERPRET_RUNTIME_ERROR;
    }

    const range = ObjRange.init(@intCast(start.as_int()), @intCast(end.as_int()), true);
    push(Value.init_obj(@ptrCast(range)));
    return .INTERPRET_OK;
}

fn opPair() InterpretResult {
    const value = pop();
    const key = pop();
    const pair = object_h.ObjPair.create(key, value);
    push(Value.init_obj(@ptrCast(pair)));
    return .INTERPRET_OK;
}

fn opCheckRange() InterpretResult {
    const value = pop();
    const range_val = pop();

    if (!range_val.is_obj() or range_val.as.obj.?.type != .OBJ_RANGE) {
        typedRuntimeError(error.TypeMismatch, "TYPE_MISMATCH", "Expected range operand.", .{});
        return .INTERPRET_RUNTIME_ERROR;
    }

    const range: *ObjRange = @ptrCast(@alignCast(range_val.as.obj));
    push(Value.init_bool(range.equals(value)));
    return .INTERPRET_OK;
}

fn opIsRange() InterpretResult {
    const value = peek(0);
    push(Value.init_bool(value.is_obj() and value.as.obj.?.type == .OBJ_RANGE));
    return .INTERPRET_OK;
}

fn opGetRangeLength() InterpretResult {
    const value = pop();
    if (!value.is_obj() or value.as.obj.?.type != .OBJ_RANGE) {
        typedRuntimeError(error.TypeMismatch, "TYPE_MISMATCH", "Expected range operand.", .{});
        return .INTERPRET_RUNTIME_ERROR;
    }
    const range: *ObjRange = @ptrCast(@alignCast(value.as.obj));
    push(range.get_length());
    return .INTERPRET_OK;
}

fn opSetIndex() InterpretResult {
    const value = pop();
    const index = pop();
    return setIndexed(pop(), index, value);
}

fn assignArrayElement(value: Value, tensor: *object_h.Tensor, offset: usize) bool {
    value.setArrayElement(tensor, offset) catch {
        typedRuntimeError(error.TypeMismatch, "TYPE_MISMATCH", "Array assignment needs a value matching the array's element type.", .{});
        return false;
    };
    return true;
}

fn setIndexed(target: Value, index: Value, value: Value) InterpretResult {
    if (target.is_obj()) {
        switch (target.as.obj.?.type) {
            .OBJ_TENSOR => {
                const tensor = target.as_tensor();
                if (index.is_obj_type(.OBJ_TENSOR))
                    return assignArrayMask(tensor, index.as_tensor(), value);
                const offset = arrayIndexOffset(tensor, index) orelse return .INTERPRET_RUNTIME_ERROR;
                if (!assignArrayElement(value, tensor, offset)) return .INTERPRET_RUNTIME_ERROR;
                push(value);
            },
            .OBJ_FVECTOR => {
                const vec: *FloatVector = @ptrCast(@alignCast(target.as.obj));
                if (!index.is_int()) {
                    typedRuntimeError(error.TypeMismatch, "TYPE_MISMATCH", "Index must be an integer.", .{});
                    return .INTERPRET_RUNTIME_ERROR;
                }
                var idx = index.as_int();
                if (idx < 0) {
                    idx += @as(i32, @intCast(vec.count));
                }
                if (idx < 0 or idx >= vec.count) {
                    indexBoundsError(@intCast(vec.count));
                    return .INTERPRET_RUNTIME_ERROR;
                }
                if (!value.is_prim_num()) {
                    typedRuntimeError(error.TypeMismatch, "TYPE_MISMATCH", "Value must be a number.", .{});
                    return .INTERPRET_RUNTIME_ERROR;
                }
                vec.set(@intCast(idx), value.as_num_double());
                push(value);
            },
            .OBJ_HASH_TABLE => {
                const table: *object_h.ObjHashTable = @ptrCast(@alignCast(target.as.obj));

                var key_str: *object_h.ObjString = undefined;
                if (index.is_string()) {
                    key_str = index.as_string();
                } else if (index.is_int()) {
                    // Convert integer index to string for JSON array-like behavior
                    var index_buf: [16]u8 = undefined;
                    const index_str_slice = std.fmt.bufPrint(&index_buf, "{d}", .{index.as_int()}) catch {
                        typedRuntimeError(error.VmInvariant, "VM_INVARIANT", "Failed to convert index to string.", .{});
                        return .INTERPRET_RUNTIME_ERROR;
                    };
                    key_str = object_h.copyString(index_str_slice.ptr, index_str_slice.len);
                } else {
                    typedRuntimeError(error.TypeMismatch, "TYPE_MISMATCH", "Hash table key must be a string or integer.", .{});
                    return .INTERPRET_RUNTIME_ERROR;
                }

                _ = table.put(key_str, value);
                push(value);
            },
            .OBJ_MATRIX_ROW => {
                const matrix_row: *object_h.MatrixRow = @ptrCast(@alignCast(target.as.obj));
                if (!index.is_int()) {
                    typedRuntimeError(error.TypeMismatch, "TYPE_MISMATCH", "Matrix column index must be an integer.", .{});
                    return .INTERPRET_RUNTIME_ERROR;
                }
                if (!value.is_prim_num()) {
                    typedRuntimeError(error.TypeMismatch, "TYPE_MISMATCH", "Matrix elements must be numbers.", .{});
                    return .INTERPRET_RUNTIME_ERROR;
                }
                var col = index.as_int();

                // MufiZ now uses 0-based indexing (like most programming languages)
                // col is already 0-based, no conversion needed

                // Handle negative indices (from end)
                if (col < 0) col += @intCast(matrix_row.matrix.cols);

                if (col < 0 or col >= @as(i32, @intCast(matrix_row.matrix.cols))) {
                    typedRuntimeError(error.IndexOutOfBounds, "INDEX_OUT_OF_BOUNDS", "Matrix column index out of bounds.", .{});
                    return .INTERPRET_RUNTIME_ERROR;
                }

                const val = @as(f64, @floatCast(value.as_num_double()));
                matrix_row.set(@intCast(col), val);
                push(value);
            },
            else => {
                typedRuntimeError(error.TypeMismatch, "TYPE_MISMATCH", "Object does not support index assignment.", .{});
                return .INTERPRET_RUNTIME_ERROR;
            },
        }
    } else {
        typedRuntimeError(error.TypeMismatch, "TYPE_MISMATCH", "Operand must be an object.", .{});
        return .INTERPRET_RUNTIME_ERROR;
    }
    return .INTERPRET_OK;
}

fn opDup() InterpretResult {
    push(peek(0));
    return .INTERPRET_OK;
}

fn opInt() InterpretResult {
    const frame = vm.currentFrame.?;
    const constant_index = frame.ip[0];
    frame.ip += 1;
    const constant = getConstant(frame, constant_index) orelse {
        typedRuntimeError(error.InvalidBytecode, "INVALID_BYTECODE", "Invalid constant index.", .{});
        return .INTERPRET_RUNTIME_ERROR;
    };
    push(constant);
    return .INTERPRET_OK;
}

fn opHashTable() InterpretResult {
    const table = object_h.ObjHashTable.init();
    push(Value.init_obj(@ptrCast(table)));
    return .INTERPRET_OK;
}

fn opAddEntry() InterpretResult {
    const value = pop();
    const key = pop();
    const table_val = peek(0);

    if (!table_val.is_obj() or table_val.as.obj.?.type != .OBJ_HASH_TABLE) {
        typedRuntimeError(error.VmInvariant, "VM_INVARIANT", "Expected hash table.", .{});
        return .INTERPRET_RUNTIME_ERROR;
    }

    const table: *object_h.ObjHashTable = @ptrCast(@alignCast(table_val.as.obj));
    if (key.is_string()) {
        _ = table.put(key.as_string(), value);
    } else {
        typedRuntimeError(error.TypeMismatch, "TYPE_MISMATCH", "Hash table keys must be strings.", .{});
        return .INTERPRET_RUNTIME_ERROR;
    }
    return .INTERPRET_OK;
}

fn opToString() InterpretResult {
    const value = pop();
    if (value.is_string()) {
        push(value);
    } else if (value.is_obj() and value.as.obj.?.type == .OBJ_RANGE) {
        const range: *ObjRange = @ptrCast(@alignCast(value.as.obj));
        push(range.toString());
    } else {
        // Fallback for other types if needed, or error
        typedRuntimeError(error.InvalidConversion, "INVALID_CONVERSION", "Cannot convert to string.", .{});
        return .INTERPRET_RUNTIME_ERROR;
    }
    return .INTERPRET_OK;
}

fn opBreak() InterpretResult {
    // Should be handled by compiler emitting jumps
    return .INTERPRET_OK;
}

fn opContinue() InterpretResult {
    // Should be handled by compiler emitting jumps
    return .INTERPRET_OK;
}

fn opFVector() InterpretResult {
    const frame = vm.currentFrame.?;
    const count = frame.ip[0];
    frame.ip += 1;

    const vector = FloatVector.init(count);
    var i: i32 = @intCast(count);
    while (i > 0) : (i -= 1) {
        const val = peek(@intCast(i - 1));
        if (val.is_prim_num()) {
            vector.push(@floatCast(val.as_num_double()));
        } else {
            vector.push(0.0);
        }
    }
    vm.stackTop -= @intCast(count);
    push(Value.init_obj(@ptrCast(vector)));
    return .INTERPRET_OK;
}

fn opMatrix() InterpretResult {
    const frame = vm.currentFrame.?;
    const rows = frame.ip[0];
    const cols = frame.ip[1];
    frame.ip += 2;

    const matrix = Matrix.init(rows, cols);

    // Pop values from stack in reverse order (last pushed = first row)
    const total_elements = rows * cols;
    var i: usize = 0;
    while (i < total_elements) {
        const val = peek(@intCast(total_elements - 1 - i));
        if (val.is_prim_num()) {
            const row = i / cols;
            const col = i % cols;
            matrix.set(row, col, @floatCast(val.as_num_double()));
        } else {
            const row = i / cols;
            const col = i % cols;
            matrix.set(row, col, 0.0);
        }
        i += 1;
    }

    vm.stackTop -= total_elements;
    push(Value.init_obj(@ptrCast(matrix)));
    return .INTERPRET_OK;
}

fn opUnknown() InterpretResult {
    const frame = vm.currentFrame.?;
    const instruction = (frame.ip - 1)[0];
    typedRuntimeError(error.InvalidBytecode, "INVALID_BYTECODE", "Unknown opcode: {d}", .{instruction});
    return .INTERPRET_RUNTIME_ERROR;
}

// Import opcode handlers
fn opImportModule() InterpretResult {
    const frame = vm.currentFrame.?;
    const name_constant = frame.ip[0];
    frame.ip += 1;

    // Validate constant index
    if (name_constant >= frame.closure.function.chunk.constants.count) {
        typedRuntimeError(error.InvalidBytecode, "INVALID_BYTECODE", "Invalid constant index for module name", .{});
        return .INTERPRET_RUNTIME_ERROR;
    }

    const name_value = frame.closure.function.chunk.constants.values[@intCast(name_constant)];

    // Validate that the value is an object string
    if (name_value.type != .VAL_OBJ) {
        typedRuntimeError(error.InvalidBytecode, "INVALID_BYTECODE", "Module name must be a string", .{});
        return .INTERPRET_RUNTIME_ERROR;
    }

    const name_obj = name_value.as.obj;
    if (!isObjType(name_value, .OBJ_STRING)) {
        typedRuntimeError(error.InvalidBytecode, "INVALID_BYTECODE", "Module name must be a string", .{});
        return .INTERPRET_RUNTIME_ERROR;
    }

    const name_str = @as(*ObjString, @ptrCast(@alignCast(name_obj)));
    const module_name = name_str.chars[0..@intCast(name_str.length)];

    const registry = @import("module_registry.zig");

    // Determine if it's a builtin or user module for snapshotting
    const is_builtin = registry.isBuiltInModule(module_name);

    // Use GPA for temporary snapshot structures
    const allocator = mem_utils.getAllocator();

    var snapshot: ?std.StringHashMap(void) = null;
    if (!is_builtin) {
        snapshot = snapshotGlobals(allocator) catch null;
    }
    defer if (snapshot) |*s| s.deinit();

    registry.loadModule(module_name) catch |err| {
        reportModuleLoadFailure(err, "Failed to load module '{s}'", .{module_name});
        return .INTERPRET_RUNTIME_ERROR;
    };

    // Create a module object and register it as a global
    const module_obj = object_h.newModule(name_str);

    var new_globals: ?std.StringHashMap(Value) = null;
    if (snapshot) |s| {
        new_globals = getGlobalsSince(allocator, s) catch null;
    }
    defer if (new_globals) |*ng| {
        // Only free the map structure, not the values (they are in VM)
        ng.deinit();
    };

    // Populate the module with its members (constants and functions)
    registry.populateModuleMembers(module_obj, module_name, new_globals) catch {
        typedRuntimeError(error.OutOfMemory, "OUT_OF_MEMORY", "Failed to populate module '{s}'", .{module_name});
        return .INTERPRET_RUNTIME_ERROR;
    };

    // Define the module as a global variable with the module name
    const module_value = Value{
        .type = .VAL_OBJ,
        .as = .{ .obj = @ptrCast(@alignCast(module_obj)) },
    };
    _ = table_h.tableSetProtected(&vm.globals, name_str, module_value, true);

    return .INTERPRET_OK;
}

const ActiveImport = struct {
    caller: ?*const ActiveImport,
    site: execution.StackFrame,
};

var active_import: ?*const ActiveImport = null;

fn opImportFile() InterpretResult {
    const frame = vm.currentFrame.?;
    const path_constant = frame.ip[0];
    frame.ip += 1;

    // Validate constant index
    if (path_constant >= frame.closure.function.chunk.constants.count) {
        typedRuntimeError(error.InvalidBytecode, "INVALID_BYTECODE", "Invalid constant index for file path", .{});
        return .INTERPRET_RUNTIME_ERROR;
    }

    const path_value = frame.closure.function.chunk.constants.values[@intCast(path_constant)];

    // Validate that the value is an object string
    if (path_value.type != .VAL_OBJ) {
        typedRuntimeError(error.InvalidBytecode, "INVALID_BYTECODE", "File path must be a string", .{});
        return .INTERPRET_RUNTIME_ERROR;
    }

    const path_obj = path_value.as.obj;
    if (!isObjType(path_value, .OBJ_STRING)) {
        typedRuntimeError(error.InvalidBytecode, "INVALID_BYTECODE", "File path must be a string", .{});
        return .INTERPRET_RUNTIME_ERROR;
    }

    const path_str = @as(*ObjString, @ptrCast(@alignCast(path_obj)));
    const file_path = path_str.chars[0..@intCast(path_str.length)];

    // Get current function's source file to use as base for relative imports
    const current_file_obj = frame.closure.function.source_file;
    const base_path = if (current_file_obj) |obj| obj.chars[0..obj.length] else null;

    const instruction = @intFromPtr(frame.ip) - @intFromPtr(frame.closure.function.chunk.code) - 1;
    const import_site: ActiveImport = .{
        .caller = active_import,
        .site = .{
            .path = base_path,
            .line = if (frame.closure.function.chunk.lines) |lines| @intCast(lines[instruction]) else null,
        },
    };
    active_import = &import_site;
    defer active_import = import_site.caller;

    const registry = @import("module_registry.zig");
    registry.loadFileWithBase(file_path, base_path) catch |err| {
        if (err == error.CompileError) {
            if (execution.active) |context| {
                var sites: [32]execution.StackFrame = undefined;
                var count: usize = 0;
                var caller = active_import;
                while (caller) |entry| : (caller = entry.caller) {
                    if (count == sites.len) {
                        context.truncated = true;
                        break;
                    }
                    sites[count] = entry.site;
                    count += 1;
                }
                context.attachImportSites(sites[0..count]);
            }
        }
        reportModuleLoadFailure(err, "Failed to load file '{s}'", .{file_path});
        return .INTERPRET_RUNTIME_ERROR;
    };

    return .INTERPRET_OK;
}

fn opImportFileAs() InterpretResult {
    const frame = vm.currentFrame.?;
    const path_constant = frame.ip[0];
    const alias_constant = frame.ip[1];
    frame.ip += 2;

    // Validate constant indices
    if (path_constant >= frame.closure.function.chunk.constants.count or
        alias_constant >= frame.closure.function.chunk.constants.count)
    {
        typedRuntimeError(error.InvalidBytecode, "INVALID_BYTECODE", "Invalid constant index for file import", .{});
        return .INTERPRET_RUNTIME_ERROR;
    }

    const path_value = frame.closure.function.chunk.constants.values[@intCast(path_constant)];
    const alias_value = frame.closure.function.chunk.constants.values[@intCast(alias_constant)];

    // Validate path is a string
    if (path_value.type != .VAL_OBJ or !isObjType(path_value, .OBJ_STRING)) {
        typedRuntimeError(error.InvalidBytecode, "INVALID_BYTECODE", "File path must be a string", .{});
        return .INTERPRET_RUNTIME_ERROR;
    }

    // Validate alias is a string
    if (alias_value.type != .VAL_OBJ or !isObjType(alias_value, .OBJ_STRING)) {
        typedRuntimeError(error.InvalidBytecode, "INVALID_BYTECODE", "Module alias must be a string", .{});
        return .INTERPRET_RUNTIME_ERROR;
    }

    const path_str = @as(*ObjString, @ptrCast(@alignCast(path_value.as.obj)));
    const alias_str = @as(*ObjString, @ptrCast(@alignCast(alias_value.as.obj)));

    const registry = @import("module_registry.zig");

    // Create a module object and populate it with only public globals from the last import
    const module_obj = object_h.newModule(path_str);

    if (registry.last_import_globals) |globals| {
        var iter = globals.iterator();
        while (iter.next()) |entry| {
            const name = entry.key_ptr.*;
            const value = entry.value_ptr.*;

            module_obj.setMember(name, value) catch {
                typedRuntimeError(error.OutOfMemory, "OUT_OF_MEMORY", "Failed to populate module member '{s}'", .{name});
                return .INTERPRET_RUNTIME_ERROR;
            };
        }
    }

    // Register the module under the alias name
    const module_value = Value{
        .type = .VAL_OBJ,
        .as = .{ .obj = @ptrCast(@alignCast(module_obj)) },
    };
    _ = table_h.tableSetProtected(&vm.globals, alias_str, module_value, true);
    const slot = getGlobalSlot(alias_str);
    writeGlobalSlot(slot, module_value);

    return .INTERPRET_OK;
}

fn reportMissingNamedImport(
    candidate: ?[]const u8,
    comptime format: []const u8,
    args: anytype,
) void {
    if (execution.active != null) {
        if (candidate) |name| {
            var buffer: [1024]u8 = undefined;
            const message = std.fmt.bufPrint(&buffer, format, args) catch "Import not found.";
            const suggestion: execution.Suggestion = .{ .message = "Did you mean this public export?", .fix = name };
            _ = captureRuntimeDiagnosticWithSuggestions(error.ModuleMemberNotFound, "MODULE_MEMBER_NOT_FOUND", message, &.{suggestion});
            resetStack();
            return;
        }
    }
    typedRuntimeError(error.ModuleMemberNotFound, "MODULE_MEMBER_NOT_FOUND", format, args);
}

fn closestFileExport(name: []const u8, globals: std.StringHashMap(Value)) ?[]const u8 {
    var best = errors.NameMatch.init(name);
    const entries = vm.publicGlobals.entries orelse return null;
    for (entries[0..@intCast(vm.publicGlobals.capacity)]) |entry| {
        const key = entry.key orelse continue;
        if (entry.deleted) continue;
        const candidate = zstr(key);
        if (globals.contains(candidate)) best.consider(candidate);
    }
    return best.closest;
}

fn opFromImportFile() InterpretResult {
    const frame = vm.currentFrame.?;
    const path_constant = frame.ip[0];
    const func_constant = frame.ip[1];
    frame.ip += 2;

    // Validate constant indices
    if (path_constant >= frame.closure.function.chunk.constants.count or
        func_constant >= frame.closure.function.chunk.constants.count)
    {
        typedRuntimeError(error.InvalidBytecode, "INVALID_BYTECODE", "Invalid constant index for import", .{});
        return .INTERPRET_RUNTIME_ERROR;
    }

    const path_value = frame.closure.function.chunk.constants.values[@intCast(path_constant)];
    if (path_value.type != .VAL_OBJ or !isObjType(path_value, .OBJ_STRING)) {
        typedRuntimeError(error.InvalidBytecode, "INVALID_BYTECODE", "File path must be a string", .{});
        return .INTERPRET_RUNTIME_ERROR;
    }

    const func_value = frame.closure.function.chunk.constants.values[@intCast(func_constant)];
    if (func_value.type != .VAL_OBJ or !isObjType(func_value, .OBJ_STRING)) {
        typedRuntimeError(error.InvalidBytecode, "INVALID_BYTECODE", "Function name must be a string", .{});
        return .INTERPRET_RUNTIME_ERROR;
    }

    const func_str = @as(*ObjString, @ptrCast(@alignCast(func_value.as.obj)));
    const func_name = func_str.chars[0..@intCast(func_str.length)];

    const registry = @import("module_registry.zig");

    // Check if the requested name exists in the last imported symbols and is public
    var found = false;
    if (registry.last_import_globals) |globals| {
        if (globals.get(func_name)) |_| {
            found = true;
            if (!isPublicGlobal(func_str)) {
                const path_str = @as(*ObjString, @ptrCast(@alignCast(path_value.as.obj)));
                const file_path = path_str.chars[0..@intCast(path_str.length)];
                typedRuntimeError(error.PrivateExport, "PRIVATE_EXPORT", "'{s}' is not a public export of '{s}'", .{ func_name, file_path });
                return .INTERPRET_RUNTIME_ERROR;
            }
        }
    }

    if (!found) {
        const path_str = @as(*ObjString, @ptrCast(@alignCast(path_value.as.obj)));
        const file_path = path_str.chars[0..@intCast(path_str.length)];
        const candidate = if (execution.active != null)
            if (registry.last_import_globals) |globals| closestFileExport(func_name, globals) else null
        else
            null;
        reportMissingNamedImport(candidate, "'{s}' not found in '{s}'", .{ func_name, file_path });
        return .INTERPRET_RUNTIME_ERROR;
    }

    return .INTERPRET_OK;
}

fn opImportSpecific() InterpretResult {
    const frame = vm.currentFrame.?;
    const module_constant = frame.ip[0];
    const func_constant = frame.ip[1];
    frame.ip += 2;

    // Validate constant indices
    if (module_constant >= frame.closure.function.chunk.constants.count or
        func_constant >= frame.closure.function.chunk.constants.count)
    {
        typedRuntimeError(error.InvalidBytecode, "INVALID_BYTECODE", "Invalid constant index for import", .{});
        return .INTERPRET_RUNTIME_ERROR;
    }

    const module_value = frame.closure.function.chunk.constants.values[@intCast(module_constant)];

    // Validate module name is a string
    if (module_value.type != .VAL_OBJ or !isObjType(module_value, .OBJ_STRING)) {
        typedRuntimeError(error.InvalidBytecode, "INVALID_BYTECODE", "Module name must be a string", .{});
        return .INTERPRET_RUNTIME_ERROR;
    }

    const module_obj = module_value.as.obj;
    const module_str = @as(*ObjString, @ptrCast(@alignCast(module_obj)));
    const module_name = module_str.chars[0..@intCast(module_str.length)];

    const func_value = frame.closure.function.chunk.constants.values[@intCast(func_constant)];

    // Validate function name is a string
    if (func_value.type != .VAL_OBJ or !isObjType(func_value, .OBJ_STRING)) {
        typedRuntimeError(error.InvalidBytecode, "INVALID_BYTECODE", "Function name must be a string", .{});
        return .INTERPRET_RUNTIME_ERROR;
    }

    const func_obj = func_value.as.obj;
    const func_str = @as(*ObjString, @ptrCast(@alignCast(func_obj)));
    const func_name = func_str.chars[0..@intCast(func_str.length)];

    const registry = @import("module_registry.zig");
    registry.loadSpecificFunction(module_name, func_name) catch |err| {
        if (err == error.ModuleMemberNotFound and execution.active != null) {
            var best = errors.NameMatch.init(func_name);
            for (@import("stdlib_core.zig").getGlobalRegistry().functions.items) |function| {
                if (std.mem.eql(u8, function.module, module_name)) best.consider(function.name);
            }
            reportMissingNamedImport(best.closest, "Failed to import '{s}' from '{s}' ({s})", .{ func_name, module_name, @errorName(err) });
        } else {
            reportModuleLoadFailure(err, "Failed to import '{s}' from '{s}'", .{ func_name, module_name });
        }
        return .INTERPRET_RUNTIME_ERROR;
    };

    return .INTERPRET_OK;
}

fn opImportModuleAs() InterpretResult {
    const frame = vm.currentFrame.?;
    const name_constant = frame.ip[0];
    const alias_constant = frame.ip[1];
    frame.ip += 2;

    // Validate constant indices
    if (name_constant >= frame.closure.function.chunk.constants.count or
        alias_constant >= frame.closure.function.chunk.constants.count)
    {
        typedRuntimeError(error.InvalidBytecode, "INVALID_BYTECODE", "Invalid constant index for module import", .{});
        return .INTERPRET_RUNTIME_ERROR;
    }

    const name_value = frame.closure.function.chunk.constants.values[@intCast(name_constant)];
    const alias_value = frame.closure.function.chunk.constants.values[@intCast(alias_constant)];

    // Validate that both values are object strings
    if (name_value.type != .VAL_OBJ or !isObjType(name_value, .OBJ_STRING)) {
        typedRuntimeError(error.InvalidBytecode, "INVALID_BYTECODE", "Module name must be a string", .{});
        return .INTERPRET_RUNTIME_ERROR;
    }

    if (alias_value.type != .VAL_OBJ or !isObjType(alias_value, .OBJ_STRING)) {
        typedRuntimeError(error.InvalidBytecode, "INVALID_BYTECODE", "Module alias must be a string", .{});
        return .INTERPRET_RUNTIME_ERROR;
    }

    const name_str = @as(*ObjString, @ptrCast(@alignCast(name_value.as.obj)));
    const alias_str = @as(*ObjString, @ptrCast(@alignCast(alias_value.as.obj)));
    const module_name = name_str.chars[0..@intCast(name_str.length)];

    const registry = @import("module_registry.zig");
    registry.loadModule(module_name) catch |err| {
        reportModuleLoadFailure(err, "Failed to load module '{s}'", .{module_name});
        return .INTERPRET_RUNTIME_ERROR;
    };

    // Create a module object and register it with the alias name
    const module_obj = object_h.newModule(name_str);

    // Populate the module with its members (constants and functions)
    registry.populateModuleMembers(module_obj, module_name, null) catch {
        typedRuntimeError(error.OutOfMemory, "OUT_OF_MEMORY", "Failed to populate module '{s}'", .{module_name});
        return .INTERPRET_RUNTIME_ERROR;
    };

    // Define the module as a global variable with the alias name
    const module_value = Value{
        .type = .VAL_OBJ,
        .as = .{ .obj = @ptrCast(@alignCast(module_obj)) },
    };
    _ = table_h.tableSetProtected(&vm.globals, alias_str, module_value, true);
    const slot = getGlobalSlot(alias_str);
    writeGlobalSlot(slot, module_value);

    return .INTERPRET_OK;
}

fn opSymbol() InterpretResult {
    const frame = vm.currentFrame.?;
    const constant_index = frame.ip[0];
    frame.ip += 1;
    const constant = getConstant(frame, constant_index) orelse {
        typedRuntimeError(error.InvalidBytecode, "INVALID_BYTECODE", "Invalid constant index.", .{});
        return .INTERPRET_RUNTIME_ERROR;
    };

    if (constant.type != .VAL_OBJ or !isObjType(constant, .OBJ_STRING)) {
        typedRuntimeError(error.InvalidBytecode, "INVALID_BYTECODE", "Symbol name must be a string.", .{});
        return .INTERPRET_RUNTIME_ERROR;
    }

    const symbol_obj = object_h.newSymbol(constant.as_string());
    push(Value{ .type = .VAL_OBJ, .as = .{ .obj = @ptrCast(@alignCast(symbol_obj)) } });
    return .INTERPRET_OK;
}

const jumpTable = blk: {
    var table: [256]OpHandler = undefined;
    for (0..256) |i| {
        table[i] = opUnknown;
    }
    // Visibility opcodes (94-97)
    table[@intFromEnum(OpCode.OP_DEFINE_PUBLIC_GLOBAL)] = opDefinePublicGlobal;
    table[@intFromEnum(OpCode.OP_DEFINE_PUBLIC_CONST_GLOBAL)] = opDefinePublicConstGlobal;
    table[@intFromEnum(OpCode.OP_IMPORT_FILE_AS)] = opImportFileAs;
    table[@intFromEnum(OpCode.OP_FROM_IMPORT_FILE)] = opFromImportFile;

    table[@intFromEnum(OpCode.OP_CONSTANT)] = opConstant;
    table[@intFromEnum(OpCode.OP_NIL)] = opNil;
    table[@intFromEnum(OpCode.OP_TRUE)] = opTrue;
    table[@intFromEnum(OpCode.OP_FALSE)] = opFalse;
    table[@intFromEnum(OpCode.OP_POP)] = opPop;
    table[@intFromEnum(OpCode.OP_GET_LOCAL)] = opGetLocal;
    table[@intFromEnum(OpCode.OP_SET_LOCAL)] = opSetLocal;
    table[@intFromEnum(OpCode.OP_GET_GLOBAL)] = opGetGlobal;
    table[@intFromEnum(OpCode.OP_DEFINE_GLOBAL)] = opDefineGlobal;
    table[@intFromEnum(OpCode.OP_DEFINE_CONST_GLOBAL)] = opDefineConstGlobal;
    table[@intFromEnum(OpCode.OP_SET_GLOBAL)] = opSetGlobal;
    table[@intFromEnum(OpCode.OP_GET_UPVALUE)] = opGetUpvalue;
    table[@intFromEnum(OpCode.OP_SET_UPVALUE)] = opSetUpvalue;
    table[@intFromEnum(OpCode.OP_GET_PROPERTY)] = opGetProperty;
    table[@intFromEnum(OpCode.OP_SET_PROPERTY)] = opSetProperty;
    table[@intFromEnum(OpCode.OP_GET_SUPER)] = opGetSuper;
    table[@intFromEnum(OpCode.OP_EQUAL)] = opEqual;
    table[@intFromEnum(OpCode.OP_COMPARE_EQUAL)] = opCompareEqual;
    table[@intFromEnum(OpCode.OP_NOT_EQUAL)] = opNotEqual;
    table[@intFromEnum(OpCode.OP_LESS_EQUAL)] = opLessEqual;
    table[@intFromEnum(OpCode.OP_GREATER)] = opGreater;
    table[@intFromEnum(OpCode.OP_LESS)] = opLess;
    table[@intFromEnum(OpCode.OP_GREATER_EQUAL)] = opGreaterEqual;
    table[@intFromEnum(OpCode.OP_ADD)] = opAdd;
    table[@intFromEnum(OpCode.OP_SUBTRACT)] = opSubtract;
    table[@intFromEnum(OpCode.OP_MULTIPLY)] = opMultiply;
    table[@intFromEnum(OpCode.OP_DIVIDE)] = opDivide;
    table[@intFromEnum(OpCode.OP_MODULO)] = opModulo;
    table[@intFromEnum(OpCode.OP_EXPONENT)] = opExponent;
    table[@intFromEnum(OpCode.OP_BAND)] = opBand;
    table[@intFromEnum(OpCode.OP_BOR)] = opBor;
    table[@intFromEnum(OpCode.OP_BXOR)] = opBxor;
    table[@intFromEnum(OpCode.OP_BNOT)] = opBnot;
    table[@intFromEnum(OpCode.OP_SHL)] = opShl;
    table[@intFromEnum(OpCode.OP_SHR)] = opShr;
    table[@intFromEnum(OpCode.OP_NOT)] = opNot;
    table[@intFromEnum(OpCode.OP_NEGATE)] = opNegate;
    table[@intFromEnum(OpCode.OP_PRINT)] = opPrint;
    table[@intFromEnum(OpCode.OP_JUMP)] = opJump;
    table[@intFromEnum(OpCode.OP_JUMP_IF_FALSE)] = opJumpIfFalse;
    table[@intFromEnum(OpCode.OP_LOOP)] = opLoop;
    table[@intFromEnum(OpCode.OP_CALL)] = opCall;
    table[@intFromEnum(OpCode.OP_TAIL_CALL)] = opTailCall;
    table[@intFromEnum(OpCode.OP_INVOKE)] = opInvoke;
    table[@intFromEnum(OpCode.OP_SUPER_INVOKE)] = opSuperInvoke;
    table[@intFromEnum(OpCode.OP_CLOSURE)] = opClosure;
    table[@intFromEnum(OpCode.OP_CLOSE_UPVALUE)] = opCloseUpvalue;
    table[@intFromEnum(OpCode.OP_RETURN)] = opReturn;
    table[@intFromEnum(OpCode.OP_CLASS)] = opClass;
    table[@intFromEnum(OpCode.OP_INHERIT)] = opInherit;
    table[@intFromEnum(OpCode.OP_METHOD)] = opMethod;
    table[@intFromEnum(OpCode.OP_LENGTH)] = opLength;
    table[@intFromEnum(OpCode.OP_GET_INDEX)] = opGetIndex;
    table[@intFromEnum(OpCode.OP_FOREACH_ITEM)] = opForeachItem;
    table[@intFromEnum(OpCode.OP_SLICE)] = opSlice;
    table[@intFromEnum(OpCode.OP_RANGE)] = opRange;
    table[@intFromEnum(OpCode.OP_RANGE_INCLUSIVE)] = opRangeInclusive;
    table[@intFromEnum(OpCode.OP_PAIR)] = opPair;
    table[@intFromEnum(OpCode.OP_CHECK_RANGE)] = opCheckRange;
    table[@intFromEnum(OpCode.OP_IS_RANGE)] = opIsRange;
    table[@intFromEnum(OpCode.OP_GET_RANGE_LENGTH)] = opGetRangeLength;
    table[@intFromEnum(OpCode.OP_SET_INDEX)] = opSetIndex;
    table[@intFromEnum(OpCode.OP_PREPARE_MULTI_INDEX)] = opPrepareMultiIndex;
    table[@intFromEnum(OpCode.OP_GET_MULTI_INDEX)] = opGetMultiIndex;
    table[@intFromEnum(OpCode.OP_SET_MULTI_INDEX)] = opSetMultiIndex;
    table[@intFromEnum(OpCode.OP_DUP)] = opDup;
    table[@intFromEnum(OpCode.OP_INT)] = opInt;
    table[@intFromEnum(OpCode.OP_HASH_TABLE)] = opHashTable;
    table[@intFromEnum(OpCode.OP_ADD_ENTRY)] = opAddEntry;
    table[@intFromEnum(OpCode.OP_TO_STRING)] = opToString;
    table[@intFromEnum(OpCode.OP_BREAK)] = opBreak;
    table[@intFromEnum(OpCode.OP_CONTINUE)] = opContinue;
    table[@intFromEnum(OpCode.OP_FVECTOR)] = opFVector;
    table[@intFromEnum(OpCode.OP_MATRIX)] = opMatrix;
    table[@intFromEnum(OpCode.OP_GET_MATRIX_FLAT)] = opGetMatrixFlat;

    table[@intFromEnum(OpCode.OP_SYMBOL)] = opSymbol;

    // Import opcodes
    table[@intFromEnum(OpCode.OP_IMPORT_MODULE)] = opImportModule;
    table[@intFromEnum(OpCode.OP_IMPORT_FILE)] = opImportFile;
    table[@intFromEnum(OpCode.OP_IMPORT_SPECIFIC)] = opImportSpecific;
    table[@intFromEnum(OpCode.OP_IMPORT_MODULE_AS)] = opImportModuleAs;
    table[@intFromEnum(OpCode.OP_GET_MODULE_MEMBER)] = opGetModuleMember;

    table[@intFromEnum(OpCode.OP_GET_GLOBAL_SLOT)] = opGetGlobalSlot;
    table[@intFromEnum(OpCode.OP_SET_GLOBAL_SLOT)] = opSetGlobalSlot;
    table[@intFromEnum(OpCode.OP_SET_GLOBAL_SLOT_KEEP)] = opSetGlobalSlotKeep;
    table[@intFromEnum(OpCode.OP_ELEMENT_WISE_MULTIPLY)] = opElementWiseMultiply;
    table[@intFromEnum(OpCode.OP_ELEMENT_WISE_DIVIDE)] = opElementWiseDivide;
    table[@intFromEnum(OpCode.OP_ELEMENT_WISE_POWER)] = opElementWisePower;
    table[@intFromEnum(OpCode.OP_MATRIX_SLICE)] = opMatrixSlice;

    break :blk table;
};

fn opGetMatrixFlat() InterpretResult {
    const index = pop();
    const target = pop();

    if (!target.is_obj() or !object_h.isObjType(target, .OBJ_MATRIX)) {
        typedRuntimeError(error.TypeMismatch, "TYPE_MISMATCH", "Operand must be a matrix.", .{});
        return .INTERPRET_RUNTIME_ERROR;
    }

    if (!index.is_int()) {
        typedRuntimeError(error.TypeMismatch, "TYPE_MISMATCH", "Matrix flat index must be an integer.", .{});
        return .INTERPRET_RUNTIME_ERROR;
    }

    const matrix: *object_h.Matrix = @ptrCast(@alignCast(target.as.obj));
    const idx = index.as_int();
    const total_elements = matrix.data.len;

    if (idx < 0 or idx >= total_elements) {
        typedRuntimeError(error.IndexOutOfBounds, "INDEX_OUT_OF_BOUNDS", "Matrix flat index out of bounds.", .{});
        return .INTERPRET_RUNTIME_ERROR;
    }

    const element = matrix.getFlat(@intCast(idx));
    push(Value.init_double(element));
    return .INTERPRET_OK;
}

pub fn run() InterpretResult {
    vm.currentFrame = &vm.frames[@intCast(vm.frameCount - 1)];

    while (true) {
        const frame = vm.currentFrame.?;
        if (debug_opts.trace_exec) {
            print("          ", .{});
            var i: usize = 0;
            while (i < vm.stackTop) : (i += 1) {
                print("[ ", .{});
                printValue(vm.stack[i]);
                print(" ]", .{});
            }
            print("\n", .{});
            const offset = @intFromPtr(frame.ip) - @intFromPtr(frame.closure.function.chunk.code);
            _ = debug_h.disassembleInstruction(&frame.closure.function.chunk, @intCast(offset));
        }
        const instruction = frame.ip[0];
        frame.ip += 1;

        // Instrumentation for optimization analysis
        const vm_trace = @import("vm_trace.zig");
        if (vm_trace.isEnabled()) {
            vm_trace.recordQuick(instruction, vm.stackTop);
        }

        const result = jumpTable[instruction]();
        if (result != .INTERPRET_OK) {
            if (result == .INTERPRET_FINISHED) return .INTERPRET_OK;
            return result;
        }
    }
}

/// Execute bytecode until the frame count returns to target_depth
pub fn runUntil(target_depth: i32) InterpretResult {
    // Ensure currentFrame is up to date
    if (vm.frameCount > 0) {
        vm.currentFrame = &vm.frames[@intCast(vm.frameCount - 1)];
    }

    while (vm.frameCount > target_depth) {
        const frame = vm.currentFrame.?;
        const instruction = frame.ip[0];
        frame.ip += 1;

        // Instrumentation for optimization analysis
        const vm_trace = @import("vm_trace.zig");
        if (vm_trace.isEnabled()) {
            vm_trace.recordQuick(instruction, vm.stackTop);
        }

        const result = jumpTable[instruction]();
        if (result != .INTERPRET_OK) {
            if (result == .INTERPRET_FINISHED) {
                if (vm.frameCount <= target_depth) return .INTERPRET_OK;
                continue; // Should not happen if target_depth >= 0
            }
            return result;
        }
    }
    return .INTERPRET_OK;
}

inline fn peek(distance: u32) Value {
    return vm.stack[vm.stackTop - 1 - distance];
}
