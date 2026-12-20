//! Native Language Server Protocol transport for MufiZ.
const std = @import("std");
const mufiz = @import("lib.zig");
const symbols = @import("lsp_symbols.zig");
const execution = @import("execution.zig");
const stdlib = @import("stdlib_core.zig");
const Diagnostic = execution.Diagnostic;
const Allocator = std.mem.Allocator;
const Json = std.json.Value;
const Position = symbols.Position;
const Range = symbols.Range;
const max_message = 16 * 1024 * 1024;

const Document = struct {
    text: []const u8,
    version: ?i64,
};

const LspDiagnostic = struct {
    range: Range,
    severity: u8 = 1,
    source: []const u8 = "mufiz",
    message: []const u8,
    data: Diagnostic,
};

const CodeAction = struct {
    title: []const u8,
    kind: []const u8 = "quickfix",
    edit: struct {
        documentChanges: []const DocumentEdit,
    },
};

const TextEdit = struct { range: Range, newText: []const u8 };

const DocumentEdit = struct {
    textDocument: struct { uri: []const u8, version: ?i64 },
    edits: []const TextEdit,
};

const StdlibCompletion = struct {
    name: []const u8,
    module: []const u8,
    signature: []const u8,
    description: []const u8,
};

const Server = struct {
    allocator: Allocator,
    io: std.Io,
    writer: *std.Io.Writer,
    documents: std.StringHashMap(Document),
    root: ?[]const u8 = null,
    shutdown: bool = false,
    stdlib_initialized: bool = false,

    fn deinit(self: *Server) void {
        var documents = self.documents.iterator();
        while (documents.next()) |entry| {
            self.allocator.free(entry.key_ptr.*);
            self.allocator.free(entry.value_ptr.text);
        }
        self.documents.deinit();
        if (self.root) |root| self.allocator.free(root);
    }

    fn replace(self: *Server, uri: []const u8, text: []const u8, version: ?i64) !void {
        const owned = try self.allocator.dupe(u8, text);
        errdefer self.allocator.free(owned);
        if (self.documents.getPtr(uri)) |entry| {
            self.allocator.free(entry.text);
            entry.* = .{ .text = owned, .version = version };
            return;
        }
        const key = try self.allocator.dupe(u8, uri);
        errdefer self.allocator.free(key);
        try self.documents.put(key, .{ .text = owned, .version = version });
    }

    fn send(self: *Server, payload: anytype, options: std.json.Stringify.Options) !void {
        const body = try std.json.Stringify.valueAlloc(self.allocator, payload, options);
        defer self.allocator.free(body);
        try self.writer.print("Content-Length: {d}\r\n\r\n", .{body.len});
        try self.writer.writeAll(body);
        try self.writer.flush();
    }

    fn reply(self: *Server, id: Json, result: anytype) !void {
        try self.send(.{ .jsonrpc = "2.0", .id = id, .result = result }, .{});
    }

    fn fail(self: *Server, id: Json, code: i32, message: []const u8) !void {
        try self.send(.{ .jsonrpc = "2.0", .id = id, .@"error" = .{ .code = code, .message = message } }, .{});
    }

    fn publish(self: *Server, uri: []const u8, version: ?i64, diagnostics: []const LspDiagnostic) !void {
        try self.send(.{
            .jsonrpc = "2.0",
            .method = "textDocument/publishDiagnostics",
            .params = .{ .uri = uri, .version = version, .diagnostics = diagnostics },
        }, .{ .emit_null_optional_fields = false });
    }

    fn diagnose(self: *Server, a: Allocator, uri: []const u8, doc: Document) !void {
        var context = mufiz.ExecutionContext.init(a);
        defer context.deinit();
        const path = symbols.pathFromUri(a, uri) catch uri;
        var diagnostics: std.ArrayList(LspDiagnostic) = .empty;
        mufiz.checkWithContext(&context, .{ .path = path, .bytes = doc.text }) catch |err| {
            if (context.diagnostics().len == 0) {
                const message = if (err == error.InvalidSource) "Source contains a NUL byte." else @errorName(err);
                try diagnostics.append(a, .{
                    .range = .{ .start = .{}, .end = .{} },
                    .message = message,
                    .data = .{ .code = @errorName(err), .phase = .compile, .message = message },
                });
            }
        };
        for (context.diagnostics()) |diagnostic| {
            var message: std.Io.Writer.Allocating = .init(a);
            try message.writer.print("{s}\n", .{diagnostic.message});
            try execution.writeDiagnosticDetails(&message.writer, diagnostic, doc.text);
            try diagnostics.append(a, .{
                .range = diagnosticRange(doc.text, diagnostic),
                .message = std.mem.trimEnd(u8, message.written(), "\n"),
                .data = diagnostic,
            });
        }
        try self.publish(uri, doc.version, diagnostics.items);
    }

    fn stdlibCompletions(self: *Server, a: Allocator) ![]const StdlibCompletion {
        if (!self.stdlib_initialized) {
            try mufiz.stdlib.initializeStdlib();
            self.stdlib_initialized = true;
        }
        const functions = stdlib.getGlobalRegistry().functions.items;
        const entries = try a.alloc(StdlibCompletion, functions.len);
        for (functions, entries) |function, *entry| {
            var signature: std.Io.Writer.Allocating = .init(a);
            try signature.writer.print("{s}(", .{function.name});
            for (function.params, 0..) |param, index| {
                if (index > 0) try signature.writer.writeAll(", ");
                try signature.writer.print("{s}: {s}", .{ param.name, param.type.toString() });
                if (param.optional) try signature.writer.writeByte('?');
            }
            try signature.writer.print(") -> {s}", .{function.return_type.toString()});
            entry.* = .{
                .name = function.name,
                .module = function.module,
                .signature = signature.written(),
                .description = function.description,
            };
        }
        return entries;
    }

    fn formatDocument(self: *Server, a: Allocator, uri: []const u8) !?TextEdit {
        const document = self.documents.get(uri) orelse return null;
        const formatted = try mufiz.formatSource(a, document.text);
        if (eql(formatted, document.text)) return null;
        return .{
            .range = .{ .start = .{}, .end = symbols.positionAt(document.text, document.text.len) },
            .newText = formatted,
        };
    }

    fn codeActions(self: *Server, a: Allocator, uri: []const u8, requested: Range) ![]const CodeAction {
        const doc = self.documents.get(uri) orelse return &.{};
        var context = mufiz.ExecutionContext.init(a);
        defer context.deinit();
        const path = symbols.pathFromUri(a, uri) catch uri;
        mufiz.checkWithContext(&context, .{ .path = path, .bytes = doc.text }) catch {};

        var actions: std.ArrayList(CodeAction) = .empty;
        for (context.diagnostics()) |diagnostic| {
            const range = diagnosticRange(doc.text, diagnostic);
            if (before(range.end, requested.start) or before(requested.end, range.start)) continue;
            for (diagnostic.suggestions) |suggestion| {
                const fix = suggestion.fix orelse continue;
                const span = suggestion.edit orelse continue;
                if (span.start > span.end or span.end > doc.text.len) continue;

                const changes = try a.alloc(DocumentEdit, 1);
                const edits = try a.dupe(TextEdit, &.{.{
                    .range = .{ .start = symbols.positionAt(doc.text, span.start), .end = symbols.positionAt(doc.text, span.end) },
                    .newText = try a.dupe(u8, fix),
                }});
                changes[0] = .{ .textDocument = .{ .uri = uri, .version = doc.version }, .edits = edits };
                try actions.append(a, .{
                    .title = try a.dupe(u8, suggestion.message),
                    .edit = .{ .documentChanges = changes },
                });
            }
        }
        return actions.items;
    }

    fn readSource(self: *Server, arena: Allocator, path: []const u8, uri: []const u8) ?[]const u8 {
        if (self.documents.get(uri)) |doc| return doc.text;
        return std.Io.Dir.cwd().readFileAlloc(self.io, path, arena, .limited(1_048_576)) catch null;
    }

    const Location = struct { uri: []const u8, range: Range };

    fn definition(self: *Server, a: Allocator, uri: []const u8, position: Position) !?Location {
        const doc = self.documents.get(uri) orelse return null;
        const offset = symbols.offsetAt(doc.text, position) orelse return null;
        const target = (try symbols.find(a, doc.text, offset)) orelse return null;
        switch (target) {
            .local => |range| return .{ .uri = uri, .range = range },
            .imported => |import| {
                const current = symbols.pathFromUri(a, uri) catch return null;
                const base = std.fs.path.dirname(current) orelse return null;
                for ([_][]const u8{ base, self.root orelse base }) |directory| {
                    const path = try std.fs.path.resolve(a, &.{ directory, import.path });
                    const target_uri = try symbols.uriFromPath(a, path);
                    const source = self.readSource(a, path, target_uri) orelse continue;
                    const range = if (import.name) |name|
                        (try symbols.declaration(a, source, name, import.public_only)) orelse return null
                    else
                        Range{ .start = .{}, .end = .{} };
                    return .{ .uri = target_uri, .range = range };
                }
                return null;
            },
        }
    }

    fn dispatch(self: *Server, a: Allocator, request: Json) !bool {
        const id = field(request, "id");
        const method = string(field(request, "method")) orelse {
            if (id != .null) try self.fail(id, -32600, "Invalid request");
            return true;
        };
        const params = field(request, "params");
        if (eql(method, "exit")) return false;
        if (self.shutdown) {
            if (id != .null) try self.fail(id, -32600, "Server has shut down");
            return true;
        }
        if (eql(method, "initialize")) {
            if (self.root) |root| self.allocator.free(root);
            self.root = if (string(field(params, "rootUri"))) |uri| symbols.pathFromUri(self.allocator, uri) catch null else null;
            try self.reply(id, .{
                .capabilities = .{
                    .positionEncoding = "utf-16",
                    .textDocumentSync = .{ .openClose = true, .change = 1 },
                    .definitionProvider = true,
                    .documentFormattingProvider = true,
                    .codeActionProvider = .{ .codeActionKinds = &[_][]const u8{"quickfix"} },
                },
                .serverInfo = .{ .name = "MufiZ" },
            });
            return true;
        }
        if (eql(method, "shutdown")) {
            self.shutdown = true;
            try self.reply(id, null);
            return true;
        }
        const document = field(params, "textDocument");
        const uri = string(field(document, "uri"));
        if (eql(method, "textDocument/didOpen") or eql(method, "textDocument/didChange")) {
            const key = uri orelse return true;
            const changes = field(params, "contentChanges");
            const text = if (eql(method, "textDocument/didOpen"))
                string(field(document, "text"))
            else if (changes == .array and changes.array.items.len != 0)
                string(field(changes.array.items[changes.array.items.len - 1], "text"))
            else
                null;
            if (text) |contents| {
                const value = field(document, "version");
                const version = if (value == .integer) value.integer else null;
                try self.replace(key, contents, version);
                try self.diagnose(a, key, self.documents.get(key).?);
            }
        } else if (eql(method, "textDocument/didClose")) {
            if (uri) |key| {
                if (self.documents.fetchRemove(key)) |entry| {
                    self.allocator.free(entry.key);
                    self.allocator.free(entry.value.text);
                }
                try self.publish(key, null, &.{});
            }
        } else if (eql(method, "mufiz/stdlib")) {
            try self.reply(id, try self.stdlibCompletions(a));
        } else if (eql(method, "textDocument/formatting")) {
            const edits = if (uri) |key| self.formatDocument(a, key) catch |err| {
                try self.fail(id, -32603, @errorName(err));
                return true;
            } else null;
            try self.reply(id, if (edits) |edit| @as([]const TextEdit, &.{edit}) else &.{});
        } else if (eql(method, "textDocument/codeAction")) {
            const range = field(params, "range");
            const start = parsePosition(field(range, "start"));
            const end = parsePosition(field(range, "end"));
            const actions = if (uri != null and start != null and end != null)
                try self.codeActions(a, uri.?, .{ .start = start.?, .end = end.? })
            else
                &.{};
            try self.reply(id, actions);
        } else if (eql(method, "textDocument/definition")) {
            const pos = field(params, "position");
            const line = size(field(pos, "line"));
            const character = size(field(pos, "character"));
            const result = if (uri != null and line != null and character != null)
                try self.definition(a, uri.?, .{ .line = line.?, .character = character.? })
            else
                null;
            try self.reply(id, result);
        } else if (id != .null) {
            try self.fail(id, -32601, "Method not found");
        }
        return true;
    }
};

fn parsePosition(value: Json) ?Position {
    return .{
        .line = size(field(value, "line")) orelse return null,
        .character = size(field(value, "character")) orelse return null,
    };
}

fn before(left: Position, right: Position) bool {
    return left.line < right.line or (left.line == right.line and left.character < right.character);
}

fn diagnosticRange(text: []const u8, diagnostic: Diagnostic) Range {
    const start = if (diagnostic.byte_span) |span| span.start else symbols.lineOffset(text, (diagnostic.line orelse 1) -| 1) +| ((diagnostic.column orelse 1) -| 1);
    const end = if (diagnostic.byte_span) |span| span.end else start +| (diagnostic.length orelse 1);
    return .{ .start = symbols.positionAt(text, start), .end = symbols.positionAt(text, @max(start, end)) };
}

fn field(object: Json, name: []const u8) Json {
    return if (object == .object) object.object.get(name) orelse .null else .null;
}

fn string(value: Json) ?[]const u8 {
    return if (value == .string) value.string else null;
}

fn size(value: Json) ?usize {
    return if (value == .integer) std.math.cast(usize, value.integer) else null;
}

fn eql(left: []const u8, right: []const u8) bool {
    return std.mem.eql(u8, left, right);
}

fn nextBody(reader: *std.Io.Reader, a: Allocator) !?[]const u8 {
    var length: ?usize = null;
    while (try reader.takeDelimiter('\n')) |raw| {
        const line = std.mem.trimEnd(u8, raw, "\r");
        if (line.len == 0) {
            const count = length orelse return error.MissingContentLength;
            if (count > max_message) return error.MessageTooLarge;
            const body = try a.alloc(u8, count);
            try reader.readSliceAll(body);
            return body;
        }
        const colon = std.mem.indexOfScalar(u8, line, ':') orelse return error.InvalidHeader;
        if (std.ascii.eqlIgnoreCase(line[0..colon], "Content-Length")) {
            length = try std.fmt.parseInt(usize, std.mem.trim(u8, line[colon + 1 ..], " \t"), 10);
        }
    }
    return null;
}

pub fn serve(io: std.Io, allocator: Allocator) !u8 {
    var input_buffer: [8192]u8 = undefined;
    var output_buffer: [8192]u8 = undefined;
    var input = std.Io.File.stdin().readerStreaming(io, &input_buffer);
    var output = std.Io.File.stdout().writerStreaming(io, &output_buffer);
    var server: Server = .{
        .allocator = allocator,
        .io = io,
        .writer = &output.interface,
        .documents = .init(allocator),
    };
    defer server.deinit();
    while (true) {
        var arena = std.heap.ArenaAllocator.init(allocator);
        defer arena.deinit();
        const a = arena.allocator();
        const body = (try nextBody(&input.interface, a)) orelse return 0;
        const request = std.json.parseFromSliceLeaky(Json, a, body, .{ .allocate = .alloc_always }) catch {
            try server.fail(.null, -32700, "Parse error");
            continue;
        };
        if (!try server.dispatch(a, request)) return if (server.shutdown) 0 else 1;
    }
}
