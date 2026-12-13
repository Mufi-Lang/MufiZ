const std = @import("std");

/// Set by the CLI for the lifetime of one invocation. Library callers retain
/// stderr output unless they provide a writer.
pub threadlocal var writer: ?*std.Io.Writer = null;
pub threadlocal var write_failed = false;

pub fn print(comptime format: []const u8, args: anytype) void {
    if (writer) |destination| {
        destination.print(format, args) catch {
            write_failed = true;
        };
    } else {
        std.debug.print(format, args);
    }
}
