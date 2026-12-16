# MufiZ Library API Documentation

**Version:** 0.12.0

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

### Typed execution

Use `interpretWithContext` for new Zig integrations. It accepts a bounded
source slice, rejects embedded NUL bytes, and handles termination internally.
Set `SourceInput.path` to identify the source in diagnostics and resolve
relative imports.

`interpretWithContext` returns a Zig error union and keeps diagnostics on
the supplied context. The first typed paths cover scanner and parser reports,
collection bounds errors, and malformed JSON. File imports report
`ModuleNotFound`, `ModuleReadFailed`, or `SourceTooLarge` at the import
site. Named imports and module member access can report
`ModuleMemberNotFound` or `PrivateExport`. Failures inside imported code
retain their original diagnostic.
Other failures can still return
`CompileError` or `RuntimeError` through the legacy paths.

```zig
var context = mufiz.ExecutionContext.init(allocator);
defer context.deinit();

mufiz.interpretWithContext(&context, .{
    .path = "example.mufi",
    .bytes = "var values = [2, 4]; values[2];",
}) catch |err| {
    for (context.diagnostics()) |diagnostic| {
        std.debug.print("{s}: {s}\n", .{ diagnostic.code, diagnostic.message });
    }
    return err;
};
```

Initialize MufiZ before calling this API. The context owns the returned
diagnostic data until its next evaluation, reset, or deinitialization.
Check `context.truncated` to detect omitted diagnostics. Execution still
uses the global VM and must be serialized by the caller.

### CLI JSON diagnostics

Script runs and the terminal REPL use the typed API by default. The CLI
renders text diagnostics on stderr with source excerpts and fix previews
when source and a suggested edit are available. For script runs, `--diagnostics=json`
writes a single result document to stderr, including
script setup failures such as a missing file. The JSON envelope contains:

| Field | Meaning |
| --- | --- |
| `schemaVersion` | Integer schema version, currently `1`. |
| `error` | Zig error name as a string, or `null` on success. |
| `diagnostics` | List of records containing `code`, `severity`, `phase`, `message`, `primarySpan`, `stack`, `importSites`, `suggestions`, and `stackTruncated`. |
| `truncated` | Whether diagnostic records were dropped due to allocation failure or the report limit. |

`primarySpan.startByte` and `endByte` are zero-based UTF-8 offsets with an
exclusive end. Lines and columns are one-based. Columns currently count
bytes. Coordinates may be null when unavailable, including for runtime
instructions that have line information only. Stack frames are ordered
from the failing frame toward its callers. Imported modules have their own
source paths and byte offsets. A nested compile error may include
`importSites` in nearest-to-farthest order. Each site provides the source
path and line of an import that led to the failure.

Each suggestion has a `message` and may include a `fix` or `example` as
text. When a suggestion also includes an `edit`, its `start` and `end`
are half-open UTF-8 byte offsets in the primary source file. Preview the
edit by replacing that range with `fix`. Suggestions are advisory. A
misspelled named import can suggest a unique close match from the module’s
public exports. An unresolved variable read can suggest a visible local
or captured binding and include the byte range of the misspelling. The
parser can suggest missing punctuation, and an index error can describe
the valid range.

For typed runs, invalid calls in `io`, `types`, and `collections` report
named Zig errors. Malformed numeric strings report `InvalidConversion`;
numeric overflow reports `NumberOutOfRange`. An stdin read failure reports
`InputReadFailed`, and EOF still yields an empty string. Collection failures
can report `IndexOutOfBounds`, `DimensionMismatch`, or `EmptyCollection`.
A missing hash key and an empty linked-list pop still yield `nil`.
Untyped callers retain the former conversion fallbacks. Vector statistics
use populated elements when checking lengths and computing results.

Typed JSON readers consume a complete document and decode string escapes.
JSON `null` becomes Mufi `nil` and round-trips as `null`. In typed runs,
`nil` has its own value tag and compares unequal to numeric zero. The legacy
execution path retains its historical zero representation.

Malformed JSON reports `InvalidJson`. Numbers outside MufiZ’s representation
report `NumberOutOfRange`. JSON output rejects unsupported objects and
non-finite numeric values with `UnsupportedSerializationValue`. Excessive
nesting reports `SerializationLimitExceeded`. Serde reports unknown formats
as `UnsupportedSerializationFormat` and malformed TOML or YAML reported by
their parsers as `InvalidSerializedData`. JSON validation predicates return
a Boolean for syntax and can report allocation failures.

Matrix and tensor operations distinguish invalid operand types, incompatible
dimensions or rank, and out-of-bounds indices. Constructor dimensions must be
positive and the backing storage size must fit the target address space.
Inversion and linear solving can report `SingularMatrix`, QR can report
`RankDeficient`, and Cholesky can report `MatrixNotPositiveDefinite`.
A singular determinant is zero and a singular condition number is infinity.
Tensor element-wise division reports `DivisionByZero` for either signed zero,
including elements processed by the SIMD loop.

Scanner diagnostics include byte spans for unexpected characters and
unterminated strings or block comments. A missing string delimiter can
include an insertion preview. Oversized vector and matrix literals are
diagnosed before their counts can overflow the bytecode operands.

Typed VM calls distinguish wrong argument counts, non-callable values,
missing properties and methods, division by zero, and exhausted call
frames. Detected invalid opcode and constant operands report
`InvalidBytecode`. Detected inconsistent internal state reports
`VmInvariant`. Runtime error recovery closes captured locals before
reusing the stack so closures published earlier in a failed evaluation
retain their captured values.

An empty diagnostic list can accompany a non-null error for setup failures
or execution paths that have yet to produce a structured diagnostic. Treat
`error` and the exit status as the execution result. Use diagnostic codes
for classification and messages for display.

### Basic Usage

```zig
const std = @import("std");
const mufiz = @import("mufiz");

pub fn main() !void {
    try mufiz.init(.{});
    defer mufiz.deinit();

    var context = mufiz.ExecutionContext.init(std.heap.page_allocator);
    defer context.deinit();

    mufiz.interpretWithContext(&context, .{
        .path = "example.mufi",
        .bytes = "print(42);",
    }) catch |err| {
        for (context.diagnostics()) |diagnostic| {
            std.debug.print("{s}: {s}\n", .{ diagnostic.code, diagnostic.message });
        }
        return err;
    };
}
```

### Migrating from the numeric API

- Replace `interpret(source)` with `interpretWithContext(&context, .{ .bytes = source })`.
  Pass the slice without its terminating NUL. Use `Runner.runFileWithContext`
  for file-based execution.
- Replace numeric status checks with Zig error handling. On failure, read
  `context.diagnostics()` and use `context.truncated` to detect omitted
  records. The Zig error remains the execution result even when the list
  is empty. Copy any diagnostics you need to keep across evaluations.
- Review CLI scripts that rely on legacy fallbacks when upgrading.
  Typed execution distinguishes `nil` from zero, and migrated library
  operations can return a named error where legacy execution used a sentinel.

`interpret`, `Runner.runFile`, and the numeric result constants remain
supported throughout 0.12.x. There is no scheduled removal. A future
deprecation will be announced in release notes before removal. The CLI
uses text diagnostics by default, with structured reports available
through `--diagnostics=json`. Use `--legacy` for script runs that still
require the earlier execution behavior.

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

#### Legacy numeric interpretation

```zig
pub fn interpret(source: []const u8) u8
```

Interpret a NUL-terminated MufiZ source buffer through the compatibility API.
The terminator must be present in the backing buffer.

**Returns:**
- `OK` (0) - Success
- `COMPILE_ERROR` (1) - Compilation failed
- `RUNTIME_ERROR` (2) - Runtime error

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

**Version:** 0.12.0

**License:** MIT