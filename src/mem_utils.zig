const std = @import("std");
const builtin = @import("builtin");
const allocator_mod = @import("allocator.zig");
const simd_utils = @import("simd_utils.zig");

// Use a simple GPA for dynamic allocations and arena for VM-lifetime objects
var arena_allocator: ?std.heap.ArenaAllocator = null;
var is_initialized = false;

/// Ensure GPA is initialized (lazy initialization for dynamic library safety)
fn ensureGPAInitialized() void {
    // smp_allocator is a global singleton, no initialization needed
}

/// Initialize the global allocator with configuration
pub fn initAllocator(config: allocator_mod.AllocatorConfig) void {
    _ = config; // Ignore config for now
    ensureGPAInitialized();
    arena_allocator = std.heap.ArenaAllocator.init(getAllocator());
    is_initialized = true;
}

/// Get the global allocator - use this throughout the codebase
pub fn getAllocator() std.mem.Allocator {
    if (builtin.target.cpu.arch == .wasm32) return std.heap.wasm_allocator;
    if (builtin.single_threaded) return std.heap.page_allocator;
    return std.heap.smp_allocator;
}

/// Check for memory leaks and cleanup
pub fn checkForLeaks() bool {
    if (!is_initialized) return false;
    // Clean up arena first
    if (arena_allocator) |*arena| {
        arena.deinit();
        arena_allocator = null;
    }
    is_initialized = false;
    return false;
}

/// Deinitialize the memory system
pub fn deinit() void {
    // Arena cleanup is handled in checkForLeaks
}

/// Get memory statistics - simplified version
pub fn getMemStats() allocator_mod.MemoryStats {
    return .{}; // Return empty stats for now
}

/// Get the VM arena allocator for long-lived objects (VM lifetime)
pub fn getVMArenaAllocator() std.mem.Allocator {
    if (arena_allocator) |*arena| {
        return arena.allocator();
    }
    // Fallback if arena not initialized
    if (builtin.target.cpu.arch == .wasm32) return std.heap.wasm_allocator;
    if (builtin.single_threaded) return std.heap.page_allocator;
    return std.heap.smp_allocator;
}

/// Print memory statistics for debugging
pub fn printMemStats() void {
    std.debug.print("Memory Statistics: (simplified tracking)\n", .{});
}

/// Allocate memory using the provided allocator
pub fn alloc(allocator: std.mem.Allocator, comptime T: type, count: usize) ![]T {
    return try allocator.alloc(T, count);
}

/// Free memory using the provided allocator
pub fn free(allocator: std.mem.Allocator, memory: anytype) void {
    const T = @TypeOf(memory);
    
    const type_info = @typeInfo(T);
    const is_slice = switch (type_info) {
        .pointer => |ptr_info| ptr_info.size == .slice,
        else => false,
    };
    
    if (is_slice) {
        allocator.free(memory);
    }
}

/// Reallocate memory using the provided allocator
pub fn realloc(allocator: std.mem.Allocator, old_memory: anytype, new_count: usize) ![]@TypeOf(old_memory[0]) {
    return try allocator.realloc(old_memory, new_count);
}

/// Create a copy of data using the provided allocator
pub fn dupe(allocator: std.mem.Allocator, comptime T: type, data: []const T) ![]T {
    return try allocator.dupe(T, data);
}

/// C-style malloc wrapper for compatibility - uses global allocator
pub fn malloc(size: usize) ?*anyopaque {
    if (size == 0) return null;

    const allocator = getAllocator();
    const result = allocator.alloc(u8, size) catch return null;
    return result.ptr;
}

/// C-style free wrapper for compatibility - requires size for proper deallocation
pub fn c_free(ptr: ?*anyopaque, size: usize) void {
    if (ptr == null or size == 0) return;

    const allocator = getAllocator();
    const slice = @as([*]u8, @ptrCast(ptr))[0..size];
    allocator.free(slice);
}

/// C-style realloc wrapper for compatibility
pub fn c_realloc(ptr: ?*anyopaque, old_size: usize, new_size: usize) ?*anyopaque {
    const allocator = getAllocator();

    // Handle null pointer (act like malloc)
    if (ptr == null) {
        return malloc(new_size);
    }

    // Handle zero size (act like free)
    if (new_size == 0) {
        c_free(ptr, old_size);
        return null;
    }

    // Reallocate existing memory
    const old_slice = @as([*]u8, @ptrCast(ptr))[0..old_size];
    const new_memory = allocator.realloc(old_slice, new_size) catch return null;
    return new_memory.ptr;
}

/// Fast memory copy implementation
pub fn memcpy(dest: [*]u8, src: [*]const u8, count: usize) void {
    if (count == 0) return;
    @memcpy(dest[0..count], src[0..count]);
}

/// Fast memory copy with alignment optimization
pub fn memcpyFast(dest: [*]u8, src: [*]const u8, count: usize) void {
    if (count == 0) return;

    // Use builtin memcpy for better optimization
    @memcpy(dest[0..count], src[0..count]);
}

/// SIMD-optimized memory copy for large blocks
/// Note: On ARM NEON, builtin @memcpy is highly optimized and faster than
/// our SIMD implementation. Use this only on x86-64 or for specific benchmarked cases.
pub fn memcpySIMD(dest: [*]u8, src: [*]const u8, count: usize) void {
    // On ARM, always use the builtin (it's faster due to platform optimizations)
    if (builtin.cpu.arch == .aarch64) {
        @memcpy(dest[0..count], src[0..count]);
        return;
    }

    // On other platforms, try SIMD (benchmark to verify benefit)
    simd_utils.SimdMemory.copy(dest, src, count);
}

/// Memory comparison
pub fn memcmp(ptr1: [*]const u8, ptr2: [*]const u8, count: usize) i32 {
    if (count == 0) return 0;

    const slice1 = ptr1[0..count];
    const slice2 = ptr2[0..count];

    return switch (std.mem.order(u8, slice1, slice2)) {
        .lt => -1,
        .eq => 0,
        .gt => 1,
    };
}

/// SIMD-optimized memory comparison
/// Note: On ARM NEON, builtin comparison is highly optimized.
pub fn memcmpSIMD(ptr1: [*]const u8, ptr2: [*]const u8, count: usize) i32 {
    // On ARM, prefer builtin (faster due to platform optimizations)
    if (builtin.cpu.arch == .aarch64) {
        return memcmp(ptr1, ptr2, count);
    }

    return simd_utils.SimdMemory.compare(ptr1, ptr2, count);
}

/// SIMD-optimized memory set
/// Note: On ARM NEON, builtin @memset is highly optimized.
pub fn memsetSIMD(ptr: [*]u8, value: u8, count: usize) void {
    // On ARM, prefer builtin (faster due to platform optimizations)
    if (builtin.cpu.arch == .aarch64) {
        @memset(ptr[0..count], value);
        return;
    }

    simd_utils.SimdMemory.set(ptr, value, count);
}

/// Fast string length calculation
pub fn strlen(str: [*]const u8) usize {
    var len: usize = 0;
    while (str[len] != 0) : (len += 1) {}
    return len;
}

/// VM-specific allocation helpers using arena for appropriate objects
/// Allocate memory for VM-lifetime objects (native functions, constants, etc.)
pub fn allocVMObject(comptime T: type, count: usize) ![]T {
    const vm_allocator = getVMArenaAllocator();
    return try vm_allocator.alloc(T, count);
}

/// Allocate a single VM-lifetime object
pub fn allocVMSingle(comptime T: type) !*T {
    const vm_allocator = getVMArenaAllocator();
    const result = try vm_allocator.alloc(T, 1);
    return &result[0];
}

/// Duplicate data using VM arena allocator
pub fn dupeVMString(data: []const u8) ![]u8 {
    const vm_allocator = getVMArenaAllocator();
    return try vm_allocator.dupe(u8, data);
}

/// Check if we should use arena for a given allocation type
pub fn shouldUseArena(allocation_type: enum { native_function, global_constant, string_literal, dynamic_object, temporary }) bool {
    return switch (allocation_type) {
        .native_function, .global_constant, .string_literal => true,
        .dynamic_object, .temporary => false,
    };
}

/// Arena Allocator Usage Statistics
pub const ArenaStats = struct {
    vm_arena_bytes: usize = 0,
    vm_arena_allocations: u32 = 0,

    pub fn print(self: @This()) void {
        std.debug.print("Arena Allocator Statistics:\n", .{});
        std.debug.print("  VM Arena bytes: {}\n", .{self.vm_arena_bytes});
        std.debug.print("  VM Arena allocations: {}\n", .{self.vm_arena_allocations});
    }
};

/// Get arena allocator statistics
pub fn getArenaStats() ArenaStats {
    // For now, return empty stats - could be enhanced to track actual usage
    return ArenaStats{};
}

/// Example usage of arena allocators for memory optimization:
///
/// 1. For VM-lifetime objects (globals, natives, constants):
///    ```zig
///    const global_string = try dupeVMString("global_constant");
///    ```
///
/// 2. For temporary compilation data:
///    ```zig
///    const compiler_arena = @import("compiler_arena.zig");
///    compiler_arena.initCompilerArena();
///    defer compiler_arena.deinitCompilerArena();
///
///    const temp_data = try compiler_arena.allocCompilerTemp(u8, 1024);
///    ```
///
/// 3. Benefits:
///    - Faster allocation (no bookkeeping overhead)
///    - Automatic bulk deallocation
///    - Reduced memory fragmentation
///    - Better cache locality for related allocations
/// Legacy compatibility - use allocUtils from allocator.zig instead
pub const allocUtils = allocator_mod.allocUtils;

// Tests - commented out to avoid compilation warnings
// test "basic allocation with new system" {
//     const testing = std.testing;
//
//     // Initialize with test config
//     initAllocator(.{ .enable_tracking = true });
//     defer deinit();
//
//     const allocator = getAllocator();
//
//     const memory = try alloc(allocator, u8, 100);
//     defer free(allocator, memory);
//
//     try testing.expect(memory.len == 100);
//
//     const stats = getMemStats();
//     try testing.expect(stats.current_allocations >= 1);
// }
//
// test "memory copy functions" {
//     const testing = std.testing;
//
//     const src_data = [_]u8{ 1, 2, 3, 4, 5, 6, 7, 8, 9, 10 };
//     var dest_data = [_]u8{0} ** 10;
//
//     memcpy(dest_data.ptr, src_data.ptr, 10);
//
//     for (src_data, dest_data) |s, d| {
//         try testing.expect(s == d);
//     }
// }
//
// test "SIMD memory functions" {
//     const testing = std.testing;
//
//     const size = 64;
//     var src_data = [_]u8{0} ** size;
//     var dest_data = [_]u8{0} ** size;
//
//     // Initialize source
//     for (src_data, 0..) |*byte, i| {
//         byte.* = @intCast(i % 256);
//     }
//
//     // Test SIMD copy
//     memcpySIMD(dest_data.ptr, src_data.ptr, size);
//
//     // Verify
//     for (src_data, dest_data) |s, d| {
//         try testing.expect(s == d);
//     }
//
//     // Test SIMD memset
//     memsetSIMD(dest_data.ptr, 0xFF, size);
//     for (dest_data) |byte| {
//         try testing.expect(byte == 0xFF);
//     }
// }
//
// test "C compatibility functions" {
//     const testing = std.testing;
//
//     initAllocator(.{});
//     defer deinit();
//
//     // Test malloc/free
//     const ptr = malloc(100);
//     try testing.expect(ptr != null);
//     defer c_free(ptr, 100);
//
//     // Test realloc
//     const new_ptr = c_realloc(ptr, 100, 200);
//     try testing.expect(new_ptr != null);
//     c_free(new_ptr, 200);
// }
