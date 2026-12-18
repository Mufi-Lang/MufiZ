const std = @import("std");
const mem = std.mem;
const builtin = @import("builtin");

pub const Args = struct {
    help: bool = false,
    version: bool = false,
    run: ?[]const u8 = null,
    repl: bool = false,
    docs: bool = false,
    fmt: ?[]const u8 = null,
    test_gen: bool = false,
    analyze_bytecode: ?[]const u8 = null,
    trace_sequences: ?[]const u8 = null,
    full_stdlib: bool = false,
    diagnostics_json: bool = false,
    legacy: bool = false,
    output_file: ?[]const u8 = null,
    positional: std.ArrayList([]const u8),
    allocator: std.mem.Allocator,

    pub fn deinit(self: *Args) void {
        self.positional.deinit(self.allocator);
    }
};

pub fn parseArgs(allocator: std.mem.Allocator, argv: []const []const u8) !Args {
    var args = Args{
        .positional = try std.ArrayList([]const u8).initCapacity(allocator, argv.len),
        .allocator = allocator,
    };

    errdefer args.deinit();

    var i: usize = 1; // Skip program name
    while (i < argv.len) : (i += 1) {
        const arg = argv[i];

        if (mem.eql(u8, arg, "-h") or mem.eql(u8, arg, "--help")) {
            args.help = true;
        } else if (mem.eql(u8, arg, "-v") or mem.eql(u8, arg, "--version")) {
            args.version = true;
        } else if (mem.eql(u8, arg, "-r") or mem.eql(u8, arg, "--run")) {
            if (i + 1 < argv.len) {
                i += 1;
                args.run = argv[i];
            }
        } else if (mem.eql(u8, arg, "--repl")) {
            args.repl = true;
        } else if (mem.eql(u8, arg, "--docs")) {
            args.docs = true;
        } else if (mem.eql(u8, arg, "--fmt")) {
            if (i + 1 < argv.len) {
                i += 1;
                args.fmt = argv[i];
            }
        } else if (mem.eql(u8, arg, "--test-gen")) {
            args.test_gen = true;
        } else if (mem.eql(u8, arg, "--analyze-bytecode")) {
            if (i + 1 < argv.len) {
                i += 1;
                args.analyze_bytecode = argv[i];
            }
        } else if (mem.eql(u8, arg, "--trace-sequences")) {
            if (i + 1 < argv.len) {
                i += 1;
                args.trace_sequences = argv[i];
            }
        } else if (mem.eql(u8, arg, "--output-file")) {
            if (i + 1 == argv.len) return error.MissingOutputPath;
            i += 1;
            args.output_file = argv[i];
        } else if (mem.eql(u8, arg, "--legacy")) {
            args.legacy = true;
        } else if (mem.eql(u8, arg, "--diagnostics=json")) {
            args.diagnostics_json = true;
        } else if (mem.eql(u8, arg, "--full-stdlib")) {
            args.full_stdlib = true;
        } else if (mem.startsWith(u8, arg, "-")) {
            std.debug.print("Unknown option: {s}\n", .{arg});
        } else {
            try args.positional.append(allocator, arg);
        }
    }

    return args;
}

pub fn printHelp() void {
    const help_text =
        \\Mufi Interpreter
        \\
        \\USAGE:
        \\    mufiz [OPTIONS] [FILE]
        \\
        \\OPTIONS:
        \\    -h, --help                   Displays this help and exit.
        \\    -v, --version                Prints the version and codename.
        \\    -r, --run <str>              Runs a Mufi Script
        \\    --repl                       Runs Mufi Repl system
        \\    --docs                       Standard Library Documentation
        \\    --fmt <str>                  Formats a Mufi Script
        \\    --test-gen                   Generates synthetic Mufi tests
        \\    --analyze-bytecode <str>     Report bytecode size and instruction frequencies
        \\    --trace-sequences <str>      Trace instruction sequences for optimization analysis
        \\    --diagnostics=json          Write structured script diagnostics to stderr
        \\    --legacy                    Use legacy execution for script runs
        \\    --output-file <path>         Write script output and opcode traces to a file
        \\    --full-stdlib                Initialize all standard library modules (compat mode)
    ;
    std.debug.print("{s}\n", .{help_text});
    if (builtin.os.tag == .wasi) {
        std.debug.print(
            \\
            \\PROJECT COMMAND:
            \\    mufiz pm docs                Generate project documentation
            \\
        , .{});
    } else {
        std.debug.print(
            \\
            \\PROJECT COMMANDS:
            \\    mufiz pm new <name>          Create a project in a new directory
            \\    mufiz pm init <name>         Initialize a project in the current directory
            \\    mufiz pm run                 Run the current project
            \\    mufiz pm --help              Show all package manager commands
            \\
        , .{});
    }
}
