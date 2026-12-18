const std = @import("std");
const builtin = @import("builtin");
const features = @import("features");
const core = @import("../stdlib_core.zig");
const system = @import("../system.zig");
const object = @import("../object.zig");
const vm = @import("../vm.zig");
const Value = @import("../value.zig").Value;

const available = features.enable_fs and !features.sandbox and builtin.os.tag != .freestanding;
const text_limit = 8 * 1024 * 1024;

fn unavailable() Value {
    return core.diagnosticError(error.FilesystemUnavailable, "FILESYSTEM_UNAVAILABLE", "Filesystem operations are unavailable in this build.", .{});
}

fn validPath(path: []const u8) bool {
    return path.len > 0 and std.mem.indexOfScalar(u8, path, 0) == null;
}

fn badPath() Value {
    return core.diagnosticError(error.InvalidArgument, "INVALID_PATH", "Use a nonempty path without null bytes.", .{});
}

fn filesystemError(operation: []const u8, path: []const u8, err: anyerror) Value {
    return switch (err) {
        error.OutOfMemory => core.diagnosticError(error.OutOfMemory, "OUT_OF_MEMORY", "Could not allocate a filesystem result.", .{}),
        error.StreamTooLong => core.diagnosticError(error.FilesystemLimitExceeded, "FILESYSTEM_LIMIT_EXCEEDED", "File text exceeds the 8 MiB limit.", .{}),
        else => core.diagnosticError(error.FilesystemError, "FILESYSTEM_ERROR", "{s} failed for '{s}' ({s}).", .{ operation, path, @errorName(err) }),
    };
}

fn readText(_: i32, args: [*]Value) Value {
    if (comptime !available) return unavailable();
    const path = args[0].as_zstring();
    if (!validPath(path)) return badPath();
    const allocator = std.heap.page_allocator;
    const bytes = std.Io.Dir.cwd().readFileAlloc(system.global_io, path, allocator, .limited(text_limit + 1)) catch |err|
        return filesystemError("read_text", path, err);
    defer allocator.free(bytes);
    if (bytes.len > text_limit) return filesystemError("read_text", path, error.StreamTooLong);
    if (!std.unicode.utf8ValidateSlice(bytes))
        return core.diagnosticError(error.InvalidSource, "INVALID_FILE_TEXT", "File '{s}' does not contain valid UTF-8.", .{path});
    return Value.init_obj(@ptrCast(object.copyString(bytes.ptr, bytes.len)));
}

fn writeText(_: i32, args: [*]Value) Value {
    if (comptime !available) return unavailable();
    const path = args[0].as_zstring();
    if (!validPath(path)) return badPath();
    const bytes = args[1].as_zstring();
    if (bytes.len > text_limit) return filesystemError("write_text", path, error.StreamTooLong);
    if (!std.unicode.utf8ValidateSlice(bytes))
        return core.diagnosticError(error.InvalidArgument, "INVALID_FILE_TEXT", "write_text() expects valid UTF-8.", .{});
    const io = system.global_io;
    var file = std.Io.Dir.cwd().createFileAtomic(io, path, .{ .replace = true }) catch |err|
        return filesystemError("write_text", path, err);
    defer file.deinit(io);
    file.file.writeStreamingAll(io, bytes) catch |err| return filesystemError("write_text", path, err);
    file.replace(io) catch |err| return filesystemError("write_text", path, err);
    return Value.init_nil();
}

fn probe(comptime kind: ?std.Io.File.Kind) fn (i32, [*]Value) Value {
    return struct {
        fn call(_: i32, args: [*]Value) Value {
            if (comptime !available) return unavailable();
            const path = args[0].as_zstring();
            if (!validPath(path)) return badPath();
            const info = std.Io.Dir.cwd().statFile(system.global_io, path, .{}) catch |err| return switch (err) {
                error.FileNotFound, error.NotDir => Value.init_bool(false),
                else => filesystemError("stat", path, err),
            };
            return Value.init_bool(if (kind) |wanted| info.kind == wanted else true);
        }
    }.call;
}

fn makeDir(_: i32, args: [*]Value) Value {
    if (comptime !available) return unavailable();
    const path = args[0].as_zstring();
    if (!validPath(path)) return badPath();
    std.Io.Dir.cwd().createDirPath(system.global_io, path) catch |err| return filesystemError("make_dir", path, err);
    return Value.init_nil();
}

fn listDir(_: i32, args: [*]Value) Value {
    if (comptime !available) return unavailable();
    const path = args[0].as_zstring();
    if (!validPath(path)) return badPath();
    const io = system.global_io;
    var dir = std.Io.Dir.cwd().openDir(io, path, .{ .iterate = true }) catch |err| return filesystemError("list_dir", path, err);
    defer dir.close(io);
    const list = object.LinkedList.init();
    const result = Value.init_obj(@ptrCast(list));
    vm.push(result);
    defer _ = vm.pop();
    var entries = dir.iterate();
    while (entries.next(io) catch |err| return filesystemError("list_dir", path, err)) |entry| {
        list.push(Value.init_obj(@ptrCast(object.copyString(entry.name.ptr, entry.name.len))));
    }
    return result;
}

const Path = [_]core.ParamSpec{.{ .name = "path", .type = .string }};
const read_text = core.DefineFunction("read_text", "filesystem", "Read a UTF-8 file into a string (up to 8 MiB).", &Path, .string, &.{}, readText);
const write_text = core.DefineFunction("write_text", "filesystem", "Create or replace a UTF-8 file and return nil.", &(Path ++ [_]core.ParamSpec{.{ .name = "text", .type = .string }}), .nil, &.{}, writeText);
const exists = core.DefineFunction("exists", "filesystem", "Return whether a path exists.", &Path, .bool, &.{}, probe(null));
const is_file = core.DefineFunction("is_file", "filesystem", "Return whether a path is a regular file.", &Path, .bool, &.{}, probe(.file));
const is_dir = core.DefineFunction("is_dir", "filesystem", "Return whether a path is a directory.", &Path, .bool, &.{}, probe(.directory));
const make_dir = core.DefineFunction("make_dir", "filesystem", "Create a directory and missing parents, then return nil.", &Path, .nil, &.{}, makeDir);
const list_dir = core.DefineFunction("list_dir", "filesystem", "Return immediate child names as a linked list in filesystem order.", &Path, .object, &.{}, listDir);

fn string(bytes: []const u8) Value {
    return Value.init_obj(@ptrCast(object.copyString(bytes.ptr, bytes.len)));
}

fn putField(map: *object.HashTable, name: []const u8, value: Value) !void {
    vm.push(value);
    defer _ = vm.pop();
    if (!map.put(object.copyString(name.ptr, name.len), value)) return error.OutOfMemory;
}

fn statImpl(_: i32, args: [*]Value) Value {
    if (comptime !available) return unavailable();
    const path = args[0].as_zstring();
    if (!validPath(path)) return badPath();
    const info = std.Io.Dir.cwd().statFile(system.global_io, path, .{ .follow_symlinks = false }) catch |err|
        return filesystemError("stat", path, err);
    const map = object.HashTable.init();
    const result = Value.init_obj(@ptrCast(map));
    vm.push(result);
    defer _ = vm.pop();
    putField(map, "kind", string(switch (info.kind) {
        .sym_link => "symlink",
        else => @tagName(info.kind),
    })) catch |err| return filesystemError("stat", path, err);
    putField(map, "size", Value.init_double(@floatFromInt(info.size))) catch |err| return filesystemError("stat", path, err);
    putField(map, "mtime_ms", Value.init_double(@floatFromInt(info.mtime.toMilliseconds()))) catch |err| return filesystemError("stat", path, err);
    return result;
}

fn appendImpl(_: i32, args: [*]Value) Value {
    if (comptime !available) return unavailable();
    const path = args[0].as_zstring();
    if (!validPath(path)) return badPath();
    const bytes = args[1].as_zstring();
    if (bytes.len > text_limit) return filesystemError("append_text", path, error.StreamTooLong);
    if (!std.unicode.utf8ValidateSlice(bytes))
        return core.diagnosticError(error.InvalidArgument, "INVALID_FILE_TEXT", "append_text() expects valid UTF-8.", .{});
    const io = system.global_io;
    const file = std.Io.Dir.cwd().createFile(io, path, .{
        .truncate = false,
        .lock = if (builtin.os.tag == .wasi) .none else .exclusive,
    }) catch |err| return filesystemError("append_text", path, err);
    defer file.close(io);
    const length = file.length(io) catch |err| return filesystemError("append_text", path, err);
    var writer = file.writer(io, &.{});
    writer.seekTo(length) catch |err| return filesystemError("append_text", path, err);
    writer.interface.writeAll(bytes) catch |err| {
        file.setLength(io, length) catch |rollback| return filesystemError("append_text rollback", path, rollback);
        return filesystemError("append_text", path, err);
    };
    return Value.init_nil();
}

fn copyImpl(argc: i32, args: [*]Value) Value {
    if (comptime !available) return unavailable();
    const source = args[0].as_zstring();
    const destination = args[1].as_zstring();
    if (!validPath(source) or !validPath(destination)) return badPath();
    const dir = std.Io.Dir.cwd();
    dir.copyFile(source, dir, destination, system.global_io, .{
        .replace = argc == 3 and args[2].as_bool(),
    }) catch |err| return filesystemError("copy_file", destination, err);
    return Value.init_nil();
}

fn renameImpl(_: i32, args: [*]Value) Value {
    if (comptime !available) return unavailable();
    const source = args[0].as_zstring();
    const destination = args[1].as_zstring();
    if (!validPath(source) or !validPath(destination)) return badPath();
    const dir = std.Io.Dir.cwd();
    dir.rename(source, dir, destination, system.global_io) catch |err|
        return filesystemError("rename", destination, err);
    return Value.init_nil();
}

fn remove(comptime directory: bool) fn (i32, [*]Value) Value {
    return struct {
        fn call(_: i32, args: [*]Value) Value {
            if (comptime !available) return unavailable();
            const path = args[0].as_zstring();
            if (!validPath(path)) return badPath();
            const dir = std.Io.Dir.cwd();
            if (directory) {
                dir.deleteDir(system.global_io, path) catch |err| return filesystemError("remove_dir", path, err);
            } else {
                dir.deleteFile(system.global_io, path) catch |err| return filesystemError("remove_file", path, err);
            }
            return Value.init_nil();
        }
    }.call;
}

fn appendTree(dir: std.Io.Dir, io: std.Io, list: *object.LinkedList, prefix: *std.ArrayList(u8), depth: usize) !void {
    if (depth >= 128) return error.DirectoryDepthLimit;
    const allocator = std.heap.page_allocator;
    var entries = dir.iterate();
    while (try entries.next(io)) |entry| {
        const parent_len = prefix.items.len;
        defer prefix.shrinkRetainingCapacity(parent_len);
        if (parent_len != 0) try prefix.append(allocator, std.fs.path.sep);
        try prefix.appendSlice(allocator, entry.name);
        list.push(string(prefix.items));
        if (entry.kind == .directory) {
            const child = try dir.openDir(io, entry.name, .{ .iterate = true, .follow_symlinks = false });
            defer child.close(io);
            if ((try child.stat(io)).kind == .directory)
                try appendTree(child, io, list, prefix, depth + 1);
        }
    }
}

fn walkImpl(_: i32, args: [*]Value) Value {
    if (comptime !available) return unavailable();
    const path = args[0].as_zstring();
    if (!validPath(path)) return badPath();
    const io = system.global_io;
    const dir = std.Io.Dir.cwd().openDir(io, path, .{ .iterate = true, .follow_symlinks = false }) catch |err|
        return filesystemError("walk_dir", path, err);
    defer dir.close(io);
    const info = dir.stat(io) catch |err| return filesystemError("walk_dir", path, err);
    if (info.kind != .directory) return filesystemError("walk_dir", path, error.NotDir);
    const list = object.LinkedList.init();
    const result = Value.init_obj(@ptrCast(list));
    vm.push(result);
    defer _ = vm.pop();
    var prefix: std.ArrayList(u8) = .empty;
    defer prefix.deinit(std.heap.page_allocator);
    appendTree(dir, io, list, &prefix, 0) catch |err| return filesystemError("walk_dir", path, err);
    return result;
}

fn tempImpl(argc: i32, args: [*]Value) Value {
    if (comptime !available) return unavailable();
    const parent = if (argc == 1) args[0].as_zstring() else ".";
    if (!validPath(parent)) return badPath();
    const io = system.global_io;
    const dir = std.Io.Dir.cwd().openDir(io, parent, .{}) catch |err| return filesystemError("temp_dir", parent, err);
    defer dir.close(io);
    const allocator = std.heap.page_allocator;
    for (0..8) |_| {
        var random: [16]u8 = undefined;
        io.randomSecure(&random) catch |err| return filesystemError("temp_dir", parent, err);
        const hex = std.fmt.bytesToHex(random, .lower);
        const name = "mufi-" ++ hex;
        const path = std.fs.path.join(allocator, &.{ parent, name }) catch |err|
            return filesystemError("temp_dir", parent, err);
        defer allocator.free(path);
        dir.createDir(io, name, if (builtin.os.tag == .windows or builtin.os.tag == .wasi) .default_dir else @fromBackingInt(@intCast(0o700))) catch |err| {
            if (err == error.PathAlreadyExists) continue;
            return filesystemError("temp_dir", parent, err);
        };
        return string(path);
    }
    return filesystemError("temp_dir", parent, error.PathAlreadyExists);
}

const SourceDestination = [_]core.ParamSpec{
    .{ .name = "source", .type = .string },
    .{ .name = "destination", .type = .string },
};
const stat = core.DefineFunction("stat", "filesystem", "Return kind, size in bytes, and mtime_ms without following the final symlink.", &Path, .object, &.{}, statImpl);
const append_text = core.DefineFunction("append_text", "filesystem", "Append UTF-8 text to a file, creating it if needed.", &(Path ++ [_]core.ParamSpec{.{ .name = "text", .type = .string }}), .nil, &.{}, appendImpl);
const copy_file = core.DefineFunction("copy_file", "filesystem", "Copy a file. Replacement requires overwrite=true.", &(SourceDestination ++ [_]core.ParamSpec{.{ .name = "overwrite", .type = .bool, .optional = true }}), .nil, &.{}, copyImpl);
const rename = core.DefineFunction("rename", "filesystem", "Move or rename a path on the same filesystem, replacing an existing destination when supported.", &SourceDestination, .nil, &.{}, renameImpl);
const remove_file = core.DefineFunction("remove_file", "filesystem", "Remove a file and return nil.", &Path, .nil, &.{}, remove(false));
const remove_dir = core.DefineFunction("remove_dir", "filesystem", "Remove an empty directory and return nil.", &Path, .nil, &.{}, remove(true));
const walk_dir = core.DefineFunction("walk_dir", "filesystem", "List relative descendant paths without following symbolic links.", &Path, .object, &.{}, walkImpl);
const temp_dir = core.DefineFunction("temp_dir", "filesystem", "Create a unique directory under a parent (working directory by default).", &.{
    .{ .name = "parent", .type = .string, .optional = true },
}, .string, &.{}, tempImpl);

pub fn register() !void {
    try core.getGlobalRegistry().registerExports("filesystem", .{
        read_text, write_text,  exists,    is_file, is_dir,      make_dir,   list_dir,
        stat,      append_text, copy_file, rename,  remove_file, remove_dir, walk_dir,
        temp_dir,
    });
}
