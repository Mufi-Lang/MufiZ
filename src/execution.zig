const std = @import("std");

pub const InterpretError = error{
    NotInitialized,
    ReentrantExecution,
    InvalidSource,
    OutOfMemory,
    SyntaxError,
    CompileError,
    IndexOutOfBounds,
    InvalidJson,
    InvalidSerializedData,
    UnsupportedSerializationFormat,
    UnsupportedSerializationValue,
    SerializationLimitExceeded,
    InvalidArgument,
    WrongArgumentCount,
    TypeMismatch,
    InvalidConversion,
    NumberOutOfRange,
    InputReadFailed,
    NetworkUnavailable,
    HttpRequestFailed,
    HttpServerFailed,
    FilesystemUnavailable,
    FilesystemError,
    FilesystemLimitExceeded,
    TimeError,
    InvalidTemplate,
    MissingTemplateValue,
    TemplateReadFailed,
    TemplateLimitExceeded,
    HttpTimeout,
    HttpResponseTooLarge,
    DimensionMismatch,
    SingularMatrix,
    RankDeficient,
    MatrixNotPositiveDefinite,
    NumericalFailure,
    DivisionByZero,
    EmptyCollection,
    UndefinedVariable,
    ModuleNotFound,
    ModuleMemberNotFound,
    PrivateExport,
    ModuleReadFailed,
    SourceTooLarge,
    StackOverflow,
    NotCallable,
    UndefinedProperty,
    UndefinedMethod,
    ImmutableBinding,
    InvalidBytecode,
    VmInvariant,
    RuntimeError,
};

pub const SourceInput = struct {
    path: ?[]const u8 = null,
    bytes: []const u8,
};

pub const ByteSpan = struct {
    start: usize,
    end: usize,
};

pub const StackFrame = struct {
    function: ?[]const u8 = null,
    path: ?[]const u8 = null,
    line: ?u32 = null,
};

pub const Suggestion = struct {
    message: []const u8,
    fix: ?[]const u8 = null,
    edit: ?ByteSpan = null,
    example: ?[]const u8 = null,
};

pub const Diagnostic = struct {
    code: []const u8,
    severity: enum { @"error", warning } = .@"error",
    phase: enum { compile, runtime },
    message: []const u8,
    path: ?[]const u8 = null,
    line: ?u32 = null,
    column: ?u32 = null,
    length: ?u32 = null,
    byte_span: ?ByteSpan = null,
    stack: []const StackFrame = &.{},
    import_sites: []const StackFrame = &.{},
    suggestions: []const Suggestion = &.{},
    stack_truncated: bool = false,
};

pub const ExecutionContext = struct {
    arena: std.heap.ArenaAllocator,
    records: std.ArrayList(Diagnostic) = .empty,
    lint_warnings: ?*ExecutionContext = null,
    failure: ?InterpretError = null,
    status: ?enum { success, compile_error, runtime_error } = null,
    truncated: bool = false,

    pub fn init(allocator: std.mem.Allocator) ExecutionContext {
        return .{ .arena = std.heap.ArenaAllocator.init(allocator) };
    }

    pub fn deinit(self: *ExecutionContext) void {
        self.arena.deinit();
        self.* = undefined;
    }

    /// Invalidates the previously borrowed diagnostic slice.
    pub fn reset(self: *ExecutionContext) void {
        _ = self.arena.reset(.free_all);
        self.records = .empty;
        self.failure = null;
        self.status = null;
        self.truncated = false;
    }

    pub fn diagnostics(self: *const ExecutionContext) []const Diagnostic {
        return self.records.items;
    }

    pub fn report(self: *ExecutionContext, failure: InterpretError, diagnostic: Diagnostic) void {
        if (self.failure == null) self.failure = failure;
        self.addDiagnostic(diagnostic);
    }

    pub fn addDiagnostic(self: *ExecutionContext, diagnostic: Diagnostic) void {
        if (self.records.items.len >= 64 or self.truncated) {
            self.truncated = true;
            return;
        }
        self.appendOwned(diagnostic) catch {
            self.truncated = true;
        };
    }

    pub fn attachImportSites(self: *ExecutionContext, sites: []const StackFrame) void {
        if (self.records.items.len == 0) return;
        const owned = self.ownFrames(sites) catch {
            self.truncated = true;
            return;
        };
        for (self.records.items) |*diagnostic| {
            if (diagnostic.phase == .compile) diagnostic.import_sites = owned;
        }
    }

    fn ownFrames(self: *ExecutionContext, frames: []const StackFrame) ![]const StackFrame {
        if (frames.len == 0) return &.{};
        const allocator = self.arena.allocator();
        const owned = try allocator.dupe(StackFrame, frames);
        for (owned) |*frame| {
            if (frame.function) |name| frame.function = try allocator.dupe(u8, name);
            if (frame.path) |path| frame.path = try allocator.dupe(u8, path);
        }
        return owned;
    }

    fn appendOwned(self: *ExecutionContext, diagnostic: Diagnostic) !void {
        const allocator = self.arena.allocator();
        var owned = diagnostic;
        owned.code = try allocator.dupe(u8, diagnostic.code);
        owned.message = try allocator.dupe(u8, diagnostic.message);
        if (diagnostic.path) |path| owned.path = try allocator.dupe(u8, path);
        owned.stack = try self.ownFrames(diagnostic.stack);
        owned.import_sites = try self.ownFrames(diagnostic.import_sites);
        if (diagnostic.suggestions.len > 0) {
            const suggestions = try allocator.dupe(Suggestion, diagnostic.suggestions);
            for (suggestions) |*suggestion| {
                suggestion.message = try allocator.dupe(u8, suggestion.message);
                if (suggestion.fix) |fix| suggestion.fix = try allocator.dupe(u8, fix);
                if (suggestion.example) |example| suggestion.example = try allocator.dupe(u8, example);
            }
            owned.suggestions = suggestions;
        }
        try self.records.append(allocator, owned);
    }
};

// Scoped to interpretWithContext while the interpreter uses a single global VM.
pub var active: ?*ExecutionContext = null;

/// Emit schema v1. Byte spans are zero-based and half-open; lines and columns are one-based.
pub fn writeJson(
    writer: *std.Io.Writer,
    context: *const ExecutionContext,
    failure: ?anyerror,
) !void {
    var json: std.json.Stringify = .{ .writer = writer, .options = .{} };
    try json.beginObject();
    try json.objectField("schemaVersion");
    try json.write(@as(u8, 1));
    try json.objectField("error");
    try json.write(if (failure) |err| @as(?[]const u8, @errorName(err)) else null);
    try json.objectField("diagnostics");
    try json.beginArray();
    for (context.diagnostics()) |diagnostic| {
        try json.write(.{
            .code = diagnostic.code,
            .severity = @tagName(diagnostic.severity),
            .phase = @tagName(diagnostic.phase),
            .message = diagnostic.message,
            .primarySpan = .{
                .path = diagnostic.path,
                .startByte = if (diagnostic.byte_span) |span| @as(?usize, span.start) else null,
                .endByte = if (diagnostic.byte_span) |span| @as(?usize, span.end) else null,
                .line = diagnostic.line,
                .column = diagnostic.column,
                .length = diagnostic.length,
            },
            .stack = diagnostic.stack,
            .importSites = diagnostic.import_sites,
            .suggestions = diagnostic.suggestions,
            .stackTruncated = diagnostic.stack_truncated,
        });
    }
    try json.endArray();
    try json.objectField("truncated");
    try json.write(context.truncated);
    try json.endObject();
    try writer.writeByte('\n');
}

const SourceLine = struct {
    number: usize,
    start: usize,
    end: usize,
    highlight_start: usize,
    highlight_end: usize,

    fn at(bytes: []const u8, span: ByteSpan) ?SourceLine {
        if (span.start > span.end or span.end > bytes.len) return null;
        const start = if (std.mem.lastIndexOfScalar(u8, bytes[0..span.start], '\n')) |newline| newline + 1 else 0;
        const end_of_line = if (std.mem.indexOfScalarPos(u8, bytes, span.start, '\n')) |newline| newline else bytes.len;
        const end = if (end_of_line > start and bytes[end_of_line - 1] == '\r') end_of_line - 1 else end_of_line;
        return .{
            .number = std.mem.count(u8, bytes[0..start], "\n") + 1,
            .start = start,
            .end = end,
            .highlight_start = @min(span.start, end),
            .highlight_end = @min(span.end, end),
        };
    }

    fn forDiagnostic(bytes: []const u8, diagnostic: Diagnostic) ?SourceLine {
        if (diagnostic.byte_span) |span| return at(bytes, span);
        const number = diagnostic.line orelse return null;
        if (number == 0) return null;
        var offset: usize = 0;
        for (1..number) |_| offset = (std.mem.indexOfScalarPos(u8, bytes, offset, '\n') orelse return null) + 1;
        var line = at(bytes, .{ .start = offset, .end = offset }) orelse return null;
        const column = diagnostic.column orelse {
            line.highlight_end = line.end;
            return line;
        };
        line.highlight_start = offset + @min(column -| 1, line.end - offset);
        line.highlight_end = line.highlight_start + @min(diagnostic.length orelse 0, line.end - line.highlight_start);
        return line;
    }
};

fn writeSourcePart(writer: *std.Io.Writer, bytes: []const u8) !void {
    for (bytes) |byte| {
        try writer.writeByte(if ((byte < ' ' and byte != '\t') or byte == 127) '?' else byte);
    }
}

fn writeExcerpt(writer: *std.Io.Writer, bytes: []const u8, line: SourceLine) !void {
    var digits: [24]u8 = undefined;
    const number = try std.fmt.bufPrint(&digits, "{d}", .{line.number});
    try writer.print("{s} | ", .{number});
    try writeSourcePart(writer, bytes[line.start..line.end]);
    try writer.writeByte('\n');
    try writer.splatByteAll(' ', number.len);
    try writer.writeAll(" | ");
    for (bytes[line.start..line.highlight_start]) |byte| {
        if (byte & 0xc0 == 0x80) continue;
        try writer.writeByte(if (byte == '\t') '\t' else ' ');
    }
    var width: usize = 0;
    for (bytes[line.highlight_start..line.highlight_end]) |byte| width += @intFromBool(byte & 0xc0 != 0x80);
    try writer.splatByteAll('^', @max(1, width));
    try writer.writeByte('\n');
}

fn writeFixPreview(writer: *std.Io.Writer, bytes: []const u8, suggestion: Suggestion) !void {
    const edit = suggestion.edit orelse return;
    const replacement = suggestion.fix orelse return;
    const line = SourceLine.at(bytes, edit) orelse return;
    if (edit.start > line.end or edit.end > line.end or std.mem.indexOfScalar(u8, replacement, '\n') != null) return;

    try writer.print("{d} + ", .{line.number});
    try writeSourcePart(writer, bytes[line.start..edit.start]);
    try writeSourcePart(writer, replacement);
    try writeSourcePart(writer, bytes[edit.end..line.end]);
    try writer.writeByte('\n');
}

/// Render the diagnostic source excerpt, suggestions, and fix previews.
pub fn writeDiagnosticDetails(writer: *std.Io.Writer, diagnostic: Diagnostic, bytes: ?[]const u8) !void {
    if (bytes) |text| {
        if (SourceLine.forDiagnostic(text, diagnostic)) |line| try writeExcerpt(writer, text, line);
    }
    for (diagnostic.suggestions) |suggestion| {
        try writer.print("  help: {s}", .{suggestion.message});
        if (suggestion.fix) |fix| try writer.print(" `{s}`", .{fix});
        if (suggestion.example) |example| try writer.print(" (example: {s})", .{example});
        try writer.writeByte('\n');
        if (bytes) |text| try writeFixPreview(writer, text, suggestion);
    }
}

/// Render typed failures for a human reader without changing the execution path.
pub fn writeText(writer: *std.Io.Writer, context: *const ExecutionContext, failure: ?anyerror, source: ?SourceInput, io: std.Io) !void {
    const allocator = std.heap.page_allocator;

    for (context.diagnostics()) |diagnostic| {
        if (diagnostic.path) |path| try writer.print("{s}:{d}:{d}: ", .{ path, diagnostic.line orelse 1, diagnostic.column orelse 1 });
        try writer.print("{s} [{s}]: {s}\n", .{ @tagName(diagnostic.severity), diagnostic.code, diagnostic.message });
        var loaded: ?[]u8 = null;
        defer if (loaded) |bytes| allocator.free(bytes);
        const bytes: ?[]const u8 = if (diagnostic.path) |path| blk: {
            if (source) |input| {
                if (std.mem.eql(u8, path, input.path orelse "<script>")) break :blk input.bytes;
            }
            if (path.len == 0 or path[0] == '<') break :blk null;
            loaded = std.Io.Dir.cwd().readFileAlloc(io, path, allocator, .limited(1024 * 1024)) catch null;
            break :blk loaded;
        } else null;
        try writeDiagnosticDetails(writer, diagnostic, bytes);
        for (diagnostic.import_sites) |site| {
            if (site.path) |path| try writer.print("  imported here: {s}:{d}\n", .{ path, site.line orelse 1 });
        }
        for (diagnostic.stack) |frame| {
            try writer.print("  at {s} ({s}:{d})\n", .{ frame.function orelse "<script>", frame.path orelse "<unknown>", frame.line orelse 1 });
        }
        if (diagnostic.stack_truncated) try writer.writeAll("  additional stack frames omitted\n");
    }
    if (context.truncated) try writer.writeAll("additional diagnostics omitted\n");
    if (failure) |err| {
        if (context.diagnostics().len == 0 or @as(?anyerror, context.failure) != failure)
            try writer.print("error: {s}\n", .{@errorName(err)});
    }
}
