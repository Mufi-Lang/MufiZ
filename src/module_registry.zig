const system = @import("system.zig");
const execution = @import("execution.zig");

/// Module Registry System for MufiZ
/// Manages lazy-loading of standard library modules and file imports
const std = @import("std");
const stdlib_main = @import("stdlib_main.zig");
const stdlib_core = @import("stdlib_core.zig");

/// Information about a module that can be loaded
pub const ModuleInfo = struct {
    name: []const u8,
    register_fn: *const fn () anyerror!void,
    populate_constants: ?*const fn (*@import("object.zig").ObjModule) anyerror!void = null,
};

/// Registry of available standard library modules
pub const MODULE_REGISTRY = [_]ModuleInfo{
    .{
        .name = "math",
        .register_fn = stdlib_main.MathModule.register,
        .populate_constants = stdlib_main.MathModule.populateConstants,
    },
    .{
        .name = "collections",
        .register_fn = stdlib_main.CollectionsModule.register,
    },
    .{
        .name = "matrix",
        .register_fn = stdlib_main.MatrixModule.register,
    },
    .{
        .name = "array",
        .register_fn = @import("stdlib/array.zig").register,
    },
    .{
        .name = "tensor",
        .register_fn = stdlib_main.TensorModule.register,
    },
    .{
        .name = "io",
        .register_fn = stdlib_main.IoModule.register,
    },
    .{
        .name = "types",
        .register_fn = stdlib_main.TypesModule.register,
    },
    .{
        .name = "utils",
        .register_fn = stdlib_main.UtilsModule.register,
    },
    .{
        .name = "filesystem",
        .register_fn = @import("stdlib/filesystem.zig").register,
    },
    .{
        .name = "path",
        .register_fn = @import("stdlib/path.zig").register,
    },
    .{
        .name = "time",
        .register_fn = @import("stdlib/time.zig").register,
    },
    .{
        .name = "network",
        .register_fn = stdlib_main.NetworkModule.register,
    },
    .{
        .name = "json",
        .register_fn = stdlib_main.JsonModule.register,
    },
    .{
        .name = "serde",
        .register_fn = stdlib_main.SerdeModule.register,
    },
    .{
        .name = "symbolic",
        .register_fn = stdlib_main.SymbolicModule.register,
    },
};

var loaded_modules: std.StringHashMap(bool) = undefined;
var dependency_map: std.StringHashMap([]const u8) = undefined;
/// Stores globals defined during the most recent file/module import
pub var last_import_globals: ?std.StringHashMap(@import("value.zig").Value) = null;
var allocator: std.mem.Allocator = undefined;
var initialized: bool = false;

/// Initialize the module registry
pub fn init(alloc: std.mem.Allocator) void {
    allocator = alloc;
    loaded_modules = std.StringHashMap(bool).init(alloc);
    dependency_map = std.StringHashMap([]const u8).init(alloc);
    initialized = true;
}

/// Deinitialize the module registry
pub fn deinit() void {
    if (!initialized) return;
    loaded_modules.deinit();

    var iter = dependency_map.iterator();
    while (iter.next()) |entry| {
        allocator.free(entry.key_ptr.*);
        allocator.free(entry.value_ptr.*);
    }
    dependency_map.deinit();

    if (last_import_globals) |*map| {
        @import("vm.zig").deinitGlobalSnapshot(map);
        last_import_globals = null;
    }

    initialized = false;
}

/// Register a dependency mapping
pub fn registerDependency(name: []const u8, path: []const u8) !void {
    if (!initialized) return error.RegistryNotInitialized;

    const key = try allocator.dupe(u8, name);
    const value = try allocator.dupe(u8, path);

    if (dependency_map.get(name)) |old_path| {
        allocator.free(old_path);
    }

    try dependency_map.put(key, value);
}

/// Load a module by name (lazy loading)
pub fn loadModule(name: []const u8) !void {
    if (!initialized) {
        std.debug.print("Error: Module registry not initialized!\n", .{});
        return error.RegistryNotInitialized;
    }

    // Check if already loaded
    if (loaded_modules.get(name)) |loaded| {
        if (loaded) return; // Already loaded
    }

    if (findBuiltIn(name)) |module| {
        try module.register_fn();
        try loaded_modules.put(module.name, true);
        return;
    }

    // 2. Check registered dependencies from package manager
    if (dependency_map.get(name)) |dep_path| {
        try loadFile(dep_path);
        try loaded_modules.put(name, true);
        return;
    }

    if (execution.active == null)
        std.debug.print("Error: Module '{s}' not found!\n", .{name});
    return error.ModuleNotFound;
}

/// Resolve a named import through the same registered exports as the namespace.
pub fn loadSpecificFunction(module_name: []const u8, func_name: []const u8) !void {
    try loadModule(module_name);
    const module = findBuiltIn(module_name) orelse return;
    const function = stdlib_core.getGlobalRegistry().findExport(module.name, func_name) orelse return error.ModuleMemberNotFound;
    @import("vm.zig").defineNative(function.name, @ptrCast(function.call_fn));
}

/// Resolve a file path, checking dependencies if not found locally
fn resolvePath(path: []const u8, base_file: ?[]const u8) ![]const u8 {
    // 1. Check if it's a built-in module name (don't resolve as file)
    for (MODULE_REGISTRY) |module| {
        if (std.mem.eql(u8, module.name, path)) {
            return error.IsBuiltInModule;
        }
    }

    // 2. Try relative to the current file if it's a relative-looking path or if base_file is provided
    if (base_file) |bf| {
        if (std.fs.path.dirname(bf)) |dir| {
            const joined = try std.fs.path.join(allocator, &[_][]const u8{ dir, path });
            std.Io.Dir.cwd().access(system.global_io, joined, .{}) catch |err| {
                // Let the read report errors on an inaccessible relative module.
                if (execution.active != null and err != error.FileNotFound) return joined;
                allocator.free(joined);
                return resolvePathNoBase(path);
            };
            return joined;
        }
    }

    return resolvePathNoBase(path);
}

fn resolvePathNoBase(path: []const u8) ![]const u8 {
    // Try current working directory
    std.Io.Dir.cwd().access(system.global_io, path, .{}) catch |err| {
        if (execution.active != null and err != error.FileNotFound)
            return try allocator.dupe(u8, path);
        // Check dependency map
        if (dependency_map.get(path)) |dep_path| {
            return try allocator.dupe(u8, dep_path);
        }

        return try allocator.dupe(u8, path);
    };

    return try allocator.dupe(u8, path);
}

/// Load and execute a MufiZ file
pub fn loadFile(path: []const u8) !void {
    try loadFileWithBase(path, null);
}

/// Load and execute a MufiZ file with a base path for relative resolution
/// Scoped to the experimental register interpreter while it runs a script.
pub var file_executor: ?*const fn ([:0]const u8, []const u8) anyerror!void = null;

pub fn loadFileWithBase(path: []const u8, base_file: ?[]const u8) !void {
    if (!initialized) {
        std.debug.print("Error: Module registry not initialized!\n", .{});
        return error.RegistryNotInitialized;
    }

    const resolved_path = resolvePath(path, base_file) catch |err| {
        if (err == error.IsBuiltInModule) return; // Handled by loadModule
        return err;
    };
    defer allocator.free(resolved_path);

    // Read the file
    const source = std.Io.Dir.cwd().readFileAlloc(system.global_io, resolved_path, allocator, std.Io.Limit.limited(1_048_576)) catch |err| {
        if (execution.active != null) return err;
        std.debug.print("Error: Failed to read file '{s}': {any}\n", .{ resolved_path, err });
        return error.FileReadError;
    };
    defer allocator.free(source);

    // Add null terminator for compatibility with C-style string functions
    const source_with_null = allocator.allocSentinel(u8, source.len, 0) catch |err| {
        if (execution.active == null)
            std.debug.print("Error: Failed to allocate memory: {any}\n", .{err});
        return error.OutOfMemory;
    };
    defer allocator.free(source_with_null);
    @memcpy(source_with_null[0..source.len], source);

    // Compile the file
    const compiler_h = @import("compiler.zig");
    const object_h = @import("object.zig");
    const Value = @import("value.zig").Value;
    const vm_module = @import("vm.zig");

    // Snapshot before execution
    const snapshot = try vm_module.snapshotGlobals(allocator);
    defer {
        var mut_s = snapshot;
        vm_module.deinitGlobalSnapshot(&mut_s);
    }

    if (file_executor) |execute_file| {
        try execute_file(source_with_null, resolved_path);
    } else {
        const compiled = if (vm_module.benchmark_source_map) |map|
            compiler_h.compileMapped(source_with_null.ptr, resolved_path, map)
        else
            compiler_h.compile(source_with_null.ptr, resolved_path);
        const function = compiled orelse {
            if (execution.active == null)
                std.debug.print("Error: Failed to compile file '{s}'\n", .{resolved_path});
            return error.CompileError;
        };

        // Create closure and call it in the current VM context
        // Push the function first (will be popped when creating closure)
        vm_module.push(Value{
            .type = .VAL_OBJ,
            .as = .{ .obj = @ptrCast(@alignCast(function)) },
        });
        const closure = object_h.newClosure(@ptrCast(function));
        _ = vm_module.pop();

        // Push the closure on the stack for the call
        vm_module.push(Value{
            .type = .VAL_OBJ,
            .as = .{ .obj = @ptrCast(@alignCast(closure)) },
        });

        const vm_ptr = vm_module.getVM();
        const prev_depth = vm_ptr.frameCount;

        // Call the closure with 0 arguments (pushes a new frame)
        if (!vm_module.call(closure, 0)) {
            if (execution.active == null)
                std.debug.print("Error: Failed to execute file '{s}'\n", .{resolved_path});
            return error.InterpretError;
        }

        // Run until the frame count returns to the previous level
        const result = vm_module.runUntil(prev_depth);
        if (result != .INTERPRET_OK) {
            if (execution.active == null)
                std.debug.print("Error: Failed to execute file '{s}': {any}\n", .{ resolved_path, result });
            return error.InterpretError;
        }
    }

    // Capture what was added
    if (last_import_globals) |*old| {
        vm_module.deinitGlobalSnapshot(old);
        last_import_globals = null;
    }
    last_import_globals = try vm_module.getGlobalsSince(allocator, snapshot);
}

fn findBuiltIn(name: []const u8) ?ModuleInfo {
    for (MODULE_REGISTRY) |module| {
        if (std.mem.eql(u8, module.name, name)) return module;
    }
    return null;
}

pub fn isBuiltInModule(name: []const u8) bool {
    return findBuiltIn(name) != null;
}

/// Check if a module is loaded
pub fn isModuleLoaded(name: []const u8) bool {
    if (!initialized) return false;
    return loaded_modules.get(name) orelse false;
}

/// Populate a module object with its members (constants and functions)
pub fn populateModuleMembers(
    module: *@import("object.zig").ObjModule,
    module_name: []const u8,
    new_globals: ?std.StringHashMap(@import("value.zig").Value),
) !void {
    const vm_module = @import("vm.zig");

    const Value = @import("value.zig").Value;

    const builtin_module = findBuiltIn(module_name);
    if (builtin_module) |builtin| {
        const object = @import("object.zig");
        vm_module.push(Value.init_obj(@ptrCast(module)));
        defer _ = vm_module.pop();
        for (stdlib_core.getGlobalRegistry().functions.items) |function| {
            if (!std.mem.eql(u8, function.module, builtin.name)) continue;
            const native = Value.init_obj(@ptrCast(object.newNative(@ptrCast(function.call_fn))));
            try module.setMember(function.name, native);
        }
        if (builtin.populate_constants) |populate| try populate(module);
        return;
    }

    if (new_globals == null) {
        if (vm_module.vm.globals.entries) |entries| {
            for (entries[0..vm_module.vm.globals.capacity]) |entry| {
                const key = entry.key orelse continue;
                if (entry.deleted or !vm_module.isPublicGlobal(key)) continue;
                try module.setMember(key.chars[0..key.length], entry.value);
            }
        }
        return;
    }

    // Use the provided new_globals (snapshot result)

    var iter = new_globals.?.iterator();

    while (iter.next()) |entry| {
        const name = entry.key_ptr.*;

        const value = entry.value_ptr.*;

        // Extract Objekt String for public check

        const object_h = @import("object.zig");

        const name_obj = object_h.copyString(name.ptr, name.len);

        // We only add PUB members to module objects for user modules

        if (vm_module.isPublicGlobal(name_obj)) {
            try module.setMember(name, value);
        }
    }
}
