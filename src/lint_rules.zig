//! Conservative source-level lints over compiler-delimited statements and expressions.
const std = @import("std");
const execution = @import("execution.zig");
const scanner = @import("scanner_optimized.zig");
const Token = scanner.Token;
const Span = execution.ByteSpan;
const Allocator = std.mem.Allocator;
const none = std.math.maxInt(usize);

pub const ConditionPair = struct { earlier: Span, later: Span };
pub const AssignmentPair = struct { earlier: Span, later: usize };
pub const Comparison = struct { left: Span, operator: Span, right: Span, equal: bool };

const Input = struct {
    conditions: []const ConditionPair,
    comparisons: []const Comparison,
    assignments: []const AssignmentPair,
    loop_assignments: []const Span,
    locals: []const Token,
};

const Range = struct {
    start: usize,
    end: usize,

    fn len(self: Range) usize {
        return self.end - self.start;
    }
};

const Shape = struct {
    dimensions: [16]usize = undefined,
    rank: usize = 0,

    fn add(self: *Shape, dimension: usize) bool {
        if (self.rank == self.dimensions.len) return false;
        self.dimensions[self.rank] = dimension;
        self.rank += 1;
        return true;
    }

    fn slice(self: *const Shape) []const usize {
        return self.dimensions[0..self.rank];
    }
};

pub fn run(a: Allocator, source: []const u8, path: ?[]const u8, warnings: *execution.ExecutionContext, input: Input) !void {
    const previous_scanner = scanner.scanner;
    const reporting_errors = scanner.errorManagerInitialized;
    scanner.errorManagerInitialized = false;
    defer {
        scanner.scanner = previous_scanner;
        scanner.errorManagerInitialized = reporting_errors;
    }
    scanner.init_scanner(@constCast(source.ptr));

    var tokens: std.ArrayList(Token) = .empty;
    while (true) {
        const token = scanner.scanToken();
        if (token.type == .TOKEN_EOF) break;
        if (token.type == .TOKEN_ERROR) return;
        try tokens.append(a, token);
    }

    const matching = try a.alloc(usize, tokens.items.len);
    @memset(matching, none);
    const scopes = try a.alloc(usize, tokens.items.len);
    var openings: std.ArrayList(usize) = .empty;
    var scope: usize = none;
    for (tokens.items, 0..) |token, i| {
        scopes[i] = scope;
        switch (token.type) {
            .TOKEN_LEFT_PAREN, .TOKEN_LEFT_SQPAREN, .TOKEN_LEFT_BRACE => {
                try openings.append(a, i);
                if (token.type == .TOKEN_LEFT_BRACE) scope = i;
            },
            .TOKEN_RIGHT_PAREN, .TOKEN_RIGHT_SQPAREN, .TOKEN_RIGHT_BRACE => {
                const open = openings.pop() orelse return;
                matching[open] = i;
                if (token.type == .TOKEN_RIGHT_BRACE) scope = scopes[open];
            },
            else => {},
        }
    }

    const check: Analysis = .{
        .a = a,
        .source = source,
        .path = path,
        .warnings = warnings,
        .tokens = tokens.items,
        .matching = matching,
        .scopes = scopes,
        .locals = input.locals,
    };
    for (input.conditions) |pair| try check.duplicateCondition(pair);
    for (input.comparisons) |comparison| try check.comparison(comparison);
    for (input.assignments) |pair| check.unusedAssignment(pair);
    for (input.loop_assignments) |span| check.repeatedAllocation(span);
    for (check.tokens, 0..) |token, i| {
        if (token.type == .TOKEN_IDENTIFIER) try check.arrayCall(i);
    }
}

const Analysis = struct {
    a: Allocator,
    source: []const u8,
    path: ?[]const u8,
    warnings: *execution.ExecutionContext,
    tokens: []const Token,
    matching: []const usize,
    scopes: []const usize,
    locals: []const Token,

    fn start(self: Analysis, token: Token) usize {
        return @intFromPtr(token.start) - @intFromPtr(self.source.ptr);
    }

    fn text(token: Token) []const u8 {
        return token.start[0..@intCast(token.length)];
    }

    fn kind(self: Analysis, index: usize) scanner.TokenType {
        return if (index < self.tokens.len) self.tokens[index].type else .TOKEN_EOF;
    }

    fn at(self: Analysis, offset: usize) usize {
        var low: usize = 0;
        var high = self.tokens.len;
        while (low < high) {
            const middle = low + (high - low) / 2;
            if (self.start(self.tokens[middle]) < offset) low = middle + 1 else high = middle;
        }
        return low;
    }

    fn range(self: Analysis, span: Span) Range {
        return .{ .start = self.at(span.start), .end = self.at(span.end) };
    }

    fn warn(self: Analysis, span: Span, code: []const u8, message: []const u8, suggestion: ?execution.Suggestion) void {
        const token = self.tokens[self.at(span.start)];
        const line_start = if (std.mem.lastIndexOfScalar(u8, self.source[0..span.start], '\n')) |newline| newline + 1 else 0;
        self.warnings.addDiagnostic(.{
            .code = code,
            .severity = .warning,
            .phase = .compile,
            .message = message,
            .path = self.path,
            .line = @intCast(token.line),
            .column = @intCast(span.start - line_start + 1),
            .byte_span = span,
            .suggestions = if (suggestion) |fix| &.{fix} else &.{},
        });
    }

    fn tokenSpan(self: Analysis, index: usize) Span {
        const token = self.tokens[index];
        const offset = self.start(token);
        return .{ .start = offset, .end = offset + text(token).len };
    }

    fn duplicateCondition(self: Analysis, pair: ConditionPair) !void {
        const earlier = self.range(pair.earlier);
        const later = self.range(pair.later);
        if (earlier.len() != later.len() or earlier.len() == 0) return;
        for (self.tokens[earlier.start..earlier.end], self.tokens[later.start..later.end]) |left, right| {
            if (!eql(text(left), text(right))) return;
            switch (left.type) {
                .TOKEN_IDENTIFIER, .TOKEN_INT, .TOKEN_DOUBLE, .TOKEN_TRUE, .TOKEN_FALSE, .TOKEN_NIL, .TOKEN_BANG, .TOKEN_EQUAL_EQUAL, .TOKEN_BANG_EQUAL, .TOKEN_LESS, .TOKEN_LESS_EQUAL, .TOKEN_GREATER, .TOKEN_GREATER_EQUAL, .TOKEN_AND, .TOKEN_OR => {},
                else => return,
            }
        }
        const note = try std.fmt.allocPrint(self.a, "The same condition appears on line {d}.", .{self.tokens[earlier.start].line});
        self.warn(pair.later, "DUPLICATE_CONDITION", "this else-if repeats an earlier condition", .{ .message = note });
    }

    fn scalarLiteral(token: Token) bool {
        return switch (token.type) {
            .TOKEN_INT, .TOKEN_DOUBLE, .TOKEN_STRING, .TOKEN_TRUE, .TOKEN_FALSE, .TOKEN_NIL => true,
            else => false,
        };
    }

    fn unusedAssignment(self: Analysis, pair: AssignmentPair) void {
        const earlier = self.range(pair.earlier);
        const declaration = self.kind(earlier.start) == .TOKEN_VAR;
        const lhs = earlier.start + @intFromBool(declaration);
        const later = self.at(pair.later);
        if (earlier.end != lhs + 4 or self.kind(lhs) != .TOKEN_IDENTIFIER or
            self.kind(lhs + 1) != .TOKEN_EQUAL or !scalarLiteral(self.tokens[lhs + 2]) or
            self.kind(lhs + 3) != .TOKEN_SEMICOLON or self.kind(later + 1) != .TOKEN_EQUAL or
            !scalarLiteral(self.tokens[later + 2]) or self.kind(later + 3) != .TOKEN_SEMICOLON or
            !eql(text(self.tokens[lhs]), text(self.tokens[later]))) return;
        const edit: Span = if (declaration)
            .{ .start = self.tokenSpan(lhs).end, .end = self.tokenSpan(lhs + 2).end }
        else
            pair.earlier;
        self.warn(self.tokenSpan(lhs), "UNUSED_ASSIGNMENT", "this value is overwritten before it is read", if (self.cleanTrivia(earlier)) .{ .message = "Remove the overwritten value", .fix = "", .edit = edit } else null);
    }

    fn cleanTrivia(self: Analysis, tokens: Range) bool {
        var i = tokens.start + 1;
        while (i < tokens.end) : (i += 1) {
            const gap = self.source[self.tokenSpan(i - 1).end..self.tokenSpan(i).start];
            if (std.mem.trim(u8, gap, " \t\r\n").len != 0) return false;
        }
        return true;
    }

    fn within(self: Analysis, occurrence: usize, declaration: usize) bool {
        const target = self.scopes[declaration];
        if (target == none) return true;
        var scope = self.scopes[occurrence];
        while (scope != none) : (scope = self.scopes[scope]) {
            if (scope == target) return true;
        }
        return false;
    }

    fn unambiguous(self: Analysis, at_token: usize, name: []const u8) bool {
        for (self.locals) |local| {
            if (local.start != self.tokens[at_token].start and eql(text(local), name)) return false;
        }
        for (self.tokens, 0..) |token, i| {
            if (i != at_token and token.type == .TOKEN_IDENTIFIER and eql(text(token), name) and
                (i == 0 or self.kind(i - 1) != .TOKEN_DOT))
            {
                switch (self.kind(i + 1)) {
                    .TOKEN_EQUAL, .TOKEN_PLUS_EQUAL, .TOKEN_MINUS_EQUAL, .TOKEN_STAR_EQUAL, .TOKEN_SLASH_EQUAL, .TOKEN_PLUS_PLUS, .TOKEN_MINUS_MINUS => return false,
                    else => {},
                }
            }
            if (i + 1 == at_token or self.kind(i + 1) != .TOKEN_IDENTIFIER) continue;
            if (token.type == .TOKEN_IMPORT and i > 0 and
                (self.kind(i - 1) == .TOKEN_IDENTIFIER or self.kind(i - 1) == .TOKEN_STRING))
            {
                var member = i + 1;
                while (self.kind(member) == .TOKEN_IDENTIFIER) : (member += 2) {
                    if (eql(text(self.tokens[member]), name)) return false;
                    if (self.kind(member + 1) != .TOKEN_COMMA) break;
                }
            }
            switch (token.type) {
                .TOKEN_VAR, .TOKEN_CONST, .TOKEN_FUN, .TOKEN_CLASS, .TOKEN_SYM, .TOKEN_AS => {
                    if (eql(text(self.tokens[i + 1]), name)) return false;
                },
                else => {},
            }
        }
        return true;
    }

    fn initializer(self: Analysis, reference: usize, allow_local_var: bool) ?Range {
        const name = text(self.tokens[reference]);
        var i = reference;
        while (i > 1) {
            i -= 1;
            const immutable = self.kind(i - 1) == .TOKEN_CONST;
            const local_var = allow_local_var and self.kind(i - 1) == .TOKEN_VAR and self.scopes[i] != none;
            if (!(immutable or local_var) or self.kind(i) != .TOKEN_IDENTIFIER or
                self.kind(i + 1) != .TOKEN_EQUAL or !eql(text(self.tokens[i]), name) or
                !self.within(reference, i) or !self.unambiguous(i, name)) continue;
            var end = i + 2;
            while (end < reference and self.kind(end) != .TOKEN_SEMICOLON) end = self.skip(end);
            if (self.kind(end) == .TOKEN_SEMICOLON) return .{ .start = i + 2, .end = end };
        }
        return null;
    }

    fn stripParens(self: Analysis, input: Range) Range {
        var operand = input;
        while (operand.len() >= 2 and self.kind(operand.start) == .TOKEN_LEFT_PAREN and
            self.matching[operand.start] == operand.end - 1)
        {
            operand.start += 1;
            operand.end -= 1;
        }
        return operand;
    }

    fn isBoolean(self: Analysis, input: Range) bool {
        const operand = self.stripParens(input);
        if (operand.len() != 1) return false;
        const value = if (self.kind(operand.start) == .TOKEN_IDENTIFIER)
            self.initializer(operand.start, false) orelse return false
        else
            operand;
        return value.len() == 1 and (self.kind(value.start) == .TOKEN_TRUE or self.kind(value.start) == .TOKEN_FALSE);
    }

    fn floatingArithmetic(self: Analysis, input: Range) bool {
        var operand = self.stripParens(input);
        if (operand.len() == 1 and self.kind(operand.start) == .TOKEN_IDENTIFIER)
            operand = self.initializer(operand.start, false) orelse return false;
        var has_float = false;
        var has_arithmetic = false;
        var previous: scanner.TokenType = .TOKEN_EOF;
        for (self.tokens[operand.start..operand.end]) |token| {
            switch (token.type) {
                .TOKEN_DOUBLE => has_float = true,
                .TOKEN_PLUS, .TOKEN_MINUS, .TOKEN_STAR, .TOKEN_SLASH, .TOKEN_HAT => {
                    if (previous == .TOKEN_INT or previous == .TOKEN_DOUBLE or previous == .TOKEN_RIGHT_PAREN)
                        has_arithmetic = true;
                },
                .TOKEN_INT, .TOKEN_LEFT_PAREN, .TOKEN_RIGHT_PAREN => {},
                else => return false,
            }
            previous = token.type;
        }
        return has_float and has_arithmetic;
    }

    fn comparison(self: Analysis, comparison_data: Comparison) !void {
        const left = self.range(comparison_data.left);
        const right = self.range(comparison_data.right);
        const left_literal = left.len() == 1 and (self.kind(left.start) == .TOKEN_TRUE or self.kind(left.start) == .TOKEN_FALSE);
        const right_literal = right.len() == 1 and (self.kind(right.start) == .TOKEN_TRUE or self.kind(right.start) == .TOKEN_FALSE);
        if (left_literal != right_literal) {
            const operand = if (left_literal) right else left;
            const literal = if (left_literal) left else right;
            if (self.isBoolean(operand)) {
                const span: Span = .{ .start = comparison_data.left.start, .end = comparison_data.right.end };
                const keep = self.source[self.tokenSpan(operand.start).start..self.tokenSpan(operand.end - 1).end];
                const negate = comparison_data.equal != (self.kind(literal.start) == .TOKEN_TRUE);
                const replacement = if (negate) try std.fmt.allocPrint(self.a, "!({s})", .{keep}) else keep;
                self.warn(comparison_data.operator, "REDUNDANT_BOOLEAN_COMPARISON", "comparison to a Boolean literal is redundant", if (self.cleanTrivia(self.range(span))) .{ .message = "Use the Boolean value directly", .fix = replacement, .edit = span } else null);
                return;
            }
        }
        if (self.floatingArithmetic(left) or self.floatingArithmetic(right)) {
            self.warn(comparison_data.operator, "FLOAT_EQUALITY", "exact comparison of a floating-point calculation can be sensitive to rounding", .{ .message = "Consider a tolerance appropriate to the scale of the values." });
        }
    }

    fn skip(self: Analysis, index: usize) usize {
        const close = self.matching[index];
        return if (close == none) index + 1 else close + 1;
    }

    fn arguments(self: Analysis, open: usize, output: []Range) ?[]Range {
        const close = self.matching[open];
        if (close == none) return null;
        var count: usize = 0;
        var index = open + 1;
        while (index < close) {
            if (count == output.len) return null;
            const first = index;
            while (index < close and self.kind(index) != .TOKEN_COMMA) index = self.skip(index);
            if (index == first or index > close) return null;
            output[count] = .{ .start = first, .end = index };
            count += 1;
            index += 1;
        }
        return output[0..count];
    }

    fn arrayNamespace(self: Analysis, index: usize) bool {
        if (self.kind(index) != .TOKEN_IDENTIFIER or (index > 0 and self.kind(index - 1) == .TOKEN_DOT)) return false;
        const name = text(self.tokens[index]);
        for (self.tokens[0..index], 0..) |token, i| {
            if (token.type != .TOKEN_IMPORT) continue;
            if (i > 0 and (self.kind(i - 1) == .TOKEN_IDENTIFIER or self.kind(i - 1) == .TOKEN_STRING)) continue;
            if (self.kind(i + 1) != .TOKEN_IDENTIFIER or !eql(text(self.tokens[i + 1]), "array")) continue;
            const binding = if (self.kind(i + 2) == .TOKEN_AS) i + 3 else i + 1;
            if (binding < index and eql(text(self.tokens[binding]), name) and self.within(index, binding) and
                self.unambiguous(binding, name)) return true;
        }
        return false;
    }

    fn parseInteger(self: Analysis, part: Range) ?i64 {
        const negative = part.len() == 2 and self.kind(part.start) == .TOKEN_MINUS;
        if (part.len() != 1 + @as(usize, @intFromBool(negative)) or self.kind(part.end - 1) != .TOKEN_INT) return null;
        const value = std.fmt.parseInt(i64, text(self.tokens[part.end - 1]), 10) catch return null;
        return if (negative) -value else value;
    }

    fn dimensions(self: Analysis, expression: Range) ?Shape {
        if (expression.len() < 2 or self.kind(expression.start) != .TOKEN_LEFT_BRACE or
            self.matching[expression.start] != expression.end - 1) return null;
        var parts: [16]Range = undefined;
        const values = self.arguments(expression.start, &parts) orelse return null;
        if (values.len == 0) return null;
        var result: Shape = .{};
        for (values) |part| {
            const value = self.parseInteger(part) orelse return null;
            if (value < 0 or value > std.math.maxInt(i32) or !result.add(@intCast(value))) return null;
        }
        return result;
    }

    fn shape(self: Analysis, input: Range, depth: usize) ?Shape {
        if (depth == 0) return null;
        const value = self.stripParens(input);
        if (value.len() == 1 and self.kind(value.start) == .TOKEN_IDENTIFIER) {
            const init = self.stripParens(self.initializer(value.start, true) orelse return null);
            // Rank-one literals can grow through aliases even when the binding itself is const.
            if (self.kind(init.start) == .TOKEN_LEFT_SQPAREN and self.kind(init.start + 1) != .TOKEN_LEFT_SQPAREN)
                return null;
            return self.shape(init, depth - 1);
        }
        if (value.len() >= 2 and self.kind(value.start) == .TOKEN_LEFT_SQPAREN and
            self.matching[value.start] == value.end - 1)
        {
            var rows: usize = 0;
            var columns: ?usize = null;
            const matrix = self.kind(value.start + 1) == .TOKEN_LEFT_SQPAREN;
            var item = value.start + 1;
            while (item < value.end - 1) {
                const next = self.skip(item);
                if (matrix) {
                    if (self.kind(item) != .TOKEN_LEFT_SQPAREN) return null;
                    const row = self.shape(.{ .start = item, .end = next }, depth - 1) orelse return null;
                    if (row.rank != 1 or (columns != null and columns.? != row.dimensions[0])) return null;
                    columns = row.dimensions[0];
                } else {
                    // Vector element expressions may contain nested calls with commas.
                    var end = item;
                    while (end < value.end - 1 and self.kind(end) != .TOKEN_COMMA) end = self.skip(end);
                    item = end + 1;
                    rows += 1;
                    continue;
                }
                rows += 1;
                item = next + 1;
            }
            var result: Shape = .{};
            _ = result.add(rows);
            if (columns) |width| _ = result.add(width);
            return result;
        }
        if (value.len() < 5 or self.kind(value.start + 1) != .TOKEN_DOT or
            self.kind(value.start + 2) != .TOKEN_IDENTIFIER or self.kind(value.start + 3) != .TOKEN_LEFT_PAREN or
            self.matching[value.start + 3] != value.end - 1 or !self.arrayNamespace(value.start)) return null;
        const member = text(self.tokens[value.start + 2]);
        var parts: [3]Range = undefined;
        const args = self.arguments(value.start + 3, &parts) orelse return null;
        if (args.len >= 1 and oneOf(member, &.{ "zeros", "ones", "full" })) return self.dimensions(args[0]);
        if (args.len == 2 and eql(member, "reshape")) return self.dimensions(args[1]);
        return null;
    }

    fn shapeWarning(self: Analysis, operation: usize, detail: []const u8, left: []const usize, right: []const usize) !void {
        const message = try std.fmt.allocPrint(self.a, "{s}: left shape {any}, right shape {any}", .{ detail, left, right });
        self.warn(self.tokenSpan(operation), "ARRAY_SHAPE_MISMATCH", message, null);
    }

    fn axisWarning(self: Analysis, axis: Range, rank: usize) !void {
        const index = self.parseInteger(axis) orelse return;
        const length: i64 = @intCast(rank);
        if (index >= -length and index < length) return;
        const message = try std.fmt.allocPrint(self.a, "axis {d} is out of bounds for rank {d}; valid axes are {d} through {d}", .{ index, rank, -length, length - 1 });
        self.warn(.{ .start = self.tokenSpan(axis.start).start, .end = self.tokenSpan(axis.end - 1).end }, "AXIS_OUT_OF_BOUNDS", message, null);
    }

    fn arrayCall(self: Analysis, namespace: usize) !void {
        const member = namespace + 2;
        const open = namespace + 3;
        if (self.kind(namespace + 1) != .TOKEN_DOT or self.kind(member) != .TOKEN_IDENTIFIER or
            self.kind(open) != .TOKEN_LEFT_PAREN) return;
        const name = text(self.tokens[member]);
        const matmul = eql(name, "matmul");
        const broadcast = oneOf(name, &.{ "add", "subtract", "multiply", "divide", "minimum", "maximum", "broadcast_to" });
        const axes = oneOf(name, &.{ "sum", "prod", "mean", "min", "max", "variance", "stddev", "flip", "transpose", "slice", "concatenate" });
        if (!(matmul or broadcast or axes) or !self.arrayNamespace(namespace)) return;

        var parts: [4]Range = undefined;
        const args = self.arguments(open, &parts) orelse return;
        if (args.len < 2) return;
        const left = self.shape(args[0], 8) orelse return;
        if (matmul or broadcast) {
            const to = eql(name, "broadcast_to");
            const right = if (to)
                self.dimensions(args[1]) orelse return
            else
                self.shape(args[1], 8) orelse return;
            if (matmul and left.dimensions[left.rank - 1] != right.dimensions[right.rank -| 2]) {
                try self.shapeWarning(member, "matrix multiplication inner dimensions do not match", left.slice(), right.slice());
                return;
            }
            const left_batch = left.slice()[0..left.rank -| if (matmul) @as(usize, 2) else 0];
            const right_batch = right.slice()[0..right.rank -| if (matmul) @as(usize, 2) else 0];
            const compatible = if (to)
                canBroadcastTo(left_batch, right_batch)
            else
                canBroadcast(left_batch, right_batch);
            if (!compatible) try self.shapeWarning(member, "array dimensions cannot be broadcast together", left.slice(), right.slice());
        } else if (eql(name, "transpose")) {
            const order = args[1];
            if (order.len() < 2 or self.kind(order.start) != .TOKEN_LEFT_BRACE or
                self.matching[order.start] != order.end - 1) return;
            var entries: [16]Range = undefined;
            for (self.arguments(order.start, &entries) orelse return) |axis| try self.axisWarning(axis, left.rank);
        } else if (eql(name, "concatenate")) {
            if (args.len == 3) try self.axisWarning(args[2], left.rank);
        } else {
            try self.axisWarning(args[1], left.rank);
        }
    }

    fn repeatedAllocation(self: Analysis, statement: Span) void {
        const tokens = self.range(statement);
        const lhs = tokens.start;
        const namespace = lhs + 2;
        const open = lhs + 5;
        if (tokens.len() < 9 or self.kind(lhs + 1) != .TOKEN_EQUAL or
            self.kind(namespace + 1) != .TOKEN_DOT or self.kind(namespace + 2) != .TOKEN_IDENTIFIER or
            !eql(text(self.tokens[namespace + 2]), "concatenate") or self.kind(open) != .TOKEN_LEFT_PAREN or
            self.matching[open] != tokens.end - 2 or !self.arrayNamespace(namespace)) return;
        var parts: [3]Range = undefined;
        const args = self.arguments(open, &parts) orelse return;
        if (args.len < 2) return;
        const name = text(self.tokens[lhs]);
        for (args[0..2]) |arg| {
            if (arg.len() != 1 or self.kind(arg.start) != .TOKEN_IDENTIFIER or !eql(text(self.tokens[arg.start]), name)) continue;
            self.warn(self.tokenSpan(namespace + 2), "REPEATED_ARRAY_ALLOCATION", "concatenating into the same array in a loop repeatedly copies its contents", .{ .message = "Consider preallocating an array or collecting chunks and concatenating once." });
            return;
        }
    }
};

fn eql(a: []const u8, b: []const u8) bool {
    return std.mem.eql(u8, a, b);
}

fn oneOf(name: []const u8, choices: []const []const u8) bool {
    for (choices) |choice| {
        if (eql(name, choice)) return true;
    }
    return false;
}

fn canBroadcast(left: []const usize, right: []const usize) bool {
    for (0..@min(left.len, right.len)) |i| {
        const a = left[left.len - 1 - i];
        const b = right[right.len - 1 - i];
        if (a != b and a != 1 and b != 1) return false;
    }
    return true;
}

fn canBroadcastTo(left: []const usize, right: []const usize) bool {
    if (left.len > right.len) return false;
    for (0..left.len) |i| {
        const a = left[left.len - 1 - i];
        if (a != 1 and a != right[right.len - 1 - i]) return false;
    }
    return true;
}
