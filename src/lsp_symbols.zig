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
