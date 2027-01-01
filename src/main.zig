/// MufiZ Interpreter Entry Point
/// This is the main entry point for the MufiZ language interpreter.
/// It provides the command-line interface to the MufiZ library.
const std = @import("std");
const builtin = @import("builtin");

const cli_parser = @import("cli_parser.zig");
const features = @import("features");

const mufiz = @import("lib.zig");
const pm = @import("pm.zig");
const system = @import("system.zig");
const output = @import("output.zig");
const execution = @import("execution.zig");
const gc_profile = @import("gc_profile.zig");
const phase_profile = @import("vm_phase_profile.zig");

// Interpreter exit codes (re-exported from library)
pub const OK: u8 = mufiz.OK;
pub const COMPILE_ERROR: u8 = mufiz.COMPILE_ERROR;
pub const RUNTIME_ERROR: u8 = mufiz.RUNTIME_ERROR;

/// Returns the global allocator used throughout the interpreter
/// This provides a centralized memory management interface
pub fn getGlobalAllocator() std.mem.Allocator {
    return mufiz.getAllocator() catch unreachable; // Safe because init() is always called first
}

/// Main entry point for the MufiZ interpreter
/// Initializes all subsystems and handles command-line arguments
pub fn main(init: std.process.Init) !u8 {
    const gpa_allocator = init.gpa;
    mufiz.system.global_io = init.io;
    mufiz.system.global_environ = init.environ_map;

    // Convert Args to slice of strings for compatibility with existing code
    var args_list = try std.ArrayList([]const u8).initCapacity(gpa_allocator, 16);
    defer {
        for (args_list.items) |arg| gpa_allocator.free(arg);
        args_list.deinit(gpa_allocator);
    }

    var args_iter = try std.process.Args.Iterator.initAllocator(init.minimal.args, gpa_allocator);
    defer args_iter.deinit();
    while (args_iter.next()) |arg| {
        try args_list.append(gpa_allocator, try gpa_allocator.dupe(u8, arg));
    }

    if (!features.sandbox and args_list.items.len >= 2 and std.mem.eql(u8, args_list.items[1], "pm")) {
        const project_args = args_list.items[2..];
        if (project_args.len != 0 and std.mem.eql(u8, project_args[0], "run")) {
            const backend: mufiz.ExecutionBackend = switch (project_args.len) {
                1 => mufiz.default_execution_backend,
                3 => if (std.mem.eql(u8, project_args[1], "--vm"))
                    std.meta.stringToEnum(mufiz.ExecutionBackend, project_args[2]) orelse return error.InvalidVmMode
                else
                    return error.UnexpectedArgument,
                else => return error.UnexpectedArgument,
            };
            mufiz.execution_backend = backend;
            if (builtin.os.tag == .wasi) {
                try std.Io.Dir.cwd().access(init.io, "mufi.zon", .{});
                const entry = try pm.readEntryPoint(gpa_allocator, .cwd());
                defer gpa_allocator.free(entry);
                try mufiz.init(.{});
                defer mufiz.deinit();
                return runScript(.{ .run = entry }, init.io, gpa_allocator);
            }
            return handlePmCommand(project_args[0..1], gpa_allocator);
        }
        if (builtin.os.tag == .wasi) {
            if (project_args.len == 1 and std.mem.eql(u8, project_args[0], "docs")) {
                try pm.docs(gpa_allocator);
                return 0;
            }
            std.debug.print("This package manager command requires native MufiZ. WASI supports 'pm docs' and local 'pm run'.\n", .{});
            return 1;
        }
        return handlePmCommand(project_args, gpa_allocator);
    }

    const args = try cli_parser.parseArgs(args_list.items);
    mufiz.execution_backend = args.backend;
    const phase_file = if (args.vm_profile) |path| blk: {
        const file = try std.Io.Dir.cwd().createFile(init.io, path, .{ .exclusive = true });
        phase_profile.enable(init.io);
        break :blk file;
    } else null;
    defer if (phase_file) |file| {
        defer file.close(init.io);
        var writer = file.writerStreaming(init.io, &.{});
        phase_profile.write(&writer.interface) catch |err|
            std.debug.print("Could not write VM phase profile: {s}\n", .{@errorName(err)});
    };
    const profile_file = if (!args.help and !args.version)
        if (args.gc_stats) |path| try std.Io.Dir.cwd().createFile(init.io, path, .{ .exclusive = true }) else null
    else
        null;
    defer if (profile_file) |file| file.close(init.io);
    var profile_writer: std.Io.File.Writer = undefined;
    if (profile_file) |file| {
        profile_writer = file.writerStreaming(init.io, &.{});
        gc_profile.start(&profile_writer.interface, init.io, mufiz.mem_utils.getAllocator());
    }
    defer if (profile_file != null) gc_profile.stop();

    const initialization_start = phase_profile.start();
    try mufiz.init(.{
        .enable_leak_detection = true,
        .enable_tracking = true,
        .enable_safety = true,
    });
    phase_profile.stop(.initialization, initialization_start);
    if (args.gc_growth) |percent| mufiz.memory.setGrowthPercent(percent);
    defer {
        mufiz.memory.writeProfileSummary();
        mufiz.deinit();
    }

    if (!features.sandbox and args.lsp and !args.help and !args.version)
        return @import("lsp.zig").serve(init.io, gpa_allocator);

    if (!features.sandbox and !args.help and !args.version) {
        if (args.vm_bench) |mode| return @import("register_vm.zig").benchmark(args.run.?, mode, init.io, gpa_allocator);
    }

    if (!features.sandbox and !args.help and !args.version and args.run != null)
        return runScript(args, init.io, gpa_allocator);

    if (!features.sandbox and !args.help and !args.version and args.lint)
        return @import("lint.zig").run(args.lint_path, args.fix, args.diagnostics_json, init.io, gpa_allocator);

    const log = if (args.output_file) |path|
        try std.Io.Dir.cwd().createFile(init.io, path, .{})
    else
        null;
    defer if (log) |file| file.close(init.io);

    var output_writer = (log orelse std.Io.File.stdout()).writerStreaming(init.io, &.{});
    output.writer = &output_writer.interface;
    output.write_failed = false;
    defer output.writer = null;

    try run(args);
    if (output.write_failed) return error.OutputWriteFailed;
    return 0;
}

fn runScript(args: cli_parser.Args, io: std.Io, allocator: std.mem.Allocator) !u8 {
    var context = execution.ExecutionContext.init(allocator);
    defer context.deinit();
    var runner = system.Runner.init(allocator);
    defer runner.deinit();

    const failure: ?anyerror = if (evaluateScript(args, io, &runner, &context)) |_| null else |err| err;
    var stderr = std.Io.File.stderr().writerStreaming(io, &.{});
    if (args.diagnostics_json)
        try execution.writeJson(&stderr.interface, &context, failure)
    else if (failure) |err|
        try execution.writeText(&stderr.interface, &context, err, if (runner.main) |bytes| .{ .path = runner.main_path, .bytes = bytes } else null, io);
    return if (failure == null) 0 else 1;
}

fn evaluateScript(args: cli_parser.Args, io: std.Io, runner: *system.Runner, context: *execution.ExecutionContext) !void {
    if (features.sandbox or args.help or args.version) return error.ExpectedScriptRun;
    const path = args.run orelse return error.ExpectedScriptRun;
    const read_start = phase_profile.start();
    try runner.setMain(@constCast(path));
    phase_profile.stop(.source_read, read_start);

    const log = if (args.output_file) |destination|
        try std.Io.Dir.cwd().createFile(io, destination, .{})
    else
        null;
    defer if (log) |file| file.close(io);
    var destination = (log orelse std.Io.File.stdout()).writerStreaming(io, &.{});
    output.writer = &destination.interface;
    output.write_failed = false;
    defer output.writer = null;

    const result = runner.runFileWithContext(context);
    if (output.write_failed) return error.OutputWriteFailed;
    try result;
}

fn run(args: cli_parser.Args) !void {
    // Check if running in sandbox mode (REPL-only)
    if (features.sandbox) {
        try mufiz.startRepl();
    } else {
        // Handle command-line arguments
        if (args.help) {
            cli_parser.printHelp();
            return;
        } else if (args.version) {
            mufiz.printVersion();
        } else if (args.fmt) |s| {
            try mufiz.system.format(s);
        } else if (args.analyze_bytecode) |s| {
            try analyzeBytecode(s);
        } else if (args.trace_sequences) |s| {
            try traceSequences(s);
        } else if (args.repl) {
            try mufiz.startRepl();
        } else {
            mufiz.printVersion();
            cli_parser.printHelp();
            return;
        }
    }
}

/// Trace instruction sequences in a script for optimization analysis
fn traceSequences(path: []const u8) !void {
    const vm_trace = @import("vm_trace.zig");
    const allocator = getGlobalAllocator();

    const source = try std.Io.Dir.cwd().readFileAllocOptions(
        system.global_io, path, allocator, .limited(10 * 1024 * 1024), .of(u8), 0,
    );
    defer allocator.free(source);

    // Initialize tracing
    try vm_trace.init(allocator);
    defer vm_trace.deinit();

    // Enable tracing
    vm_trace.enable();

    output.print("\n🔍 Tracing instruction sequences: {s}\n", .{path});
    output.print("Running script with instrumentation enabled...\n\n", .{});

    // Run the script (this will populate trace data)
    const result = mufiz.interpret(source);

    // Disable tracing
    vm_trace.disable();

    // Print results
    if (result == OK) {
        output.print("\n✅ Script completed successfully\n", .{});
        vm_trace.printReport();

        // Optionally export to file
        const trace_file = "vm_trace.csv";
        vm_trace.exportToFile(trace_file) catch |err| {
            std.debug.print("Warning: Could not export trace to file: {}\n", .{err});
        };
        output.print("📁 Trace data exported to: {s}\n", .{trace_file});
    } else {
        std.debug.print("\n❌ Script failed with error code: {d}\n", .{result});
        output.print("Trace data collected before error:\n", .{});
        vm_trace.printReport();
    }
}

/// Analyze bytecode from a script file
fn analyzeBytecode(path: []const u8) !void {
    const bytecode_analyzer = @import("bytecode_analyzer.zig");
    const compiler_h = @import("compiler.zig");
    const allocator = getGlobalAllocator();

    const source = try std.Io.Dir.cwd().readFileAllocOptions(
        system.global_io, path, allocator, .limited(10 * 1024 * 1024), .of(u8), 0,
    );
    defer allocator.free(source);

    output.print("\n📊 Analyzing bytecode for: {s}\n", .{path});
    output.print("Source size: {d} bytes\n", .{source.len});

    // Compile the source (compiler expects null-terminated string)
    const function = compiler_h.compile(source.ptr, path);
    if (function == null) {
        std.debug.print("❌ Compilation failed. Cannot analyze bytecode.\n", .{});
        return;
    }

    // Analyze the compiled bytecode
    try bytecode_analyzer.analyzeAndReport(&function.?.chunk, allocator);
}

/// Handle package manager commands
fn handlePmCommand(args: []const []const u8, allocator: std.mem.Allocator) !u8 {
    if (args.len == 0) {
        pm.printHelp();
        return 0;
    }

    const subcommand = args[0];

    if (std.mem.eql(u8, subcommand, "new")) {
        if (args.len < 2) {
            std.debug.print("Error: 'pm new' requires a project name\n", .{});
            std.debug.print("Usage: mufiz pm new <project_name>\n", .{});
            return 1;
        }
        const project_name = args[1];
        try pm.newProject(allocator, project_name);
    } else if (std.mem.eql(u8, subcommand, "init")) {
        if (args.len < 2) {
            std.debug.print("Error: 'pm init' requires a project name\n", .{});
            std.debug.print("Usage: mufiz pm init <project_name>\n", .{});
            return 1;
        }
        const project_name = args[1];
        try pm.initProject(allocator, project_name);
    } else if (std.mem.eql(u8, subcommand, "info")) {
        try pm.info(allocator);
    } else if (std.mem.eql(u8, subcommand, "run")) {
        try pm.run(allocator);
    } else if (std.mem.eql(u8, subcommand, "install")) {
        try pm.install(allocator);
    } else if (std.mem.eql(u8, subcommand, "update")) {
        try pm.update(allocator);
    } else if (std.mem.eql(u8, subcommand, "add")) {
        if (args.len < 5) {
            std.debug.print("Error: 'pm add' requires name, src, type, and version\n", .{});
            std.debug.print("Usage: mufiz pm add <name> <src> <type> <version>\n", .{});
            return 1;
        }
        const name = args[1];
        const src = args[2];
        const dep_type = args[3];
        const version = args[4];
        try pm.addDependency(allocator, name, src, dep_type, version);
    } else if (std.mem.eql(u8, subcommand, "cache")) {
        if (args.len < 2) {
            std.debug.print("Error: 'pm cache' requires a subcommand (info|clear)\n", .{});
            return 1;
        }
        const cache_cmd = args[1];
        if (std.mem.eql(u8, cache_cmd, "info")) {
            try pm.cacheInfo(allocator);
        } else if (std.mem.eql(u8, cache_cmd, "clear")) {
            try pm.cacheClear(allocator);
        } else {
            std.debug.print("Error: Unknown cache command: {s}\n", .{cache_cmd});
            std.debug.print("Available: info, clear\n", .{});
            return 1;
        }
    } else if (std.mem.eql(u8, subcommand, "docs")) {
        try pm.docs(allocator);
    } else if (std.mem.eql(u8, subcommand, "help") or std.mem.eql(u8, subcommand, "--help") or std.mem.eql(u8, subcommand, "-h")) {
        pm.printHelp();
    } else {
        std.debug.print("Error: Unknown pm command: {s}\n", .{subcommand});
        pm.printHelp();
        return 1;
    }
    return 0;
}
