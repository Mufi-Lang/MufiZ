const std = @import("std");
const mufiz = @import("lib.zig");
const execution = @import("execution.zig");

pub fn run(path: ?[]const u8, fix: bool, json: bool, io: std.Io, allocator: std.mem.Allocator) !u8 {
    var stderr = std.Io.File.stderr().writerStreaming(io, &.{});
    var report = execution.ExecutionContext.init(allocator);
    defer report.deinit();
    const output: Output = .{ .writer = &stderr.interface, .json_report = if (json) &report else null };

    const failed = if (path) |file|
        try checkFile(file, fix, output, io, allocator)
    else
        try checkProject(fix, output, io, allocator);

    if (json) try execution.writeJson(output.writer, &report, report.failure);
    return if (failed) 1 else 0;
}

const Output = struct {
    writer: *std.Io.Writer,
    json_report: ?*execution.ExecutionContext,
};

fn findProjectRoot(io: std.Io, allocator: std.mem.Allocator) !?[]const u8 {
    const cwd = if (@import("builtin").os.tag == .wasi)
        try allocator.dupe(u8, ".")
    else
        try std.process.currentPathAlloc(io, allocator);
    defer allocator.free(cwd);

    var candidate: []const u8 = cwd;
    while (true) {
        const manifest = try std.fs.path.join(allocator, &.{ candidate, "mufi.zon" });
        defer allocator.free(manifest);
        if (std.Io.Dir.cwd().statFile(io, manifest, .{})) |stat| {
            if (stat.kind != .file) return error.ExpectedProjectManifest;
            return try allocator.dupe(u8, candidate);
        } else |err| switch (err) {
            error.FileNotFound => {},
            else => return err,
        }
        candidate = std.fs.path.dirname(candidate) orelse return null;
    }
}

fn checkProject(fix: bool, output: Output, io: std.Io, allocator: std.mem.Allocator) !bool {
    const root = try findProjectRoot(io, allocator) orelse {
        const message = "No mufi.zon found. Run lint from a MufiZ project or pass a .mufi file.";
        if (output.json_report) |report| {
            report.report(error.InvalidSource, .{ .code = "PROJECT_NOT_FOUND", .phase = .compile, .message = message });
        } else {
            try output.writer.print("error: {s}\n", .{message});
        }
        return true;
    };
    defer allocator.free(root);

    var dir = try std.Io.Dir.cwd().openDir(io, root, .{ .iterate = true });
    defer dir.close(io);
    var walker = try dir.walkSelectively(allocator);
    defer walker.deinit();

    var failed = false;
    while (try walker.next(io)) |entry| {
        if (entry.basename[0] == '.') continue;
        if (entry.kind == .directory) {
            try walker.enter(io, entry);
            continue;
        }
        if (entry.kind != .file or !std.mem.endsWith(u8, entry.basename, ".mufi")) continue;
        const file_path = try std.fs.path.join(allocator, &.{ root, entry.path });
        defer allocator.free(file_path);
        if (try checkFile(file_path, fix, output, io, allocator)) failed = true;
    }
    return failed;
}

fn checkFile(path: []const u8, fix: bool, output: Output, io: std.Io, allocator: std.mem.Allocator) !bool {
    const dir = std.Io.Dir.cwd();
    const stat = try dir.statFile(io, path, .{ .follow_symlinks = !fix });
    if (stat.kind != .file) return error.ExpectedRegularFile;
    const bytes = try dir.readFileAlloc(io, path, allocator, .unlimited);
    defer allocator.free(bytes);

    var warnings = execution.ExecutionContext.init(allocator);
    defer warnings.deinit();
    var context = execution.ExecutionContext.init(allocator);
    defer context.deinit();
    context.lint_warnings = &warnings;
    const source: execution.SourceInput = .{ .path = path, .bytes = bytes };
    const failure: ?execution.InterpretError = if (mufiz.checkWithContext(&context, source)) |_| null else |err| err;

    var updated: ?[]const u8 = null;
    defer if (updated) |text| allocator.free(text);
    if (fix) {
        if (failure != null) {
            if (try syntaxFix(allocator, source, &context)) |candidate| {
                if (try acceptCandidate(allocator, path, candidate, &warnings)) updated = candidate;
            }
        }

        if (failure == null or updated != null) {
            while (try lintFixes(allocator, .{ .path = path, .bytes = updated orelse bytes }, &warnings)) |candidate| {
                if (!try acceptCandidate(allocator, path, candidate, &warnings)) break;
                if (updated) |text| allocator.free(text);
                updated = candidate;
            }
        }
    }

    if (updated) |text| {
        try replaceFile(dir, path, bytes, text, stat.permissions, io, allocator);
        if (output.json_report == null) try output.writer.print("Fixed {s}\n", .{path});
        try writeWarnings(output, &warnings, .{ .path = path, .bytes = text }, io);
        return false;
    }

    if (failure) |err| {
        if (output.json_report) |report| {
            for (context.diagnostics()) |diagnostic| report.report(err, diagnostic);
            if (report.failure == null) report.failure = err;
            report.truncated = report.truncated or context.truncated;
        } else {
            try execution.writeText(output.writer, &context, err, source, io);
        }
        return true;
    }
    try writeWarnings(output, &warnings, source, io);
    return false;
}

fn writeWarnings(output: Output, warnings: *const execution.ExecutionContext, source: execution.SourceInput, io: std.Io) !void {
    if (output.json_report) |report| {
        for (warnings.diagnostics()) |warning| report.addDiagnostic(warning);
        report.truncated = report.truncated or warnings.truncated;
    } else {
        try execution.writeText(output.writer, warnings, null, source, io);
    }
}

fn replaceFile(
    dir: std.Io.Dir,
    path: []const u8,
    original: []const u8,
    updated: []const u8,
    permissions: std.Io.File.Permissions,
    io: std.Io,
    allocator: std.mem.Allocator,
) !void {
    var file = try dir.createFileAtomic(io, path, .{ .replace = true, .permissions = permissions });
    defer file.deinit(io);
    var buffer: [4096]u8 = undefined;
    var writer = file.file.writer(io, &buffer);
    try writer.interface.writeAll(updated);
    try writer.flush();

    const stat = try dir.statFile(io, path, .{ .follow_symlinks = false });
    if (stat.kind != .file) return error.FileChangedDuringLint;
    const current = try dir.readFileAlloc(io, path, allocator, .unlimited);
    defer allocator.free(current);
    if (!std.mem.eql(u8, original, current)) return error.FileChangedDuringLint;
    try file.replace(io);
}

// Takes ownership of rejected candidates. A successful check replaces the accumulated warnings.
fn acceptCandidate(
    allocator: std.mem.Allocator,
    path: []const u8,
    candidate: []const u8,
    warnings: *execution.ExecutionContext,
) !bool {
    var accepted = false;
    defer if (!accepted) allocator.free(candidate);
    var next_warnings = execution.ExecutionContext.init(allocator);
    defer next_warnings.deinit();
    var verification = execution.ExecutionContext.init(allocator);
    defer verification.deinit();
    verification.lint_warnings = &next_warnings;
    mufiz.checkWithContext(&verification, .{ .path = path, .bytes = candidate }) catch |err| {
        if (err == error.OutOfMemory) return err;
        return false;
    };
    std.mem.swap(execution.ExecutionContext, warnings, &next_warnings);
    accepted = true;
    return true;
}

const Edit = struct {
    span: execution.ByteSpan,
    replacement: []const u8,

    fn lessThan(_: void, left: Edit, right: Edit) bool {
        if (left.span.start != right.span.start) return left.span.start < right.span.start;
        return left.span.end < right.span.end;
    }
};

fn lintFixes(
    allocator: std.mem.Allocator,
    source: execution.SourceInput,
    warnings: *const execution.ExecutionContext,
) !?[]const u8 {
    var edits: std.ArrayList(Edit) = .empty;
    defer edits.deinit(allocator);
    for (warnings.diagnostics()) |diagnostic| {
        const path = diagnostic.path orelse continue;
        if (!std.mem.eql(u8, path, source.path.?)) continue;
        // These rules only attach edits when their safety checks pass.
        if (!std.mem.eql(u8, diagnostic.code, "UNUSED_VARIABLE") and
            !std.mem.eql(u8, diagnostic.code, "UNUSED_IMPORT") and
            !std.mem.eql(u8, diagnostic.code, "UNUSED_ASSIGNMENT") and
            !std.mem.eql(u8, diagnostic.code, "REDUNDANT_BOOLEAN_COMPARISON")) continue;
        for (diagnostic.suggestions) |suggestion| {
            const span = suggestion.edit orelse continue;
            const replacement = suggestion.fix orelse continue;
            if (span.start >= span.end or span.end > source.bytes.len) continue;
            if (std.mem.eql(u8, source.bytes[span.start..span.end], replacement)) continue;
            try edits.append(allocator, .{ .span = span, .replacement = replacement });
        }
    }
    if (edits.items.len == 0) return null;

    // Overlapping edits can occur in import lists. Leave those for the next check,
    // which will produce new spans and preserve the final member of each list.
    std.mem.sort(Edit, edits.items, {}, Edit.lessThan);
    var result: std.ArrayList(u8) = .empty;
    defer result.deinit(allocator);
    var offset: usize = 0;
    for (edits.items) |edit| {
        if (edit.span.start < offset) continue;
        try result.appendSlice(allocator, source.bytes[offset..edit.span.start]);
        try result.appendSlice(allocator, edit.replacement);
        offset = edit.span.end;
    }
    try result.appendSlice(allocator, source.bytes[offset..]);
    return try result.toOwnedSlice(allocator);
}

fn syntaxFix(
    allocator: std.mem.Allocator,
    source: execution.SourceInput,
    context: *const execution.ExecutionContext,
) !?[]const u8 {
    if (context.truncated) return null;
    // Require one unambiguous, explicitly positioned insertion in this file.
    var edit: ?execution.ByteSpan = null;
    var replacement: []const u8 = "";
    for (context.diagnostics()) |diagnostic| {
        const path = diagnostic.path orelse continue;
        if (!std.mem.eql(u8, path, source.path.?)) continue;
        for (diagnostic.suggestions) |suggestion| {
            const span = suggestion.edit orelse continue;
            const text = suggestion.fix orelse continue;
            if (span.start != span.end or span.end > source.bytes.len or text.len == 0) continue;
            if (edit) |existing| {
                if (existing.start != span.start or !std.mem.eql(u8, replacement, text)) return null;
            }
            edit = span;
            replacement = text;
        }
    }

    const span = edit orelse return null;
    return try std.mem.concat(allocator, u8, &.{ source.bytes[0..span.start], replacement, source.bytes[span.end..] });
}
