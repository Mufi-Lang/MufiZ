# MufiZ Library API Documentation

**Version:** 0.11.0+  
**Last Updated:** 2024  
**Language:** Zig

---

## Overview

MufiZ can be used as both a standalone interpreter and as an embeddable library. This document covers the Zig library API.

### Use Cases

- **Embedded Scripting** - Add MufiZ as a scripting language to your application
- **Build Tools** - Create custom build tools using MufiZ
- **Testing Frameworks** - Use MufiZ for test scripting
- **Package Management** - Programmatically manage MufiZ projects
- **Code Formatting** - Format MufiZ code from your tools

---

## Zig Library API

### Installation

Add MufiZ as a dependency in your `build.zig.zon`:

```zon
.{
    .name = "my-project",
    .version = "0.1.0",
    .dependencies = .{
        .mufiz = .{
            .url = "https://github.com/Mustafif/MufiZ",
            .hash = "...",
        },
    },
}
```

Then in your `build.zig`:

```zig
const mufiz_dep = b.dependency("mufiz", .{
    .target = target,
    .optimize = optimize,
});
exe.root_module.addImport("mufiz", mufiz_dep.module("mufiz"));
```

### Basic Usage

```zig
const std = @import("std");
const mufiz = @import("mufiz");

pub fn main() !void {
    // Initialize the library
    try mufiz.init(.{
        .enable_leak_detection = true,
        .enable_tracking = true,
        .enable_safety = true,
    });
    defer mufiz.deinit();

    // Interpret some code
    const result = mufiz.interpret("var x = 42; println(x);");
    
    if (result == mufiz.OK) {
        std.debug.print("Execution successful!\n", .{});
    }
}
```

### Core Functions

#### Initialization

```zig
pub fn init(options: InitOptions) !void
```

Initialize the MufiZ library. Must be called before any other library functions.

**Parameters:**
- `options` - Configuration options for initialization

**Options:**
```zig
pub const InitOptions = struct {
    enable_leak_detection: bool = false,
    enable_tracking: bool = false,
    enable_safety: bool = false,
};
```

**Errors:**
- `LibraryError.AlreadyInitialized` - Library already initialized

**Example:**
```zig
try mufiz.init(.{
    .enable_leak_detection = true,
    .enable_tracking = false,
    .enable_safety = true,
});
```

---

#### Cleanup

```zig
pub fn deinit() void
```

Clean up and deinitialize the library. Should be called when done. Idempotent.

**Example:**
```zig
defer mufiz.deinit();
```

---

#### Interpretation

```zig
pub fn interpret(source: []const u8) u8
```

Interpret MufiZ source code.

**Parameters:**
- `source` - MufiZ source code as a byte slice

**Returns:**
- `OK` (0) - Success
- `COMPILE_ERROR` (65) - Compilation failed
- `RUNTIME_ERROR` (70) - Runtime error

**Example:**
```zig
const source = "var x = 10; println(x);";
const result = mufiz.interpret(source);
if (result != mufiz.OK) {
    std.debug.print("Execution failed with code: {}\n", .{result});
}
```

---

#### Get Allocator

```zig
pub fn getAllocator() !std.mem.Allocator
```

Get the global allocator used by the library.

**Returns:** The allocator instance

**Errors:**
- `LibraryError.NotInitialized` - Library not initialized

**Example:**
```zig
const allocator = try mufiz.getAllocator();
const buffer = try allocator.alloc(u8, 100);
defer allocator.free(buffer);
```

---

### Package Management API

#### Initialize Project

```zig
pub fn pmInit(allocator: std.mem.Allocator, project_name: []const u8) !void
```

Initialize a new MufiZ project in the current directory.

**Example:**
```zig
const allocator = std.heap.page_allocator;
try mufiz.pmInit(allocator, "my-project");
```

---

#### Create New Project

```zig
pub fn pmNew(allocator: std.mem.Allocator, project_name: []const u8) !void
```

Create a new MufiZ project in a new directory.

**Example:**
```zig
try mufiz.pmNew(allocator, "my-new-project");
```

---

#### Install Dependencies

```zig
pub fn pmInstall(allocator: std.mem.Allocator) !void
```

Install all dependencies from mufi.zon.

**Example:**
```zig
try mufiz.pmInstall(allocator);
```

---

#### Add Dependency

```zig
pub fn pmAddDependency(
    allocator: std.mem.Allocator,
    name: []const u8,
    url: []const u8,
    version: []const u8,
) !void
```

Add a dependency to mufi.zon.

**Example:**
```zig
try mufiz.pmAddDependency(
    allocator,
    "http",
    "https://github.com/user/mufiz-http",
    "v1.0.0",
);
```

---

### Formatting API

#### Format Source

```zig
pub fn formatSource(allocator: std.mem.Allocator, source: []const u8) ![]const u8
```

Format MufiZ source code. Returns allocated string (caller must free).

**Example:**
```zig
const source = "var x=10+20;";
const formatted = try mufiz.formatSource(allocator, source);
defer allocator.free(formatted);
std.debug.print("Formatted: {s}\n", .{formatted});
```

---

#### Format File

```zig
pub fn formatFile(allocator: std.mem.Allocator, filepath: []const u8) !void
```

Format a MufiZ file in-place.

**Example:**
```zig
try mufiz.formatFile(allocator, "src/main.mufi");
```

---

#### Check Formatting

```zig
pub fn needsFormatting(allocator: std.mem.Allocator, source: []const u8) !bool
```

Check if source needs formatting.

**Example:**
```zig
const source = "var x=10;";
const needs = try mufiz.needsFormatting(allocator, source);
if (needs) {
    std.debug.print("File needs formatting\n", .{});
}
```

---

### Advanced Usage

#### Running Scripts from Files

```zig
const mufiz = @import("mufiz");

pub fn main() !void {
    try mufiz.init(.{});
    defer mufiz.deinit();
    
    const allocator = try mufiz.getAllocator();
    var runner = mufiz.Runner.init(allocator);
    defer runner.deinit();
    
    try runner.setMain(@constCast("script.mufi"));
    try runner.runFile();
}
```

---

#### REPL Integration

```zig
const mufiz = @import("mufiz");

pub fn main() !void {
    try mufiz.init(.{});
    defer mufiz.deinit();
    
    try mufiz.startRepl();
}
```

---

## Best Practices

### Memory Management

1. **Always call deinit()**: Use `defer` in Zig
2. **Enable leak detection** in development:
   ```zig
   try mufiz.init(.{ .enable_leak_detection = true });
   ```

### Error Handling

1. **Check return values**: Always check error codes
2. **Use proper cleanup**: Ensure cleanup runs even on errors
3. **Log errors**: Provide meaningful error messages

### Thread Safety

**Current Status:** MufiZ is **NOT** thread-safe.

- Use one instance per thread, or
- Implement external synchronization

**Future:** Thread-safe API planned for v0.12.0

---

## Performance Considerations

### Initialization Overhead

- ~1-2ms on modern hardware
- Initialize once, reuse for multiple interpretations

### Interpretation Performance

- ~10-50x slower than native code (typical for interpreters)
- Optimized for developer productivity, not raw speed
- JIT compilation planned for future releases

### Memory Usage

- Base: ~2-5 MB
- Per script: ~100-500 KB
- Enable tracking to monitor usage

---

## Troubleshooting

### Crashes on Init

Check Zig version compatibility:
- Use the Zig version in `.zig_version`
- Rebuild if Zig version changed

---

## Resources

- **GitHub**: https://github.com/Mustafif/MufiZ
- **Documentation**: https://mufi-lang.mokareads.org
- **Examples**: See `examples/` directory

---

**Version:** 0.11.0+  
**Last Updated:** 2024  
**License:** MIT