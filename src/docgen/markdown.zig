const std = @import("std");

const Buffer = struct {
    allocator: std.mem.Allocator,
    bytes: std.ArrayList(u8) = .empty,

    fn add(self: *Buffer, value: []const u8) !void {
        try self.bytes.appendSlice(self.allocator, value);
    }

    fn escape(self: *Buffer, value: []const u8) !void {
        for (value) |byte| switch (byte) {
            '&' => try self.add("&amp;"),
            '<' => try self.add("&lt;"),
            '>' => try self.add("&gt;"),
            '"' => try self.add("&quot;"),
            '\'' => try self.add("&#39;"),
            else => try self.bytes.append(self.allocator, byte),
        };
    }
};

fn safeLink(url: []const u8) bool {
    if (url.len == 0 or std.mem.indexOfAny(u8, url, " \t\r\n\\") != null) return false;
    if (std.mem.startsWith(u8, url, "//")) return false;
    const colon = std.mem.indexOfScalar(u8, url, ':') orelse return true;
    const scheme = url[0..colon];
    return std.ascii.eqlIgnoreCase(scheme, "https") or
        std.ascii.eqlIgnoreCase(scheme, "http") or
        std.ascii.eqlIgnoreCase(scheme, "mailto");
}

fn inlineText(out: *Buffer, text: []const u8, depth: u8) error{OutOfMemory}!void {
    if (depth == 12) return out.escape(text);
    var cursor: usize = 0;
    while (cursor < text.len) {
        const rest = text[cursor..];
        if (rest[0] == '\\' and rest.len > 1 and std.ascii.isPunctuation(rest[1])) {
            try out.escape(rest[1..2]);
            cursor += 2;
            continue;
        }
        if (rest[0] == '[') {
            if (std.mem.indexOf(u8, rest, "](")) |label_end| {
                const url_start = label_end + 2;
                if (std.mem.indexOfScalarPos(u8, rest, url_start, ')')) |end| {
                    const url = rest[url_start..end];
                    if (safeLink(url)) {
                        try out.add("<a href=\"");
                        try out.escape(url);
                        try out.add("\">");
                        try inlineText(out, rest[1..label_end], depth + 1);
                        try out.add("</a>");
                        cursor += end + 1;
                        continue;
                    }
                }
            }
        }
        const marker: []const u8 = if (std.mem.startsWith(u8, rest, "**") or std.mem.startsWith(u8, rest, "__"))
            rest[0..2]
        else if (rest[0] == '`' or rest[0] == '*' or rest[0] == '_')
            rest[0..1]
        else
            "";
        if (marker.len != 0 and !(rest[0] == '_' and cursor != 0 and std.ascii.isAlphanumeric(text[cursor - 1]))) {
            if (std.mem.indexOfPos(u8, rest, marker.len, marker)) |end| {
                const body = rest[marker.len..end];
                if (body.len != 0 and (rest[0] == '`' or (!std.ascii.isWhitespace(body[0]) and !std.ascii.isWhitespace(body[body.len - 1])))) {
                    if (rest[0] == '`') {
                        try out.add("<code>");
                        try out.escape(body);
                        try out.add("</code>");
                    } else {
                        try out.add(if (marker.len == 2) "<strong>" else "<em>");
                        try inlineText(out, body, depth + 1);
                        try out.add(if (marker.len == 2) "</strong>" else "</em>");
                    }
                    cursor += end + marker.len;
                    continue;
                }
            }
        }
        try out.escape(rest[0..1]);
        cursor += 1;
    }
}

pub fn renderInline(allocator: std.mem.Allocator, source: []const u8) ![]u8 {
    var out: Buffer = .{ .allocator = allocator };
    errdefer out.bytes.deinit(allocator);
    try inlineText(&out, source, 0);
    return out.bytes.toOwnedSlice(allocator);
}

const Block = enum {
    none,
    paragraph,
    unordered,
    ordered,
    quote,

    fn close(self: Block, out: *Buffer) !void {
        try out.add(switch (self) {
            .none => "",
            .paragraph => "</p>\n",
            .unordered => "</ul>\n",
            .ordered => "</ol>\n",
            .quote => "</p></blockquote>\n",
        });
    }
};

const Fence = struct {
    marker: u8,
    width: usize,

    fn read(line: []const u8) ?Fence {
        if (line.len < 3 or (line[0] != '`' and line[0] != '~')) return null;
        var width: usize = 0;
        while (width < line.len and line[width] == line[0]) : (width += 1) {}
        if (width < 3) return null;
        return .{ .marker = line[0], .width = width };
    }
};

fn listItem(line: []const u8) ?struct { block: Block, text: []const u8 } {
    if (line.len >= 2 and (line[0] == '-' or line[0] == '*' or line[0] == '+') and line[1] == ' ')
        return .{ .block = .unordered, .text = line[2..] };
    var digits: usize = 0;
    while (digits < line.len and std.ascii.isDigit(line[digits])) : (digits += 1) {}
    if (digits != 0 and std.mem.startsWith(u8, line[digits..], ". "))
        return .{ .block = .ordered, .text = line[digits + 2 ..] };
    return null;
}

pub fn render(allocator: std.mem.Allocator, source: []const u8) ![]u8 {
    var out: Buffer = .{ .allocator = allocator };
    errdefer out.bytes.deinit(allocator);
    var lines = std.mem.splitScalar(u8, source, '\n');
    var block: Block = .none;
    var fence: ?Fence = null;
    while (lines.next()) |raw| {
        const line = std.mem.trim(u8, raw, " \t\r");
        if (fence) |open| {
            if (Fence.read(line)) |end| {
                if (end.marker == open.marker and end.width >= open.width and end.width == line.len) {
                    try out.add("</code></pre>\n");
                    fence = null;
                    continue;
                }
            }
            try out.escape(std.mem.trimEnd(u8, raw, "\r"));
            try out.add("\n");
            continue;
        }
        if (Fence.read(line)) |start| {
            try block.close(&out);
            block = .none;
            fence = start;
            const info = std.mem.trim(u8, line[start.width..], " \t");
            const language = info[0 .. std.mem.indexOfAny(u8, info, " \t,") orelse info.len];
            try out.add("<pre><code");
            if (language.len != 0) {
                try out.add(" class=\"language-");
                try out.escape(language);
                try out.add("\"");
            }
            try out.add(">");
            continue;
        }
        if (line.len == 0) {
            try block.close(&out);
            block = .none;
            continue;
        }
        var hashes: usize = 0;
        while (hashes < line.len and line[hashes] == '#') : (hashes += 1) {}
        if (hashes > 0 and hashes <= 6 and hashes < line.len and line[hashes] == ' ') {
            try block.close(&out);
            block = .none;
            // Reserve h1 and h2 for the page and its API sections.
            const level = [_]u8{@as(u8, @intCast(@min(hashes + 2, 6))) + '0'};
            try out.add("<h");
            try out.add(&level);
            try out.add(">");
            try inlineText(&out, std.mem.trimStart(u8, line[hashes + 1 ..], " "), 0);
            try out.add("</h");
            try out.add(&level);
            try out.add(">\n");
            continue;
        }
        if (listItem(line)) |item| {
            if (block != item.block) {
                try block.close(&out);
                try out.add(if (item.block == .ordered) "<ol>\n" else "<ul>\n");
                block = item.block;
            }
            try out.add("<li>");
            try inlineText(&out, item.text, 0);
            try out.add("</li>\n");
            continue;
        }
        const next: Block = if (line[0] == '>') .quote else .paragraph;
        if (block != next) {
            try block.close(&out);
            try out.add(if (next == .quote) "<blockquote><p>" else "<p>");
            block = next;
        } else {
            try out.add("\n");
        }
        try inlineText(&out, if (next == .quote) std.mem.trimStart(u8, line[1..], " ") else line, 0);
    }
    try block.close(&out);
    if (fence != null) try out.add("</code></pre>\n");
    return out.bytes.toOwnedSlice(allocator);
}

test "renders documentation blocks and escapes HTML and unsafe links" {
    const allocator = std.testing.allocator;
    const html = try render(allocator,
        \\Summary with **bold**, *emphasis*, and `x < y`.
        \\
        \\# Examples
        \\
        \\- [Guide](guide.html#example)
        \\- [Unsafe](javascript:alert)
        \\
        \\```mufi
        \\    print("<tag>");
        \\```
        \\
        \\> A note
        \\
        \\<script>evil</script>
    );
    defer allocator.free(html);
    const expected = [_][]const u8{
        "<strong>bold</strong>",
        "<em>emphasis</em>",
        "<code>x &lt; y</code>",
        "<h3>Examples</h3>",
        "<a href=\"guide.html#example\">Guide</a>",
        "[Unsafe](javascript:alert)",
        "<pre><code class=\"language-mufi\">    print(&quot;&lt;tag&gt;&quot;);",
        "<blockquote><p>A note</p></blockquote>",
        "&lt;script&gt;evil&lt;/script&gt;",
    };
    for (expected) |fragment| try std.testing.expect(std.mem.indexOf(u8, html, fragment) != null);
    try std.testing.expect(std.mem.indexOf(u8, html, "href=\"javascript:") == null);
}
