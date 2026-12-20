const std = @import("std");
const stdlib_core = @import("stdlib_core.zig");
const Value = @import("value.zig").Value;
const vm_h = @import("vm.zig");
const table_h = @import("table.zig");

// Import all migrated modules
const math = @import("stdlib/math.zig");
const io = @import("stdlib/io.zig");
const types = @import("stdlib/types.zig");
const utils = @import("stdlib/utils.zig");
const collections = @import("stdlib/collections.zig");
const network = @import("stdlib/network.zig");
const matrix = @import("stdlib/matrix.zig");
const tensor = @import("stdlib/tensor.zig");
const json = @import("stdlib/json.zig");
const serde = @import("stdlib/serde.zig");
const symbolic = @import("stdlib/symbolic.zig");

// Feature flags (can be set at compile time)
const enable_fs = @import("features.zig").enable_fs;
const enable_net = @import("features.zig").enable_net;

// Core function implementation for what_is
fn what_is_impl(argc: i32, args: [*]Value) Value {
    _ = argc;
    const conv = @import("conv.zig");
    const object_h = @import("object.zig");
    const type_str = conv.what_is(args[0]);
    // Use copyString which handles memory management properly through the object system
    const str_obj = object_h.copyString(type_str.ptr, type_str.len);
    return Value.init_obj(@ptrCast(str_obj));
}

fn whos_impl(argc: i32, args: [*]Value) Value {
    _ = argc;
    _ = args;

    std.debug.print("\n{s: <20} {s: <15} {s: <20}\n", .{ "Name", "Type", "Value" });
    std.debug.print("------------------------------------------------------------\n", .{});

    const globals = &vm_h.vm.globals;
    if (globals.entries) |entries| {
        for (0..globals.capacity) |i| {
            const entry = &entries[i];
            if (entry.isActive()) {
                const name = entry.key.?;
                if (entry.protected) continue;
                if (table_h.isInternalName(name)) continue;

                const type_name = @import("conv.zig").what_is(entry.value);
                const val_str = @import("value.zig").valueToString(entry.value);

                std.debug.print("{s: <20} {s: <15} {s: <20}\n", .{
                    name.chars[0..name.length],
                    type_name,
                    val_str,
                });
            }
        }
    }
    std.debug.print("------------------------------------------------------------\n", .{});

    return Value.init_nil();
}

fn clear_impl(argc: i32, args: [*]Value) Value {
    const globals = &vm_h.vm.globals;
    const mem_utils = @import("mem_utils.zig");
    const allocator = mem_utils.getAllocator();
    const object_h = @import("object.zig");

    if (argc == 0) {
        // Clear all non-protected, non-internal variables
        if (globals.entries) |entries| {
            // First pass: collect keys to delete
            const ObjString = object_h.ObjString;
            var keys_to_delete: std.ArrayListUnmanaged(?*ObjString) = .empty;
            defer keys_to_delete.deinit(allocator);

            for (0..globals.capacity) |i| {
                const entry = &entries[i];
                if (entry.isActive()) {
                    if (entry.protected) continue;
                    if (table_h.isInternalName(entry.key)) continue;
                    keys_to_delete.append(allocator, entry.key) catch continue;
                }
            }

            // Second pass: delete collected keys
            for (keys_to_delete.items) |key| {
                _ = table_h.tableDelete(globals, key);
            }
        }
    } else {
        // Clear specific named variables
        var i: i32 = 0;
        while (i < argc) : (i += 1) {
            const arg = args[@intCast(i)];
            if (arg.is_string()) {
                const name = arg.as_string();
                // Look up the interned string in the VM's string table
                const interned = table_h.tableFindString(&vm_h.vm.strings, name.chars.ptr, name.length, object_h.hashString(name.chars.ptr, name.length));
                if (interned) |key| {
                    _ = table_h.tableDelete(globals, key);
                }
            }
        }
    }

    return Value.init_nil();
}

// Core functions wrapper
pub const what_is = stdlib_core.DefineFunction(
    "what_is",
    "core",
    "Shows the type of a value",
    stdlib_core.OneAny,
    .string,
    &[_][]const u8{
        "what_is(42) -> \"int\"",
        "what_is(\"hello\") -> \"string\"",
        "what_is(true) -> \"bool\"",
    },
    what_is_impl,
);

pub const whos = stdlib_core.DefineFunction(
    "whos",
    "core",
    "List all global variables",
    stdlib_core.NoParams,
    .nil,
    &[_][]const u8{
        "whos()",
    },
    whos_impl,
);

pub const clear = stdlib_core.DefineFunction(
    "clear",
    "core",
    "Clear global variables",
    &[_]stdlib_core.ParamSpec{
        .{ .name = "name1", .type = .string, .optional = true },
        .{ .name = "name2", .type = .string, .optional = true },
        .{ .name = "name3", .type = .string, .optional = true },
    },
    .nil,
    &[_][]const u8{
        "clear()",
        "clear(\"x\")",
        "clear(\"x\", \"y\")",
    },
    clear_impl,
);

// Module entry points
pub const MathModule = math;

pub const IoModule = io;

pub const TypesModule = types;

pub const UtilsModule = utils;

pub const CollectionsModule = collections;

pub const NetworkModule = network;

pub const MatrixModule = matrix;

pub const TensorModule = tensor;

pub const JsonModule = json;

pub const SerdeModule = serde;

pub const SymbolicModule = symbolic;

fn registerCoreExports() !void {
    try stdlib_core.getGlobalRegistry().registerExports("core", .{ what_is, whos, clear });
}

// Main initialization function
pub fn initializeStdlib() !void {
    try registerCoreExports();

    // Register module metadata for tools and library clients.
    try MathModule.register();
    try IoModule.register();
    try TypesModule.register();
    try UtilsModule.register();
    try CollectionsModule.register();

    try @import("stdlib/filesystem.zig").register();
    try @import("stdlib/time.zig").register();
    try @import("stdlib/path.zig").register();
    try NetworkModule.register();

    // Always register matrix, json, tensor, serde, and symbolic modules
    try MatrixModule.register();
    try JsonModule.register();
    try TensorModule.register();
    try @import("stdlib/array.zig").register();
    try SerdeModule.register();
    try SymbolicModule.register();

    // std.log.info("Standard library initialized with all modules", .{});
}

// Register all functions with the VM
pub fn registerWithVM() void {
    const registry = stdlib_core.getGlobalRegistry();
    registry.registerAll();
}

// Register only core functions (minimal stdlib)
pub fn registerCoreOnly() !void {
    const registry = stdlib_core.getGlobalRegistry();

    // Register only essential functions
    try registerCoreExports();
    try IoModule.register();
    try TypesModule.register();
    try MathModule.register(); // Add math module to core
    try UtilsModule.register(); // Add utils (includes assert) to core

    registry.registerAll();
}

// Register specific modules
pub fn registerMath() !void {
    try MathModule.register();
}

pub fn registerCollections() !void {
    try CollectionsModule.register();
}

pub fn registerUtils() !void {
    try UtilsModule.register();
}

pub fn registerNetwork() !void {
    try NetworkModule.register();
}

pub fn registerMatrix() !void {
    try MatrixModule.register();
}

pub fn registerJson() !void {
    try JsonModule.register();
}

pub fn registerSerde() !void {
    try SerdeModule.register();
}

// Print documentation for all registered functions
pub fn printDocs() void {
    const registry = stdlib_core.getGlobalRegistry();
    registry.printDocs();
}

// Print documentation for a specific module
pub fn printModuleDocs(module_name: []const u8) void {
    const registry = stdlib_core.getGlobalRegistry();

    std.debug.print("=== {s} Module Documentation ===\n", .{module_name});

    var found = false;
    for (registry.functions.items) |func| {
        if (std.mem.eql(u8, func.module, module_name)) {
            found = true;

            std.debug.print("\n{s}(", .{func.name});
            for (func.params, 0..) |param, i| {
                if (i > 0) std.debug.print(", ", .{});
                std.debug.print("{s}: {s}", .{ param.name, param.type.toString() });
                if (param.optional) std.debug.print("?", .{});
            }
            std.debug.print(") -> {s}\n", .{func.return_type.toString()});
            std.debug.print("  {s}\n", .{func.description});

            if (func.examples.len > 0) {
                std.debug.print("  Examples:\n", .{});
                for (func.examples) |example| {
                    std.debug.print("    {s}\n", .{example});
                }
            }
        }
    }

    if (!found) {
        std.debug.print("No functions found in module '{s}'\n", .{module_name});
    }
}

// Get statistics about registered functions
pub fn getStats() struct {
    total_functions: usize,
    core_functions: usize,
    math_functions: usize,
    io_functions: usize,
    types_functions: usize,
    time_functions: usize,
    utils_functions: usize,
    collections_functions: usize,
    fs_functions: usize,
    network_functions: usize,
    matrix_functions: usize,
    json_functions: usize,
    serde_functions: usize,
} {
    const registry = stdlib_core.getGlobalRegistry();

    return .{
        .total_functions = registry.getFunctionCount(),
        .core_functions = registry.getModuleFunctionCount("core"),
        .math_functions = registry.getModuleFunctionCount("math"),
        .io_functions = registry.getModuleFunctionCount("io"),
        .types_functions = registry.getModuleFunctionCount("types"),
        .time_functions = registry.getModuleFunctionCount("time"),
        .utils_functions = registry.getModuleFunctionCount("utils"),
        .collections_functions = registry.getModuleFunctionCount("collections"),
        .fs_functions = registry.getModuleFunctionCount("filesystem"),
        .network_functions = registry.getModuleFunctionCount("network"),
        .matrix_functions = registry.getModuleFunctionCount("matrix"),
        .json_functions = registry.getModuleFunctionCount("json"),
        .serde_functions = registry.getModuleFunctionCount("serde"),
    };
}

// Print statistics
pub fn printStats() void {
    const stats = getStats();

    std.debug.print("\n=== MufiZ Standard Library Statistics ===\n", .{});
    std.debug.print("Total Functions: {}\n", .{stats.total_functions});
    std.debug.print("\nBy Module:\n", .{});
    std.debug.print("  Core:        {}\n", .{stats.core_functions});
    std.debug.print("  Math:        {}\n", .{stats.math_functions});
    std.debug.print("  I/O:         {}\n", .{stats.io_functions});
    std.debug.print("  Types:       {}\n", .{stats.types_functions});
    std.debug.print("  Time:        {}\n", .{stats.time_functions});
    std.debug.print("  Utils:       {}\n", .{stats.utils_functions});
    std.debug.print("  Collections: {}\n", .{stats.collections_functions});
    std.debug.print("  Filesystem:  {}\n", .{stats.fs_functions});
    std.debug.print("  Network:     {}\n", .{stats.network_functions});
    std.debug.print("  Matrix:      {}\n", .{stats.matrix_functions});
    std.debug.print("  JSON:        {}\n", .{stats.json_functions});
    std.debug.print("  Serde:       {}\n", .{stats.serde_functions});

    std.debug.print("\nFeature Flags:\n", .{});
    std.debug.print("  File System: {}\n", .{enable_fs});
    std.debug.print("  Network:     {}\n", .{enable_net});
}

// List all available modules
pub fn listModules() void {
    std.debug.print("\n=== Available Modules ===\n", .{});
    std.debug.print("  core (1 function)\n", .{});
    std.debug.print("  math (22 functions)\n", .{});
    std.debug.print("  io (4 functions)\n", .{});
    std.debug.print("  types (10 functions)\n", .{});
    std.debug.print("  time (7 functions)\n", .{});
    std.debug.print("  utils (8 functions)\n", .{});
    std.debug.print("  collections (10 functions)\n", .{});
    std.debug.print("  filesystem (10 functions)\n", .{});
    std.debug.print("  network (10 functions)\n", .{});
    std.debug.print("  matrix (20 functions)\n", .{});
    std.debug.print("  json (6 functions)\n", .{});
    std.debug.print("  serde (10 functions)\n", .{});
}

// Help command implementation
pub fn help(command: ?[]const u8) void {
    if (command == null) {
        std.debug.print("\n=== MufiZ Standard Library Help ===\n", .{});
        std.debug.print("Usage: help [command|module]\n\n", .{});
        std.debug.print("Available commands:\n", .{});
        std.debug.print("  help          - Show this help\n", .{});
        std.debug.print("  help stats    - Show function statistics\n", .{});
        std.debug.print("  help modules  - List all modules\n", .{});
        std.debug.print("  help docs     - Show all function documentation\n", .{});
        std.debug.print("  help <module> - Show documentation for specific module\n", .{});
        std.debug.print("\nAvailable modules: core, math, io, types, time, utils, collections, filesystem, network, matrix, json\n", .{});
        return;
    }

    const cmd = command.?;

    if (std.mem.eql(u8, cmd, "stats")) {
        printStats();
    } else if (std.mem.eql(u8, cmd, "modules")) {
        listModules();
    } else if (std.mem.eql(u8, cmd, "docs")) {
        printDocs();
    } else {
        // Try as module name
        const registry = stdlib_core.getGlobalRegistry();
        if (registry.getModuleFunctionCount(cmd) > 0) {
            printModuleDocs(cmd);
        } else {
            std.debug.print("Unknown command or module: {s}\n", .{cmd});
            std.debug.print("Use 'help' to see available options.\n", .{});
        }
    }
}

// Compatibility functions for existing code
pub fn prelude() !void {
    try registerCoreOnly();
}

pub fn addMath() !void {
    try registerMath();
}

pub fn addCollections() !void {
    try registerCollections();
}

pub fn addUtils() !void {
    try registerUtils();
}

pub fn addNet() !void {
    try registerNetwork();
}

pub fn addMatrix() !void {
    try registerMatrix();
}

pub fn addJson() !void {
    try registerJson();
}

pub fn addSerde() !void {
    try registerSerde();
}

// Get total function count (for compatibility)
pub fn getTotalFunctionCount() usize {
    const registry = stdlib_core.getGlobalRegistry();
    return registry.getFunctionCount();
}
