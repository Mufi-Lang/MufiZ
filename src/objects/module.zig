/// Module Object for MufiZ
/// Represents an imported module with its own namespace for constants and functions
const std = @import("std");
const Obj = @import("obj.zig").Obj;
const ObjType = @import("obj.zig").ObjType;
const value_h = @import("../value.zig");
const Value = value_h.Value;
const object_h = @import("../object.zig");
const ObjString = object_h.ObjString;

/// Module object that holds a namespace of constants and functions
pub const Module = struct {
    obj: Obj,
    name: *ObjString,
    members: std.StringHashMap(Value),
    allocator: std.mem.Allocator,

    /// Get a member from the module by name
    pub fn getMember(self: *Module, name: []const u8) ?Value {
        return self.members.get(name);
    }

    /// Set a member in the module
    pub fn setMember(self: *Module, name: []const u8, value: Value) !void {
        if (self.members.getPtr(name)) |existing| {
            existing.* = value;
            return;
        }
        const owned_name = try self.allocator.dupe(u8, name);
        errdefer self.allocator.free(owned_name);
        try self.members.put(owned_name, value);
    }

    /// Check if a member exists in the module
    pub fn hasMember(self: *Module, name: []const u8) bool {
        return self.members.contains(name);
    }

    /// Free the module's resources
    pub fn deinit(self: *Module) void {
        var names = self.members.keyIterator();
        while (names.next()) |name| self.allocator.free(name.*);
        self.members.deinit();
    }
};

pub const ObjModule = Module;
