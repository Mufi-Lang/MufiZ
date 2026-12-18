const std = @import("std");
const builtin = @import("builtin");
const features = @import("features");
const core = @import("../stdlib_core.zig");
const Value = @import("../value.zig").Value;
const object = @import("../object.zig");
const vm = @import("../vm.zig");
const net = @import("../net.zig");
const listeners = @import("../http_listener.zig");
const static_files = @import("../http_static.zig");
const json = @import("json.zig");
const templates = @import("../html_template.zig");
const native_http = features.enable_net and !features.sandbox and builtin.os.tag != .wasi and builtin.os.tag != .freestanding;
const system = @import("../system.zig");

fn string(bytes: []const u8) Value {
    return Value.init_obj(@ptrCast(object.copyString(bytes.ptr, bytes.len)));
}

fn field(table: *object.HashTable, name: []const u8, value: Value) !void {
    vm.push(value);
    defer _ = vm.pop();
    if (!table.put(object.copyString(name.ptr, name.len), value)) return error.OutOfMemory;
}

fn outOfMemory() Value {
    return core.diagnosticError(error.OutOfMemory, "OUT_OF_MEMORY", "Could not allocate the network result.", .{});
}

fn unavailable() Value {
    return core.diagnosticError(error.NetworkUnavailable, "NETWORK_UNAVAILABLE", "HTTP requires a native MufiZ build with networking enabled.", .{});
}

pub fn deinitServers() void {
    if (comptime native_http) listeners.deinit();
}

fn runRequest(method: std.http.Method, url: []const u8, options: net.Options, comptime structured: bool) Value {
    if (comptime !native_http) {
        return unavailable();
    } else {
        const allocator = std.heap.page_allocator;
        const buffer = allocator.alloc(u8, net.response_limit) catch return outOfMemory();
        defer allocator.free(buffer);

        var arena = std.heap.ArenaAllocator.init(allocator);
        defer arena.deinit();
        const response = net.request(arena.allocator(), system.global_io, method, url, options, buffer) catch |err| return switch (err) {
            error.OutOfMemory => outOfMemory(),
            error.InvalidHttpUrl, error.UriMissingHost, error.InvalidHostName, error.UnsupportedUriScheme => core.diagnosticError(error.InvalidArgument, "INVALID_HTTP_URL", "Use an absolute HTTP or HTTPS URL without embedded credentials.", .{}),
            error.HttpTimeout => core.diagnosticError(error.HttpTimeout, "HTTP_TIMEOUT", "HTTP {s} exceeded its {d} ms timeout.", .{ @tagName(method), options.timeout_ms }),
            error.ManagedHttpHeader, error.DuplicateHttpHeader => core.diagnosticError(error.InvalidArgument, "INVALID_HTTP_HEADER", "Request headers must be unique and cannot override transport-managed fields.", .{}),
            error.InvalidHttpHeader => core.diagnosticError(error.InvalidArgument, "INVALID_HTTP_HEADER", "Use valid HTTP header names and values without line breaks or invalid control characters.", .{}),
            error.InvalidHttpBody => core.diagnosticError(error.InvalidArgument, "INVALID_HTTP_BODY", "{s} does not accept a request body.", .{@tagName(method)}),
            error.HttpResponseTooLarge => core.diagnosticError(error.HttpResponseTooLarge, "HTTP_RESPONSE_TOO_LARGE", "HTTP response exceeds the {d}-byte body limit.", .{net.response_limit}),
            else => core.diagnosticError(error.HttpRequestFailed, "HTTP_REQUEST_FAILED", "HTTP {s} failed ({s}).", .{ @tagName(method), @errorName(err) }),
        };
        if (!structured) return string(response.body);

        const table = object.HashTable.init();
        const result = Value.init_obj(@ptrCast(table));
        vm.push(result);
        defer _ = vm.pop();
        field(table, "status", Value.init_int(response.status)) catch return outOfMemory();
        field(table, "ok", Value.init_bool(response.status >= 200 and response.status < 300)) catch return outOfMemory();
        field(table, "body", string(response.body)) catch return outOfMemory();

        const headers = responseHeaders(response.headers) catch return outOfMemory();
        field(table, "headers", headers) catch return outOfMemory();
        return result;
    }
}

fn responseHeaders(entries: []const std.http.Header) !Value {
    const headers = object.HashTable.init();
    const header_map = Value.init_obj(@ptrCast(headers));
    vm.push(header_map);
    defer _ = vm.pop();
    for (entries) |header| {
        const key = object.copyString(header.name.ptr, header.name.len);
        vm.push(Value.init_obj(@ptrCast(key)));
        defer _ = vm.pop();
        const values = if (headers.get(key)) |value| value.as_linked_list() else list: {
            const list = object.LinkedList.init();
            if (!headers.put(key, Value.init_obj(@ptrCast(list)))) return error.OutOfMemory;
            break :list list;
        };
        values.push(string(header.value));
    }
    return header_map;
}

fn parseHeaders(allocator: std.mem.Allocator, value: Value) ![]const std.http.Header {
    if (!value.is_obj_type(.OBJ_HASH_TABLE)) return error.InvalidHeaderMap;
    const map = value.as_hash_table();
    const headers = try allocator.alloc(std.http.Header, map.len());
    errdefer allocator.free(headers);
    var entries = map.map.iterator();
    var index: usize = 0;
    while (entries.next()) |header| : (index += 1) {
        if (!header.value_ptr.is_string()) return error.InvalidHeaderValue;
        headers[index] = .{
            .name = Value.init_obj(@ptrCast(header.key_ptr.*)).as_zstring(),
            .value = header.value_ptr.as_zstring(),
        };
    }
    return headers;
}

fn headerError(err: anyerror) Value {
    return switch (err) {
        error.OutOfMemory => outOfMemory(),
        error.InvalidHeaderMap => core.diagnosticError(error.TypeMismatch, "TYPE_MISMATCH", "HTTP headers must be a hash map.", .{}),
        error.InvalidHeaderValue => core.diagnosticError(error.TypeMismatch, "TYPE_MISMATCH", "HTTP header values must be strings.", .{}),
        else => core.diagnosticError(error.InvalidArgument, "INVALID_HTTP_HEADER", "Use valid, unique HTTP headers and leave transport headers to MufiZ.", .{}),
    };
}

fn requestImpl(argc: i32, args: [*]Value) Value {
    const method = std.meta.stringToEnum(std.http.Method, args[0].as_zstring()) orelse
        return core.diagnosticError(error.InvalidArgument, "INVALID_HTTP_METHOD", "Use an uppercase HTTP method such as GET or POST.", .{});
    switch (method) {
        .GET, .HEAD, .POST, .PUT, .PATCH, .DELETE, .OPTIONS => {},
        else => return core.diagnosticError(error.InvalidArgument, "INVALID_HTTP_METHOD", "HTTP method {s} is unavailable.", .{@tagName(method)}),
    }
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    var options: net.Options = .{};
    if (argc == 3) {
        if (!args[2].is_obj_type(.OBJ_HASH_TABLE))
            return core.diagnosticError(error.TypeMismatch, "TYPE_MISMATCH", "HTTP options must be a hash map.", .{});
        var entries = args[2].as_hash_table().map.iterator();
        while (entries.next()) |entry| {
            const key = Value.init_obj(@ptrCast(entry.key_ptr.*)).as_zstring();
            if (std.mem.eql(u8, key, "timeout_ms")) {
                const value = entry.value_ptr.*;
                if (!value.is_int() or value.as_int() <= 0)
                    return core.diagnosticError(error.InvalidArgument, "INVALID_HTTP_TIMEOUT", "timeout_ms must be a positive integer.", .{});
                options.timeout_ms = value.as_int();
                continue;
            }
            if (std.mem.eql(u8, key, "headers")) {
                options.headers = parseHeaders(arena.allocator(), entry.value_ptr.*) catch |err| return headerError(err);
                continue;
            }
            const target = if (std.mem.eql(u8, key, "body")) &options.body else if (std.mem.eql(u8, key, "content_type")) &options.content_type else if (std.mem.eql(u8, key, "authorization")) &options.authorization else return core.diagnosticError(error.InvalidArgument, "INVALID_HTTP_OPTION", "HTTP options are body, content_type, authorization, headers, and timeout_ms.", .{});
            if (!entry.value_ptr.is_string())
                return core.diagnosticError(error.TypeMismatch, "TYPE_MISMATCH", "HTTP option values must be strings.", .{});
            target.* = entry.value_ptr.as_zstring();
        }
    }
    return runRequest(method, args[1].as_zstring(), options, true);
}

fn bodyOnly(comptime method: std.http.Method, comptime payload: bool) fn (i32, [*]Value) Value {
    return struct {
        fn call(_: i32, args: [*]Value) Value {
            return runRequest(method, args[0].as_zstring(), .{
                .body = if (payload) args[1].as_zstring() else null,
                .content_type = if (payload) "application/json" else null,
            }, false);
        }
    }.call;
}

fn component(part: std.Uri.Component) []const u8 {
    return switch (part) {
        .raw => |bytes| bytes,
        .percent_encoded => |bytes| bytes,
    };
}

fn parseUrl(_: i32, args: [*]Value) Value {
    const uri = std.Uri.parse(args[0].as_zstring()) catch
        return core.diagnosticError(error.InvalidArgument, "INVALID_URL", "Could not parse the URL.", .{});

    const table = object.HashTable.init();
    const result = Value.init_obj(@ptrCast(table));
    vm.push(result);
    defer _ = vm.pop();
    field(table, "scheme", string(uri.scheme)) catch return outOfMemory();
    field(table, "path", string(component(uri.path))) catch return outOfMemory();
    if (uri.port) |port| field(table, "port", Value.init_int(port)) catch return outOfMemory();
    inline for (.{ "host", "user", "password", "query", "fragment" }) |name| {
        if (@field(uri, name)) |part| field(table, name, string(component(part))) catch return outOfMemory();
    }
    return result;
}

fn encodeComponent(writer: *std.Io.Writer, input: []const u8) std.Io.Writer.Error!void {
    const hex = "0123456789ABCDEF";
    for (input) |byte| {
        if (std.ascii.isAlphanumeric(byte) or std.mem.indexOfScalar(u8, "-._~", byte) != null) {
            try writer.writeByte(byte);
        } else {
            try writer.writeAll(&.{ '%', hex[byte >> 4], hex[byte & 0xf] });
        }
    }
}

fn urlEncode(_: i32, args: [*]Value) Value {
    var buffer: std.Io.Writer.Allocating = .init(std.heap.page_allocator);
    defer buffer.deinit();
    encodeComponent(&buffer.writer, args[0].as_zstring()) catch return outOfMemory();
    return string(buffer.written());
}

fn validUrlText(text: []const u8) bool {
    for (text, 0..) |byte, index| {
        if (byte <= ' ' or byte == 127) return false;
        if (byte == '%' and (text.len - index < 3 or
            !std.ascii.isHex(text[index + 1]) or !std.ascii.isHex(text[index + 2])))
            return false;
    }
    return true;
}

fn absoluteUrl(text: []const u8) ?std.Uri {
    if (!validUrlText(text)) return null;
    const uri = std.Uri.parse(text) catch return null;
    return if (uri.host != null) uri else null;
}

fn invalidUrl(comptime message: []const u8) Value {
    return core.diagnosticError(error.InvalidArgument, "INVALID_URL", message, .{});
}

fn urlResolve(_: i32, args: [*]Value) Value {
    const base = absoluteUrl(args[0].as_zstring()) orelse
        return invalidUrl("The base URL must be absolute and include a host.");
    const reference = args[1].as_zstring();
    if (!validUrlText(reference)) return invalidUrl("Invalid URL reference.");

    const allocator = std.heap.page_allocator;
    const merge_extra = std.math.add(usize, component(base.path).len, 1) catch return outOfMemory();
    const copied_reference = std.math.mul(usize, reference.len, 2) catch return outOfMemory();
    const capacity = std.math.add(usize, copied_reference, merge_extra) catch return outOfMemory();
    const storage = allocator.alloc(u8, capacity) catch return outOfMemory();
    defer allocator.free(storage);
    @memcpy(storage[0..reference.len], reference);
    var remaining = storage;
    const resolved = base.resolveInPlace(reference.len, &remaining) catch
        return invalidUrl("Invalid URL reference.");
    if (resolved.host == null) return invalidUrl("The resolved URL must include a host.");

    var buffer: std.Io.Writer.Allocating = .init(allocator);
    defer buffer.deinit();
    resolved.format(&buffer.writer) catch return outOfMemory();
    return string(buffer.written());
}

fn appendQueryPair(writer: *std.Io.Writer, separator: *?u8, name: []const u8, value: Value) !void {
    if (!value.is_string()) return error.InvalidQueryValue;
    if (separator.*) |byte| try writer.writeByte(byte);
    try encodeComponent(writer, name);
    try writer.writeByte('=');
    try encodeComponent(writer, value.as_zstring());
    separator.* = '&';
}

fn appendQueryParams(writer: *std.Io.Writer, initial_separator: ?u8, params: *object.HashTable) !void {
    var separator = initial_separator;
    var entries = params.map.iterator();
    while (entries.next()) |entry| {
        const name = Value.init_obj(@ptrCast(entry.key_ptr.*)).as_zstring();
        const value = entry.value_ptr.*;
        if (value.is_obj_type(.OBJ_LINKED_LIST)) {
            var node = value.as_linked_list().head;
            while (node) |item| : (node = item.next)
                try appendQueryPair(writer, &separator, name, item.data);
        } else {
            try appendQueryPair(writer, &separator, name, value);
        }
    }
}

fn urlWithQuery(_: i32, args: [*]Value) Value {
    const url = args[0].as_zstring();
    const uri = absoluteUrl(url) orelse
        return invalidUrl("The URL must be absolute and include a host.");
    if (!args[1].is_obj_type(.OBJ_HASH_TABLE))
        return core.diagnosticError(error.TypeMismatch, "TYPE_MISMATCH", "Query parameters must be a hash map.", .{});

    const end = std.mem.indexOfScalar(u8, url, '#') orelse url.len;
    const prefix = url[0..end];
    const separator: ?u8 = if (uri.query) |query|
        (if (component(query).len == 0 or prefix[prefix.len - 1] == '&') null else '&')
    else
        '?';

    var buffer: std.Io.Writer.Allocating = .init(std.heap.page_allocator);
    defer buffer.deinit();
    buffer.writer.writeAll(prefix) catch return outOfMemory();
    appendQueryParams(&buffer.writer, separator, args[1].as_hash_table()) catch |err| return switch (err) {
        error.InvalidQueryValue => core.diagnosticError(error.TypeMismatch, "TYPE_MISMATCH", "Query values must be strings or linked lists of strings.", .{}),
        error.WriteFailed => outOfMemory(),
    };
    buffer.writer.writeAll(url[end..]) catch return outOfMemory();
    return string(buffer.written());
}

fn badEscape() Value {
    return core.diagnosticError(error.InvalidArgument, "INVALID_URL_ESCAPE", "Each percent sign must be followed by two hexadecimal digits.", .{});
}

fn urlDecode(_: i32, args: [*]Value) Value {
    const input = args[0].as_zstring();
    const allocator = std.heap.page_allocator;
    const buffer = allocator.alloc(u8, input.len) catch return outOfMemory();
    defer allocator.free(buffer);

    var index: usize = 0;
    var len: usize = 0;
    while (index < input.len) : (len += 1) {
        if (input[index] != '%') {
            buffer[len] = input[index];
            index += 1;
            continue;
        }
        if (input.len - index < 3) return badEscape();
        const high = std.fmt.charToDigit(input[index + 1], 16) catch return badEscape();
        const low = std.fmt.charToDigit(input[index + 2], 16) catch return badEscape();
        buffer[len] = high << 4 | low;
        index += 3;
    }
    return string(buffer[0..len]);
}

const Url = &[_]core.ParamSpec{.{ .name = "url", .type = .string }};
const Text = &[_]core.ParamSpec{.{ .name = "value", .type = .string }};
const Payload = Url.* ++ [_]core.ParamSpec{.{ .name = "body", .type = .string }};
const HttpOptions = &[_]core.ParamSpec{
    .{ .name = "method", .type = .string },
    .{ .name = "url", .type = .string },
    .{ .name = "options", .type = .object, .optional = true },
};

pub const request = core.DefineFunction("request", "network", "Send an HTTP request and return status, ok, body, and response headers.", HttpOptions, .object, &.{}, requestImpl);
pub const http_get = core.DefineFunction("http_get", "network", "Send GET and return the response body.", Url, .string, &.{}, bodyOnly(.GET, false));
pub const http_post = core.DefineFunction("http_post", "network", "Send POST with a JSON body and return the response body.", &Payload, .string, &.{}, bodyOnly(.POST, true));
pub const http_put = core.DefineFunction("http_put", "network", "Send PUT with a JSON body and return the response body.", &Payload, .string, &.{}, bodyOnly(.PUT, true));
pub const http_delete = core.DefineFunction("http_delete", "network", "Send DELETE and return the response body.", Url, .string, &.{}, bodyOnly(.DELETE, false));
pub const parse_url = core.DefineFunction("parse_url", "network", "Parse a URL into a map without decoding its components.", Url, .object, &.{}, parseUrl);
pub const url_encode = core.DefineFunction("url_encode", "network", "Percent-encode a URL component.", Text, .string, &.{}, urlEncode);
pub const url_decode = core.DefineFunction("url_decode", "network", "Decode percent escapes in a URL component. A plus sign remains literal.", Text, .string, &.{}, urlDecode);

pub const url_with_query = core.DefineFunction("url_with_query", "network", "Append query parameters to an absolute URL.", &(Url.* ++ [_]core.ParamSpec{.{ .name = "params", .type = .object }}), .string, &.{}, urlWithQuery);
pub const url_resolve = core.DefineFunction("url_resolve", "network", "Resolve a relative or absolute reference against an absolute base URL.", &.{
    .{ .name = "base", .type = .string },
    .{ .name = "reference", .type = .string },
}, .string, &.{}, urlResolve);

fn serverError(operation: []const u8, err: anyerror) Value {
    return switch (err) {
        error.OutOfMemory => outOfMemory(),
        error.HttpTimeout => core.diagnosticError(error.HttpTimeout, "HTTP_TIMEOUT", "HTTP server {s} exceeded its I/O timeout.", .{operation}),
        error.RequestPending => core.diagnosticError(error.InvalidArgument, "HTTP_SERVER_STATE", "Respond to the pending request before accepting another one.", .{}),
        error.NoPendingRequest => core.diagnosticError(error.InvalidArgument, "HTTP_SERVER_STATE", "Accept a request before sending a response.", .{}),
        else => core.diagnosticError(error.HttpServerFailed, "HTTP_SERVER_FAILED", "HTTP server {s} failed ({s}).", .{ operation, @errorName(err) }),
    };
}

fn badListener() Value {
    return core.diagnosticError(error.InvalidArgument, "HTTP_SERVER_STATE", "Use an open HTTP listener handle.", .{});
}

fn listenImpl(argc: i32, args: [*]Value) Value {
    if (comptime !native_http) return unavailable();
    const port = std.math.cast(u16, args[0].as_int()) orelse
        return core.diagnosticError(error.InvalidArgument, "INVALID_HTTP_PORT", "Use a port from 0 to 65535.", .{});
    const host = if (argc > 1) args[1].as_zstring() else "127.0.0.1";
    const address = std.Io.net.IpAddress.parse(host, port) catch
        return core.diagnosticError(error.InvalidArgument, "INVALID_HTTP_ADDRESS", "Use a numeric IPv4 or IPv6 address to listen.", .{});
    const handle = listeners.listen(system.global_io, address) catch |err| return serverError("listen", err);
    return Value.init_int(handle);
}

fn portImpl(_: i32, args: [*]Value) Value {
    if (comptime !native_http) return unavailable();
    const listener = listeners.get(args[0].as_int()) orelse return badListener();
    return Value.init_int(listener.port());
}

fn acceptImpl(_: i32, args: [*]Value) Value {
    if (comptime !native_http) return unavailable();
    const listener = listeners.get(args[0].as_int()) orelse return badListener();
    const request_data = listener.accept() catch |err| return serverError("accept", err);
    const table = object.HashTable.init();
    const result = Value.init_obj(@ptrCast(table));
    vm.push(result);
    defer _ = vm.pop();
    field(table, "method", string(@tagName(request_data.method))) catch return outOfMemory();
    field(table, "target", string(request_data.target)) catch return outOfMemory();
    const raw_path, const query: ?[]const u8 = if (std.mem.cutScalar(u8, request_data.target, '?')) |split|
        .{ split[0], split[1] }
    else
        .{ request_data.target, null };
    const path = if (absoluteUrl(request_data.target)) |url|
        (if (url.path.isEmpty()) "/" else component(url.path))
    else
        raw_path;
    field(table, "path", string(path)) catch return outOfMemory();
    field(table, "query", if (query) |text| string(text) else Value.init_nil()) catch return outOfMemory();
    field(table, "body", string(request_data.body)) catch return outOfMemory();
    const headers = responseHeaders(request_data.headers) catch return outOfMemory();
    field(table, "headers", headers) catch return outOfMemory();
    return result;
}

fn respondImpl(argc: i32, args: [*]Value) Value {
    if (comptime !native_http) return unavailable();
    const listener = listeners.get(args[0].as_int()) orelse return badListener();
    const status = args[1].as_int();
    const body = args[2].as_zstring();
    const allocator = std.heap.page_allocator;
    const headers = if (argc == 4) parseHeaders(allocator, args[3]) catch |err| return headerError(err) else &.{};
    defer if (argc == 4) allocator.free(headers);
    net.validateHeaders(.{ .headers = headers }) catch |err| return headerError(err);
    return sendResponse(listener, status, body, headers);
}

fn sendResponse(listener: *listeners.Listener, status: i32, body: []const u8, headers: []const std.http.Header) Value {
    if (status < 200 or status > 599)
        return core.diagnosticError(error.InvalidArgument, "INVALID_HTTP_STATUS", "Use a final HTTP status from 200 to 599.", .{});
    if ((status == 204 or status == 205 or status == 304) and body.len > 0)
        return core.diagnosticError(error.InvalidArgument, "INVALID_HTTP_BODY", "This HTTP status requires an empty body.", .{});
    listener.respond(@fromBackingInt(@intCast(status)), body, headers) catch |err| return serverError("respond", err);
    return Value.init_nil();
}

const html_headers: []const std.http.Header = &.{
    .{ .name = "Content-Type", .value = "text/html; charset=utf-8" },
};

fn htmlImpl(_: i32, args: [*]Value) Value {
    if (comptime !native_http) return unavailable();
    const listener = listeners.get(args[0].as_int()) orelse return badListener();
    return sendResponse(listener, args[1].as_int(), args[2].as_zstring(), html_headers);
}

fn jsonImpl(_: i32, args: [*]Value) Value {
    if (comptime !native_http) return unavailable();
    const listener = listeners.get(args[0].as_int()) orelse return badListener();
    const body = json.json_stringify.call(1, args + 2);
    if (!body.is_string()) return body;
    return sendResponse(listener, args[1].as_int(), body.as_zstring(), &.{
        .{ .name = "Content-Type", .value = "application/json" },
    });
}

fn renderImpl(_: i32, args: [*]Value) Value {
    if (comptime !native_http) return unavailable();
    if (comptime !features.enable_fs)
        return core.diagnosticError(error.FilesystemUnavailable, "FILESYSTEM_UNAVAILABLE", "HTML templates require filesystem support.", .{});
    const listener = listeners.get(args[0].as_int()) orelse return badListener();
    _ = listener.pendingMethod() orelse return serverError("render", error.NoPendingRequest);
    if (!args[3].is_obj_type(.OBJ_HASH_TABLE))
        return core.diagnosticError(error.TypeMismatch, "TYPE_MISMATCH", "HTML template data must be a hash map.", .{});

    const allocator = std.heap.page_allocator;
    const path = args[2].as_zstring();
    const source = std.Io.Dir.cwd().readFileAlloc(listener.io, path, allocator, .limited(templates.source_limit)) catch |err| return switch (err) {
        error.OutOfMemory => outOfMemory(),
        error.StreamTooLong => core.diagnosticError(error.TemplateLimitExceeded, "TEMPLATE_LIMIT_EXCEEDED", "The HTML template exceeds the 1 MiB source limit.", .{}),
        else => core.diagnosticError(error.TemplateReadFailed, "TEMPLATE_READ_FAILED", "Could not read HTML template '{s}' ({s}).", .{ path, @errorName(err) }),
    };
    defer allocator.free(source);
    const buffer = allocator.alloc(u8, templates.output_limit) catch return outOfMemory();
    defer allocator.free(buffer);
    var writer: std.Io.Writer = .fixed(buffer);
    var key: ?[]const u8 = null;
    templates.render(source, args[3].as_hash_table(), &writer, &key) catch |err| return switch (err) {
        error.MissingTemplateValue => core.diagnosticError(error.MissingTemplateValue, "MISSING_TEMPLATE_VALUE", "HTML template '{s}' needs a value for '{s}'.", .{ path, key.? }),
        error.InvalidTemplateValue => core.diagnosticError(error.TypeMismatch, "TYPE_MISMATCH", "The template value for '{s}' must be UTF-8 text, a number, a boolean, or nil.", .{key.?}),
        error.PlaceholderOutsideText => core.diagnosticError(error.InvalidTemplate, "INVALID_TEMPLATE_CONTEXT", "Use placeholders in HTML text, outside tags, comments, and raw-text elements.", .{}),
        error.InvalidTemplateText => core.diagnosticError(error.InvalidTemplate, "INVALID_TEMPLATE", "The template must be UTF-8 text without null bytes.", .{}),
        error.InvalidMarkup => core.diagnosticError(error.InvalidTemplate, "INVALID_TEMPLATE", "The template contains incomplete or unsupported HTML markup.", .{}),
        error.InvalidPlaceholder, error.UnclosedPlaceholder => core.diagnosticError(error.InvalidTemplate, "INVALID_TEMPLATE", "Use {{ name }} with a simple identifier for each placeholder.", .{}),
        error.WriteFailed => core.diagnosticError(error.TemplateLimitExceeded, "TEMPLATE_LIMIT_EXCEEDED", "Rendered HTML exceeds the 4 MiB output limit.", .{}),
    };
    return sendResponse(listener, args[1].as_int(), writer.buffered(), html_headers);
}

fn serveFileImpl(_: i32, args: [*]Value) Value {
    if (comptime !native_http) return unavailable();
    if (comptime !features.enable_fs)
        return core.diagnosticError(error.FilesystemUnavailable, "FILESYSTEM_UNAVAILABLE", "Static files require filesystem support.", .{});
    const listener = listeners.get(args[0].as_int()) orelse return badListener();
    const method = listener.pendingMethod() orelse return serverError("serve file", error.NoPendingRequest);
    if (method != .GET and method != .HEAD)
        return sendResponse(listener, 405, "Method not allowed", &.{.{ .name = "Allow", .value = "GET, HEAD" }});

    const allocator = std.heap.page_allocator;
    const asset = static_files.read(allocator, listener.io, args[1].as_zstring(), args[2].as_zstring()) catch |err| return switch (err) {
        error.InvalidStaticPath, error.FileNotFound, error.NotDir, error.IsDir, error.AccessDenied, error.PermissionDenied, error.SymLinkLoop, error.BadPathName, error.NameTooLong => sendResponse(listener, 404, "Not found", &.{.{ .name = "Content-Type", .value = "text/plain; charset=utf-8" }}),
        error.StaticFileTooLarge => sendResponse(listener, 413, "File too large", &.{.{ .name = "Content-Type", .value = "text/plain; charset=utf-8" }}),
        else => serverError("serve file", err),
    };
    defer allocator.free(asset.body);
    return sendResponse(listener, 200, asset.body, &.{
        .{ .name = "Content-Type", .value = asset.content_type },
        .{ .name = "X-Content-Type-Options", .value = "nosniff" },
    });
}

fn closeImpl(_: i32, args: [*]Value) Value {
    if (comptime !native_http) return unavailable();
    if (!listeners.close(args[0].as_int())) return badListener();
    return Value.init_nil();
}

const ServerHandle = [_]core.ParamSpec{.{ .name = "listener", .type = .int }};
pub const http_listen = core.DefineFunction("http_listen", "network", "Listen on a TCP port and return a listener handle.", &.{
    .{ .name = "port", .type = .int },
    .{ .name = "host", .type = .string, .optional = true },
}, .int, &.{}, listenImpl);
pub const http_port = core.DefineFunction("http_port", "network", "Return the bound port of a listener.", &ServerHandle, .int, &.{}, portImpl);
pub const http_accept = core.DefineFunction("http_accept", "network", "Wait for an HTTP request and return its method, target, path, query, body, and headers.", &ServerHandle, .object, &.{}, acceptImpl);
pub const http_respond = core.DefineFunction("http_respond", "network", "Send a final response and close the current client connection.", &(ServerHandle ++ [_]core.ParamSpec{
    .{ .name = "status", .type = .int },
    .{ .name = "body", .type = .string },
    .{ .name = "headers", .type = .object, .optional = true },
}), .nil, &.{}, respondImpl);
pub const http_close = core.DefineFunction("http_close", "network", "Close an HTTP listener and its pending client.", &ServerHandle, .nil, &.{}, closeImpl);

pub const http_html = core.DefineFunction("http_html", "network", "Send an HTML response with a UTF-8 content type.", &(ServerHandle ++ [_]core.ParamSpec{
    .{ .name = "status", .type = .int },
    .{ .name = "html", .type = .string },
}), .nil, &.{}, htmlImpl);
pub const http_json = core.DefineFunction("http_json", "network", "Serialize a value and send it as JSON.", &(ServerHandle ++ [_]core.ParamSpec{
    .{ .name = "status", .type = .int },
    .{ .name = "value", .type = .any },
}), .nil, &.{}, jsonImpl);
pub const http_serve_file = core.DefineFunction("http_serve_file", "network", "Serve a static GET or HEAD request from a directory.", &(ServerHandle ++ [_]core.ParamSpec{
    .{ .name = "root", .type = .string },
    .{ .name = "path", .type = .string },
}), .nil, &.{}, serveFileImpl);

pub const http_render = core.DefineFunction("http_render", "network", "Render a local HTML template with escaped text placeholders.", &(ServerHandle ++ [_]core.ParamSpec{
    .{ .name = "status", .type = .int },
    .{ .name = "template_path", .type = .string },
    .{ .name = "data", .type = .object },
}), .nil, &.{}, renderImpl);

pub fn register() !void {
    try core.getGlobalRegistry().registerExports("network", .{
        request,
        http_get,
        http_post,
        http_put,
        http_delete,
        http_listen,
        http_port,
        http_accept,
        http_respond,
        http_html,
        http_render,
        http_json,
        http_serve_file,
        http_close,
        parse_url,
        url_encode,
        url_decode,
        url_with_query,
        url_resolve,
    });
}
