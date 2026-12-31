const std = @import("std");
const testing = std.testing;

const scanner_h = @import("scanner_optimized.zig");
const TokenType = scanner_h.TokenType;

/// MufiZ Code Formatter
/// Implements formatting logic based on the formal PEG grammar.
pub const Formatter = struct {
    allocator: std.mem.Allocator,

    pub fn init(allocator: std.mem.Allocator) Formatter {
        return .{ .allocator = allocator };
    }

    /// Formats the provided Mufi-Lang source code.
    /// Returns a new allocated string with the formatted code.
    pub fn format(self: *Formatter, source: []const u8) ![]u8 {
        if (std.mem.indexOfScalar(u8, source, 0) != null) return self.allocator.dupe(u8, source);

        var output: std.ArrayList(u8) = .empty;
        defer output.deinit(self.allocator);

        // Initialize scanner
        // The scanner expects a null-terminated string or at least a stable pointer.
        // We'll create a null-terminated copy to be safe.
        const source_z = try self.allocator.dupeSentinel(u8, source, 0);
        defer self.allocator.free(source_z);

        const report_errors = scanner_h.errorManagerInitialized;
        scanner_h.errorManagerInitialized = false;
        defer scanner_h.errorManagerInitialized = report_errors;
        scanner_h.init_scanner(source_z.ptr);

        var previous_end: usize = 0;
        var indent_level: usize = 0;
        var paren_depth: usize = 0;
        var for_header_depth: ?usize = null;
        var last_token_type: ?TokenType = null;
        var at_start_of_line = true;

        while (true) {
            const token = scanner_h.scanToken();
            if (token.type == .TOKEN_ERROR) return self.allocator.dupe(u8, source);
            const start = @intFromPtr(token.start) - @intFromPtr(source_z.ptr);
            const gap = source[previous_end..start];
            // The scanner skips comments. Copy trivia containing a comment
            // verbatim, including comments at the end of the file.
            const comment_gap = std.mem.indexOfScalar(u8, gap, '/') != null;
            if (comment_gap) {
                if (at_start_of_line and output.items.len > 0) _ = output.pop();
                try output.appendSlice(self.allocator, gap);
                at_start_of_line = output.items[output.items.len - 1] == '\n';
            }
            if (token.type == .TOKEN_EOF) break;
            const token_text = token.start[0..@intCast(token.length)];
            previous_end = start + token_text.len;

            if (token.type == .TOKEN_RIGHT_BRACE) {
                if (indent_level > 0) indent_level -= 1;
            }

            if (!comment_gap and last_token_type == .TOKEN_RIGHT_BRACE and token.type == .TOKEN_ELSE) {
                output.items[output.items.len - 1] = ' ';
                at_start_of_line = false;
            }

            if (at_start_of_line) {
                var i: usize = 0;
                while (i < indent_level) : (i += 1) {
                    try output.appendSlice(self.allocator, "    ");
                }
                at_start_of_line = false;
            } else if (!comment_gap and last_token_type != null) {
                const last = last_token_type.?;
                // Add spacing logic
                const is_op = switch (token.type) {
                    .TOKEN_EQUAL, .TOKEN_EQUAL_EQUAL, .TOKEN_PLUS, .TOKEN_MINUS, .TOKEN_STAR, .TOKEN_SLASH, .TOKEN_GREATER, .TOKEN_GREATER_EQUAL, .TOKEN_LESS, .TOKEN_LESS_EQUAL, .TOKEN_BANG_EQUAL, .TOKEN_PERCENT, .TOKEN_ARROW, .TOKEN_AND, .TOKEN_OR, .TOKEN_QUESTION, .TOKEN_COLON => true,
                    else => false,
                };

                const last_was_op = switch (last) {
                    .TOKEN_EQUAL, .TOKEN_EQUAL_EQUAL, .TOKEN_PLUS, .TOKEN_MINUS, .TOKEN_STAR, .TOKEN_SLASH, .TOKEN_GREATER, .TOKEN_GREATER_EQUAL, .TOKEN_LESS, .TOKEN_LESS_EQUAL, .TOKEN_BANG_EQUAL, .TOKEN_PERCENT, .TOKEN_ARROW, .TOKEN_AND, .TOKEN_OR, .TOKEN_QUESTION, .TOKEN_COLON, .TOKEN_COMMA, .TOKEN_SEMICOLON => true,
                    else => false,
                };

                const is_keyword = switch (token.type) {
                    .TOKEN_VAR, .TOKEN_CONST, .TOKEN_FUN, .TOKEN_CLASS, .TOKEN_IF, .TOKEN_WHILE, .TOKEN_FOR, .TOKEN_FOREACH, .TOKEN_RETURN => true,
                    else => false,
                };

                const last_was_keyword = switch (last) {
                    .TOKEN_VAR, .TOKEN_CONST, .TOKEN_FUN, .TOKEN_CLASS, .TOKEN_IF, .TOKEN_WHILE, .TOKEN_FOR, .TOKEN_FOREACH, .TOKEN_RETURN => true,
                    else => false,
                };

                const joins_words = output.items.len != 0 and
                    isWordByte(output.items[output.items.len - 1]) and isWordByte(token_text[0]);
                const needs_space = joins_words or is_op or last_was_op or last_was_keyword or
                    ((is_keyword or token.type == .TOKEN_LEFT_BRACE) and last != .TOKEN_LEFT_PAREN);

                if (needs_space) {
                    if (output.items.len > 0 and output.items[output.items.len - 1] != '\n' and output.items[output.items.len - 1] != ' ') {
                        try output.append(self.allocator, ' ');
                    }
                }
            }

            try output.appendSlice(self.allocator, token_text);

            switch (token.type) {
                .TOKEN_LEFT_BRACE => indent_level += 1,
                .TOKEN_LEFT_PAREN => {
                    paren_depth += 1;
                    if (last_token_type == .TOKEN_FOR) for_header_depth = paren_depth;
                },
                .TOKEN_RIGHT_PAREN => {
                    if (for_header_depth == paren_depth) for_header_depth = null;
                    if (paren_depth > 0) paren_depth -= 1;
                },
                else => {},
            }

            const statement_end = token.type == .TOKEN_SEMICOLON and for_header_depth != paren_depth;
            if (statement_end or token.type == .TOKEN_LEFT_BRACE or token.type == .TOKEN_RIGHT_BRACE) {
                try output.append(self.allocator, '\n');
                at_start_of_line = true;
            }

            last_token_type = token.type;
        }

        // Final newline if missing
        if (output.items.len > 0 and output.items[output.items.len - 1] != '\n') {
            try output.append(self.allocator, '\n');
        }

        const formatted_z = try self.allocator.dupeSentinel(u8, output.items, 0);
        defer self.allocator.free(formatted_z);
        if (!sameTokens(source_z, formatted_z)) return self.allocator.dupe(u8, source);
        return output.toOwnedSlice(self.allocator);
    }
};

fn isWordByte(byte: u8) bool {
    return std.ascii.isAlphanumeric(byte) or byte == '_';
}

// Whitespace is significant to the scanner in forms such as imaginary
// literals. Reject a formatted result if spacing changes any token.
fn sameTokens(original: [:0]u8, formatted: [:0]u8) bool {
    scanner_h.init_scanner(original.ptr);
    var original_scanner = scanner_h.scanner;
    scanner_h.init_scanner(formatted.ptr);
    while (true) {
        const right = scanner_h.scanToken();
        const formatted_scanner = scanner_h.scanner;
        scanner_h.scanner = original_scanner;
        const left = scanner_h.scanToken();
        original_scanner = scanner_h.scanner;
        scanner_h.scanner = formatted_scanner;

        if (left.type != right.type or left.length != right.length) return false;
        if (left.type == .TOKEN_EOF) return true;
        if (left.type == .TOKEN_ERROR) return false;
        const length: usize = @intCast(left.length);
        if (!std.mem.eql(u8, left.start[0..length], right.start[0..length])) return false;
    }
}

test "basic formatting - indentation" {
    var fmt = Formatter.init(testing.allocator);
    const source = "fun main() {\nprint(\"hello\");\n}";
    const expected = "fun main() {\n    print(\"hello\");\n}\n";

    const result = try fmt.format(source);
    defer testing.allocator.free(result);

    try testing.expectEqualStrings(expected, result);
}

test "basic formatting - spacing" {
    var fmt = Formatter.init(testing.allocator);
    const source = "var x=10+20;";
    const expected = "var x = 10 + 20;\n";

    const result = try fmt.format(source);
    defer testing.allocator.free(result);

    try testing.expectEqualStrings(expected, result);
}

test "control flow formatting is idempotent" {
    const source = "for(var i=0;i<2;i=i+1){if(i==0){print(i);}else{print(2);}}";
    const expected =
        \\for (var i = 0; i < 2; i = i + 1) {
        \\    if (i == 0) {
        \\        print(i);
        \\    } else {
        \\        print(2);
        \\    }
        \\}
        \\
    ;
    const formatted = try formatSource(testing.allocator, source);
    defer testing.allocator.free(formatted);
    try testing.expectEqualStrings(expected, formatted);

    const repeated = try formatSource(testing.allocator, formatted);
    defer testing.allocator.free(repeated);
    try testing.expectEqualStrings(formatted, repeated);
}

// ============================================================================
// Public API Functions (for library use)
// ============================================================================

/// Format a MufiZ source string
/// Returns allocated formatted string (caller must free)
pub fn formatSource(allocator: std.mem.Allocator, source: []const u8) ![]const u8 {
    var formatter = Formatter.init(allocator);
    return try formatter.format(source);
}

/// Format a MufiZ file in-place
/// Note: Not implemented in Zig 0.16+ due to API changes
pub fn formatFile(allocator: std.mem.Allocator, filepath: []const u8) !void {
    _ = allocator;
    _ = filepath;
    return error.NotImplementedInZig016;
}
