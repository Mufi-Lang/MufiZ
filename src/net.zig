const std = @import("std");

pub const response_limit = 1024 * 1024;

pub const Options = struct {
    body: ?[]const u8 = null,
    content_type: ?[]const u8 = null,
    authorization: ?[]const u8 = null,
    headers: []const std.http.Header = &.{},
    timeout_ms: i32 = 30_000,
};

pub const Response = struct {
    status: u16,
    body: []const u8,
    headers: []const std.http.Header,
};

/// Allocate response headers in the request arena. The response body borrows buffer.
pub fn request(
    allocator: std.mem.Allocator,
    io: std.Io,
    method: std.http.Method,
    url: []const u8,
    options: Options,
    buffer: []u8,
) !Response {
    if (options.timeout_ms <= 0) return error.InvalidHttpTimeout;
    return withDeadline(Response, io, options.timeout_ms, performRequest, .{ allocator, io, method, url, options, buffer });
}

pub fn withDeadline(comptime T: type, io: std.Io, timeout_ms: i32, comptime operation: anytype, args: std.meta.ArgsTuple(@TypeOf(operation))) !T {
    const Result = union(enum) { response: anyerror!T, timer: std.Io.Cancelable!void };
    var pending: [2]Result = undefined;
    var tasks: std.Io.Select(Result) = .init(io, &pending);
    defer tasks.cancelDiscard();
    try tasks.concurrent(.timer, std.Io.sleep, .{ io, .fromMilliseconds(timeout_ms), .awake });
    try tasks.concurrent(.response, operation, args);
    switch (try tasks.await()) {
        .response => |response| return response,
        .timer => |timer| {
            try timer;
            return error.HttpTimeout;
        },
    }
}

fn validateHeaderValue(value: []const u8) !void {
    for (value) |byte| {
        if ((byte < ' ' and byte != '\t') or byte == 127) return error.InvalidHttpHeader;
    }
}

pub fn validateHeaders(options: Options) !void {
    if (options.content_type) |value| try validateHeaderValue(value);
    if (options.authorization) |value| try validateHeaderValue(value);
    for (options.headers, 0..) |header, index| {
        if (header.name.len == 0) return error.InvalidHttpHeader;
        for (header.name) |byte| {
            if (!std.ascii.isAlphanumeric(byte) and std.mem.indexOfScalar(u8, "!#$%&'*+-.^`_|~", byte) == null)
                return error.InvalidHttpHeader;
        }
        try validateHeaderValue(header.value);
        for ([_][]const u8{ "host", "accept-encoding", "content-length", "transfer-encoding", "connection", "upgrade", "expect", "trailer", "te", "proxy-authorization", "proxy-connection" }) |reserved| {
            if (std.ascii.eqlIgnoreCase(header.name, reserved)) return error.ManagedHttpHeader;
        }
        if ((options.content_type != null and std.ascii.eqlIgnoreCase(header.name, "content-type")) or
            (options.authorization != null and std.ascii.eqlIgnoreCase(header.name, "authorization")))
            return error.DuplicateHttpHeader;
        for (options.headers[0..index]) |previous| {
            if (std.ascii.eqlIgnoreCase(header.name, previous.name)) return error.DuplicateHttpHeader;
        }
    }
}

fn performRequest(
    arena: std.mem.Allocator,
    io: std.Io,
    method: std.http.Method,
    url: []const u8,
    options: Options,
    buffer: []u8,
) !Response {
    for (url) |byte| {
        if (byte <= ' ' or byte == 127) return error.InvalidHttpUrl;
    }
    var uri = std.Uri.parse(url) catch return error.InvalidHttpUrl;
    if (uri.host == null or uri.user != null or uri.password != null) return error.InvalidHttpUrl;
    if (std.ascii.eqlIgnoreCase(uri.scheme, "http")) {
        uri.scheme = "http";
    } else if (std.ascii.eqlIgnoreCase(uri.scheme, "https")) {
        uri.scheme = "https";
    } else return error.InvalidHttpUrl;

    if (options.body != null and !method.requestHasBody()) return error.InvalidHttpBody;
    try validateHeaders(options);

    const allocator = std.heap.page_allocator;
    var client = std.http.Client{ .allocator = allocator, .io = io };
    defer client.deinit();

    var req = try client.request(method, uri, .{
        .redirect_behavior = .unhandled,
        .keep_alive = false,
        .extra_headers = options.headers,
        .headers = .{
            .content_type = if (options.content_type) |value| .{ .override = value } else .omit,
            .authorization = if (options.authorization) |value| .{ .override = value } else .omit,
        },
    });
    defer req.deinit();
    if (options.body) |payload| {
        req.transfer_encoding = .{ .content_length = payload.len };
        var body = try req.sendBodyUnflushed(&.{});
        try body.writer.writeAll(payload);
        try body.end();
        try req.connection.?.flush();
    } else {
        try req.sendBodiless();
    }

    var response = try req.receiveHead(&.{});
    var headers: std.ArrayList(std.http.Header) = .empty;
    var iterator = response.head.iterateHeaders();
    while (iterator.next()) |header| {
        try headers.append(arena, .{
            .name = try std.ascii.allocLowerString(arena, header.name),
            .value = try arena.dupe(u8, header.value),
        });
    }
    const status = @backingInt(response.head.status);
    var writer: std.Io.Writer = .fixed(buffer);
    if (method != .HEAD and status >= 200 and status != 204 and status != 304)
        try readBody(&response, &writer);
    return .{ .status = status, .body = writer.buffered(), .headers = headers.items };
}

fn readBody(response: *std.http.Client.Response, writer: *std.Io.Writer) !void {
    const allocator = std.heap.page_allocator;
    const decode_buffer: []u8 = switch (response.head.content_encoding) {
        .identity => &.{},
        .zstd => try allocator.alloc(u8, std.compress.zstd.default_window_len),
        .deflate, .gzip => try allocator.alloc(u8, std.compress.flate.max_window_len),
        .compress => return error.UnsupportedCompressionMethod,
    };
    defer if (decode_buffer.len != 0) allocator.free(decode_buffer);
    var transfer_buffer: [64]u8 = undefined;
    var decompress: std.http.Decompress = undefined;
    const reader = response.readerDecompressing(&transfer_buffer, &decompress, decode_buffer);
    _ = reader.streamRemaining(writer) catch |err| return switch (err) {
        error.ReadFailed => response.bodyErr() orelse err,
        error.WriteFailed => error.HttpResponseTooLarge,
    };
}
