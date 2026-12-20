const std = @import("std");
const fs = std.fs;
const mem = std.mem;

const mem_utils = @import("mem_utils.zig");
const SimpleLineEditor = @import("simple_line.zig").SimpleLineEditor;
const syntax = @import("syntax_min.zig");
const vm_h = @import("vm.zig");
const execution = @import("execution.zig");

pub var global_io: std.Io = undefined;
pub var global_environ: ?*const std.process.Environ.Map = null;

pub const MAJOR: u8 = 0;
pub const MINOR: u8 = 12;
pub const PATCH: u8 = 0;
const CODENAME: []const u8 = "Rose";

pub inline fn version() void {
    std.debug.print("MufiZ v{d}.{d}.{d} ({s} Release)\n", .{ MAJOR, MINOR, PATCH, CODENAME });
}

pub inline fn usage() void {
    std.debug.print("Usage: mufiz [OPTIONS] <file.mufi> | mufiz fmt <file.mufi|directory> | mufiz repl\n", .{});
    std.debug.print("Options:\n", .{});
    std.debug.print("  --help         Show this help message\n", .{});
    std.debug.print("  --version      Show version information\n", .{});
}

fn processSpecialCommand(command: []const u8) bool {
    const cmd = std.mem.trim(u8, command, " \t\r\n");

    if (std.mem.eql(u8, cmd, "help") or std.mem.eql(u8, cmd, "?")) {
        std.debug.print("\n📚 MufiZ Interactive Help\n", .{});
        std.debug.print("═════════════════════════\n", .{});
        std.debug.print("Special commands:\n", .{});
        std.debug.print("  help, ?         Display this help\n", .{});
        std.debug.print("  exit, quit      Exit the interpreter\n", .{});
        std.debug.print("  version         Show version information\n", .{});
        std.debug.print("  clear           Clear the screen\n", .{});
        std.debug.print("  history         Show command history\n", .{});
        std.debug.print("\nLanguage features:\n", .{});
        std.debug.print("  • Variables: var x = 5;\n", .{});
        std.debug.print("  • Functions: fn add(a, b) {{ return a + b; }}\n", .{});
        std.debug.print("  • Multi-line: Start typing and continue on next lines\n", .{});
        std.debug.print("  • Math: +, -, *, /, %, pow(), sqrt(), etc.\n", .{});
        std.debug.print("  • Built-ins: print(), time(), collections, etc.\n", .{});
        std.debug.print("\n", .{});
        return true;
    } else if (std.mem.eql(u8, cmd, "version") or std.mem.eql(u8, cmd, "ver")) {
        std.debug.print("\n", .{});
        version();
        std.debug.print("\n", .{});
        return true;
    } else if (std.mem.eql(u8, cmd, "clear") or std.mem.eql(u8, cmd, "cls")) {
        // Clear screen using ANSI escape codes
        std.debug.print("\x1B[2J\x1B[H", .{});
        std.debug.print("🚀 MufiZ Interactive Shell\n", .{});
        version();
        std.debug.print("\n", .{});
        return true;
    }

    return false;
}

fn isStatementComplete(input: []const u8) bool {
    var brace_count: i32 = 0;
    var paren_count: i32 = 0;
    var in_string: bool = false;
    var i: usize = 0;

    while (i < input.len) {
        const c = input[i];

        // Handle string literals
        if (c == '"' and (i == 0 or input[i - 1] != '\\')) {
            in_string = !in_string;
        }

        // Only count braces/parens outside of strings
        if (!in_string) {
            switch (c) {
                '{' => brace_count += 1,
                '}' => brace_count -= 1,
                '(' => paren_count += 1,
                ')' => paren_count -= 1,
                else => {},
            }
        }

        i += 1;
    }

    // Statement is complete if all braces and parens are balanced
    return brace_count <= 0 and paren_count <= 0;
}

pub fn repl() !void {
    // Create arena allocator for the REPL session
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const allocator = arena.allocator();

    // Set VM to REPL mode for better user experience
    vm_h.setReplMode(true);
    defer vm_h.setReplMode(false);

    // Initialize our line editor with history support
    var line_editor = try SimpleLineEditor.init(allocator, 2048);
    defer line_editor.deinit();

    // Display welcome message and version
    std.debug.print("\n🚀 Welcome to MufiZ REPL Shell\n", .{});
    std.debug.print("════════════════════════════════\n", .{});
    version();
    std.debug.print("Type 'help' for commands, 'exit' to quit\n", .{});
    std.debug.print("Multi-line input supported with automatic continuation\n\n", .{});

    var statement_buffer = std.ArrayList(u8).initCapacity(allocator, 0) catch unreachable;
    defer statement_buffer.deinit(allocator);

    var context = execution.ExecutionContext.init(std.heap.page_allocator);
    defer context.deinit();
    var evaluation: usize = 0;

    while (true) {
        // Determine the prompt based on whether we're in a multi-line statement
        const prompt = if (statement_buffer.items.len == 0) "(mufi) » " else "   │ ";

        const input = line_editor.readLine(prompt) catch |err| {
            if (err != error.LineTooLong) return err;
            std.debug.print("Input line is too long.\n", .{});
            statement_buffer.clearRetainingCapacity();
            continue;
        } orelse {
            try executeStatement(&statement_buffer, &line_editor, &context, &evaluation);
            return;
        };

        // Trim whitespace from input
        const trimmed_input = std.mem.trim(u8, input, " \t\r\n");

        // Skip empty lines only if we're not in a multi-line statement
        if (trimmed_input.len == 0) {
            if (statement_buffer.items.len == 0) {
                continue;
            } else {
                // Empty line in multi-line mode might indicate completion
                if (isStatementComplete(statement_buffer.items)) {
                    try executeStatement(&statement_buffer, &line_editor, &context, &evaluation);
                    continue;
                }
            }
        }

        // Let the session unwind normally on exit.
        if (statement_buffer.items.len == 0 and
            (mem.eql(u8, trimmed_input, "exit") or mem.eql(u8, trimmed_input, "quit") or mem.eql(u8, trimmed_input, "bye"))) return;

        if (statement_buffer.items.len == 0 and processSpecialCommand(trimmed_input)) {
            continue;
        }

        // Add the current line to our statement buffer
        if (statement_buffer.items.len > 0) {
            try statement_buffer.append(allocator, '\n'); // Add newline between lines for proper multi-line
        }
        try statement_buffer.appendSlice(allocator, input);

        // Check if the statement is complete
        if (isStatementComplete(statement_buffer.items)) {
            try executeStatement(&statement_buffer, &line_editor, &context, &evaluation);
        }
        // If statement is not complete, continue reading more lines
    }
}

pub const InterpreterError = error{
    // this might confuse you, but what if something that isn't supposed to happen happens?
    // then by definition its an error because it's not expected.
    OK,
    CompileError,
    RuntimeError,
};

pub const Runner = struct {
    main: ?[:0]u8 = null,
    main_path: []const u8 = "script",
    allocator: std.mem.Allocator,

    const max_bytes: usize = @intCast(std.math.maxInt(u16));
    const Self = @This();

    pub fn init(allocator: std.mem.Allocator) Self {
        return .{ .allocator = allocator };
    }

    pub fn deinit(self: *Self) void {
        if (self.main) |source| {
            self.allocator.free(source);
            self.main = null;
        }
    }

    fn read_file(self: *Self, path: []const u8) ![:0]u8 {
        return std.Io.Dir.cwd().readFileAllocOptions(global_io, path, self.allocator, .limited(max_bytes), .of(u8), 0);
    }

    fn run(source: [:0]const u8) InterpreterError!void {
        const result = vm_h.interpret(source.ptr);
        if (result == .INTERPRET_COMPILE_ERROR) return InterpreterError.CompileError;
        if (result == .INTERPRET_RUNTIME_ERROR) return InterpreterError.RuntimeError;
    }

    pub fn setMain(self: *Self, main: []u8) !void {
        const source = try self.read_file(main);
        if (self.main) |previous| self.allocator.free(previous);
        self.main = source;
        self.main_path = main;
    }

    pub fn runFile(self: Self) !void {
        vm_h.setSourceFile(self.main_path);
        try run(self.main orelse "");
    }

    pub fn runFileWithContext(self: Self, context: *@import("execution.zig").ExecutionContext) !void {
        try @import("lib.zig").interpretWithContext(context, .{ .path = self.main_path, .bytes = self.main orelse "" });
    }

};

fn executeStatement(buffer: *std.ArrayList(u8), editor: *SimpleLineEditor, context: *execution.ExecutionContext, evaluation: *usize) !void {
    if (buffer.items.len == 0) return;
    evaluation.* += 1;
    var path_buffer: [32]u8 = undefined;
    const path = try std.fmt.bufPrint(&path_buffer, "<repl:{d}>", .{evaluation.*});
    @import("lib.zig").interpretWithContext(context, .{ .path = path, .bytes = buffer.items }) catch |err| {
        var stderr = std.Io.File.stderr().writerStreaming(global_io, &.{});
        try execution.writeText(&stderr.interface, context, err, .{ .path = path, .bytes = buffer.items }, global_io);
    };
    try editor.addHistory(buffer.items);
    buffer.clearRetainingCapacity();
}

pub fn format(path: []const u8) !void {
    const cwd = std.Io.Dir.cwd();
    const stat = try cwd.statFile(global_io, path, .{ .follow_symlinks = false });
    switch (stat.kind) {
        .file => if (try formatFile(cwd, path)) std.debug.print("Formatted {s}\n", .{path}),
        .directory => {
            const allocator = mem_utils.getAllocator();
            var dir = try cwd.openDir(global_io, path, .{ .iterate = true, .follow_symlinks = false });
            defer dir.close(global_io);
            var walker = try dir.walk(allocator);
            defer walker.deinit();

            var failed = false;
            while (try walker.next(global_io)) |entry| {
                if (entry.kind != .file or !std.mem.endsWith(u8, entry.basename, ".mufi")) continue;
                const changed = formatFile(entry.dir, entry.basename) catch |err| {
                    std.debug.print("Could not format {s}/{s}: {s}\n", .{ path, entry.path, @errorName(err) });
                    failed = true;
                    continue;
                };
                if (changed) std.debug.print("Formatted {s}/{s}\n", .{ path, entry.path });
            }
            if (failed) return error.DirectoryFormatFailed;
            return;
        },
        else => return error.ExpectedFileOrDirectory,
    }
}

fn formatFile(dir: std.Io.Dir, path: []const u8) !bool {
    const allocator = mem_utils.getAllocator();
    const stat = try dir.statFile(global_io, path, .{ .follow_symlinks = false });
    if (stat.kind != .file) return error.ExpectedRegularFile;
    const source = try dir.readFileAlloc(global_io, path, allocator, .unlimited);
    defer allocator.free(source);

    const formatted = try @import("fmt.zig").formatSource(allocator, source);
    defer allocator.free(formatted);
    if (std.mem.eql(u8, source, formatted)) return false;

    var output_file = try dir.createFileAtomic(global_io, path, .{
        .replace = true,
        .permissions = stat.permissions,
    });
    defer output_file.deinit(global_io);
    var buffer: [4096]u8 = undefined;
    var writer = output_file.file.writer(global_io, &buffer);
    try writer.interface.writeAll(formatted);
    try writer.flush();
    try output_file.replace(global_io);
    return true;
}
