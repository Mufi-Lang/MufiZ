const std = @import("std");
const object = @import("object.zig");
const Value = @import("value.zig").Value;

pub const source_limit = 1024 * 1024;
pub const output_limit = 4 * 1024 * 1024;

const Lookup = struct {
    pub fn hash(_: Lookup, name: []const u8) u64 {
        return object.hashString(name.ptr, name.len);
    }

    pub fn eql(_: Lookup, name: []const u8, key: *object.ObjString) bool {
        return std.mem.eql(u8, name, key.chars[0..key.length]);
    }
};

pub fn render(source: []const u8, data: *object.HashTable, writer: *std.Io.Writer, key: *?[]const u8) !void {
    if (!std.unicode.utf8ValidateSlice(source) or std.mem.indexOfScalar(u8, source, 0) != null)
        return error.InvalidTemplateText;
    var remaining = source;
    var cursor: usize = 0;
    while (std.mem.findAnyPos(u8, remaining, cursor, "<{")) |index| {
        const tail = remaining[index..];
        if (tail[0] == '<') {
            cursor = index + try markupLength(tail);
        } else if (std.mem.startsWith(u8, tail, "{{")) {
            const end = std.mem.indexOfPos(u8, tail, 2, "}}") orelse return error.UnclosedPlaceholder;
            const name = std.mem.trim(u8, tail[2..end], " \t\r\n");
            if (!validName(name)) return error.InvalidPlaceholder;
            key.* = name;
            const value = data.map.getAdapted(name, Lookup{}) orelse return error.MissingTemplateValue;
            try writer.writeAll(remaining[0..index]);
            try writeValue(writer, value);
            remaining = tail[end + 2 ..];
            cursor = 0;
        } else {
            cursor = index + 1;
        }
    }
    try writer.writeAll(remaining);
}

fn validName(name: []const u8) bool {
    if (name.len == 0 or (!std.ascii.isAlphabetic(name[0]) and name[0] != '_')) return false;
    for (name[1..]) |byte| {
        if (!std.ascii.isAlphanumeric(byte) and byte != '_') return false;
    }
    return true;
}

fn writeValue(writer: *std.Io.Writer, value: Value) !void {
    switch (value.type) {
        .VAL_NIL => {},
        .VAL_INT => try writer.print("{d}", .{value.as_int()}),
        .VAL_DOUBLE => try writer.print("{d}", .{value.as_double()}),
        .VAL_BOOL => try writer.writeAll(if (value.as_bool()) "true" else "false"),
        .VAL_OBJ => {
            if (!value.is_string()) return error.InvalidTemplateValue;
            const text = value.as_zstring();
            if (!std.unicode.utf8ValidateSlice(text)) return error.InvalidTemplateValue;
            var start: usize = 0;
            for (text, 0..) |byte, index| {
                const escaped = switch (byte) {
                    '&' => "&amp;",
                    '<' => "&lt;",
                    '>' => "&gt;",
                    '"' => "&quot;",
                    '\'' => "&#39;",
                    else => continue,
                };
                try writer.writeAll(text[start..index]);
                try writer.writeAll(escaped);
                start = index + 1;
            }
            try writer.writeAll(text[start..]);
        },
        else => return error.InvalidTemplateValue,
    }
}

fn markupLength(tail: []const u8) !usize {
    if (std.mem.startsWith(u8, tail, "<{{")) return error.PlaceholderOutsideText;
    if (tail.len < 2) return 1;
    if (std.mem.startsWith(u8, tail, "<!--")) {
        const end = (std.mem.indexOfPos(u8, tail, 4, "-->") orelse return error.InvalidMarkup) + 3;
        return checkMarkup(tail, end);
    }
    const marker = tail[1];
    if (marker == '!' or marker == '?') {
        const end = (std.mem.indexOfScalar(u8, tail, '>') orelse return error.InvalidMarkup) + 1;
        return checkMarkup(tail, end);
    }
    if (marker != '/' and !std.ascii.isAlphabetic(marker)) return 1;

    const end = try tagLength(tail);
    if (std.ascii.isAlphabetic(marker)) {
        const name_end = std.mem.findAnyPos(u8, tail, 1, " \r\n\t\x0c/>") orelse return error.InvalidMarkup;
        const name = tail[1..name_end];
        const raw_tags = [_][]const u8{ "script", "style", "iframe", "title", "textarea", "xmp", "noscript", "noembed", "noframes", "plaintext" };
        for (raw_tags) |raw_tag| {
            if (std.ascii.eqlIgnoreCase(name, raw_tag))
                return checkMarkup(tail, try rawEnd(tail, end, raw_tag));
        }
    }
    return checkMarkup(tail, end);
}

fn checkMarkup(tail: []const u8, end: usize) !usize {
    if (std.mem.indexOf(u8, tail[0..end], "{{") != null) return error.PlaceholderOutsideText;
    return end;
}

const html_space = " \t\r\n\x0c";

fn skipSpace(text: []const u8, start: usize) usize {
    var index = start;
    while (index < text.len and std.mem.indexOfScalar(u8, html_space, text[index]) != null)
        index += 1;
    return index;
}

fn tagLength(tail: []const u8) !usize {
    const name_start: usize = if (tail[1] == '/') 2 else 1;
    var end = std.mem.findAnyPos(u8, tail, name_start, html_space ++ "/>") orelse return error.InvalidMarkup;
    if (end == name_start or std.mem.findAny(u8, tail[name_start..end], "\"'<=") != null)
        return error.InvalidMarkup;

    while (end < tail.len) {
        const start = skipSpace(tail, end);
        if (start == tail.len) break;
        if (tail[start] == '>') return start + 1;
        if (std.mem.startsWith(u8, tail[start..], "/>")) return start + 2;
        if (start == end) break;

        const name_end = std.mem.findAnyPos(u8, tail, start, html_space ++ "=/>") orelse return error.InvalidMarkup;
        if (name_end == start or std.mem.findAny(u8, tail[start..name_end], "\"'<") != null)
            return error.InvalidMarkup;
        end = name_end;
        const equals = skipSpace(tail, end);
        if (equals == tail.len or tail[equals] != '=') continue;

        const value_start = skipSpace(tail, equals + 1);
        if (value_start == tail.len) break;
        const first = tail[value_start];
        if (first == '"' or first == '\'') {
            end = (std.mem.indexOfScalarPos(u8, tail, value_start + 1, first) orelse return error.InvalidMarkup) + 1;
        } else {
            end = std.mem.findAnyPos(u8, tail, value_start, html_space ++ ">") orelse return error.InvalidMarkup;
            if (end == value_start or std.mem.findAny(u8, tail[value_start..end], "\"'<=`") != null)
                return error.InvalidMarkup;
        }
    }
    return error.InvalidMarkup;
}

fn rawEnd(tail: []const u8, start: usize, name: []const u8) !usize {
    if (std.mem.eql(u8, name, "plaintext")) return tail.len;
    var cursor = start;
    while (std.mem.indexOfScalarPos(u8, tail, cursor, '<')) |index| {
        const rest = tail[index..];
        // These constructs can change where the browser recognizes a closing tag.
        if (std.mem.startsWith(u8, rest, "<![CDATA[") or
            (std.mem.eql(u8, name, "script") and std.mem.startsWith(u8, rest, "<!--")))
            return error.InvalidMarkup;
        const name_end = name.len + 2;
        if (rest.len > name_end and rest[1] == '/' and std.ascii.eqlIgnoreCase(rest[2..name_end], name) and
            std.mem.indexOfScalar(u8, " \t\r\n\x0c/>", rest[name_end]) != null)
            return index + try tagLength(rest);
        cursor = index + 1;
    }
    return error.InvalidMarkup;
}
