const std = @import("std");
const transport = @import("net.zig");

const allocator = std.heap.page_allocator;
const connection_timeout_ms = 10_000;
const request_limit = 1024 * 1024;

pub const Request = struct {
    method: std.http.Method,
    target: []const u8,
    headers: []const std.http.Header,
    body: []const u8,
};

const Connection = struct {
    stream: std.Io.net.Stream,
    arena: std.heap.ArenaAllocator,
    incoming: std.Io.net.Stream.Reader,
    outgoing: std.Io.net.Stream.Writer,
    server: std.http.Server,
    request: std.http.Server.Request,
    read_buffer: [16 * 1024]u8,
    write_buffer: [4096]u8,
    transfer_buffer: [4096]u8,

    fn read(self: *Connection) anyerror!Request {
        self.request = try self.server.receiveHead();
        const head = self.request.head;
        if (head.method == .CONNECT or head.transfer_compression != .identity or
            (head.content_length != null and head.transfer_encoding != .none))
            return error.UnsupportedHttpRequest;
        if (head.content_length) |size| {
            if (size > request_limit) {
                self.request.head.expect = null;
                try self.request.respond("", .{ .status = .payload_too_large, .keep_alive = false });
                return error.RequestTooLarge;
            }
        }

        const arena = self.arena.allocator();
        var headers: std.ArrayList(std.http.Header) = .empty;
        var iterator = self.request.iterateHeaders();
        while (iterator.next()) |header| {
            try headers.append(arena, .{
                .name = try std.ascii.allocLowerString(arena, header.name),
                .value = try arena.dupe(u8, header.value),
            });
        }
        const target = try arena.dupe(u8, head.target);
        const body = if (head.content_length != null or head.transfer_encoding != .none) read_body: {
            const reader = try self.request.readerExpectContinue(&self.transfer_buffer);
            break :read_body reader.allocRemaining(arena, .limited(request_limit)) catch |err| {
                if (err == error.StreamTooLong) {
                    try self.request.respond("", .{ .status = .payload_too_large, .keep_alive = false });
                    return error.RequestTooLarge;
                }
                return err;
            };
        } else "";
        return .{ .method = head.method, .target = target, .headers = headers.items, .body = body };
    }

    fn send(self: *Connection, status: std.http.Status, body: []const u8, headers: []const std.http.Header) anyerror!void {
        try self.request.respond(body, .{
            .status = status,
            .extra_headers = headers,
            .keep_alive = false,
            .transfer_encoding = if (status == .no_content or status == .not_modified) .none else null,
        });
    }

    fn destroy(self: *Connection, io: std.Io) void {
        self.stream.close(io);
        self.arena.deinit();
        allocator.destroy(self);
    }
};

pub const Listener = struct {
    io: std.Io,
    socket: std.Io.net.Server,
    pending: ?*Connection = null,

    pub fn port(self: *const Listener) u16 {
        return self.socket.socket.address.getPort();
    }

    pub fn accept(self: *Listener) !Request {
        if (self.pending != null) return error.RequestPending;
        while (true) {
            const stream = try self.socket.accept(self.io);
            const connection = allocator.create(Connection) catch |err| {
                stream.close(self.io);
                return err;
            };
            connection.stream = stream;
            connection.arena = .init(allocator);
            connection.incoming = .init(stream, self.io, &connection.read_buffer);
            connection.outgoing = .init(stream, self.io, &connection.write_buffer);
            connection.server = .init(&connection.incoming.interface, &connection.outgoing.interface);

            const request = transport.withDeadline(Request, self.io, connection_timeout_ms, Connection.read, .{connection}) catch |err| {
                connection.destroy(self.io);
                // Drop malformed, abandoned, and timed-out peers and keep listening.
                switch (err) {
                    error.OutOfMemory, error.ConcurrencyUnavailable, error.Canceled => return err,
                    else => continue,
                }
            };
            self.pending = connection;
            return request;
        }
    }

    pub fn pendingMethod(self: *const Listener) ?std.http.Method {
        const connection = self.pending orelse return null;
        return connection.request.head.method;
    }

    pub fn respond(self: *Listener, status: std.http.Status, body: []const u8, headers: []const std.http.Header) !void {
        const connection = self.pending orelse return error.NoPendingRequest;
        self.pending = null;
        defer connection.destroy(self.io);
        try transport.withDeadline(void, self.io, connection_timeout_ms, Connection.send, .{ connection, status, body, headers });
    }

    pub fn close(self: *Listener) void {
        if (self.pending) |connection| connection.destroy(self.io);
        self.socket.deinit(self.io);
    }
};

var listeners: std.AutoHashMapUnmanaged(i32, Listener) = .empty;
var next_id: i32 = 1;

pub fn listen(io: std.Io, address: std.Io.net.IpAddress) !i32 {
    const next = std.math.add(i32, next_id, 1) catch return error.ListenerIdExhausted;
    var socket = try address.listen(io, .{});
    errdefer socket.deinit(io);
    const id = next_id;
    try listeners.put(allocator, id, .{ .io = io, .socket = socket });
    next_id = next;
    return id;
}

pub fn get(id: i32) ?*Listener {
    return listeners.getPtr(id);
}

pub fn close(id: i32) bool {
    var entry = listeners.fetchRemove(id) orelse return false;
    entry.value.close();
    return true;
}

pub fn deinit() void {
    var iterator = listeners.valueIterator();
    while (iterator.next()) |listener| listener.close();
    listeners.deinit(allocator);
    listeners = .empty;
}
