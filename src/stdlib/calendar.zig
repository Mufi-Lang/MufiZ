const std = @import("std");

pub const Parts = struct {
    year: i64,
    month: i64,
    day: i64,
    hour: i64 = 0,
    minute: i64 = 0,
    second: i64 = 0,
    millisecond: i64 = 0,
};

const day_ms = 86_400_000;

fn leap(year: i64) bool {
    return @mod(year, 4) == 0 and (@mod(year, 100) != 0 or @mod(year, 400) == 0);
}

fn monthDays(year: i64, month: i64) i64 {
    const lengths = [_]i64{ 31, 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31 };
    return lengths[@intCast(month - 1)] + @as(i64, @intFromBool(month == 2 and leap(year)));
}

fn yearStart(year: i64) i64 {
    const y = year - 1;
    return y * 365 + @divFloor(y, 4) - @divFloor(y, 100) + @divFloor(y, 400);
}

pub fn fromParts(parts: Parts) error{InvalidDate}!i64 {
    if (parts.year < 1 or parts.year > 9999 or parts.month < 1 or parts.month > 12 or
        parts.day < 1 or parts.day > monthDays(parts.year, parts.month) or
        parts.hour < 0 or parts.hour > 23 or parts.minute < 0 or parts.minute > 59 or
        parts.second < 0 or parts.second > 59 or parts.millisecond < 0 or parts.millisecond > 999)
        return error.InvalidDate;
    var days = yearStart(parts.year) - yearStart(1970) + parts.day - 1;
    var month: i64 = 1;
    while (month < parts.month) : (month += 1) days += monthDays(parts.year, month);
    return days * day_ms + ((parts.hour * 60 + parts.minute) * 60 + parts.second) * 1000 + parts.millisecond;
}

pub fn toParts(ms: i64) error{InvalidDate}!Parts {
    const days = @divFloor(ms, day_ms) + yearStart(1970);
    if (days < 0 or days >= yearStart(10000)) return error.InvalidDate;
    var low: i64 = 1;
    var high: i64 = 10000;
    while (high - low > 1) {
        const mid = @divTrunc(low + high, 2);
        if (yearStart(mid) <= days) low = mid else high = mid;
    }
    var day = days - yearStart(low);
    var month: i64 = 1;
    while (day >= monthDays(low, month)) : (month += 1) day -= monthDays(low, month);
    const tod = @mod(ms, day_ms);
    return .{
        .year = low,
        .month = month,
        .day = day + 1,
        .hour = @divTrunc(tod, 3_600_000),
        .minute = @mod(@divTrunc(tod, 60_000), 60),
        .second = @mod(@divTrunc(tod, 1000), 60),
        .millisecond = @mod(tod, 1000),
    };
}

fn digits(text: []const u8) error{InvalidDate}!i64 {
    var value: i64 = 0;
    for (text) |byte| {
        if (!std.ascii.isDigit(byte)) return error.InvalidDate;
        value = value * 10 + byte - '0';
    }
    return value;
}

pub fn parse(text: []const u8) error{InvalidDate}!i64 {
    if (text.len < 20 or text[4] != '-' or text[7] != '-' or text[10] != 'T' or text[13] != ':' or text[16] != ':')
        return error.InvalidDate;
    var parts: Parts = .{
        .year = try digits(text[0..4]),
        .month = try digits(text[5..7]),
        .day = try digits(text[8..10]),
        .hour = try digits(text[11..13]),
        .minute = try digits(text[14..16]),
        .second = try digits(text[17..19]),
    };
    var zone: usize = 19;
    if (text[zone] == '.') {
        const start = zone + 1;
        zone = start;
        while (zone < text.len and std.ascii.isDigit(text[zone])) : (zone += 1) {}
        parts.millisecond = switch (zone - start) {
            1 => (try digits(text[start..zone])) * 100,
            2 => (try digits(text[start..zone])) * 10,
            3 => try digits(text[start..zone]),
            else => return error.InvalidDate,
        };
    }
    const local = try fromParts(parts);
    const suffix = text[zone..];
    if (std.mem.eql(u8, suffix, "Z")) return local;
    if (suffix.len != 6 or (suffix[0] != '+' and suffix[0] != '-') or suffix[3] != ':')
        return error.InvalidDate;
    const hour = try digits(suffix[1..3]);
    const minute = try digits(suffix[4..6]);
    if (hour > 23 or minute > 59) return error.InvalidDate;
    const offset = (hour * 60 + minute) * 60_000;
    const utc = if (suffix[0] == '+') local - offset else local + offset;
    _ = try toParts(utc);
    return utc;
}
