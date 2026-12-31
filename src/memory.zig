//! Stop-the-world tracing collector. Collection runs only at VM safe points.
const std = @import("std");
const print = std.debug.print;
const debug_opts = @import("debug");
const profile = @import("gc_profile.zig");
const chunk_h = @import("chunk.zig");
const mem_utils = @import("mem_utils.zig");
const object_h = @import("object.zig");
const Obj = object_h.Obj;
const Node = object_h.Node;
const ObjHashTable = object_h.ObjHashTable;
const table_h = @import("table.zig");
const markTable = table_h.markTable;
const freeTable = table_h.freeTable;
const value_h = @import("value.zig");
const Value = value_h.Value;
const vm_h = @import("vm.zig");

const minimum_budget = 1024 * 1024;
pub const default_growth_percent: u16 = 50;

pub const Collector = struct {
    gray_head: ?*Obj = null,
    requested: bool = false,
    collecting: bool = false,
    allocated_since_collection: usize = 0,
    budget: usize = minimum_budget,
    live_bytes: usize = 0,
    growth_percent: u16 = default_growth_percent,
    objects: usize = 0,
    collections: usize = 0,
    reclaimed: usize = 0,
};

fn allocationBudget(live_bytes: usize, growth_percent: u16) usize {
    const allowance = @as(u128, live_bytes) * growth_percent / 100;
    return @max(minimum_budget, @as(usize, @intCast(@min(allowance, std.math.maxInt(usize)))));
}

pub fn setGrowthPercent(percent: u16) void {
    const gc = &vm_h.vm.gc;
    gc.growth_percent = percent;
    gc.budget = allocationBudget(gc.live_bytes, percent);
    gc.requested = gc.requested or gc.allocated_since_collection >= gc.budget;
}

pub fn linkObject(object: *Obj, size: usize) void {
    object.next = vm_h.vm.objects;
    vm_h.vm.objects = object;
    vm_h.vm.gc.objects += 1;
    noteAllocation(size);
}

/// Allocation may happen while Zig temporaries hold objects. Defer tracing to a safe point.
pub fn noteAllocation(size: usize) void {
    const gc = &vm_h.vm.gc;
    gc.allocated_since_collection +|= size;
    gc.requested = gc.requested or debug_opts.stress_gc or gc.allocated_since_collection >= gc.budget;
}

pub inline fn collectIfRequested() void {
    if (vm_h.vm.gc.requested) collectGarbage();
}

pub fn markObject(object: ?*Obj) void {
    const obj = object orelse return;
    if (obj.isMarked) return;
    obj.isMarked = true;
    obj.gray_next = vm_h.vm.gc.gray_head;
    vm_h.vm.gc.gray_head = obj;
}

pub fn markValue(value: Value) void {
    if (value.type == .VAL_OBJ) markObject(value.as.obj);
}

fn markRoots() void {
    const vm = &vm_h.vm;
    for (vm.stack[0..vm.stackTop]) |value| markValue(value);
    for (vm.frames[0..@intCast(vm.frameCount)]) |frame| markObject(&frame.closure.obj);

    markTable(&vm.globals);
    markTable(&vm.globalConstants);
    markTable(&vm.publicGlobals);
    markTable(&vm.globalNames);
    for (vm.globalValues[0..vm.globalCount]) |value| markValue(value);
    if (vm.initString) |name| markObject(&name.obj);
    if (vm.empty_string) |empty| markObject(&empty.obj);

    var upvalue = vm.openUpvalues;
    while (upvalue) |open| : (upvalue = open.next) markObject(&open.obj);

    if (@import("module_registry.zig").last_import_globals) |globals| {
        var values = globals.valueIterator();
        while (values.next()) |value| markValue(value.*);
    }
}

/// Call with all live objects visible to the VM. The gray stack is intrusive so
/// tracing can finish even when the allocator cannot supply more memory.
pub fn collectGarbage() void {
    const gc = &vm_h.vm.gc;
    if (gc.collecting) return;
    gc.collecting = true;
    defer gc.collecting = false;

    const profiling = profile.active();
    const heap_before = if (profiling) heapFootprint() else undefined;
    const bytes_before = if (profiling) profile.memory().runtime.current else 0;
    const allocation_debt = gc.allocated_since_collection;
    const roots_start = if (profiling) profile.now() else 0;
    markRoots();
    const trace_start = if (profiling) profile.now() else 0;
    while (gc.gray_head) |obj| {
        gc.gray_head = obj.gray_next;
        obj.gray_next = null;
        blackenObject(obj);
    }
    const sweep_start = if (profiling) profile.now() else 0;
    // The intern table is weak. Remove dead entries while their keys are valid.
    table_h.tableRemoveWhite(&vm_h.vm.strings);

    const before = gc.objects;
    var survivors: HeapFootprint = .{};
    var link = &vm_h.vm.objects;
    while (link.*) |obj| {
        if (obj.isMarked) {
            survivors.addObject(obj);
            obj.isMarked = false;
            link = &obj.next;
        } else {
            link.* = obj.next;
            freeObject(obj);
            gc.objects -= 1;
        }
    }
    const end = if (profiling) profile.now() else 0;
    gc.collections +|= 1;
    gc.reclaimed +|= before - gc.objects;
    gc.allocated_since_collection = 0;
    survivors.total();
    gc.live_bytes = survivors.total_bytes;
    gc.budget = allocationBudget(gc.live_bytes, gc.growth_percent);
    gc.requested = false;
    if (debug_opts.log_gc) print("GC: {d} reclaimed, {d} live\n", .{ before - gc.objects, gc.objects });
    if (profiling) {
        const heap_after = survivors;
        var trace_counts: TraceCounts = .{};
        var live = vm_h.vm.objects;
        while (live) |obj| : (live = obj.next) trace_counts.count(obj);
        const measured = profile.memory();
        profile.write(.{
            .kind = "collection",
            .index = gc.collections,
            .objects_reclaimed = before - gc.objects,
            .objects_live = gc.objects,
            .allocation_debt_bytes = allocation_debt,
            .next_budget_bytes = gc.budget,
            .next_heap_target_bytes = gc.live_bytes +| gc.budget,
            .growth_percent = gc.growth_percent,
            .heap_before = heap_before,
            .heap_after = heap_after,
            .managed_reclaimed_bytes = heap_before.total_bytes -| heap_after.total_bytes,
            .allocator_before_bytes = bytes_before,
            .memory = measured,
            .root_ns = profile.elapsed(roots_start, trace_start),
            .trace_ns = profile.elapsed(trace_start, sweep_start),
            .trace_counts = trace_counts,
            .sweep_ns = profile.elapsed(sweep_start, end),
            .pause_ns = profile.elapsed(roots_start, end),
        });
    }
}

const TraceCounts = struct {
    objects: usize = 0,
    small_objects: usize = 0,
    small_reference_objects: usize = 0,
    pointer_free_objects: usize = 0,

    fn count(self: *TraceCounts, obj: *const Obj) void {
        self.objects += 1;
        const pointer_free = switch (obj.type) {
            .OBJ_NATIVE, .OBJ_STRING, .OBJ_RANGE, .OBJ_SYMBOL => true,
            .OBJ_TENSOR => blk: {
                const tensor: *const object_h.Tensor = @ptrCast(@alignCast(obj));
                break :blk tensor.view_owner == null;
            },
            else => false,
        };
        if (pointer_free) self.pointer_free_objects += 1;
        // This threshold covers the common string, closure and collection headers.
        if (objectBytes(obj.type) <= 128) {
            self.small_objects += 1;
            if (!pointer_free) self.small_reference_objects += 1;
        }
    }
};

fn objectBytes(kind: object_h.ObjType) usize {
    return switch (kind) {
        .OBJ_BOUND_METHOD => @sizeOf(object_h.ObjBoundMethod),
        .OBJ_CLASS => @sizeOf(object_h.ObjClass),
        .OBJ_CLOSURE => @sizeOf(object_h.ObjClosure),
        .OBJ_FUNCTION => @sizeOf(object_h.ObjFunction),
        .OBJ_INSTANCE => @sizeOf(object_h.ObjInstance),
        .OBJ_NATIVE => @sizeOf(object_h.ObjNative),
        .OBJ_STRING => @sizeOf(object_h.ObjString),
        .OBJ_UPVALUE => @sizeOf(object_h.ObjUpvalue),
        .OBJ_LINKED_LIST => @sizeOf(object_h.LinkedList),
        .OBJ_HASH_TABLE => @sizeOf(ObjHashTable),
        .OBJ_RANGE => @sizeOf(object_h.ObjRange),
        .OBJ_PAIR => @sizeOf(object_h.ObjPair),
        .OBJ_MODULE => @sizeOf(object_h.ObjModule),
        .OBJ_SYMBOL => @sizeOf(object_h.ObjSymbol),
        .OBJ_TENSOR => @sizeOf(object_h.Tensor),
    };
}

pub const HeapFootprint = struct {
    objects_bytes: usize = 0,
    string_bytes: usize = 0,
    array_data_bytes: usize = 0,
    array_metadata_bytes: usize = 0,
    collection_nodes_bytes: usize = 0,
    tables_estimated_bytes: usize = 0,
    bytecode_bytes: usize = 0,
    closure_slots_bytes: usize = 0,
    total_bytes: usize = 0,

    fn addObject(self: *HeapFootprint, obj: *const Obj) void {
        self.objects_bytes +|= objectBytes(obj.type);
        switch (obj.type) {
            .OBJ_STRING => {
                const string: *const object_h.ObjString = @ptrCast(@alignCast(obj));
                self.string_bytes +|= string.allocation_len;
            },
            .OBJ_TENSOR => {
                const array: *const object_h.Tensor = @ptrCast(@alignCast(obj));
                self.array_metadata_bytes +|= (array.shape.len + array.stride.len) * @sizeOf(usize);
                if (array.view_owner == null)
                    self.array_data_bytes +|= (array.growable_buffer orelse array.data).len * @sizeOf(f64) +
                        array.mask_data.len * @sizeOf(bool);
            },
            .OBJ_LINKED_LIST => {
                const list: *const object_h.LinkedList = @ptrCast(@alignCast(obj));
                self.collection_nodes_bytes +|= @as(usize, @intCast(list.count)) * @sizeOf(Node);
            },
            .OBJ_HASH_TABLE => {
                const table: *const ObjHashTable = @ptrCast(@alignCast(obj));
                self.tables_estimated_bytes +|= hashTableEstimate(*object_h.ObjString, Value, table.map.capacity());
            },
            .OBJ_CLASS => {
                const class: *const object_h.ObjClass = @ptrCast(@alignCast(obj));
                self.tables_estimated_bytes +|= plainTableBytes(class.methods);
            },
            .OBJ_INSTANCE => {
                const instance: *const object_h.ObjInstance = @ptrCast(@alignCast(obj));
                self.tables_estimated_bytes +|= plainTableBytes(instance.fields);
            },
            .OBJ_MODULE => {
                const module: *const object_h.ObjModule = @ptrCast(@alignCast(obj));
                self.tables_estimated_bytes +|= hashTableEstimate([]const u8, Value, module.members.capacity());
                var names = module.members.keyIterator();
                while (names.next()) |name| self.tables_estimated_bytes +|= name.len;
            },
            .OBJ_FUNCTION => {
                const function: *const object_h.ObjFunction = @ptrCast(@alignCast(obj));
                const chunk = &function.chunk;
                self.bytecode_bytes +|= @as(usize, @intCast(chunk.capacity)) * (@sizeOf(u8) + @sizeOf(i32)) +
                    @as(usize, @intCast(chunk.constants.capacity)) * @sizeOf(Value) +
                    chunk.name_hints.capacity * @sizeOf(chunk_h.NameHint);
                for (chunk.name_hints.items) |hint| {
                    if (hint.candidate) |candidate| self.bytecode_bytes +|= candidate.len;
                }
                if (chunk.inline_caches) |caches|
                    self.tables_estimated_bytes +|= hashTableEstimate(usize, chunk_h.InlineCache, caches.capacity());
            },
            .OBJ_CLOSURE => {
                const closure: *const object_h.ObjClosure = @ptrCast(@alignCast(obj));
                self.closure_slots_bytes +|= @as(usize, @intCast(closure.upvalueCount)) * @sizeOf(?*object_h.ObjUpvalue);
            },
            else => {},
        }
    }

    fn total(self: *HeapFootprint) void {
        self.total_bytes = self.objects_bytes +| self.string_bytes +| self.array_data_bytes +|
            self.array_metadata_bytes +| self.collection_nodes_bytes +| self.tables_estimated_bytes +|
            self.bytecode_bytes +| self.closure_slots_bytes;
    }
};

fn plainTableBytes(table: table_h.Table) usize {
    return table.capacity * @sizeOf(table_h.Entry);
}

// HashMap capacity includes empty slots. Count its key/value storage and one
// metadata byte per slot. The private header and alignment padding are outside this estimate.
fn hashTableEstimate(comptime K: type, comptime V: type, capacity: usize) usize {
    return capacity * (1 + @sizeOf(K) + @sizeOf(V));
}

pub fn heapFootprint() HeapFootprint {
    var stats: HeapFootprint = .{};
    var current = vm_h.vm.objects;
    while (current) |obj| : (current = obj.next) stats.addObject(obj);
    stats.total();
    return stats;
}

pub fn writeProfileSummary() void {
    if (!profile.active()) return;
    const vm = &vm_h.vm;
    profile.write(.{
        .kind = "summary",
        .collections = vm.gc.collections,
        .objects_reclaimed = vm.gc.reclaimed,
        .resident_objects = vm.gc.objects,
        .resident_heap = heapFootprint(),
        .last_live_bytes = vm.gc.live_bytes,
        .next_budget_bytes = vm.gc.budget,
        .next_heap_target_bytes = vm.gc.live_bytes +| vm.gc.budget,
        .growth_percent = vm.gc.growth_percent,
        .vm_storage_bytes = @sizeOf(vm_h.VM) + vm.frames.len * @sizeOf(vm_h.CallFrame) +
            vm.globalValues.len * @sizeOf(Value) + plainTableBytes(vm.globals) + plainTableBytes(vm.globalNames) +
            plainTableBytes(vm.globalConstants) + plainTableBytes(vm.publicGlobals) + plainTableBytes(vm.strings),
        .memory = profile.memory(),
    });
}

pub fn freeObjects() void {
    while (vm_h.vm.objects) |object| {
        vm_h.vm.objects = object.next;
        freeObject(object);
    }
    vm_h.vm.gc = .{};
}

pub fn freeObject(object: *Obj) void {
    if (debug_opts.log_gc) print("{p} free type {any}\n", .{ @as(*anyopaque, @ptrCast(object)), object.*.type });

    switch (object.*.type) {
        .OBJ_BOUND_METHOD => {
            const allocator = mem_utils.getAllocator();
            const bound_method_slice = @as([*]u8, @ptrCast(object))[0..@sizeOf(object_h.ObjBoundMethod)];
            mem_utils.free(allocator, bound_method_slice);
        },
        .OBJ_CLASS => {
            const klass: *object_h.ObjClass = @ptrCast(object);
            freeTable(&klass.*.methods);
            const allocator = mem_utils.getAllocator();
            const class_slice = @as([*]u8, @ptrCast(object))[0..@sizeOf(object_h.ObjClass)];
            mem_utils.free(allocator, class_slice);
        },
        .OBJ_CLOSURE => {
            const closure: *object_h.ObjClosure = @ptrCast(@alignCast(object));
            const allocator = mem_utils.getAllocator();
            if (closure.*.upvalues) |upvalues| {
                const upvalues_slice = @as([*]u8, @ptrCast(upvalues))[0..@intCast(@sizeOf(?*object_h.ObjUpvalue) *% closure.*.upvalueCount)];
                mem_utils.free(allocator, upvalues_slice);
            }
            const closure_slice = @as([*]u8, @ptrCast(object))[0..@sizeOf(object_h.ObjClosure)];
            mem_utils.free(allocator, closure_slice);
        },
        .OBJ_FUNCTION => {
            const function: *object_h.ObjFunction = @ptrCast(@alignCast(object));

            chunk_h.freeChunk(&function.*.chunk);
            const allocator = mem_utils.getAllocator();
            const function_slice = @as([*]u8, @ptrCast(object))[0..@sizeOf(object_h.ObjFunction)];
            mem_utils.free(allocator, function_slice);
        },
        .OBJ_INSTANCE => {
            const instance: *object_h.ObjInstance = @ptrCast(@alignCast(object));
            freeTable(&instance.*.fields);
            const allocator = mem_utils.getAllocator();
            const instance_slice = @as([*]u8, @ptrCast(object))[0..@sizeOf(object_h.ObjInstance)];
            mem_utils.free(allocator, instance_slice);
        },
        .OBJ_NATIVE => {
            const allocator = mem_utils.getAllocator();
            const native_slice = @as([*]u8, @ptrCast(object))[0..@sizeOf(object_h.ObjNative)];
            mem_utils.free(allocator, native_slice);
        },
        .OBJ_STRING => {
            const string: *object_h.ObjString = @ptrCast(@alignCast(object));

            if (string.allocation_len > 0) {
                string.chars_allocator.free(string.chars.ptr[0..string.allocation_len]);
            }

            // The string object itself is always allocated with GPA via allocateObject
            const allocator = mem_utils.getAllocator();
            const string_slice = @as([*]u8, @ptrCast(object))[0..@sizeOf(object_h.ObjString)];
            mem_utils.free(allocator, string_slice);
        },
        .OBJ_UPVALUE => {
            const allocator = mem_utils.getAllocator();
            const upvalue_slice = @as([*]u8, @ptrCast(object))[0..@sizeOf(object_h.ObjUpvalue)];
            mem_utils.free(allocator, upvalue_slice);
        },

        .OBJ_LINKED_LIST => {
            const linkedList: *object_h.LinkedList = @ptrCast(@alignCast(object));
            object_h.LinkedList.deinit(linkedList);
        },
        .OBJ_HASH_TABLE => {
            const hashTable: *ObjHashTable = @ptrCast(@alignCast(object));

            ObjHashTable.deinit(hashTable);
        },
        .OBJ_RANGE => {
            const allocator = mem_utils.getAllocator();
            const range_slice = @as([*]u8, @ptrCast(object))[0..@sizeOf(object_h.ObjRange)];
            mem_utils.free(allocator, range_slice);
        },
        .OBJ_PAIR => {
            const allocator = mem_utils.getAllocator();
            const pair_slice = @as([*]u8, @ptrCast(object))[0..@sizeOf(object_h.ObjPair)];
            mem_utils.free(allocator, pair_slice);
        },
        .OBJ_MODULE => {
            const module: *object_h.ObjModule = @ptrCast(@alignCast(object));
            module.deinit();
            const allocator = mem_utils.getAllocator();
            const module_slice = @as([*]u8, @ptrCast(object))[0..@sizeOf(object_h.ObjModule)];
            mem_utils.free(allocator, module_slice);
        },
        .OBJ_SYMBOL => {
            const allocator = mem_utils.getAllocator();
            const sym: *object_h.ObjSymbol = @ptrCast(@alignCast(object));
            sym.expr.deinit();
            const symbol_slice = @as([*]u8, @ptrCast(object))[0..@sizeOf(object_h.ObjSymbol)];
            mem_utils.free(allocator, symbol_slice);
        },
        .OBJ_TENSOR => {
            const tensor: *object_h.Tensor = @ptrCast(@alignCast(object));
            tensor.deinit();
        },
    }
}

pub fn blackenObject(object: *Obj) void {
    switch (object.*.type) {
        .OBJ_BOUND_METHOD => {
            const bound: *object_h.ObjBoundMethod = @ptrCast(@alignCast(object));
            markValue(bound.*.receiver);
            if (bound.method == .closure) markObject(@ptrCast(@alignCast(bound.method.closure)));
        },
        .OBJ_RANGE => {
            // ObjRange has no GC-managed fields to mark
        },
        .OBJ_CLASS => {
            const klass: *object_h.ObjClass = @ptrCast(@alignCast(object));
            markObject(@ptrCast(@alignCast(klass.*.name)));
            markTable(&klass.methods);
            if (klass.superclass) |parent| markObject(&parent.obj);
        },
        .OBJ_CLOSURE => {
            const closure: *object_h.ObjClosure = @ptrCast(@alignCast(object));
            markObject(@ptrCast(@alignCast(closure.*.function)));
            for (0..@intCast(closure.*.upvalueCount)) |i| {
                if (closure.upvalues.?[i]) |upvalue| {
                    markObject(@ptrCast(@alignCast(upvalue)));
                }
            }
        },
        .OBJ_FUNCTION => {
            const function: *object_h.ObjFunction = @ptrCast(@alignCast(object));
            markObject(@ptrCast(@alignCast(function.*.name)));
            if (function.source_file) |file| markObject(&file.obj);
            markArray(&function.chunk.constants);
        },
        .OBJ_INSTANCE => {
            const instance: *object_h.ObjInstance = @ptrCast(@alignCast(object));
            markObject(@ptrCast(@alignCast(instance.*.klass)));
            markTable(&instance.*.fields);
        },
        .OBJ_UPVALUE => {
            markValue(@as(*object_h.ObjUpvalue, @ptrCast(@alignCast(object))).*.closed);
        },

        .OBJ_LINKED_LIST => {
            const linkedList: *object_h.LinkedList = @ptrCast(@alignCast(object));
            var current: ?*Node = linkedList.head;
            while (current) |node| {
                markValue(node.data);
                current = node.next;
            }
        },
        .OBJ_HASH_TABLE => {
            const hashTable: *ObjHashTable = @ptrCast(@alignCast(object));
            markHashMap(hashTable);
        },
        .OBJ_PAIR => {
            const pair: *object_h.ObjPair = @ptrCast(@alignCast(object));
            markValue(pair.key);
            markValue(pair.value);
        },
        .OBJ_MODULE => {
            const module: *object_h.ObjModule = @ptrCast(@alignCast(object));
            // Mark the module name
            markObject(@ptrCast(@alignCast(module.name)));
            // Mark all values in the module's members HashMap
            var iterator = module.members.iterator();
            while (iterator.next()) |entry| {
                markValue(entry.value_ptr.*);
            }
        },
        .OBJ_SYMBOL => {},
        .OBJ_TENSOR => {
            const tensor: *object_h.Tensor = @ptrCast(@alignCast(object));
            if (tensor.view_owner) |owner| markObject(@ptrCast(owner));
        },

        .OBJ_NATIVE, .OBJ_STRING => {},
    }
}

/// Mark all entries in a std.HashMap-based hash table
pub fn markHashMap(hashTable: *ObjHashTable) void {
    // Get iterator from the std.HashMap
    var iterator = hashTable.map.iterator();

    // Mark each key and value
    while (iterator.next()) |entry| {
        // Mark the key (ObjString)
        markObject(@ptrCast(entry.key_ptr.*));

        // Mark the value if it contains objects
        markValue(entry.value_ptr.*);
    }
}

pub fn markArray(array: *value_h.ValueArray) void {
    for (0..@intCast(array.*.count)) |i| {
        markValue(array.*.values[i]);
    }
}

test "allocation budget grows from surviving bytes with a minimum and saturation" {
    try std.testing.expectEqual(minimum_budget, allocationBudget(0, 100));
    try std.testing.expectEqual(2 * minimum_budget, allocationBudget(4 * minimum_budget, 50));
    try std.testing.expectEqual(4 * minimum_budget, allocationBudget(4 * minimum_budget, 100));
    try std.testing.expectEqual(minimum_budget, allocationBudget(4 * minimum_budget, 0));
    try std.testing.expectEqual(std.math.maxInt(usize) / 2, allocationBudget(std.math.maxInt(usize), 50));
    try std.testing.expectEqual(std.math.maxInt(usize), allocationBudget(std.math.maxInt(usize), 1000));
}

test "trace census distinguishes pointer-free headers from reference-bearing headers" {
    const string: Obj = .{ .type = .OBJ_STRING };
    const list: Obj = .{ .type = .OBJ_LINKED_LIST };
    var census: TraceCounts = .{};
    census.count(&string);
    census.count(&list);
    try std.testing.expectEqual(@as(usize, 2), census.objects);
    try std.testing.expectEqual(@as(usize, 2), census.small_objects);
    try std.testing.expectEqual(@as(usize, 1), census.small_reference_objects);
    try std.testing.expectEqual(@as(usize, 1), census.pointer_free_objects);
}
