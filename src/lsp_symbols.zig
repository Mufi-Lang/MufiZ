//! Token-based navigation for Mufi source files.
const std = @import("std");
const builtin = @import("builtin");
const scanner = @import("scanner_optimized.zig");
const Allocator = std.mem.Allocator;

pub const Position = struct { line: usize = 0, character: usize = 0 };
pub const Range = struct { start: Position, end: Position };
pub const Target = union(enum) {
    local: Range,
    imported: struct { path: []const u8, name: ?[]const u8, public_only: bool = true },
};

const Token = struct {
    kind: scanner.TokenType,
    start: usize,
    text: []const u8,

    fn range(self: Token, source: []const u8) Range {
        return .{ .start = positionAt(source, self.start), .end = positionAt(source, self.start + self.text.len) };
    }

    fn file(self: Token) []const u8 {
        return self.text[1 .. self.text.len - 1];
    }
};

pub fn lineOffset(text: []const u8, line: usize) usize {
    var start: usize = 0;
    for (0..line) |_| {
        const newline = std.mem.indexOfScalarPos(u8, text, start, '\n') orelse return text.len;
        start = newline + 1;
    }
    return start;
}

fn width(byte: u8) usize {
    return std.unicode.utf8ByteSequenceLength(byte) catch 1;
}

pub fn positionAt(text: []const u8, offset: usize) Position {
    const end = @min(offset, text.len);
    var result: Position = .{};
    var index: usize = 0;
    while (index < end) {
        const bytes = width(text[index]);
        if (index + bytes > end) break;
        if (text[index] == '\n') {
            result.line += 1;
            result.character = 0;
        } else if (text[index] != '\r') {
            result.character += if (bytes == 4) @as(usize, 2) else 1;
        }
        index += bytes;
    }
    return result;
}

pub fn offsetAt(text: []const u8, position: Position) ?usize {
    var index = lineOffset(text, position.line);
    if (index == text.len and positionAt(text, index).line != position.line) return null;
    var units: usize = 0;
    while (units < position.character and index < text.len and text[index] != '\r' and text[index] != '\n') {
        const bytes = width(text[index]);
        units += if (bytes == 4) @as(usize, 2) else 1;
        index += bytes;
    }
    return if (units == position.character and index <= text.len) index else null;
}

pub fn pathFromUri(a: Allocator, uri: []const u8) ![]const u8 {
    if (!std.mem.startsWith(u8, uri, "file://")) return error.InvalidFileUri;
    var encoded = uri["file://".len..];
    if (!std.mem.startsWith(u8, encoded, "/")) return error.InvalidFileUri;
    if (builtin.os.tag == .windows and encoded.len >= 3 and encoded[2] == ':') encoded = encoded[1..];
    var path: std.ArrayList(u8) = .empty;
    errdefer path.deinit(a);
    var index: usize = 0;
    while (index < encoded.len) : (index += 1) {
        var byte = encoded[index];
        if (byte == '%') {
            if (encoded.len - index < 3) return error.InvalidFileUri;
            byte = std.fmt.parseInt(u8, encoded[index + 1 .. index + 3], 16) catch return error.InvalidFileUri;
            index += 2;
        }
        if (byte == 0) return error.InvalidFileUri;
        try path.append(a, byte);
    }
    return path.toOwnedSlice(a);
}

pub fn uriFromPath(a: Allocator, path: []const u8) ![]const u8 {
    var writer: std.Io.Writer.Allocating = .init(a);
    errdefer writer.deinit();
    try writer.writer.writeAll(if (builtin.os.tag == .windows) "file:///" else "file://");
    for (path) |raw| {
        const byte = if (builtin.os.tag == .windows and raw == '\\') '/' else raw;
        if (std.ascii.isAlphanumeric(byte) or std.mem.indexOfScalar(u8, "-._~/:", byte) != null) {
            try writer.writer.writeByte(byte);
        } else {
            try writer.writer.print("%{X:0>2}", .{byte});
        }
    }
    return writer.toOwnedSlice();
}

fn tokenize(a: Allocator, source: []const u8) ![]const Token {
    const terminated = try a.dupeSentinel(u8, source, 0);
    const was_reporting = scanner.errorManagerInitialized;
    scanner.errorManagerInitialized = false;
    defer scanner.errorManagerInitialized = was_reporting;
    scanner.init_scanner(terminated.ptr);

    var tokens: std.ArrayList(Token) = .empty;
    while (true) {
        const token = scanner.scanToken();
        if (token.type == .TOKEN_EOF) return tokens.items;
        if (token.type == .TOKEN_ERROR) continue;
        const start = @intFromPtr(token.start) - @intFromPtr(terminated.ptr);
        try tokens.append(a, .{
            .kind = token.type,
            .start = start,
            .text = source[start..][0..@intCast(token.length)],
        });
    }
}

fn eql(left: []const u8, right: []const u8) bool {
    return std.mem.eql(u8, left, right);
}

pub fn declaration(a: Allocator, source: []const u8, name: []const u8, public_only: bool) !?Range {
    return topLevel(try tokenize(a, source), source, name, public_only);
}

fn topLevel(tokens: []const Token, source: []const u8, name: []const u8, public_only: bool) ?Range {
    var depth: usize = 0;
    for (tokens, 0..) |token, index| {
        switch (token.kind) {
            .TOKEN_LEFT_BRACE => depth += 1,
            .TOKEN_RIGHT_BRACE => depth -|= 1,
            .TOKEN_VAR, .TOKEN_CONST, .TOKEN_FUN, .TOKEN_CLASS, .TOKEN_SYM => {
                if (depth != 0 or index + 1 >= tokens.len) continue;
                if (public_only and (index == 0 or tokens[index - 1].kind != .TOKEN_PUB)) continue;
                var candidate = index + 1;
                while (candidate < tokens.len and tokens[candidate].kind == .TOKEN_IDENTIFIER) : (candidate += 2) {
                    if (eql(tokens[candidate].text, name)) return tokens[candidate].range(source);
                    if (token.kind != .TOKEN_SYM or candidate + 1 >= tokens.len or tokens[candidate + 1].kind != .TOKEN_COMMA) break;
                }
            },
            else => {},
        }
    }
    return null;
}

pub fn find(a: Allocator, source: []const u8, offset: usize) !?Target {
    const tokens = try tokenize(a, source);
    var selected: ?usize = null;
    for (tokens, 0..) |token, index| {
        if (token.start <= offset and offset < token.start + token.text.len) {
            selected = index;
            break;
        }
    }
    const index = selected orelse return null;
    const token = tokens[index];
    if (token.kind == .TOKEN_STRING and index > 0 and
        (tokens[index - 1].kind == .TOKEN_IMPORT or tokens[index - 1].kind == .TOKEN_FROM))
    {
        return .{ .imported = .{ .path = token.file(), .name = null } };
    }
    if (token.kind != .TOKEN_IDENTIFIER) return null;

    const member = index >= 2 and tokens[index - 1].kind == .TOKEN_DOT;
    const qualifier = if (member) tokens[index - 2].text else "";
    if (!member) {
        if (topLevel(tokens, source, token.text, false)) |range| return .{ .local = range };
    }
    for (tokens, 0..) |start, i| {
        if (i + 2 >= tokens.len or tokens[i + 1].kind != .TOKEN_STRING) continue;
        const path = tokens[i + 1].file();
        if (start.kind == .TOKEN_IMPORT and tokens[i + 2].kind == .TOKEN_AS and i + 3 < tokens.len) {
            const alias = tokens[i + 3];
            if (member and eql(qualifier, alias.text)) return .{ .imported = .{ .path = path, .name = token.text } };
            if (!member and eql(token.text, alias.text)) return .{ .imported = .{ .path = path, .name = null } };
        }
        if (!member and start.kind == .TOKEN_FROM and tokens[i + 2].kind == .TOKEN_IMPORT) {
            var j = i + 3;
            while (j < tokens.len and tokens[j].kind == .TOKEN_IDENTIFIER) : (j += 2) {
                if (eql(token.text, tokens[j].text)) return .{ .imported = .{ .path = path, .name = token.text } };
                if (j + 1 >= tokens.len or tokens[j + 1].kind != .TOKEN_COMMA) break;
            }
        }
    }
    return null;
}

pub const Import = struct {
    path: []const u8,
    file: bool,
    mode: enum { all, alias, selected },
};

pub const Binding = struct {
    name: []const u8,
    kind: enum(u8) { function = 3, variable = 6, class = 7, module = 9, keyword = 14, constant = 21 },
    imported: ?Import = null,
    signature: ?[]const u8 = null,
    documentation: []const u8 = "",
};

pub const CompletionContext = struct {
    range: Range,
    prefix: []const u8,
    qualifier: ?[]const u8,
    selecting_from: ?Import,
    bindings: []const Binding,
};

pub const keywords = scanner.keywords;

fn declarationKind(token: Token) ?@FieldType(Binding, "kind") {
    return switch (token.kind) {
        .TOKEN_FUN => .function,
        .TOKEN_VAR => .variable,
        .TOKEN_CONST, .TOKEN_SYM => .constant,
        .TOKEN_CLASS => .class,
        else => null,
    };
}

fn docComment(a: Allocator, source: []const u8, declaration_offset: usize) ![]const u8 {
    const declaration_line = if (std.mem.lastIndexOfScalar(u8, source[0..declaration_offset], '\n')) |newline| newline + 1 else 0;
    if (std.mem.trim(u8, source[declaration_line..declaration_offset], " \t").len != 0) return "";

    var start = declaration_line;
    while (start > 0) {
        const end = start - 1;
        const previous = if (std.mem.lastIndexOfScalar(u8, source[0..end], '\n')) |newline| newline + 1 else 0;
        const line = std.mem.trimStart(u8, source[previous..end], " \t");
        if (!std.mem.startsWith(u8, line, "///") or std.mem.startsWith(u8, line, "////")) break;
        start = previous;
    }
    if (start == declaration_line) return "";

    var documentation: std.ArrayList(u8) = .empty;
    errdefer documentation.deinit(a);
    var lines = std.mem.splitScalar(u8, source[start .. declaration_line - 1], '\n');
    var first = true;
    while (lines.next()) |raw| {
        const line = std.mem.trimEnd(u8, std.mem.trimStart(u8, raw, " \t")[3..], "\r");
        if (!first) try documentation.append(a, '\n');
        first = false;
        try documentation.appendSlice(a, if (line.len != 0 and line[0] == ' ') line[1..] else line);
    }
    return documentation.toOwnedSlice(a);
}

fn appendDeclarations(a: Allocator, bindings: *std.ArrayList(Binding), source: []const u8, tokens: []const Token, index: usize, limit: usize) !void {
    const kind = declarationKind(tokens[index]) orelse return;
    const declaration_token = if (index > 0 and tokens[index - 1].kind == .TOKEN_PUB) tokens[index - 1] else tokens[index];
    const documentation = try docComment(a, source, declaration_token.start);
    var next = index + 1;
    while (next < tokens.len and tokens[next].kind == .TOKEN_IDENTIFIER and tokens[next].start < limit) : (next += 2) {
        try bindings.append(a, .{
            .name = tokens[next].text,
            .kind = kind,
            .signature = if (kind == .function) try functionSignature(a, tokens[next..]) else null,
            .documentation = documentation,
        });
        if (tokens[index].kind != .TOKEN_SYM or next + 1 >= tokens.len or tokens[next + 1].kind != .TOKEN_COMMA) break;
    }
}

fn functionSignature(a: Allocator, tokens: []const Token) !?[]const u8 {
    if (tokens.len < 3 or tokens[1].kind != .TOKEN_LEFT_PAREN) return null;
    var end: usize = 2;
    while (end < tokens.len and tokens[end].kind != .TOKEN_RIGHT_PAREN) : (end += 1) {
        if (tokens[end].kind != .TOKEN_IDENTIFIER and tokens[end].kind != .TOKEN_COMMA) return null;
    }
    if (end == tokens.len) return null;
    var label: std.Io.Writer.Allocating = .init(a);
    try label.writer.print("{s}(", .{tokens[0].text});
    for (tokens[2..end]) |token| {
        try label.writer.writeAll(if (token.kind == .TOKEN_COMMA) ", " else token.text);
    }
    try label.writer.writeByte(')');
    return label.written();
}

pub fn exports(a: Allocator, source: []const u8, public_only: bool) ![]const Binding {
    const tokens = try tokenize(a, source);
    var bindings: std.ArrayList(Binding) = .empty;
    var depth: usize = 0;
    for (tokens, 0..) |token, index| {
        switch (token.kind) {
            .TOKEN_LEFT_BRACE => depth += 1,
            .TOKEN_RIGHT_BRACE => depth -|= 1,
            else => {
                if (depth != 0 or (public_only and (index == 0 or tokens[index - 1].kind != .TOKEN_PUB))) continue;
                try appendDeclarations(a, &bindings, source, tokens, index, source.len);
            },
        }
    }
    return bindings.items;
}

fn appendImports(a: Allocator, bindings: *std.ArrayList(Binding), tokens: []const Token, index: usize) !void {
    if (index + 1 >= tokens.len) return;
    const target = tokens[index + 1];
    if (target.kind != .TOKEN_IDENTIFIER and target.kind != .TOKEN_STRING) return;
    var imported = Import{
        .path = if (target.kind == .TOKEN_STRING) target.file() else target.text,
        .file = target.kind == .TOKEN_STRING,
        .mode = .all,
    };
    const next = index + 2;
    if (tokens[index].kind == .TOKEN_IMPORT) {
        if (index > 1 and tokens[index - 2].kind == .TOKEN_FROM) return;
        if (next >= tokens.len) return;
        if (tokens[next].kind == .TOKEN_AS and next + 1 < tokens.len and tokens[next + 1].kind == .TOKEN_IDENTIFIER) {
            imported.mode = .alias;
            try bindings.append(a, .{ .name = tokens[next + 1].text, .kind = .module, .imported = imported });
        } else if (tokens[next].kind == .TOKEN_SEMICOLON) {
            try bindings.append(a, .{ .name = if (imported.file) "" else imported.path, .kind = .module, .imported = imported });
        }
    } else if (next < tokens.len and tokens[next].kind == .TOKEN_IMPORT) {
        imported.mode = .selected;
        var name = next + 1;
        while (name < tokens.len and tokens[name].kind == .TOKEN_IDENTIFIER) : (name += 2) {
            try bindings.append(a, .{ .name = tokens[name].text, .kind = .variable, .imported = imported });
            if (name + 1 >= tokens.len or tokens[name + 1].kind != .TOKEN_COMMA) break;
        }
    }
}

fn appendParameters(a: Allocator, bindings: *std.ArrayList(Binding), tokens: []const Token, brace: usize) !void {
    if (brace == 0 or tokens[brace - 1].kind != .TOKEN_RIGHT_PAREN) return;
    var open = brace - 1;
    while (open > 0) {
        open -= 1;
        switch (tokens[open].kind) {
            .TOKEN_LEFT_PAREN => break,
            .TOKEN_IDENTIFIER, .TOKEN_COMMA => {},
            else => return,
        }
    }
    if (open < 2 or tokens[open].kind != .TOKEN_LEFT_PAREN or
        tokens[open - 1].kind != .TOKEN_IDENTIFIER or tokens[open - 2].kind != .TOKEN_FUN) return;
    for (tokens[open + 1 .. brace - 1]) |parameter| {
        if (parameter.kind == .TOKEN_IDENTIFIER) try bindings.append(a, .{ .name = parameter.text, .kind = .variable });
    }
}

fn literalAt(tokens: []const Token, source: []const u8, offset: usize) bool {
    // Comments and unterminated literals occupy gaps between scanner tokens.
    var previous_end: usize = 0;
    for (tokens) |token| {
        if (offset < token.start) break;
        const end = token.start + token.text.len;
        if (offset < end) return switch (token.kind) {
            .TOKEN_STRING, .TOKEN_MULTILINE_STRING, .TOKEN_BACKTICK_STRING, .TOKEN_F_STRING, .TOKEN_INT, .TOKEN_DOUBLE, .TOKEN_IMAGINARY => true,
            else => false,
        };
        previous_end = end;
    }
    var index = previous_end;
    var depth: usize = 0;
    while (index <= offset and index < source.len) : (index += 1) {
        const tail = source[index..];
        if (std.mem.startsWith(u8, tail, "/#")) {
            depth += 1;
            index += 1;
        } else if (depth != 0 and std.mem.startsWith(u8, tail, "#/") and index < offset) {
            depth -= 1;
            index += 1;
        } else if (depth == 0 and std.mem.startsWith(u8, tail, "//")) {
            const newline = std.mem.indexOfScalarPos(u8, source, index, '\n') orelse return true;
            if (newline >= offset) return true;
            index = newline;
        } else if (depth == 0 and (tail[0] == '"' or tail[0] == '`')) {
            return true;
        }
    }
    return depth != 0;
}

fn selectingFrom(tokens: []const Token) ?Import {
    if (tokens.len == 0) return null;
    var index = tokens.len - 1;
    while (tokens[index].kind == .TOKEN_COMMA) {
        if (index < 2 or tokens[index - 1].kind != .TOKEN_IDENTIFIER) return null;
        index -= 2;
    }
    if (index < 2 or tokens[index].kind != .TOKEN_IMPORT or tokens[index - 2].kind != .TOKEN_FROM) return null;
    const target = tokens[index - 1];
    return switch (target.kind) {
        .TOKEN_STRING => .{ .path = target.file(), .file = true, .mode = .alias },
        .TOKEN_IDENTIFIER => .{ .path = target.text, .file = false, .mode = .alias },
        else => null,
    };
}

pub fn completionContext(a: Allocator, source: []const u8, offset: usize) !?CompletionContext {
    const tokens = try tokenize(a, source);
    if (literalAt(tokens, source, offset)) return null;
    var start = offset;
    while (start > 0 and scanner.is_alphanum(source[start - 1])) start -= 1;
    var end = offset;
    while (end < source.len and scanner.is_alphanum(source[end])) end += 1;

    var qualifier: ?[]const u8 = null;
    for (tokens, 0..) |token, index| {
        if (token.start >= start) break;
        if (token.kind != .TOKEN_DOT or std.mem.trim(u8, source[token.start + 1 .. start], " \t").len != 0) continue;
        if (index == 0 or tokens[index - 1].kind != .TOKEN_IDENTIFIER or (index > 1 and tokens[index - 2].kind == .TOKEN_DOT)) return null;
        qualifier = tokens[index - 1].text;
    }

    var bindings: std.ArrayList(Binding) = .empty;
    var scopes: std.ArrayList(usize) = .empty;
    var before_cursor: usize = 0;
    for (tokens, 0..) |token, index| {
        if (token.start >= start) break;
        before_cursor = index + 1;
        switch (token.kind) {
            .TOKEN_LEFT_BRACE => {
                try scopes.append(a, bindings.items.len);
                try appendParameters(a, &bindings, tokens, index);
            },
            .TOKEN_RIGHT_BRACE => if (scopes.pop()) |len| bindings.shrinkRetainingCapacity(len),
            .TOKEN_IMPORT, .TOKEN_FROM => try appendImports(a, &bindings, tokens, index),
            else => try appendDeclarations(a, &bindings, source, tokens, index, end),
        }
    }
    return .{
        .range = .{ .start = positionAt(source, start), .end = positionAt(source, end) },
        .prefix = source[start..offset],
        .qualifier = qualifier,
        .selecting_from = if (qualifier == null) selectingFrom(tokens[0..before_cursor]) else null,
        .bindings = bindings.items,
    };
}

pub const Call = struct { callee: usize, argument: usize };

pub fn callAt(a: Allocator, source: []const u8, offset: usize) !?Call {
    const tokens = try tokenize(a, source);
    const Group = struct { close: scanner.TokenType, call: ?Call };
    var groups: std.ArrayList(Group) = .empty;
    for (tokens, 0..) |token, index| {
        if (token.start >= offset) break;
        switch (token.kind) {
            .TOKEN_LEFT_PAREN, .TOKEN_LEFT_BRACE, .TOKEN_LEFT_SQPAREN => {
                const call: ?Call = if (token.kind == .TOKEN_LEFT_PAREN and index > 0 and
                    tokens[index - 1].kind == .TOKEN_IDENTIFIER and
                    (index < 2 or tokens[index - 2].kind != .TOKEN_FUN))
                    .{ .callee = tokens[index - 1].start, .argument = 0 }
                else
                    null;
                try groups.append(a, .{ .close = switch (token.kind) {
                    .TOKEN_LEFT_PAREN => .TOKEN_RIGHT_PAREN,
                    .TOKEN_LEFT_BRACE => .TOKEN_RIGHT_BRACE,
                    .TOKEN_LEFT_SQPAREN => .TOKEN_RIGHT_SQPAREN,
                    else => unreachable,
                }, .call = call });
            },
            .TOKEN_RIGHT_PAREN, .TOKEN_RIGHT_BRACE, .TOKEN_RIGHT_SQPAREN => {
                if (groups.getLastOrNull()) |group| {
                    if (group.close == token.kind) _ = groups.pop();
                }
            },
            .TOKEN_COMMA => if (groups.items.len > 0) {
                if (groups.items[groups.items.len - 1].call) |*call| call.argument += 1;
            },
            else => {},
        }
    }
    var index = groups.items.len;
    while (index > 0) {
        index -= 1;
        if (groups.items[index].call) |call| return call;
    }
    return null;
}

pub const Usage = struct {
    name: []const u8,
    ranges: []const Range,
    declaration: usize, // index into `ranges`
    global: bool,
    renamable: bool,
};

/// Every use of the binding under `offset` in one file. Members, methods and
/// object keys are not bindings and yield null.
pub fn usages(a: Allocator, source: []const u8, offset: usize) !?Usage {
    const tokens = try tokenize(a, source);
    const Scope = struct { parent: usize, class: bool = false };
    const Decl = struct { token: usize, scope: usize, fixed: bool };
    var scopes: std.ArrayList(Scope) = .empty;
    var stack: std.ArrayList(usize) = .empty;
    var loop_ends: std.ArrayList(usize) = .empty;
    var decls: std.ArrayList(Decl) = .empty;
    const scope_of = try a.alloc(usize, tokens.len);
    try scopes.append(a, .{ .parent = 0 });
    try stack.append(a, 0);

    for (tokens, 0..) |token, index| {
        scope_of[index] = stack.items[stack.items.len - 1];
        const top = scope_of[index];
        switch (token.kind) {
            .TOKEN_FOR, .TOKEN_FOREACH => {
                var depth: usize = 0;
                var end = index + 1;
                while (end < tokens.len) : (end += 1) {
                    if (tokens[end].kind == .TOKEN_LEFT_PAREN) depth += 1;
                    if (tokens[end].kind == .TOKEN_RIGHT_PAREN) {
                        depth -|= 1;
                        if (depth == 0) break;
                    }
                }
                // Without a braced body the loop variable's scope is unclear.
                if (end + 1 >= tokens.len or tokens[end + 1].kind != .TOKEN_LEFT_BRACE) return null;
                var braces: usize = 0;
                var close = end + 1;
                while (close < tokens.len) : (close += 1) {
                    if (tokens[close].kind == .TOKEN_LEFT_BRACE) braces += 1;
                    if (tokens[close].kind == .TOKEN_RIGHT_BRACE) {
                        braces -= 1;
                        if (braces == 0) break;
                    }
                }
                try loop_ends.append(a, close);
                try scopes.append(a, .{ .parent = top });
                try stack.append(a, scopes.items.len - 1);
                scope_of[index] = scopes.items.len - 1;
                if (token.kind == .TOKEN_FOREACH and index + 2 < tokens.len and tokens[index + 2].kind == .TOKEN_IDENTIFIER)
                    try decls.append(a, .{ .token = index + 2, .scope = scopes.items.len - 1, .fixed = false });
            },
            .TOKEN_LEFT_BRACE => {
                const class = (index >= 2 and tokens[index - 2].kind == .TOKEN_CLASS) or
                    (index >= 4 and tokens[index - 4].kind == .TOKEN_CLASS and tokens[index - 2].kind == .TOKEN_LESS);
                try scopes.append(a, .{ .parent = top, .class = class });
                const scope = scopes.items.len - 1;
                try stack.append(a, scope);
                if (index == 0 or tokens[index - 1].kind != .TOKEN_RIGHT_PAREN) continue;
                var open = index - 1;
                while (open > 0 and tokens[open].kind != .TOKEN_LEFT_PAREN) open -= 1;
                if (open == 0) continue;
                const function = tokens[open - 1].kind == .TOKEN_FUN or
                    (tokens[open - 1].kind == .TOKEN_IDENTIFIER and
                        (scopes.items[top].class or (open >= 2 and tokens[open - 2].kind == .TOKEN_FUN)));
                if (!function) continue;
                for (open + 1..index - 1) |parameter| {
                    if (tokens[parameter].kind == .TOKEN_IDENTIFIER)
                        try decls.append(a, .{ .token = parameter, .scope = scope, .fixed = false });
                }
            },
            .TOKEN_RIGHT_BRACE => {
                if (stack.items.len > 1) _ = stack.pop();
                if (loop_ends.items.len > 0 and loop_ends.items[loop_ends.items.len - 1] == index) {
                    _ = loop_ends.pop();
                    _ = stack.pop();
                }
            },
            .TOKEN_VAR, .TOKEN_CONST, .TOKEN_FUN, .TOKEN_CLASS, .TOKEN_SYM => {
                var next = index + 1;
                while (next < tokens.len and tokens[next].kind == .TOKEN_IDENTIFIER) : (next += 2) {
                    const public = index > 0 and tokens[index - 1].kind == .TOKEN_PUB;
                    try decls.append(a, .{ .token = next, .scope = top, .fixed = public });
                    if (token.kind != .TOKEN_SYM or next + 1 >= tokens.len or tokens[next + 1].kind != .TOKEN_COMMA) break;
                }
            },
            .TOKEN_IMPORT, .TOKEN_AS => {
                var next = index + 1;
                while (next < tokens.len and tokens[next].kind == .TOKEN_IDENTIFIER) : (next += 2) {
                    try decls.append(a, .{ .token = next, .scope = top, .fixed = true });
                    if (next + 1 >= tokens.len or tokens[next + 1].kind != .TOKEN_COMMA) break;
                }
            },
            else => {},
        }
    }

    // The declaration each identifier refers to.
    const target = try a.alloc(?usize, tokens.len);
    for (tokens, 0..) |token, index| {
        target[index] = null;
        if (token.kind != .TOKEN_IDENTIFIER) continue;
        for (decls.items, 0..) |decl, d| {
            if (decl.token == index) target[index] = d;
        }
        if (target[index] != null) continue;
        const previous = if (index > 0) tokens[index - 1].kind else .TOKEN_EOF;
        const following = if (index + 1 < tokens.len) tokens[index + 1].kind else .TOKEN_EOF;
        if (previous == .TOKEN_DOT) continue;
        if (scopes.items[scope_of[index]].class and following == .TOKEN_LEFT_PAREN) continue;
        if (following == .TOKEN_COLON and (previous == .TOKEN_LEFT_BRACE or previous == .TOKEN_COMMA)) continue;
        var scope = scope_of[index];
        while (true) {
            for (decls.items, 0..) |decl, d| {
                if (decl.scope != scope or !eql(tokens[decl.token].text, token.text)) continue;
                // Globals may be used by functions declared above them.
                if (scope != 0 and decl.token > index) continue;
                target[index] = d;
                if (scope == 0) break;
            }
            if (target[index] != null or scope == 0) break;
            scope = scopes.items[scope].parent;
        }
    }

    const selected = for (tokens, 0..) |token, index| {
        if (token.start <= offset and offset <= token.start + token.text.len and target[index] != null) break target[index].?;
    } else return null;
    const decl = decls.items[selected];
    const name = tokens[decl.token].text;

    var ranges: std.ArrayList(Range) = .empty;
    var declared: usize = 0;
    for (tokens, 0..) |token, index| {
        if (target[index] != selected) continue;
        if (index == decl.token) declared = ranges.items.len;
        try ranges.append(a, token.range(source));
    }
    // Names inside f-strings are not tokens, so a rename would miss them.
    var renamable = !decl.fixed;
    for (tokens) |token| {
        if (token.kind == .TOKEN_F_STRING and std.mem.indexOf(u8, token.text, name) != null) renamable = false;
    }
    return .{ .name = name, .ranges = ranges.items, .declaration = declared, .global = decl.scope == 0, .renamable = renamable };
}

/// A new name must be a plain identifier that the file does not already use.
pub fn isFreeName(a: Allocator, source: []const u8, name: []const u8) !bool {
    const tokens = try tokenize(a, name);
    if (tokens.len != 1 or tokens[0].kind != .TOKEN_IDENTIFIER or tokens[0].text.len != name.len) return false;
    return !try mentions(a, source, name);
}

pub fn mentions(a: Allocator, source: []const u8, name: []const u8) !bool {
    for (try tokenize(a, source)) |token| {
        if (token.kind == .TOKEN_IDENTIFIER and eql(token.text, name)) return true;
    }
    return false;
}
