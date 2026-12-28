const std = @import("std");
const Value = @import("value.zig").Value;
const vm = @import("vm.zig");
const execution = @import("execution.zig");
const conv = @import("conv.zig");

// Improved type system for parameter validation
pub const ParamType = enum(u8) {
    any = 0,
    int = 1,
    double = 2,
    bool = 3,
    nil = 4,
    object = 5,
    complex = 6,
    number = 7, // int or double
    string = 8,
    matrix,
    tensor,
    float_vector,
    array,
    numeric_sequence,

    pub fn matches(self: ParamType, value: Value) bool {
        return switch (self) {
            .any => true,
            .int => value.is_int(),
            .double => value.is_double(),
            .bool => value.is_bool(),
            .nil => value.is_nil(),
            .object => value.is_obj(),
            .complex => value.is_complex(),
            .number => value.is_prim_num(),
            .string => value.is_string(),
            .matrix => value.is_obj_type(.OBJ_TENSOR) and value.as_tensor().rank == 2 and value.as_tensor().dtype == .float,
            .tensor => value.is_obj_type(.OBJ_TENSOR) and value.as_tensor().dtype == .float,
            .array => value.is_obj_type(.OBJ_TENSOR),
            .float_vector => value.is_fvec(),
            .numeric_sequence => value.numericSequence() != null,
        };
    }

    pub fn toString(self: ParamType) []const u8 {
        return switch (self) {
            .any => "Any",
            .int => "Int",
            .double => "Double",
            .bool => "Bool",
            .nil => "Nil",
            .object => "Object",
            .complex => "Complex",
            .number => "Number",
            .string => "String",
            .matrix => "Matrix",
            .tensor => "Tensor",
            .array => "Array",
            .float_vector => "Growable numeric array",
            .numeric_sequence => "Rank-1 numeric array or vector",
        };
    }
};

// Function parameter specification
pub const ParamSpec = struct {
    name: []const u8,
    type: ParamType,
    optional: bool = false,
    variadic: bool = false,
};

// Function metadata for automatic registration and documentation
pub const FunctionMeta = struct {
    name: []const u8,
    module: []const u8,
    description: []const u8,
    params: []const ParamSpec,
    return_type: ParamType = .any,
    examples: []const []const u8 = &[_][]const u8{},
};

// Result type for validation
const ValidationResult = union(enum) {
    ok,
    wrong_argc: struct { expected: usize, got: i32 },
    wrong_type: struct { param_idx: usize, expected: ParamType, got: []const u8 },
};

// Native function wrapper with automatic validation
pub fn NativeWrapper(comptime meta: FunctionMeta, comptime func: anytype) type {
    return struct {
        pub const function_meta = meta;

        pub fn call(argc: i32, args: [*]Value) Value {
            const typed_validation = comptime std.mem.eql(u8, meta.module, "io") or
                std.mem.eql(u8, meta.module, "network") or
                std.mem.eql(u8, meta.module, "path") or std.mem.eql(u8, meta.module, "filesystem") or std.mem.eql(u8, meta.module, "time") or
                std.mem.eql(u8, meta.module, "types") or std.mem.eql(u8, meta.module, "collections") or
                std.mem.eql(u8, meta.module, "json") or std.mem.eql(u8, meta.module, "serde") or
                std.mem.eql(u8, meta.module, "matrix") or std.mem.eql(u8, meta.module, "tensor") or std.mem.eql(u8, meta.module, "array");

            // Validate argument count
            const min_required = blk: {
                var count: usize = 0;
                for (meta.params) |param| {
                    if (!param.optional) count += 1;
                }
                break :blk count;
            };
            const max_allowed = meta.params.len;
            const variadic = max_allowed > 0 and meta.params[max_allowed - 1].variadic;

            if (argc < 0 or @as(usize, @intCast(argc)) < min_required or (!variadic and @as(usize, @intCast(argc)) > max_allowed)) {
                if (typed_validation and variadic) return diagnosticError(error.WrongArgumentCount, "WRONG_ARGUMENT_COUNT", "{s}() expects at least {d} arguments, got {d}.", .{ meta.name, min_required, argc });
                if (typed_validation) return diagnosticError(error.WrongArgumentCount, "WRONG_ARGUMENT_COUNT", "{s}() expects {d} to {d} arguments, got {d}.", .{ meta.name, min_required, max_allowed, argc });
                return stdlib_error("{}() expects {}-{} arguments, got {}", .{ meta.name, min_required, max_allowed, argc });
            }

            // Validate argument types
            for (meta.params, 0..) |param, i| {
                if (i >= @as(usize, @intCast(argc))) {
                    if (!param.optional) {
                        return stdlib_error("{}() missing required parameter: {}", .{ meta.name, param.name });
                    }
                    break;
                }

                if (!param.type.matches(args[i])) {
                    if (typed_validation) return diagnosticError(error.TypeMismatch, "TYPE_MISMATCH", "{s}() expects {s} for '{s}', got {s}.", .{ meta.name, param.type.toString(), param.name, conv.what_is(args[i]) });
                    return stdlib_error("{}() parameter '{}' expects {}, got {}", .{ meta.name, param.name, param.type.toString(), conv.what_is(args[i]) });
                }
            }

            // Call the actual function
            return @call(.auto, func, .{ argc, args });
        }
    };
}

// Registry for automatic function discovery
pub const FunctionRegistry = struct {
    functions: std.ArrayList(RegisteredFunction),
    allocator: std.mem.Allocator,

    const RegisteredFunction = struct {
        name: []const u8,
        module: []const u8,
        description: []const u8,
        params: []const ParamSpec,
        return_type: ParamType,
        examples: []const []const u8,
        call_fn: *const fn (argc: i32, args: [*]Value) Value,
    };

    pub fn init(allocator: std.mem.Allocator) FunctionRegistry {
        return .{
            .functions = .empty,
            .allocator = allocator,
        };
    }

    pub fn deinit(self: *FunctionRegistry) void {
        self.functions.deinit(self.allocator);
    }

    pub fn register(self: *FunctionRegistry, comptime wrapper: anytype) !void {
        const meta = wrapper.function_meta;
        try self.functions.append(self.allocator, .{
            .name = meta.name,
            .module = meta.module,
            .description = meta.description,
            .params = meta.params,
            .return_type = meta.return_type,
            .examples = meta.examples,
            .call_fn = wrapper.call,
        });
    }

    /// Register the module's declared public exports for imports and documentation.
    pub fn registerExports(self: *FunctionRegistry, comptime module: []const u8, comptime exports: anytype) !void {
        inline for (exports) |wrapper| {
            if (comptime !std.mem.eql(u8, module, wrapper.function_meta.module))
                @compileError("Export belongs to a different standard-library module");
            if (self.findExport(module, wrapper.function_meta.name) == null)
                try self.register(wrapper);
        }
    }

    pub fn findExport(self: *const FunctionRegistry, module: []const u8, name: []const u8) ?RegisteredFunction {
        for (self.functions.items) |function| {
            if (std.mem.eql(u8, function.module, module) and std.mem.eql(u8, function.name, name))
                return function;
        }
        return null;
    }

    pub fn registerAll(self: *FunctionRegistry) void {
        for (self.functions.items) |func| {
            if (std.mem.eql(u8, func.module, "io") or
                std.mem.eql(u8, func.module, "types") or
                std.mem.eql(u8, func.module, "utils") or
                std.mem.eql(u8, func.module, "collections") or
                std.mem.eql(u8, func.module, "math") or
                std.mem.eql(u8, func.module, "matrix") or
                std.mem.eql(u8, func.module, "json") or
                std.mem.eql(u8, func.module, "serde") or
                std.mem.eql(u8, func.module, "tensor") or
                std.mem.eql(u8, func.module, "symbolic"))
            {
                vm.defineNative(func.name, @ptrCast(func.call_fn));
            }
        }
        // Core globals such as clear take precedence over compatibility exports.
        for (self.functions.items) |func| {
            if (std.mem.eql(u8, func.module, "core"))
                vm.defineNative(func.name, @ptrCast(func.call_fn));
        }
    }

    pub fn printDocs(self: *FunctionRegistry) void {
        var current_module: ?[]const u8 = null;

        for (self.functions.items) |func| {
            if (current_module == null or !std.mem.eql(u8, current_module.?, func.module)) {
                current_module = func.module;
                std.debug.print("\n=== {s} Module ===\n", .{func.module});
            }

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

    pub fn getFunctionCount(self: *FunctionRegistry) usize {
        return self.functions.items.len;
    }

    pub fn getModuleFunctionCount(self: *FunctionRegistry, module_name: []const u8) usize {
        var count: usize = 0;
        for (self.functions.items) |func| {
            if (std.mem.eql(u8, func.module, module_name)) {
                count += 1;
            }
        }
        return count;
    }
};

// Global registry instance
var global_registry: ?FunctionRegistry = null;

pub fn getGlobalRegistry() *FunctionRegistry {
    if (global_registry == null) {
        // Initialize with a default allocator - in practice you'd want to pass this in
        global_registry = FunctionRegistry.init(std.heap.page_allocator);
    }
    return &global_registry.?;
}

// Improved error handling with consistent formatting
pub fn stdlib_error(comptime fmt: []const u8, args: anytype) Value {
    // Temporarily disable formatting to fix compile issues
    _ = fmt;
    _ = args;
    return Value.init_nil();
}

/// Native functions signal typed failures before returning through the Value ABI.
pub fn diagnosticError(
    failure: execution.InterpretError,
    code: []const u8,
    comptime format: []const u8,
    args: anytype,
) Value {
    if (execution.active != null) {
        var buffer: [512]u8 = undefined;
        const message = std.fmt.bufPrint(&buffer, format, args) catch "Standard library operation failed.";
        _ = vm.captureRuntimeDiagnostic(failure, code, message);
    }
    return Value.init_nil();
}

// Macro for easy function definition
pub fn DefineFunction(
    comptime name: []const u8,
    comptime module: []const u8,
    comptime description: []const u8,
    comptime params: []const ParamSpec,
    comptime return_type: ParamType,
    comptime examples: []const []const u8,
    comptime func: anytype,
) type {
    const meta = FunctionMeta{
        .name = name,
        .module = module,
        .description = description,
        .params = params,
        .return_type = return_type,
        .examples = examples,
    };
    return NativeWrapper(meta, func);
}

// Helper macros for common parameter patterns
pub const NoParams = &[_]ParamSpec{};
pub const OneNumber = &[_]ParamSpec{.{ .name = "value", .type = .number }};
pub const TwoNumbers = &[_]ParamSpec{
    .{ .name = "a", .type = .number },
    .{ .name = "b", .type = .number },
};
pub const OneAny = &[_]ParamSpec{.{ .name = "value", .type = .any }};
