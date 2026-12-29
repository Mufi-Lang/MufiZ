# MufiZ

> This project uses the Zig `v0.17.1`

🌐 [mufi-lang.org](https://mufi-lang.org)

This project aims to integrate the Mufi-Lang compiler with the Zig language by using the
Zig Build system. We hope to integrate more features with this language and see how nicely
we can utilize both languages in unity. The advantage of Zig's Build system is easy cross-compatibility and caching, and as we integrate more,
we can ensure more memory safety.

## Project Structure

MufiZ is structured as both a **library** and an **executable**:

- **Library (`libmufiz`)**: Core compiler and interpreter functionality that can be imported by other Zig projects
- **Executable (`mufiz`)**: Command-line interface for running MufiZ scripts and the REPL

### Language server

Run `mufiz lsp` to start the native language server over stdio. It publishes
compiler diagnostics for open buffers without running scripts. Go to definition
supports top-level declarations, relative file imports using `as` or
`from ... import`, and import paths. Open buffers take precedence over files
on disk when resolving definitions.

Build with `zig build` and run the protocol smoke test with
`python3 scripts/test_lsp.py`.

### Using MufiZ as a Library

You can integrate MufiZ into your Zig project by importing it as a library:

```zig
const std = @import("std");
const mufiz = @import("mufiz");

pub fn main() !void {
    // Initialize the MufiZ library
    try mufiz.init(.{
        .enable_leak_detection = true,
        .enable_tracking = true,
        .enable_safety = true,
    });
    defer mufiz.deinit();
    
    // Interpret some MufiZ code
    const result = mufiz.interpret("var x = 42; print(x);");
    
    if (result == mufiz.OK) {
        std.debug.print("Execution successful!\n", .{});
    }
}
```

#### Library API

The library exposes the following key functions:

- `init(options: InitOptions) !void` - Initialize the MufiZ library
- `deinit()` - Clean up and deinitialize the library
- `interpret(source: []const u8) u8` - Interpret MufiZ source code
- `startRepl() !void` - Start the interactive REPL
- `Runner` - Type for running MufiZ scripts from files
- `getAllocator() std.mem.Allocator` - Get the global allocator

Modules available:
- `vm` - Virtual machine internals
- `compiler` - Compiler internals  
- `value` - Value representation
- `object` - Object system
- `chunk` - Bytecode chunks
- `memory` - Memory management
- `stdlib` - Standard library functions

### Building

```shell
# Build both the library and executable
zig build

# Build the release matrix under zig-out/<target>/
zig build -Dmulti=true -Doptimize=ReleaseFast

# Run the executable
zig build run

# Run tests
zig build test

# Build and run the library usage example
zig build run-example
```

See `examples/library_usage.zig` for a complete example of using MufiZ as a library.

## Standard-library documentation

Generate the Mufi standard-library reference from the compiler's registered
exports.

```sh
zig build docs
```

Open `zig-out/docs/index.html` for module pages with signatures, return
types, descriptions, and usage examples. The target runs a host-side
generator, including when the configured compiler target is WASI. Use
`mufiz pm docs` to generate documentation for a Mufi project.

The [Standard Library Docs workflow](.github/workflows/docs.yml) publishes
the reference to GitHub Pages from `main`. Under **Settings → Pages**, set
the source to **GitHub Actions**. Pull requests into `main` or `next` build
the docs for validation.

## WebAssembly and output

Build the WASI interpreter and run the same integration suite used for the native CLI.
The WebAssembly suite requires Wasmtime on your PATH.

```sh
zig build wasm
python3 test_suite.py --wasm
wasmtime run --dir . zig-out/wasm/mufiz.wasm test_suite/test_simple.mufi
```

Quoted strings recognize `\n`, `\r`, `\t`, `\b`, `\f`, `\v`, `\0`, `\\`,
and escaped quotes. Use backtick strings for raw text, such as JSON snippets
whose backslashes should reach the JSON parser.

Script output goes to stdout. Use `--output-file log.txt` to write it to a fresh
file instead. Compiler and runtime diagnostics go to stderr. Builds with
`-Dtrace_exec=true` or `-Dprint_code=true` send opcode output to the same
destination as script output.

```sh
./zig-out/bin/mufiz --output-file log.txt test_suite/test_simple.mufi
wasmtime run --dir . zig-out/wasm/mufiz.wasm --output-file log.txt test_suite/test_simple.mufi
```

On Zig 0.17, `zig build run` accepts one `-Dargs` option per interpreter
argument. With a WASI target, the run step launches Wasmtime with the project
directory available to the interpreter.

```sh
zig build run -Dtarget=wasm32-wasi \
  -Dargs=test_suite/frame_stack_growth_test.mufi \
  -Dargs=--output-file -Dargs=log.txt
```

For a browser IDE, run `mufiz.wasm` with a WASI Preview 1 host. Add the editor
contents to the host's virtual filesystem, pass `-r main.mufi` as arguments, and
display writes to stdout (file descriptor 1) in the output panel. Capture stderr
(file descriptor 2) for diagnostics. If you pass `--output-file log.txt`, read that
file from the virtual filesystem after the run. Start a fresh instance for each run.

### JSON diagnostics

Script runs and the terminal REPL use typed execution and print human-readable
diagnostics by default. Import the standard-library modules your script uses.

Use `--diagnostics=json` with `-r` to get the same structured result on
native MufiZ and WASI:

```sh
mufiz --diagnostics=json main.mufi
wasmtime run --dir . zig-out/wasm/mufiz.wasm --diagnostics=json main.mufi
```

The JSON result is written to stderr. Script output stays on stdout or in
the file selected by `--output-file`. The command returns exit status 0 on
success and 1 on failure. See the [schema and source coordinates](docs/LIBRARY_API.md#cli-json-diagnostics).

## Performance benchmark

```sh
python3 benchmark/bytecode_benchmark.py
python3 benchmark/bytecode_benchmark.py --runs 15 --memory-runs 5 --script test_suite/frame_stack_growth_test.mufi
```

The runner compares two native ReleaseSafe builds from the current checkout
with compiler constant folding off and on. It checks output parity and
verifies the expected result for each built-in workload. Wall time includes process
startup, full standard library initialization, compilation, and execution.
On macOS and Linux, separate runs report the median per-process peak RSS in MiB.

| Workload | What it exercises |
| --- | --- |
| `startup.mufi` | CLI startup and one print |
| `large_source.mufi` | Compilation of 100 function bodies, with one call |
| `arithmetic_loop.mufi` | Integer arithmetic and loop dispatch |
| `constant_expressions.mufi` | Repeated calls to a function whose arithmetic can fold into one literal |
| `straight_line_calls.mufi` | Repeated calls to a straight-line arithmetic function |
| `branching_calls.mufi` | Repeated calls to a function with branches |
| `allocation_churn.mufi` | Short-lived linked lists and strings |
| `retained_collections.mufi` | A growing linked list with retained string payloads |
| `deep_recursion.mufi` | Repeated non-tail recursion to 512 levels |

Run an individual workload directly:

```sh
./zig-out/bin/mufiz benchmark/workloads/deep_recursion.mufi
```

Regular builds enable constant folding during bytecode emission. Use
`zig build -Dconstant-folding=false` to disable it.

## Recent Updates

- **Library/Executable Split**: MufiZ is now structured as a reusable library with a separate executable interface
- **Improved REPL Experience**: The interactive shell now provides a cleaner experience by not echoing characters while typing
- **Hash Table Syntax Change**: Hash tables now use `#{}` syntax to differentiate from float vectors (`{}`)

## Data Structures Syntax:

- **Float Vectors**: Use curly braces `{}` - Example: `var vector = {1, 2, 3, 4, 5}`
- **Hash Tables**: Use hash-prefixed curly braces `#{}` - Example: `var dict = #{"key": "value", "name": "John"}`

### Collection methods

Call operations directly on collection values. Hash-map and vector literals
can use their methods without loading stdlib functions.

```mufi
var map = #{"name": "Mufi"};
print(map.get("name"));
map.put("version", 12);

var lookup = map.get;
print(lookup("version"));

var values = [1, 2];
values.push(3);
print(values.nth(2));
```

Taking a method as a value keeps its original receiver. Existing collection
functions remain available.

| Value | Methods |
| --- | --- |
| Hash map | `get`, `put`, `set`, `remove`, `contains`, `len`, `is_empty`, `clear`, `pairs` |
| Linked list | `get`, `set`, `remove`, `contains`, `len`, `is_empty`, `clear`, `push`, `pop`, `push_front`, `pop_front`, `nth`, `insert`, `search`, `sort`, `reverse` |
| Float vector | `get`, `set`, `remove`, `len`, `is_empty`, `clear`, `push`, `pop`, `push_front`, `pop_front`, `nth`, `insert`, `search`, `sort`, `reverse`, `slice`, `splice`, `merge`, `sum`, `mean`, `vari`, `stddev`, `std`, `minl`, `maxl`, `dot`, `cross`, `magnitude`, `normalize`, `distance`, `angle_between`, `project`, `reject`, `lerp`, `median`, `mode`, `percentile`, `quantile`, `covariance`, `correlation`, `cumsum`, `cumprod`, `diff`, `histogram`, `moving_average` |
| Pair | `len`, `nth` |
| String | `len`, `contains`, `is_empty` |
| Range | `to_array`, `range_to_array` |

#### Return contracts

| Methods | Successful result |
| --- | --- |
| `put`, `set`, `clear`, `push`, `push_front`, `insert`, `sort`, `reverse` | Mutate the receiver and return `nil`. |
| Hash map `get(key)` | Returns the stored value, or `nil` when absent. Use `contains(key)` to distinguish an absent key from a stored `nil`. |
| Hash map `remove(key)` | Returns `true` if it removed a key, otherwise `false`. A key whose value is `nil` still counts as present. |
| `contains`, `is_empty` | Return a boolean. |
| `len` | Returns an integer count. String length counts bytes. A pair has length two. |
| Linked list or float vector `get(index)`, `nth(index)`, `remove(index)` | Return the value at the zero-based index. `remove` also deletes it. Float vector elements are returned as doubles. |
| Pair `nth(index)` | Returns the key at index 0 or the value at index 1. |
| `pop`, `pop_front` | Remove and return the last or first element, respectively. An empty linked list returns `nil`. An empty float vector raises `EmptyCollection`. |
| `search` | Returns the a matching zero-based index, or `-1` when absent. |
| `pairs` | Returns a new linked list of key-value pairs. An empty map returns an empty list. |
| `slice(start, end)`, `splice(start, end)` | Return new vectors. `slice` keeps the inclusive interval and `splice` excludes it. The original vector is unchanged. |
| `merge`, `cross`, `normalize`, `project`, `reject`, vector `lerp`, `cumsum`, `cumprod`, `diff`, `histogram`, `moving_average` | Return a new float vector. |
| `sum`, `mean`, `vari`, `stddev`, `std`, `minl`, `maxl`, `dot`, `magnitude`, `distance`, `angle_between`, `median`, `mode`, `percentile`, `quantile`, `covariance`, `correlation` | Return a double on success. |
| `to_array`, `range_to_array` | Return a new float vector, or `nil` for an empty range. |

In the default interpreter, an out-of-range index for `get`, `set`, `nth`,
or `remove` on an indexed collection raises `IndexOutOfBounds`.

## Usage:

```shell
mufiz main.mufi
mufiz main.mufi --output-file log.txt
mufiz fmt main.mufi
mufiz fmt src
mufiz repl
mufiz --help
```

Pass a directory to `mufiz fmt` to format regular `.mufi` files recursively.
Use `mufiz fmt .` for the current directory. The directory walk skips symbolic links.

Use `import "other.mufi";` in the entry script to load another Mufi file.

## Package Manager

MufiZ includes a built-in package manager for creating and managing projects. Projects use **ZON (Zig Object Notation)** format for configuration, aligning with the Zig ecosystem.

### Quick Start

```shell
# Create a new project
$ mufiz pm new my-project
$ cd my-project

# Or initialize in current directory
$ mufiz pm init my-project

# View project information
$ mufiz pm info

# Run your project
$ mufiz pm run
```

### Project Structure

```
my-project/
├── mufi.zon       # Project metadata (ZON format)
└── src/
    └── main.mufi  # Entry point
```

### Configuration File (mufi.zon)

Projects use ZON format for configuration, which is Zig's native object notation:

```zon
.{
    .package = .{
        .name = "my-project",
        .version = "0.1.0",
        .authors = .{},
        .description = "A MufiZ project",
        .license = "MIT",
    },
    .project = .{
        .entry_point = "src/main.mufi",
    },
}
```

### Why ZON?

- **Native Integration**: Same format as Zig's `build.zig.zon`
- **Type Safety**: Structured data with compile-time validation
- **Consistency**: One format across the entire Zig/MufiZ ecosystem
- **Extensibility**: Easy to add new fields and nested structures

For detailed information about the package manager and ZON format migration, see:
- `docs/ZON_MIGRATION.md` - Migration guide from TOML to ZON
- `docs/PM_ZON_UPDATE_SUMMARY.md` - Complete summary of changes

---

## Goal

> View [MufiZ Project Roadmap](https://github.com/users/Mustafif/projects/1) to see current goals I am currently working on or planning to implement for the current or next versions.

---

## Releases

| Version | Codename                                                                 | Status      |
| ------- | ------------------------------------------------------------------------ | ----------- |
| 0.1.0   | Baloo                                                                    | Archived    |
| 0.2.0   | [Zula](https://github.com/Mustafif/MufiZ/releases/tag/v0.2.0)            | Released    |
| 0.3.0   | [Iris](https://github.com/Mustafif/MufiZ/releases/tag/v0.3.0)            | Released    |
| 0.4.0   | [Voxl](https://github.com/Mustafif/MufiZ/releases/tag/v0.4.0)            | Released    |
| 0.5.0   | [Luna](https://github.com/Mustafif/MufiZ/releases/tag/v0.5.0)            | Released    |
| 0.6.0   | [Mars](https://github.com/Mustafif/MufiZ/releases/tag/v0.6.0)            | Released    |
| 0.7.0   | [Jade](https://github.com/Mustafif/MufiZ/releases/tag/v0.7.0)            | Released    |
| 0.8.0   | [Ruby](https://github.com/Mustafif/MufiZ/releases/tag/v0.8.0)            | Released    |
| 0.9.0   | [Kova](https://github.com/Mustafif/MufiZ/releases/tag/v0.9.0) | Released |
| 0.10.0  | [Echo](https://github.com/Mustafif/MufiZ/releases/tag/v0.10.0) | Released |
| 0.11.0 | [Dusk](https://github.com/Mustafif/MufiZ/releases/tag/v0.11.0) | Released |
| 0.12.0 | [Rose](https://github.com/Mustafif/MufiZ/releases/tag/v0.12.0) | Latest |

---

## Features

To support various toolchains, we have added the following features to the project, which can be enabled or disabled using the `zig build` command:

- `-Denable_net` - Enables the `net` module for the MufiZ standard library.
- `-Denable_fs` - Enables the `fs` module for the MufiZ standard library.
- `-Dsandbox` - Enables sandbox mode which limits execution to REPL only.

### Echo Release Features (v0.10.0)

- **Enhanced REPL Input**: The interactive shell now features improved input handling with non-echoing input for a cleaner experience
- **Input Visibility**: Commands are displayed after execution to maintain clarity and aid debugging
- **Disabled Echo**: Input characters are no longer echoed back while typing in the REPL, improving readability
- **Simplified Implementation**: Streamlined code for better maintainability and performance
- **Terminal Handling**: Groundwork for native Zig termios operations without C dependencies

### Data Serialization (Serde Interface)

The MufiZ language now includes a comprehensive serialization/deserialization interface supporting multiple data formats:

#### Supported Formats
- **JSON**: Full serialization and deserialization with pretty printing
- **TOML**: Complete implementation with table support and configuration parsing
- **YAML**: Full implementation with flow and block styles, indentation-aware parsing

#### Key Features
- **Format-Agnostic API**: Unified interface for all supported formats
- **Type Safety**: Full support for all MufiZ value types and objects
- **Error Handling**: Comprehensive error reporting with context
- **Auto-Detection**: Automatic format detection based on content
- **Extensible**: Plugin system for adding new formats

#### Usage Examples
```mufi
// Serialize to different formats
let data = #{name: "John", age: 30}
let json = serde_to_json(data)     // {"name":"John","age":30}
let toml = serde_to_toml(data)     // name = "John"\nage = 30
let yaml = serde_to_yaml(data)     // name: John\nage: 30

// Deserialize from strings
let parsed_json = serde_from_json('{"x": 42}')
let parsed_yaml = serde_from_yaml('x: 42')

// Auto-detect format
let format = serde_detect_format(input_string)
let result = serde_deserialize(input_string, format)
```

For detailed documentation, see `docs/serde_interface.md`

### Mathematical Operations

MufiZ provides comprehensive mathematical capabilities for numerical computing:

#### Core Features
- **Standard Math Functions**: Trigonometric, logarithmic, exponential functions
- **Hyperbolic Functions**: sinh, cosh, tanh, and their inverses
- **Vector Operations**: Dot products, norms, vector arithmetic
- **Statistical Functions**: Sum, mean, variance, standard deviation
- **Bitwise Operators**: Efficient bit manipulation with `band`, `bor`, `bxor`, `bnot`, `shl`, `shr`
- **Complex Numbers**: Full support for complex arithmetic
- **Matrix Operations**: Comprehensive linear algebra capabilities

#### Quick Example
```mufi
import math

// Vector operations
let v1 = [1, 2, 3]
let v2 = [4, 5, 6]
let dot_product = dot(v1, v2)    // 32
let magnitude = norm(v1)         // 3.74...

// Statistics
let data = [1, 2, 3, 4, 5]
let average = mean(data)         // 3.0
let deviation = stddev(data)     // 1.58...

// Bitwise operations
let flags = 5 bor 3              // 7 (binary: 0101 | 0011 = 0111)
let shifted = 4 shl 2           // 16 (4 << 2)
```

For comprehensive documentation, see [Mathematical Operations Guide](./docs/math_guide.md)
