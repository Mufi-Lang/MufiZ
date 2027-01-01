const std = @import("std");
const mem = std.mem;
const builtin = @import("builtin");

pub const VmMode = enum { stack, register, dump };

const mufiz = @import("lib.zig");
pub const Backend = mufiz.ExecutionBackend;

pub const Args = struct {
    backend: Backend = mufiz.default_execution_backend,
    vm_bench: ?VmMode = null,
    vm_profile: ?[]const u8 = null,
    help: bool = false,
    version: bool = false,
    run: ?[]const u8 = null,
    repl: bool = false,
    lsp: bool = false,
    gc_stats: ?[]const u8 = null,
    gc_growth: ?u16 = null,
    fmt: ?[]const u8 = null,
    lint: bool = false,
    lint_path: ?[]const u8 = null,
    fix: bool = false,
    analyze_bytecode: ?[]const u8 = null,
    trace_sequences: ?[]const u8 = null,
    diagnostics_json: bool = false,
    output_file: ?[]const u8 = null,
};

pub fn parseArgs(argv: []const []const u8) !Args {
    var args: Args = .{};
    var operands: [2][]const u8 = undefined;
    var operand_count: usize = 0;
    var options = true;
    var first_is_literal = false;
    var i: usize = 1;
    while (i < argv.len) : (i += 1) {
        const arg = argv[i];
        if (options and mem.eql(u8, arg, "--")) {
            options = false;
        } else if (options and (mem.eql(u8, arg, "-h") or mem.eql(u8, arg, "--help"))) {
            args.help = true;
        } else if (options and (mem.eql(u8, arg, "-v") or mem.eql(u8, arg, "--version"))) {
            args.version = true;
        } else if (options and mem.eql(u8, arg, "--analyze-bytecode")) {
            i += 1;
            if (i == argv.len) return error.MissingScriptPath;
            args.analyze_bytecode = argv[i];
        } else if (options and mem.eql(u8, arg, "--trace-sequences")) {
            i += 1;
            if (i == argv.len) return error.MissingScriptPath;
            args.trace_sequences = argv[i];
        } else if (options and mem.eql(u8, arg, "--output-file")) {
            i += 1;
            if (i == argv.len) return error.MissingOutputPath;
            args.output_file = argv[i];
        } else if (options and mem.eql(u8, arg, "--vm")) {
            i += 1;
            if (i == argv.len) return error.MissingVmMode;
            args.backend = std.meta.stringToEnum(Backend, argv[i]) orelse return error.InvalidVmMode;
        } else if (options and mem.eql(u8, arg, "--vm-profile")) {
            i += 1;
            if (i == argv.len) return error.MissingOutputPath;
            args.vm_profile = argv[i];
        } else if (options and mem.eql(u8, arg, "--vm-bench")) {
            i += 1;
            if (i == argv.len) return error.MissingVmMode;
            args.vm_bench = std.meta.stringToEnum(VmMode, argv[i]) orelse return error.InvalidVmMode;
        } else if (options and mem.eql(u8, arg, "--gc-growth")) {
            i += 1;
            if (i == argv.len) return error.MissingGcGrowth;
            const percent = std.fmt.parseInt(u16, argv[i], 10) catch return error.InvalidGcGrowth;
            if (percent > 1000) return error.InvalidGcGrowth;
            args.gc_growth = percent;
        } else if (options and mem.eql(u8, arg, "--gc-stats")) {
            i += 1;
            if (i == argv.len) return error.MissingOutputPath;
            args.gc_stats = argv[i];
        } else if (options and mem.eql(u8, arg, "--fix")) {
            args.fix = true;
        } else if (options and mem.eql(u8, arg, "--diagnostics=json")) {
            args.diagnostics_json = true;
        } else if (options and mem.startsWith(u8, arg, "-")) {
            std.debug.print("Unknown option: {s}\n", .{arg});
            return error.UnknownOption;
        } else {
            if (operand_count == operands.len) return error.UnexpectedArgument;
            if (operand_count == 0) first_is_literal = !options;
            operands[operand_count] = arg;
            operand_count += 1;
        }
    }

    if (args.help or args.version) return args;
    if (operand_count != 0) {
        const first = operands[0];
        if (!first_is_literal and mem.eql(u8, first, "fmt")) {
            if (operand_count != 2) return error.MissingScriptPath;
            args.fmt = operands[1];
        } else if (!first_is_literal and mem.eql(u8, first, "lint")) {
            args.lint = true;
            if (operand_count == 2) args.lint_path = operands[1];
        } else {
            if (operand_count != 1) return error.UnexpectedArgument;
            if (!first_is_literal and mem.eql(u8, first, "repl")) {
                args.repl = true;
            } else if (!first_is_literal and mem.eql(u8, first, "lsp")) {
                args.lsp = true;
            } else {
                args.run = first;
            }
        }
    }

    const action_count = @as(usize, @intFromBool(operand_count != 0)) +
        @intFromBool(args.analyze_bytecode != null) +
        @intFromBool(args.trace_sequences != null);
    if (action_count > 1) return error.ConflictingCommands;
    if (args.gc_stats != null and args.output_file != null and mem.eql(u8, args.gc_stats.?, args.output_file.?)) return error.ConflictingOutputPaths;
    if ((args.gc_stats != null or args.gc_growth != null) and args.run == null and !args.repl and !args.lsp) return error.ExpectedGcProfileCommand;
    if (args.lsp and args.output_file != null) return error.UnexpectedOutputFile;
    if (args.vm_bench != null and (args.run == null or args.diagnostics_json or args.output_file != null)) return error.ExpectedVmBenchmarkScript;
    if (args.fix and !args.lint) return error.ExpectedLintCommand;
    if (args.lint and args.output_file != null) return error.UnexpectedOutputFile;
    if (args.diagnostics_json and args.run == null and !args.lint) return error.ExpectedScriptRun;
    return args;
}

pub fn printHelp() void {
    const help_text =
        \\Mufi Interpreter
        \\
        \\USAGE:
        \\    mufiz [OPTIONS] <file.mufi>
        \\    mufiz fmt <file.mufi|dir>     Format a file or walk a directory recursively
        \\    mufiz lint [file.mufi] [--fix] Check a file or the current project and optionally apply verified quick fixes
        \\    mufiz repl                    Start the interactive REPL
        \\
        \\OPTIONS:
        \\    -h, --help                    Show this help
        \\    -v, --version                 Show the version and codename
        \\    --analyze-bytecode <str>     Report bytecode size and instruction frequencies
        \\    --trace-sequences <str>      Trace instruction sequences for optimization analysis
        \\    --diagnostics=json          Write structured script diagnostics to stderr
        \\    --gc-growth <percent>        Allocation allowance as a percentage of live heap (0–1000)
        \\    --vm <stack|register>     Select the execution backend for scripts and REPL
        \\    --vm-bench <stack|register|dump> Benchmark a scalar script or dump its register bytecode
        \\    --vm-profile <path>         Write startup and execution phase timings to a new JSON file
        \\    --gc-stats <path>            Write a JSON Lines GC profile for a script, REPL, or language-server session
        \\    --output-file <path>         Write script output and opcode traces to a file
    ;
    std.debug.print("{s}\nDefault execution backend: {s}\n", .{ help_text, @tagName(mufiz.default_execution_backend) });
    if (builtin.os.tag == .wasi) {
        std.debug.print(
            \\
            \\PROJECT COMMANDS:
            \\    mufiz lsp                    Start the language server over stdio
            \\    mufiz pm docs                Generate project documentation
            \\
        , .{});
    } else {
        std.debug.print(
            \\
            \\PROJECT COMMANDS:
            \\    mufiz lsp                    Start the language server over stdio
            \\    mufiz pm new <name>          Create a project in a new directory
            \\    mufiz pm init <name>         Initialize a project in the current directory
            \\    mufiz pm run                 Run the current project
            \\    mufiz pm --help              Show all package manager commands
            \\
        , .{});
    }
}
