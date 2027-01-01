/// MufiZ Library Module
/// This module exports the core compiler and interpreter functionality as a library,
/// enabling integration with other Zig projects and external tooling.
///
/// Example usage:
/// ```zig
/// const mufiz = @import("mufiz");
///
/// pub fn main() !void {
///     // Initialize the library
///     try mufiz.init(.{
///         .enable_leak_detection = true,
///         .enable_tracking = true,
///         .enable_safety = true,
///     });
///     defer mufiz.deinit();
///
///     // Interpret some code
///     const result = try mufiz.interpret("var x = 42; print(x);");
/// }
/// ```
const std = @import("std");
const execution = @import("execution.zig");
pub const ExecutionContext = execution.ExecutionContext;
pub const InterpretError = execution.InterpretError;
pub const SourceInput = execution.SourceInput;
pub const Diagnostic = execution.Diagnostic;
pub const StackFrame = execution.StackFrame;
pub const ByteSpan = execution.ByteSpan;

// Re-export core modules
pub const features = @import("features");
pub const debug = @import("debug");
pub const vm = @import("vm.zig");
pub const compiler = @import("compiler.zig");
pub const value = @import("value.zig");
pub const object = @import("object.zig");
pub const chunk = @import("chunk.zig");
pub const memory = @import("memory.zig");
pub const mem_utils = @import("mem_utils.zig");
pub const system = @import("system.zig");
pub const fmt = @import("fmt.zig");
pub const stdlib = @import("stdlib_main.zig");
const builtin = @import("builtin");
pub const pm = if (builtin.target.cpu.arch != .wasm32) @import("pm.zig") else struct {};
pub const cache = if (builtin.target.cpu.arch != .wasm32) @import("cache.zig") else struct {};
pub const resolver = if (builtin.target.cpu.arch != .wasm32) @import("resolver.zig") else struct {};
pub const docgen = if (builtin.target.cpu.arch != .wasm32) @import("docgen.zig") else struct {};

// Re-export commonly used types
pub const Value = value.Value;
pub const VM = vm.VM;
pub const Chunk = chunk.Chunk;
pub const OpCode = chunk.OpCode;

// Re-export interpreter exit codes
pub const OK: u8 = @intFromEnum(vm.InterpretResult.INTERPRET_OK);
pub const COMPILE_ERROR: u8 = @intFromEnum(vm.InterpretResult.INTERPRET_COMPILE_ERROR);
pub const RUNTIME_ERROR: u8 = @intFromEnum(vm.InterpretResult.INTERPRET_RUNTIME_ERROR);

// Track initialization state
var is_initialized: bool = false;

/// Error returned when library is used incorrectly
pub const LibraryError = error{
    AlreadyInitialized,
    NotInitialized,
};

/// Configuration options for initializing the MufiZ library
pub const InitOptions = struct {
    /// Enable memory leak detection
    enable_leak_detection: bool = false,
    /// Enable memory allocation tracking
    enable_tracking: bool = false,
    /// Enable memory safety checks
    enable_safety: bool = false,
};

/// Initialize the MufiZ library
/// Must be called before any other library functions.
/// Call `deinit()` when done to clean up resources.
/// Returns error.AlreadyInitialized if already initialized.
pub fn init(options: InitOptions) !void {
    if (is_initialized) {
        return LibraryError.AlreadyInitialized;
    }

    // Initialize memory management
    mem_utils.initAllocator(.{
        .enable_leak_detection = options.enable_leak_detection,
        .enable_tracking = options.enable_tracking,
        .enable_safety = options.enable_safety,
    });

    // Initialize the virtual machine
    vm.initVM();

    // Initialize the module registry for lazy loading
    const module_registry = @import("module_registry.zig");
    module_registry.init(mem_utils.getAllocator());

    // Initialize and register ONLY core/essential functions (core-only).
    // Standard library modules will be loaded on-demand via import statements.
    // Tests and caller code should explicitly load additional stdlib modules when needed
    // using helpers such as `stdlib.prelude()`, `stdlib.addMath()`, `stdlib.addCollections()`, etc.
    try stdlib.registerCoreOnly();

    is_initialized = true;
}

/// Clean up and deinitialize the MufiZ library
/// Should be called when the library is no longer needed.
/// Optionally checks for memory leaks.
/// This function is idempotent and safe to call multiple times.
pub fn deinit() void {
    if (!is_initialized) {
        return; // Already deinitialized or never initialized
    }

    // Deinitialize the module registry
    const module_registry = @import("module_registry.zig");
    module_registry.deinit();

    @import("stdlib/network.zig").deinitServers();

    // Free the virtual machine
    vm.freeVM();

    // Check for memory leaks if leak detection was enabled
    if (mem_utils.checkForLeaks()) {
        std.debug.print("Warning: Memory leaks detected!\n", .{});
        mem_utils.printMemStats();
    }

    // Clean up memory management
    mem_utils.deinit();

    is_initialized = false;
}

/// Interpret MufiZ source code
/// Returns the exit code (OK, COMPILE_ERROR, or RUNTIME_ERROR)
/// Requires the library to be initialized first.
pub fn interpret(source: []const u8) u8 {
    if (!is_initialized) {
        std.debug.print("Error: Library not initialized. Call init() first.\n", .{});
        return RUNTIME_ERROR;
    }
    return @intFromEnum(vm.interpret(source.ptr));
}

pub const ExecutionBackend = enum(u32) { stack, register };
pub const default_execution_backend: ExecutionBackend =
    if (@hasDecl(features, "register_vm_default") and features.register_vm_default) .register else .stack;
pub var execution_backend: ExecutionBackend = default_execution_backend;

/// Evaluate a source slice with typed failures and context-owned diagnostics.
pub fn interpretWithContext(context: *ExecutionContext, source: SourceInput) InterpretError!void {
    const phase_profile = @import("vm_phase_profile.zig");
    const evaluation_start = phase_profile.start();
    defer phase_profile.stop(.evaluation, evaluation_start);
    if (execution.active != null) return error.ReentrantExecution;
    context.reset();
    if (!is_initialized) return error.NotInitialized;
    if (std.mem.indexOfScalar(u8, source.bytes, 0) != null) return error.InvalidSource;

    const allocator = context.arena.allocator();
    const terminated = try allocator.dupeSentinel(u8, source.bytes, 0);
    const machine = vm.getVM();
    const previous_file = machine.source_file;
    const previous_source = machine.source_code;
    execution.active = context;
    defer {
        execution.active = null;
        machine.source_file = previous_file;
        machine.source_code = previous_source;
    }
    vm.setSourceFile(source.path orelse "<script>");
    const status = switch (execution_backend) {
        .stack => vm.interpret(terminated.ptr),
        .register => @import("register_vm.zig").interpret(terminated, source.path orelse "<script>", context),
    };
    context.status = switch (status) {
        .INTERPRET_OK, .INTERPRET_FINISHED => .success,
        .INTERPRET_COMPILE_ERROR => .compile_error,
        .INTERPRET_RUNTIME_ERROR => .runtime_error,
    };
    if (context.failure) |failure| return failure;
    switch (status) {
        .INTERPRET_OK, .INTERPRET_FINISHED => {},
        .INTERPRET_COMPILE_ERROR => return error.CompileError,
        .INTERPRET_RUNTIME_ERROR => return error.RuntimeError,
    }
}

/// Compile an editor buffer and collect diagnostics without running bytecode.
pub fn checkWithContext(context: *ExecutionContext, source: SourceInput) InterpretError!void {
    if (execution.active != null) return error.ReentrantExecution;
    context.reset();
    if (!is_initialized) return error.NotInitialized;
    if (std.mem.indexOfScalar(u8, source.bytes, 0) != null) return error.InvalidSource;

    const terminated = try context.arena.allocator().dupeSentinel(u8, source.bytes, 0);
    execution.active = context;
    defer execution.active = null;
    const compiled = @import("compiler.zig").compile(terminated.ptr, source.path) != null;
    memory.collectIfRequested();
    context.status = if (compiled) .success else .compile_error;
    if (context.failure) |failure| return failure;
    if (!compiled) return error.CompileError;
}

/// Get the global allocator used by the library
/// Requires the library to be initialized first.
/// Returns LibraryError.NotInitialized if library is not initialized.
pub fn getAllocator() !std.mem.Allocator {
    if (!is_initialized) {
        return LibraryError.NotInitialized;
    }
    return mem_utils.getAllocator();
}

/// Run a MufiZ script from a file
/// Requires the file system feature to be enabled.
pub const Runner = system.Runner;

/// Start the interactive REPL
/// Returns an error if initialization fails.
/// Requires the library to be initialized first.
pub fn startRepl() !void {
    if (!is_initialized) {
        return LibraryError.NotInitialized;
    }
    try system.repl();
}

/// Print version information
pub fn printVersion() void {
    system.version();
}

/// Print usage information
pub fn printUsage() void {
    system.usage();
}

/// Check if memory leaks were detected
pub fn hasMemoryLeaks() bool {
    return mem_utils.checkForLeaks();
}

/// Print memory statistics
pub fn printMemoryStats() void {
    mem_utils.printMemStats();
}

// ============================================================================
// Package Management API
// ============================================================================

/// Package management errors
pub const PackageError = error{
    ProjectNotFound,
    InvalidProjectName,
    InstallFailed,
    CacheFailed,
};

/// Initialize a new MufiZ project in the current directory
pub fn pmInit(allocator: std.mem.Allocator, project_name: []const u8) !void {
    if (builtin.target.cpu.arch == .wasm32) return error.NotSupportedInWasm;
    try pm.initProject(allocator, project_name);
}

/// Create a new MufiZ project in a new directory
pub fn pmNew(allocator: std.mem.Allocator, project_name: []const u8) !void {
    if (builtin.target.cpu.arch == .wasm32) return error.NotSupportedInWasm;
    try pm.newProject(allocator, project_name);
}

/// Display project information
pub fn pmInfo(allocator: std.mem.Allocator) !void {
    if (builtin.target.cpu.arch == .wasm32) return error.NotSupportedInWasm;
    try pm.info(allocator);
}

/// Run the current project
pub fn pmRun(allocator: std.mem.Allocator) !void {
    if (builtin.target.cpu.arch == .wasm32) return error.NotSupportedInWasm;
    try pm.run(allocator);
}

/// Install project dependencies
pub fn pmInstall(allocator: std.mem.Allocator) !void {
    if (builtin.target.cpu.arch == .wasm32) return error.NotSupportedInWasm;
    try pm.install(allocator);
}

/// Add a dependency to the project
pub fn pmAddDependency(
    allocator: std.mem.Allocator,
    name: []const u8,
    src: []const u8,
    dep_type: []const u8,
    version: []const u8,
) !void {
    if (builtin.target.cpu.arch == .wasm32) return error.NotSupportedInWasm;
    try pm.addDependency(allocator, name, src, dep_type, version);
}

/// Get package cache statistics
pub fn pmCacheInfo(allocator: std.mem.Allocator) !void {
    if (builtin.target.cpu.arch == .wasm32) return error.NotSupportedInWasm;
    try pm.cacheInfo(allocator);
}

/// Clear the package cache
pub fn pmCacheClear(allocator: std.mem.Allocator) !void {
    if (builtin.target.cpu.arch == .wasm32) return error.NotSupportedInWasm;
    try pm.cacheClear(allocator);
}

/// Generate documentation for the project
pub fn pmDocs(allocator: std.mem.Allocator) !void {
    if (builtin.target.cpu.arch == .wasm32) return error.NotSupportedInWasm;
    try pm.docs(allocator);
}

// ============================================================================
// Formatting API
// ============================================================================

/// Format a MufiZ source file
/// Returns formatted source as allocated string (caller must free)
pub fn formatSource(allocator: std.mem.Allocator, source: []const u8) ![]const u8 {
    return try fmt.formatSource(allocator, source);
}

/// Format a MufiZ file in-place
pub fn formatFile(allocator: std.mem.Allocator, filepath: []const u8) !void {
    if (builtin.target.cpu.arch == .wasm32) return error.NotSupportedInWasm;
    try fmt.formatFile(allocator, filepath);
}

/// Check if a file needs formatting (returns true if formatting would change it)
pub fn needsFormatting(allocator: std.mem.Allocator, source: []const u8) !bool {
    const formatted = try formatSource(allocator, source);
    defer allocator.free(formatted);
    return !std.mem.eql(u8, source, formatted);
}

// Tests
test {
    std.testing.refAllDecls(@This());
}

test "library initialization" {
    try init(.{
        .enable_leak_detection = true,
        .enable_tracking = true,
        .enable_safety = true,
    });
    defer deinit();

    // Basic sanity check
    const allocator = try getAllocator();
    _ = allocator;
}

test "double initialization error" {
    try init(.{});
    defer deinit();

    // Attempting to initialize again should fail
    const result = init(.{});
    try std.testing.expectError(LibraryError.AlreadyInitialized, result);
}

test "idempotent deinitialization" {
    try init(.{});
    deinit();

    // Calling deinit again should be safe
    deinit();
}

test "basic interpretation" {
    try init(.{});
    defer deinit();

    // Test a simple expression
    const result = interpret("1 + 1;");
    try std.testing.expectEqual(OK, result);
}

test "interpret without initialization" {
    // Ensure library is not initialized
    if (is_initialized) {
        deinit();
    }

    // This should fail gracefully
    const result = interpret("1 + 1;");
    try std.testing.expectEqual(RUNTIME_ERROR, result);

    // Clean up - initialize and deinitialize for next test
    try init(.{});
    deinit();
}

test "typed execution reports syntax, bounds, and JSON failures and resets" {
    try init(.{});
    defer deinit();

    var context = ExecutionContext.init(std.testing.allocator);
    defer context.deinit();

    try std.testing.expectError(error.SyntaxError, interpretWithContext(&context, .{
        .path = "syntax.mufi",
        .bytes = "var invalid = ;",
    }));
    try std.testing.expect(context.diagnostics().len > 0);
    try std.testing.expectEqualStrings("syntax.mufi", context.diagnostics()[0].path.?);
    try std.testing.expectEqual(@as(?u32, 1), context.diagnostics()[0].line);

    try std.testing.expectError(error.IndexOutOfBounds, interpretWithContext(&context, .{
        .path = "bounds.mufi",
        .bytes = "var values = [2, 4];\nvalues[2];",
    }));
    try std.testing.expectEqual(@as(usize, 1), context.diagnostics().len);
    try std.testing.expectEqualStrings("INDEX_OUT_OF_BOUNDS", context.diagnostics()[0].code);
    try std.testing.expectEqualStrings("bounds.mufi", context.diagnostics()[0].path.?);
    try std.testing.expectEqual(@as(?u32, 2), context.diagnostics()[0].line);

    try stdlib.addJson();
    stdlib.registerWithVM();
    try std.testing.expectError(error.InvalidJson, interpretWithContext(&context, .{
        .path = "json.mufi",
        .bytes = "json_parse(\"{\");",
    }));
    try std.testing.expectEqual(@as(usize, 1), context.diagnostics().len);
    try std.testing.expectEqualStrings("INVALID_JSON", context.diagnostics()[0].code);
    try std.testing.expectEqualStrings("json.mufi", context.diagnostics()[0].path.?);

    try interpretWithContext(&context, .{ .bytes = "json_parse(\"null\");" });
    try std.testing.expectEqual(@as(usize, 0), context.diagnostics().len);
    try std.testing.expect(!context.truncated);
}

test "diagnostic allocation failure preserves the typed error" {
    var failing = std.testing.FailingAllocator.init(std.testing.allocator, .{ .fail_index = 0 });
    var context = ExecutionContext.init(failing.allocator());
    defer context.deinit();

    context.report(error.IndexOutOfBounds, .{
        .code = "INDEX_OUT_OF_BOUNDS",
        .phase = .runtime,
        .message = "Index out of bounds.",
    });
    try std.testing.expectEqual(@as(?InterpretError, error.IndexOutOfBounds), context.failure);
    try std.testing.expect(context.truncated);
    try std.testing.expectEqual(@as(usize, 0), context.diagnostics().len);
}

test "typed runtime error keeps the imported file and caller stack" {
    try init(.{});
    defer deinit();

    const previous_io = system.global_io;
    system.global_io = std.testing.io;
    defer system.global_io = previous_io;
    var directory = std.testing.tmpDir(.{});
    defer directory.cleanup();
    try directory.dir.writeFile(std.testing.io, .{
        .sub_path = "child.mufi",
        .data = "fun fail() { var values = [2, 4]; values[2]; }\nfail();\n",
    });

    var path_buffer: [128]u8 = undefined;
    const path = try std.fmt.bufPrint(&path_buffer, ".zig-cache/tmp/{s}/main.mufi", .{directory.sub_path});
    var child_buffer: [128]u8 = undefined;
    const child = try std.fmt.bufPrint(&child_buffer, ".zig-cache/tmp/{s}/child.mufi", .{directory.sub_path});
    var context = ExecutionContext.init(std.testing.allocator);
    defer context.deinit();

    try std.testing.expectError(error.IndexOutOfBounds, interpretWithContext(&context, .{
        .path = path,
        .bytes = "import \"child.mufi\";",
    }));
    try std.testing.expectEqual(@as(usize, 1), context.diagnostics().len);
    const diagnostic = context.diagnostics()[0];
    try std.testing.expectEqualStrings(child, diagnostic.path.?);
    try std.testing.expectEqualStrings("fail", diagnostic.stack[0].function.?);
    try std.testing.expectEqualStrings(child, diagnostic.stack[0].path.?);
    try std.testing.expectEqualStrings(path, diagnostic.stack[diagnostic.stack.len - 1].path.?);
    try std.testing.expectError(error.ModuleNotFound, interpretWithContext(&context, .{
        .path = path,
        .bytes = "import \"missing.mufi\";",
    }));
    try std.testing.expectEqualStrings("MODULE_NOT_FOUND", context.diagnostics()[0].code);
    try std.testing.expectEqualStrings(path, context.diagnostics()[0].path.?);

    try directory.dir.createDir(std.testing.io, "directory.mufi", .default_dir);
    try std.testing.expectError(error.ModuleReadFailed, interpretWithContext(&context, .{
        .path = path,
        .bytes = "import \"directory.mufi\";",
    }));
    try std.testing.expectEqualStrings("MODULE_READ_FAILED", context.diagnostics()[0].code);
    try std.testing.expectEqualStrings(path, context.diagnostics()[0].path.?);

    const oversized = try std.testing.allocator.alloc(u8, 1_048_577);
    defer std.testing.allocator.free(oversized);
    @memset(oversized, ' ');
    try directory.dir.writeFile(std.testing.io, .{ .sub_path = "large.mufi", .data = oversized });
    try std.testing.expectError(error.SourceTooLarge, interpretWithContext(&context, .{
        .path = path,
        .bytes = "import \"large.mufi\";",
    }));
    try std.testing.expectEqualStrings("SOURCE_TOO_LARGE", context.diagnostics()[0].code);

    try interpretWithContext(&context, .{ .bytes = "1 + 1;" });
}

test "typed parser reports multiple source byte spans" {
    try init(.{});
    defer deinit();
    var context = ExecutionContext.init(std.testing.allocator);
    defer context.deinit();

    const source = "// caf\xc3\xa9\r\nvar broken = ;\r\nvar alsoBroken = ;";
    try std.testing.expectError(error.SyntaxError, interpretWithContext(&context, .{ .bytes = source }));
    try std.testing.expectEqual(@as(usize, 2), context.diagnostics().len);
    for (context.diagnostics(), 2..) |diagnostic, line| {
        try std.testing.expectEqual(@as(u32, @intCast(line)), diagnostic.line.?);
        const span = diagnostic.byte_span.?;
        try std.testing.expectEqualStrings(";", source[span.start..span.end]);
    }
}

test "typed imports distinguish missing modules, missing members, and private exports" {
    try init(.{});
    defer deinit();
    const previous_io = system.global_io;
    system.global_io = std.testing.io;
    defer system.global_io = previous_io;
    var directory = std.testing.tmpDir(.{});
    defer directory.cleanup();
    try directory.dir.writeFile(std.testing.io, .{
        .sub_path = "private.mufi",
        .data = "fun private_helper() { return 1; }",
    });
    try directory.dir.writeFile(std.testing.io, .{
        .sub_path = "exports.mufi",
        .data = "pub fun exported() { return 1; }",
    });

    var path_buffer: [128]u8 = undefined;
    const path = try std.fmt.bufPrint(&path_buffer, ".zig-cache/tmp/{s}/main.mufi", .{directory.sub_path});
    var context = ExecutionContext.init(std.testing.allocator);
    defer context.deinit();

    const cases = [_]struct { source: []const u8, expected: InterpretError, code: []const u8 }{
        .{ .source = "import missing_module_for_test;", .expected = error.ModuleNotFound, .code = "MODULE_NOT_FOUND" },
        .{ .source = "from missing_module_for_test import missing_member;", .expected = error.ModuleNotFound, .code = "MODULE_NOT_FOUND" },
        .{ .source = "from math import missing_member;", .expected = error.ModuleMemberNotFound, .code = "MODULE_MEMBER_NOT_FOUND" },
        .{ .source = "from \"private.mufi\" import private_helper;", .expected = error.PrivateExport, .code = "PRIVATE_EXPORT" },
        .{ .source = "from \"exports.mufi\" import missing_member;", .expected = error.ModuleMemberNotFound, .code = "MODULE_MEMBER_NOT_FOUND" },
        .{ .source = "import math as numbers;\nnumbers.missing_member;", .expected = error.ModuleMemberNotFound, .code = "MODULE_MEMBER_NOT_FOUND" },
        .{ .source = "numbers.missing_member();", .expected = error.ModuleMemberNotFound, .code = "MODULE_MEMBER_NOT_FOUND" },
    };
    for (cases) |case| {
        try std.testing.expectError(case.expected, interpretWithContext(&context, .{ .path = path, .bytes = case.source }));
        try std.testing.expectEqual(@as(usize, 1), context.diagnostics().len);
        try std.testing.expectEqualStrings(case.code, context.diagnostics()[0].code);
        try std.testing.expectEqualStrings(path, context.diagnostics()[0].path.?);
        try std.testing.expect(context.diagnostics()[0].line != null);
    }

    try interpretWithContext(&context, .{ .path = path, .bytes = "from math import sin; sin(0);" });
    try std.testing.expectEqual(@as(usize, 0), context.diagnostics().len);
}

test "lint checks control flow, imports and numeric expressions without executing the script" {
    try init(.{});
    defer deinit();
    var context = ExecutionContext.init(std.testing.allocator);
    defer context.deinit();
    var warnings = ExecutionContext.init(std.testing.allocator);
    defer warnings.deinit();
    context.lint_warnings = &warnings;
    const source =
        \\import array as nd;
        \\from math import sin;
        \\const ready = true;
        \\fun demo(flag) {
        \\    var sin = 0;
        \\    sin = 1;
        \\    print sin;
        \\    if (flag) print 1; else if (flag) print 2;
        \\    if (ready == true) print 3;
        \\    print (0.1 + 0.2) == 0.3;
        \\    const data = nd.zeros({2, 3});
        \\    print nd.matmul(data, nd.zeros({4, 2}));
        \\    print nd.sum(data, 2);
        \\    var items = nd.zeros({0});
        \\    while (flag) { items = nd.concatenate(items, [1]); }
        \\    if (flag) { return; } else { return; }
        \\    print 4;
        \\}
    ;
    try checkWithContext(&context, .{ .path = "main.mufi", .bytes = source });
    for ([_][]const u8{
        "UNUSED_ASSIGNMENT",
        "SHADOWED_IMPORT",
        "DUPLICATE_CONDITION",
        "REDUNDANT_BOOLEAN_COMPARISON",
        "UNREACHABLE_CODE",
        "ARRAY_SHAPE_MISMATCH",
        "AXIS_OUT_OF_BOUNDS",
        "REPEATED_ARRAY_ALLOCATION",
        "FLOAT_EQUALITY",
    }) |expected| {
        for (warnings.diagnostics()) |diagnostic| {
            if (std.mem.eql(u8, diagnostic.code, expected)) {
                try std.testing.expectEqual(.warning, diagnostic.severity);
                break;
            }
        } else {
            std.debug.print("Missing lint warning: {s}\n", .{expected});
            return error.TestExpectedEqual;
        }
    }
}

test "garbage collector preserves heap links and sweeps unreachable cycles" {
    try init(.{});
    defer deinit();
    memory.collectGarbage();
    const baseline = vm.getVM().gc.objects;

    const list = object.LinkedList.init();
    const list_value = value.Value.init_obj(&list.obj);
    list.push(list_value);
    vm.push(list_value);
    _ = object.ObjRange.init(1, 3, true);
    try std.testing.expectEqual(baseline + 2, vm.getVM().gc.objects);

    memory.collectGarbage();
    try std.testing.expectEqual(baseline + 1, vm.getVM().gc.objects);
    try std.testing.expectEqual(@as(i32, 1), list.count);
    try std.testing.expect(list.head.?.data.as.obj == &list.obj);

    _ = vm.pop();
    memory.collectGarbage();
    try std.testing.expectEqual(baseline, vm.getVM().gc.objects);
}

test "garbage collector removes unreachable interned strings" {
    try init(.{});
    defer deinit();
    const text = "temporary GC test string";
    const chars = try std.testing.allocator.dupeSentinel(u8, text, 0);
    const string = object.ObjString.takeWithAllocator(chars[0 .. text.len + 1], text.len, std.testing.allocator);
    vm.push(value.Value.init_obj(&string.obj));
    memory.collectGarbage();
    const table = @import("table.zig");
    const hash = object.hashString(text.ptr, text.len);
    try std.testing.expect(table.tableFindString(&vm.getVM().strings, text.ptr, text.len, hash) == string);

    _ = vm.pop();
    memory.collectGarbage();
    try std.testing.expect(table.tableFindString(&vm.getVM().strings, text.ptr, text.len, hash) == null);
}

test "garbage collector keeps an array view owner alive" {
    try init(.{});
    defer deinit();
    memory.collectGarbage();
    const baseline = vm.getVM().gc.objects;
    const baseline_data_bytes = memory.heapFootprint().array_data_bytes;

    const owner = try object.Tensor.initChecked(&.{ 2, 2 });
    owner.data[2] = 42;
    const view = try owner.rowViewChecked(1);
    vm.push(value.Value.init_obj(&view.obj));
    memory.collectGarbage();
    try std.testing.expectEqual(baseline + 2, vm.getVM().gc.objects);
    try std.testing.expectEqual(@as(f64, 42), view.data[0]);
    try std.testing.expectEqual(baseline_data_bytes + 4 * @sizeOf(f64), memory.heapFootprint().array_data_bytes);

    _ = vm.pop();
    memory.collectGarbage();
    try std.testing.expectEqual(baseline, vm.getVM().gc.objects);
}

test "stress garbage collection runs at VM safe points" {
    if (!debug.stress_gc) return;
    try init(.{});
    defer deinit();
    var context = ExecutionContext.init(std.testing.allocator);
    defer context.deinit();
    const before = vm.getVM().gc.collections;
    try interpretWithContext(&context, .{ .bytes =
        "for (var i = 0; i < 4; i = i + 1) { var range = 1..=i; }",
    });
    try std.testing.expect(vm.getVM().gc.collections > before);
    try std.testing.expect(vm.getVM().gc.reclaimed > 0);
}

test "GC pacing counts retained array storage once through a view" {
    try init(.{});
    defer deinit();
    memory.setGrowthPercent(50);
    const owner = try object.Tensor.initChecked(&.{ 512, 1024 });
    const view = try owner.rowViewChecked(0);
    vm.push(value.Value.init_obj(&view.obj));

    try std.testing.expect(vm.getVM().gc.requested);
    memory.collectGarbage();
    const gc = &vm.getVM().gc;
    try std.testing.expectEqual(memory.heapFootprint().total_bytes, gc.live_bytes);
    try std.testing.expectEqual(@as(usize, 4 * 1024 * 1024), memory.heapFootprint().array_data_bytes);
    try std.testing.expectEqual(gc.live_bytes / 2, gc.budget);
    try std.testing.expectEqual(@as(usize, 0), gc.allocated_since_collection);

    _ = vm.pop();
    memory.collectGarbage();
    try std.testing.expectEqual(@as(usize, 0), memory.heapFootprint().array_data_bytes);
    try std.testing.expectEqual(@as(usize, 1024 * 1024), gc.budget);
}
