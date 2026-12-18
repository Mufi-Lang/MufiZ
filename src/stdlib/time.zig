const std = @import("std");
const core = @import("../stdlib_core.zig");
const system = @import("../system.zig");
const calendar = @import("calendar.zig");
const object = @import("../object.zig");
const vm = @import("../vm.zig");
const Value = @import("../value.zig").Value;

fn milliseconds(comptime clock: std.Io.Clock) fn (i32, [*]Value) Value {
    return struct {
        fn call(_: i32, _: [*]Value) Value {
            return Value.init_double(@floatFromInt(clock.now(system.global_io).toMilliseconds()));
        }
    }.call;
}

fn sleepMs(_: i32, args: [*]Value) Value {
    const duration = args[0].as_int();
    if (duration < 0)
        return core.diagnosticError(error.InvalidArgument, "INVALID_DURATION", "sleep_ms() requires a nonnegative integer.", .{});
    if (duration != 0) system.global_io.sleep(.fromMilliseconds(duration), .awake) catch |err|
        return core.diagnosticError(error.TimeError, "TIME_ERROR", "sleep_ms() failed ({s}).", .{@errorName(err)});
    return Value.init_nil();
}

const unix_ms = core.DefineFunction("unix_ms", "time", "Return wall-clock milliseconds since the Unix epoch as a double.", core.NoParams, .double, &.{}, milliseconds(.real));
const monotonic_ms = core.DefineFunction("monotonic_ms", "time", "Return monotonic milliseconds as a double for measuring elapsed time.", core.NoParams, .double, &.{}, milliseconds(.awake));
const sleep_ms = core.DefineFunction("sleep_ms", "time", "Wait for a nonnegative number of milliseconds and return nil.", &.{
    .{ .name = "milliseconds", .type = .int },
}, .nil, &.{}, sleepMs);

fn invalidDate() Value {
    return core.diagnosticError(error.InvalidArgument, "INVALID_DATE", "Use a valid date in years 0001 through 9999 with whole-millisecond precision.", .{});
}

const calendar_fields = .{ "year", "month", "day", "hour", "minute", "second", "millisecond" };

fn readParts(value: Value) !calendar.Parts {
    if (!value.is_obj_type(.OBJ_HASH_TABLE)) return error.InvalidType;
    const map = value.as_hash_table();
    var parts: calendar.Parts = undefined;
    inline for (calendar_fields, 0..) |field, index| {
        const key = object.copyString(field.ptr, field.len);
        @field(parts, field) = if (map.get(key)) |part| read: {
            if (!part.is_int()) return error.InvalidType;
            break :read part.as_int();
        } else if (index < 3) return error.InvalidDate else 0;
    }
    return parts;
}

fn timestamp(value: Value) !i64 {
    const number = value.as_num_double();
    if (!std.math.isFinite(number) or @trunc(number) != number or @abs(number) > 9_007_199_254_740_991.0)
        return error.InvalidDate;
    return @intFromFloat(number);
}

fn fromUtcParts(_: i32, args: [*]Value) Value {
    const parts = readParts(args[0]) catch |err| {
        if (err == error.InvalidType)
            return core.diagnosticError(error.TypeMismatch, "TYPE_MISMATCH", "UTC parts must be a hash map of integer fields.", .{});
        return invalidDate();
    };
    return Value.init_double(@floatFromInt(calendar.fromParts(parts) catch return invalidDate()));
}

fn utcParts(_: i32, args: [*]Value) Value {
    const parts = calendar.toParts(timestamp(args[0]) catch return invalidDate()) catch return invalidDate();
    const map = object.HashTable.init();
    const result = Value.init_obj(@ptrCast(map));
    vm.push(result);
    defer _ = vm.pop();
    inline for (calendar_fields) |field| {
        const key = object.copyString(field.ptr, field.len);
        if (!map.put(key, Value.init_int(@intCast(@field(parts, field)))))
            return core.diagnosticError(error.OutOfMemory, "OUT_OF_MEMORY", "Could not allocate UTC parts.", .{});
    }
    return result;
}

fn parseIso(_: i32, args: [*]Value) Value {
    const parsed = calendar.parse(args[0].as_zstring()) catch return invalidDate();
    return Value.init_double(@floatFromInt(parsed));
}

fn formatIso(_: i32, args: [*]Value) Value {
    const parts = calendar.toParts(timestamp(args[0]) catch return invalidDate()) catch return invalidDate();
    var buffer: [24]u8 = undefined;
    const text = std.fmt.bufPrint(&buffer, "{d:0>4}-{d:0>2}-{d:0>2}T{d:0>2}:{d:0>2}:{d:0>2}.{d:0>3}Z", .{
        @as(u16, @intCast(parts.year)),        @as(u8, @intCast(parts.month)),  @as(u8, @intCast(parts.day)),
        @as(u8, @intCast(parts.hour)),         @as(u8, @intCast(parts.minute)), @as(u8, @intCast(parts.second)),
        @as(u16, @intCast(parts.millisecond)),
    }) catch unreachable;
    return Value.init_obj(@ptrCast(object.copyString(text.ptr, text.len)));
}

const Timestamp = [_]core.ParamSpec{.{ .name = "timestamp_ms", .type = .number }};
const format_iso8601 = core.DefineFunction("format_iso8601", "time", "Format Unix milliseconds as UTC ISO 8601.", &Timestamp, .string, &.{}, formatIso);
const parse_iso8601 = core.DefineFunction("parse_iso8601", "time", "Parse an ISO 8601 timestamp with Z or a numeric offset.", &.{.{ .name = "text", .type = .string }}, .double, &.{}, parseIso);
const utc_parts = core.DefineFunction("utc_parts", "time", "Return UTC calendar fields for Unix milliseconds.", &Timestamp, .object, &.{}, utcParts);
const from_utc_parts = core.DefineFunction("from_utc_parts", "time", "Convert UTC calendar fields to Unix milliseconds.", &.{.{ .name = "parts", .type = .object }}, .double, &.{}, fromUtcParts);

pub fn register() !void {
    try core.getGlobalRegistry().registerExports("time", .{
        unix_ms, monotonic_ms, sleep_ms, format_iso8601, parse_iso8601, utc_parts, from_utc_parts,
    });
}
