const std = @import("std");
const docgen = @import("docgen.zig");
const stdlib = @import("stdlib_main.zig");
const core = @import("stdlib_core.zig");
const system = @import("system.zig");

pub fn main(init: std.process.Init) !void {
    system.global_io = init.io;
    const allocator = init.arena.allocator();
    var args = try std.process.Args.Iterator.initAllocator(init.minimal.args, allocator);
    defer args.deinit();
    _ = args.next();
    const destination = args.next() orelse return error.MissingDocumentationDirectory;
    if (args.next() != null) return error.UnexpectedDocumentationArgument;

    const registry = core.getGlobalRegistry();
    defer registry.deinit();
    try stdlib.initializeStdlib();

    var docs = try docgen.DocGenerator.init(allocator, "Mufi Standard Library", destination);
    defer docs.deinit();
    docs.index_description = "Functions and modules available to Mufi programs";

    var modules: std.StringArrayHashMapUnmanaged(std.ArrayList(docgen.FunctionDoc)) = .empty;
    for (registry.functions.items) |function| {
        const entry = try modules.getOrPut(allocator, function.module);
        if (!entry.found_existing) entry.value_ptr.* = .empty;

        const parameters = try allocator.alloc([]const u8, function.params.len);
        for (parameters, function.params) |*label, parameter| {
            label.* = try std.fmt.allocPrint(allocator, "{s}{s}: {s}{s}", .{
                parameter.name,
                if (parameter.optional) "?" else "",
                parameter.type.toString(),
                if (parameter.variadic) "..." else "",
            });
        }

        var description: std.Io.Writer.Allocating = .init(allocator);
        try description.writer.writeAll(function.description);
        if (function.examples.len != 0) {
            // Registry examples include placeholders and expected results.
            try description.writer.writeAll("\n\n# Examples\n\n```text\n");
            for (function.examples) |example| try description.writer.print("{s}\n", .{example});
            try description.writer.writeAll("```");
        }

        try entry.value_ptr.append(allocator, .{
            .name = try allocator.dupe(u8, function.name),
            .params = parameters,
            .return_type = try allocator.dupe(u8, function.return_type.toString()),
            .doc_comment = try description.toOwnedSlice(),
            .line = 0,
            .is_pub = true,
            .allocator = allocator,
        });
    }

    for (modules.keys(), modules.values()) |name, *functions| {
        std.mem.sort(docgen.FunctionDoc, functions.items, {}, functionLessThan);
        try docs.modules.append(allocator, .{
            .name = try allocator.dupe(u8, name),
            .path = try allocator.dupe(u8, name),
            .doc_comment = if (std.mem.eql(u8, name, "core"))
                try allocator.dupe(u8, "Core functions are available without an import.")
            else
                try std.fmt.allocPrint(allocator, "Import this module with `import {s};`.", .{name}),
            .functions = try functions.toOwnedSlice(allocator),
            .classes = &.{},
            .allocator = allocator,
        });
    }
    std.mem.sort(docgen.ModuleDoc, docs.modules.items, {}, moduleLessThan);
    try docs.generate(null, null);
}

fn functionLessThan(_: void, left: docgen.FunctionDoc, right: docgen.FunctionDoc) bool {
    return std.mem.lessThan(u8, left.name, right.name);
}

fn moduleLessThan(_: void, left: docgen.ModuleDoc, right: docgen.ModuleDoc) bool {
    return std.mem.lessThan(u8, left.name, right.name);
}
