const std = @import("std");

pub const max_size = 8 * 1024 * 1024;
pub const Asset = struct {
    content_type: []const u8,
    body: []const u8,
};

/// Decode exactly one path component before passing it to a directory handle.
fn safeComponent(raw: []const u8, buffer: []u8) ![]const u8 {
    var source: usize = 0;
    var end: usize = 0;
    while (source < raw.len) : (end += 1) {
        const byte = byte: {
            const first = raw[source];
            source += 1;
            if (first != '%') break :byte first;
            if (raw.len - source < 2) return error.InvalidStaticPath;
            const high = std.fmt.charToDigit(raw[source], 16) catch return error.InvalidStaticPath;
            const low = std.fmt.charToDigit(raw[source + 1], 16) catch return error.InvalidStaticPath;
            source += 2;
            break :byte high << 4 | low;
        };
        if (byte < ' ' or byte == 127 or byte == '/' or byte == '\\' or byte == ':')
            return error.InvalidStaticPath;
        buffer[end] = byte;
    }
    const part = buffer[0..end];
    if (part.len == 0 or part[0] == '.' or part[part.len - 1] == '.' or part[part.len - 1] == ' ')
        return error.InvalidStaticPath;
    return part;
}

pub fn read(allocator: std.mem.Allocator, io: std.Io, root: []const u8, path: []const u8) !Asset {
    if (path.len == 0 or path[0] != '/') return error.InvalidStaticPath;
    const scratch = try allocator.alloc(u8, path.len);
    defer allocator.free(scratch);
    var dir = try std.Io.Dir.cwd().openDir(io, root, .{ .follow_symlinks = false });
    defer dir.close(io);
    if ((try dir.stat(io)).kind != .directory) return error.InvalidStaticPath;

    var parts = std.mem.splitScalar(u8, path[1..], '/');
    var raw = parts.next().?;
    while (parts.next()) |next| {
        const name = try safeComponent(raw, scratch);
        if ((try dir.statFile(io, name, .{ .follow_symlinks = false })).kind != .directory)
            return error.InvalidStaticPath;
        const child = try dir.openDir(io, name, .{ .follow_symlinks = false });
        dir.close(io);
        dir = child;
        if ((try dir.stat(io)).kind != .directory) return error.InvalidStaticPath;
        raw = next;
    }

    const filename = if (raw.len == 0) "index.html" else try safeComponent(raw, scratch);
    if ((try dir.statFile(io, filename, .{ .follow_symlinks = false })).kind != .file)
        return error.InvalidStaticPath;
    const file = try dir.openFile(io, filename, .{ .follow_symlinks = false, .allow_directory = false, .resolve_beneath = true });
    defer file.close(io);
    const stat = try file.stat(io);
    if (stat.kind != .file) return error.InvalidStaticPath;
    if (stat.size > max_size) return error.StaticFileTooLarge;

    var read_buffer: [4096]u8 = undefined;
    var reader = file.readerStreaming(io, &read_buffer);
    const body = reader.interface.allocRemaining(allocator, .limited(max_size)) catch |err| return switch (err) {
        error.StreamTooLong => error.StaticFileTooLarge,
        else => err,
    };
    return .{ .body = body, .content_type = mimeType(filename) };
}

fn mimeType(filename: []const u8) []const u8 {
    const extension = std.fs.path.extension(filename);
    const types = .{
        .{ ".html", "text/html; charset=utf-8" },
        .{ ".htm", "text/html; charset=utf-8" },
        .{ ".css", "text/css; charset=utf-8" },
        .{ ".js", "text/javascript; charset=utf-8" },
        .{ ".mjs", "text/javascript; charset=utf-8" },
        .{ ".txt", "text/plain; charset=utf-8" },
        .{ ".json", "application/json" },
        .{ ".svg", "image/svg+xml" },
        .{ ".png", "image/png" },
        .{ ".jpg", "image/jpeg" },
        .{ ".jpeg", "image/jpeg" },
        .{ ".gif", "image/gif" },
        .{ ".webp", "image/webp" },
        .{ ".ico", "image/x-icon" },
        .{ ".wasm", "application/wasm" },
        .{ ".woff2", "font/woff2" },
    };
    inline for (types) |entry| {
        if (std.ascii.eqlIgnoreCase(extension, entry[0])) return entry[1];
    }
    return "application/octet-stream";
}
