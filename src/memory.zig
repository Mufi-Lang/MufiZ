/// MufiZ Memory Management and Garbage Collection Module
/// This module implements the garbage collector for the MufiZ VM.
/// It provides:
/// - Generational garbage collection (young, middle, old generations)
/// - Mark-and-sweep algorithm
/// - Cycle detection for circular references
/// - Memory pressure monitoring
/// - Incremental collection support
const std = @import("std");
const system = @import("system.zig");
const print = std.debug.print;
const exit = std.process.exit;

const debug_opts = @import("debug");

const chunk_h = @import("chunk.zig");
const mem_utils = @import("mem_utils.zig");
const object_h = @import("object.zig");
const Obj = object_h.Obj;
const Node = object_h.Node;
const ObjHashTable = object_h.ObjHashTable;
const ObjMatrix = object_h.ObjMatrix;
const fvec = @import("objects/fvec.zig");
const __obj = @import("objects/obj.zig");
const table_h = @import("table.zig");
const markTable = table_h.markTable;
const freeTable = table_h.freeTable;
const value_h = @import("value.zig");
const Value = value_h.Value;
const vm_h = @import("vm.zig");

pub const GC_HEAP_GROW_FACTOR = 2;

pub const GCState = enum(i32) {
    GC_IDLE = 0,
    GC_MARK_ROOTS = 1,
    GC_TRACING = 2,
    GC_SWEEPING = 3,
};

pub const GCData = struct {
    state: GCState = .GC_IDLE,
    rootIndex: usize = 0,
    sweepingObject: ?*Obj = null,

    // Generational GC data
    youngGen: ObjectList = .{},
    middleGen: ObjectList = .{},
    oldGen: ObjectList = .{},

    // Cycle detection
    cycleRoots: ObjectList = .{},

    // Collection counters
    youngCollections: u32 = 0,
    middleCollections: u32 = 0,
    oldCollections: u32 = 0,
};

pub const ObjectList = struct {
    head: ?*Obj = null,
    count: usize = 0,

    pub fn add(self: *ObjectList, obj: *Obj) void {
        obj.next = self.head;
        self.head = obj;
        self.count += 1;
    }

    pub fn remove(self: *ObjectList, obj: *Obj) void {
        if (self.head == obj) {
            self.head = obj.next;
            self.count -= 1;
            return;
        }

        var current = self.head;
        while (current) |curr| {
            if (curr.next == obj) {
                curr.next = obj.next;
                self.count -= 1;
                return;
            }
            current = curr.next;
        }
    }
};

pub var gcData: GCData = .{};
// Debug functions for monitoring GC activity
pub fn printGCStats() void {
    if (debug_opts.log_gc) {
        print("=== GC Statistics ===\n", .{});
        print("Young generation: {d} objects\n", .{gcData.youngGen.count});
        print("Middle generation: {d} objects\n", .{gcData.middleGen.count});
        print("Old generation: {d} objects\n", .{gcData.oldGen.count});
        print("Cycle roots: {d} objects\n", .{gcData.cycleRoots.count});
        print("Young collections: {d}\n", .{gcData.youngCollections});
        print("Middle collections: {d}\n", .{gcData.middleCollections});
        print("Old collections: {d}\n", .{gcData.oldCollections});
        print("Bytes allocated: {d}\n", .{vm_h.vm.bytesAllocated});
        print("Next GC threshold: {d}\n", .{vm_h.vm.nextGC});
        print("====================\n", .{});
    }
}

pub fn debugObjectGeneration(obj: *Obj, action: []const u8) void {
    if (debug_opts.log_gc) {
        print("[{s}] Object {p} - Gen: {any}, Age: {d}, RefCount: {d}\n", .{ action, @as(*anyopaque, @ptrCast(obj)), obj.generation, obj.age, obj.refCount });
    }
}

//todo: fix collect garbage debugging
pub fn reallocate(pointer: ?*anyopaque, oldSize: usize, newSize: usize) ?*anyopaque {
    const allocator = mem_utils.getAllocator();

    if (newSize > oldSize) {
        if (debug_opts.stress_gc) collectGarbage();

        const delta = newSize - oldSize;
        vm_h.vm.bytesAllocated += delta;
    } else if (oldSize > newSize) {
        const delta = oldSize - newSize;
        if (vm_h.vm.bytesAllocated >= delta) {
            vm_h.vm.bytesAllocated -= delta;
        } else {
            // Accounting bug - prevent underflow
            vm_h.vm.bytesAllocated = 0;
        }
    }

    if (newSize == 0) {
        // Freeing memory - subtract oldSize from bytesAllocated
        if (vm_h.vm.bytesAllocated >= oldSize) {
            vm_h.vm.bytesAllocated -= oldSize;
        } else {
            // Accounting bug - prevent underflow
            vm_h.vm.bytesAllocated = 0;
        }
        if (pointer != null) {
            const old_slice = @as([*]u8, @ptrCast(pointer))[0..oldSize];
            mem_utils.free(allocator, old_slice);
        }
        return null;
    }

    if (vm_h.vm.bytesAllocated > vm_h.vm.nextGC) {
        collectGarbage();
    }

    var result: ?*anyopaque = null;

    if (pointer == null) {
        // Act like malloc
        const new_memory = mem_utils.alloc(allocator, u8, newSize) catch null;
        result = if (new_memory) |mem| mem.ptr else null;
    } else {
        // Reallocate existing memory
        const old_slice = @as([*]u8, @ptrCast(pointer))[0..oldSize];
        const new_memory = mem_utils.realloc(allocator, old_slice, newSize) catch null;
        result = if (new_memory) |mem| mem.ptr else null;
    }

    if (result == null and newSize > 0) {
        std.debug.print("Memory allocation failed. Attempted to allocate {} bytes.\n", .{newSize});
        collectGarbage();

        // Try again after GC
        if (pointer == null) {
            const new_memory = mem_utils.alloc(allocator, u8, newSize) catch null;
            result = if (new_memory) |mem| mem.ptr else null;
        } else {
            const old_slice = @as([*]u8, @ptrCast(pointer))[0..oldSize];
            const new_memory = mem_utils.realloc(allocator, old_slice, newSize) catch null;
            result = if (new_memory) |mem| mem.ptr else null;
        }

        if (result == null) {
            std.debug.print("Critical error: Memory allocation failed after garbage collection attempt.\n", .{});
            std.process.exit(1);
        }
    }

    return result;
}

// Reference counting operations
pub fn incRef(object: ?*Obj) void {
    if (object == null) return;
    const obj = object.?;
    obj.refCount += 1;

    if (debug_opts.log_gc) {
        print("{p} inc ref to {d}\n", .{ @as(*anyopaque, @ptrCast(obj)), obj.refCount });
    }
}

pub fn decRef(object: ?*Obj) void {
    if (object == null) return;
    const obj = object.?;

    if (obj.refCount == 0) return;
    obj.refCount -= 1;

    if (debug_opts.log_gc) {
        print("{p} dec ref to {d}\n", .{ @as(*anyopaque, @ptrCast(obj)), obj.refCount });
    }

    // If ref count hits zero, immediately free (unless it might be in a cycle)
    if (obj.refCount == 0) {
        if (obj.cycleColor == .Purple) {
            // Don't free immediately - might be in cycle, let cycle collector handle it
            addToCycleRoots(obj);
        } else {
            freeObject(obj);
        }
    }
}

pub fn addToCycleRoots(obj: *Obj) void {
    if (obj.inCycleDetection) return;
    obj.inCycleDetection = true;
    gcData.cycleRoots.add(obj);
}

pub fn markObject(object: ?*Obj) void {
    if (object == null) return;

    const obj = object.?;
    if (obj.isMarked) return;

    if (debug_opts.log_gc) {
        print("{p} mark ", .{@as(*anyopaque, @ptrCast(obj))});
        value_h.printValue(value_h.Value.init_obj(obj));
        print("\n", .{});
    }

    obj.isMarked = true;
    if (vm_h.vm.grayCapacity < (vm_h.vm.grayCount + 1)) {
        vm_h.vm.grayCapacity = if (vm_h.vm.grayCapacity < 8) 8 else vm_h.vm.grayCapacity * 2;
        const old_capacity: usize = @intCast(@divTrunc(vm_h.vm.grayCapacity, 2));
        const new_capacity: usize = @intCast(vm_h.vm.grayCapacity);
        vm_h.vm.grayStack = @ptrCast(@alignCast(mem_utils.c_realloc(@ptrCast(vm_h.vm.grayStack), @sizeOf(*Obj) * old_capacity, @sizeOf(*Obj) * new_capacity)));
    }
    vm_h.vm.grayCount += 1;
    if (vm_h.vm.grayStack) |stack| {
        stack[@intCast(vm_h.vm.grayCount - 1)] = @ptrCast(@alignCast(obj));
    }
}

pub fn markValue(value: Value) void {
    if (value.type == .VAL_OBJ)
        markObject(value.as.obj);
}

pub fn collectGarbage() void {
    // First try cycle collection
    collectCycles();

    // Then do generational collection based on allocation pressure
    if (shouldCollectYoung()) {
        collectGeneration(.Young);
        gcData.youngCollections += 1;
    }

    if (shouldCollectMiddle()) {
        collectGeneration(.Middle);
        gcData.middleCollections += 1;
    }

    if (shouldCollectOld()) {
        collectGeneration(.Old);
        gcData.oldCollections += 1;
    }

    // Fallback to traditional GC if needed
    while (gcData.state != .GC_IDLE) {
        incrementalGC();
    }
}

pub fn shouldCollectYoung() bool {
    return gcData.youngGen.count > 100 or vm_h.vm.bytesAllocated > vm_h.vm.nextGC;
}

pub fn shouldCollectMiddle() bool {
    return gcData.youngCollections % 5 == 0 and gcData.middleGen.count > 50;
}

pub fn shouldCollectOld() bool {
    return gcData.middleCollections % 10 == 0 and gcData.oldGen.count > 25;
}

pub fn collectGeneration(gen: __obj.Generation) void {
    if (debug_opts.log_gc) {
        print("Starting collection for generation {any}\n", .{gen});
        printGCStats();
    }

    const list = switch (gen) {
        .Young => &gcData.youngGen,
        .Middle => &gcData.middleGen,
        .Old => &gcData.oldGen,
    };

    const startTime = std.time.milliTimestamp();
    const initialCount = list.count;

    // Mark phase - mark all reachable objects
    markRootsForGeneration(gen);

    // Sweep phase - free unmarked objects and age survivors
    sweepGeneration(list, gen);

    if (debug_opts.log_gc) {
        const endTime = std.time.milliTimestamp();
        const collected = initialCount - list.count;
        print("Generation {any} collection completed in {d}ms\n", .{ gen, endTime - startTime });
        print("Collected {d} objects, {d} remaining\n", .{ collected, list.count });
        printGCStats();
    }
}

pub fn markRootsForGeneration(gen: __obj.Generation) void {
    // Mark stack roots
    for (0..vm_h.vm.stackTop) |i| {
        markValueForGeneration(vm_h.vm.stack[i], gen);
    }

    // Mark frame roots
    for (0..@intCast(vm_h.vm.frameCount)) |i| {
        markObjectForGeneration(@ptrCast(@alignCast(vm_h.vm.frames[i].closure)), gen);
    }

    // Mark global roots
    markTableForGeneration(&vm_h.vm.globals, gen);
    markTableForGeneration(&vm_h.vm.globalNames, gen);
    markTableForGeneration(&vm_h.vm.publicGlobals, gen);
    markObjectForGeneration(@ptrCast(@alignCast(vm_h.vm.initString)), gen);
}

pub fn markValueForGeneration(value: Value, gen: __obj.Generation) void {
    if (value.type == .VAL_OBJ and value.as.obj != null) {
        markObjectForGeneration(value.as.obj, gen);
    }
}

pub fn markObjectForGeneration(object: ?*Obj, gen: __obj.Generation) void {
    if (object == null) return;
    const obj = object.?;

    // Only mark objects in this generation or younger
    if (@intFromEnum(obj.generation) > @intFromEnum(gen)) return;

    if (obj.isMarked) return;
    obj.isMarked = true;

    // Add to gray stack for processing
    if (vm_h.vm.grayCapacity < (vm_h.vm.grayCount + 1)) {
        vm_h.vm.grayCapacity = if (vm_h.vm.grayCapacity < 8) 8 else vm_h.vm.grayCapacity * 2;
        const old_capacity: usize = @intCast(@divTrunc(vm_h.vm.grayCapacity, 2));
        const new_capacity: usize = @intCast(vm_h.vm.grayCapacity);
        vm_h.vm.grayStack = @ptrCast(@alignCast(mem_utils.c_realloc(@ptrCast(vm_h.vm.grayStack), @sizeOf(*Obj) * old_capacity, @sizeOf(*Obj) * new_capacity)));
    }
    vm_h.vm.grayCount += 1;
    if (vm_h.vm.grayStack) |stack| {
        stack[@intCast(vm_h.vm.grayCount - 1)] = @ptrCast(@alignCast(obj));
    }
}

pub fn markTableForGeneration(table: *table_h.Table, gen: __obj.Generation) void {
    if (table.entries) |entries| {
        for (0..@intCast(table.capacity)) |i| {
            const entry = &entries[i];
            markObjectForGeneration(@ptrCast(@alignCast(entry.key)), gen);
            markValueForGeneration(entry.value, gen);
        }
    }
}

pub fn sweepGeneration(list: *ObjectList, gen: __obj.Generation) void {
    var current = list.head;
    var prev: ?*Obj = null;

    while (current) |obj| {
        const next = obj.next;

        if (obj.isMarked) {
            // Object survived - age it and potentially promote
            obj.isMarked = false;
            obj.age += 1;

            if (shouldPromote(obj, gen)) {
                promoteObject(obj, gen);
                // Remove from current list
                if (prev) |p| {
                    p.next = next;
                } else {
                    list.head = next;
                }
                list.count -= 1;
            } else {
                prev = obj;
            }
        } else {
            // Object is garbage - remove and free
            if (prev) |p| {
                p.next = next;
            } else {
                list.head = next;
            }
            list.count -= 1;
            freeObject(obj);
        }

        current = next;
    }
}

pub fn shouldPromote(obj: *Obj, currentGen: __obj.Generation) bool {
    return switch (currentGen) {
        .Young => obj.age >= 3,
        .Middle => obj.age >= 10,
        .Old => false,
    };
}

pub fn promoteObject(obj: *Obj, fromGen: __obj.Generation) void {
    const newGen: __obj.Generation = switch (fromGen) {
        .Young => .Middle,
        .Middle => .Old,
        .Old => .Old,
    };

    obj.generation = newGen;
    obj.age = 0;

    const targetList = switch (newGen) {
        .Young => &gcData.youngGen,
        .Middle => &gcData.middleGen,
        .Old => &gcData.oldGen,
    };

    targetList.add(obj);

    debugObjectGeneration(obj, "PROMOTE");
}

// Cycle collection using purple-gray-black algorithm
pub fn collectCycles() void {
    if (debug_opts.log_gc) {
        print("Starting cycle collection with {d} roots\n", .{gcData.cycleRoots.count});
    }

    const startTime = std.time.milliTimestamp();
    const initialRoots = gcData.cycleRoots.count;
    var cyclesCollected: u32 = 0;

    // Mark possible cycle roots
    var current = gcData.cycleRoots.head;
    while (current) |obj| {
        if (obj.cycleColor == .Purple) {
            markCycleRoots(obj);
        }
        current = obj.next;
    }

    // Scan for cycles
    current = gcData.cycleRoots.head;
    while (current) |obj| {
        if (obj.cycleColor == .Gray) {
            scanCycles(obj);
        }
        current = obj.next;
    }

    // Collect white objects (garbage cycles)
    current = gcData.cycleRoots.head;
    var prev: ?*Obj = null;
    while (current) |obj| {
        const next = obj.next;

        if (obj.cycleColor == .White) {
            collectWhite(obj);
            cyclesCollected += 1;
            // Remove from cycle roots
            if (prev) |p| {
                p.next = next;
            } else {
                gcData.cycleRoots.head = next;
            }
            gcData.cycleRoots.count -= 1;
        } else {
            obj.cycleColor = .Black;
            obj.inCycleDetection = false;
            prev = obj;
        }

        current = next;
    }

    if (debug_opts.log_gc) {
        const endTime = std.time.milliTimestamp();
        print("Cycle collection completed in {d}ms\n", .{endTime - startTime});
        print("Processed {d} roots, collected {d} cycles\n", .{ initialRoots, cyclesCollected });
    }
}

pub fn markCycleRoots(obj: *Obj) void {
    if (obj.cycleColor != .Purple) return;
    obj.cycleColor = .Gray;

    // Decrement ref count of children
    decrementChildren(obj);

    // Add children to processing queue
    addChildrenToCycleDetection(obj);
}

pub fn scanCycles(obj: *Obj) void {
    if (obj.cycleColor != .Gray) return;

    if (obj.refCount > 0) {
        // Object is still reachable
        scanBlack(obj);
    } else {
        // Object might be in a cycle
        obj.cycleColor = .White;
        scanChildrenForCycles(obj);
    }
}

pub fn scanBlack(obj: *Obj) void {
    obj.cycleColor = .Black;
    scanChildrenBlack(obj);
}

pub fn scanChildrenBlack(obj: *Obj) void {
    // Implementation depends on object type - similar to blackenObject
    switch (obj.type) {
        .OBJ_CLOSURE => {
            const closure: *object_h.ObjClosure = @ptrCast(@alignCast(obj));
            if (closure.function.obj.cycleColor != .Black) scanBlack(&closure.function.obj);
            if (closure.upvalues) |upvalues| {
                for (0..@intCast(closure.upvalueCount)) |i| {
                    if (upvalues[i]) |upvalue| {
                        if (upvalue.obj.cycleColor != .Black) scanBlack(&upvalue.obj);
                    }
                }
            }
        },
        else => {}, // Add other object types as needed
    }
}

pub fn scanChildrenForCycles(obj: *Obj) void {
    // Similar to scanChildrenBlack but marks children as white if gray
    switch (obj.type) {
        .OBJ_CLOSURE => {
            const closure: *object_h.ObjClosure = @ptrCast(@alignCast(obj));
            if (closure.function.obj.cycleColor == .Gray) scanCycles(&closure.function.obj);
            if (closure.upvalues) |upvalues| {
                for (0..@intCast(closure.upvalueCount)) |i| {
                    if (upvalues[i]) |upvalue| {
                        if (upvalue.obj.cycleColor == .Gray) scanCycles(&upvalue.obj);
                    }
                }
            }
        },
        else => {},
    }
}

pub fn collectWhite(obj: *Obj) void {
    if (obj.cycleColor == .White and !obj.isMarked) {
        obj.cycleColor = .Black; // Prevent recursive collection
        collectWhiteChildren(obj);
        freeObject(obj);
    }
}

pub fn collectWhiteChildren(obj: *Obj) void {
    // Free children that are also white
    switch (obj.type) {
        .OBJ_CLOSURE => {
            const closure: *object_h.ObjClosure = @ptrCast(@alignCast(obj));
            collectWhite(&closure.function.obj);
            if (closure.upvalues) |upvalues| {
                for (0..@intCast(closure.upvalueCount)) |i| {
                    if (upvalues[i]) |upvalue| {
                        collectWhite(&upvalue.obj);
                    }
                }
            }
        },
        else => {},
    }
}

pub fn decrementChildren(obj: *Obj) void {
    // Decrement ref count of all children
    switch (obj.type) {
        .OBJ_CLOSURE => {
            const closure: *object_h.ObjClosure = @ptrCast(@alignCast(obj));
            closure.function.obj.refCount -= 1;
            if (closure.upvalues) |upvalues| {
                for (0..@intCast(closure.upvalueCount)) |i| {
                    if (upvalues[i]) |upvalue| {
                        upvalue.obj.refCount -= 1;
                    }
                }
            }
        },
        else => {},
    }
}

pub fn addChildrenToCycleDetection(obj: *Obj) void {
    // Add children to cycle detection if they're purple
    switch (obj.type) {
        .OBJ_CLOSURE => {
            const closure: *object_h.ObjClosure = @ptrCast(@alignCast(obj));
            if (closure.function.obj.cycleColor == .Purple) {
                addToCycleRoots(&closure.function.obj);
            }
            if (closure.upvalues) |upvalues| {
                for (0..@intCast(closure.upvalueCount)) |i| {
                    if (upvalues[i]) |upvalue| {
                        if (upvalue.obj.cycleColor == .Purple) {
                            addToCycleRoots(&upvalue.obj);
                        }
                    }
                }
            }
        },
        else => {},
    }
}

pub fn freeObjects() void {
    // Free traditional object list only (hybrid GC objects are also in this list)
    var object: ?*Obj = vm_h.vm.objects;
    while (object) |current| {
        const next = current.next;
        freeObject(@ptrCast(@alignCast(current)));
        object = next;
    }

    // Clear hybrid GC lists without freeing (objects already freed above)
    gcData.youngGen.head = null;
    gcData.youngGen.count = 0;
    gcData.middleGen.head = null;
    gcData.middleGen.count = 0;
    gcData.oldGen.head = null;
    gcData.oldGen.count = 0;
    gcData.cycleRoots.head = null;
    gcData.cycleRoots.count = 0;

    if (vm_h.vm.grayStack) |stack| {
        mem_utils.c_free(@ptrCast(stack), @sizeOf(*Obj) * @as(usize, @intCast(vm_h.vm.grayCapacity)));
        vm_h.vm.grayStack = null;
        vm_h.vm.grayCapacity = 0;
        vm_h.vm.grayCount = 0;
    }
}

pub fn freeObjectList(list: *ObjectList) void {
    // Clear the list without freeing objects (they're freed via vm.objects list)
    list.head = null;
    list.count = 0;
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

            if (string.chars.len > 0) {
                // Use the correct allocator based on how the chars were allocated
                const chars_allocator = switch (string.chars_allocator_type) {
                    .GPA => mem_utils.getAllocator(),
                    .Arena => mem_utils.getVMArenaAllocator(),
                };

                // String chars were allocated with length + 1 for null terminator
                // but stored as slice of length. We need to free the original allocation size.
                const chars_with_null = string.chars.ptr[0 .. string.length + 1];
                mem_utils.free(chars_allocator, chars_with_null);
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
        .OBJ_FVECTOR => {
            const fvector: *object_h.FloatVector = @ptrCast(@alignCast(object));
            fvec.FloatVector.deinit(fvector);
        },
        .OBJ_RANGE => {
            const allocator = mem_utils.getAllocator();
            const range_slice = @as([*]u8, @ptrCast(object))[0..@sizeOf(object_h.ObjRange)];
            mem_utils.free(allocator, range_slice);
        },
        .OBJ_PAIR => {
            const pair: *object_h.ObjPair = @ptrCast(@alignCast(object));
            pair.key.release();
            pair.value.release();
            const allocator = mem_utils.getAllocator();
            const pair_slice = @as([*]u8, @ptrCast(object))[0..@sizeOf(object_h.ObjPair)];
            mem_utils.free(allocator, pair_slice);
        },
        .OBJ_MATRIX => {
            const matrix: *object_h.Matrix = @ptrCast(@alignCast(object));
            matrix.deinit();
            const allocator = mem_utils.getAllocator();
            const matrix_slice = @as([*]u8, @ptrCast(object))[0..@sizeOf(object_h.Matrix)];
            mem_utils.free(allocator, matrix_slice);
        },
        .OBJ_MATRIX_ROW => {
            // Matrix row objects don't own data, just free the object itself
            const allocator = mem_utils.getAllocator();
            const matrix_row_slice = @as([*]u8, @ptrCast(object))[0..@sizeOf(object_h.MatrixRow)];
            mem_utils.free(allocator, matrix_row_slice);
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
    if (debug_opts.log_gc) {
        print("{p} blacken ", .{@as(*anyopaque, @ptrCast(object))});
        value_h.printValue(value_h.Value.init_obj(object));
        print("\n", .{});
    }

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
            var klass: *object_h.ObjClass = @ptrCast(@alignCast(object));
            _ = &klass;
            markObject(@ptrCast(@alignCast(klass.*.name)));
            markTable(&klass.*.methods);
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
            markArray(&function.*.chunk.constants);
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
        .OBJ_FVECTOR => {
            const vector: *object_h.FloatVector = @ptrCast(@alignCast(object));
            if (vector.storage) |storage| markObject(@ptrCast(storage));
        },
        .OBJ_MATRIX => {
            const matrix: *object_h.Matrix = @ptrCast(@alignCast(object));
            if (matrix.storage) |storage| markObject(@ptrCast(storage));
        },
        .OBJ_MATRIX_ROW => {
            const matrix_row: *object_h.MatrixRow = @ptrCast(@alignCast(object));
            // Mark the parent matrix to keep it alive
            markObject(@ptrCast(matrix_row.matrix));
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
            // Tensor buffers contain only floating-point or Boolean elements.
        },

        else => {},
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

pub fn incrementalGC() void {
    const INCREMENT_LIMIT: i32 = 500;

    var workDone: i32 = 0;
    while (workDone < INCREMENT_LIMIT) {
        switch (gcData.state) {
            .GC_IDLE => {
                gcData.state = .GC_MARK_ROOTS;
                gcData.rootIndex = 0;
                gcData.sweepingObject = null;
            },
            .GC_MARK_ROOTS => {
                while ((gcData.rootIndex < vm_h.vm.stackTop) and (workDone < INCREMENT_LIMIT)) : (gcData.rootIndex +%= 1) {
                    markValue(vm_h.vm.stack[gcData.rootIndex]);
                    workDone += 1;
                }
                if (gcData.rootIndex >= vm_h.vm.stackTop) {
                    for (0..@intCast(vm_h.vm.frameCount)) |i| {
                        markObject(@ptrCast(@alignCast(vm_h.vm.frames[i].closure)));
                    }
                    markTable(&vm_h.vm.globals);
                    markTable(&vm_h.vm.globalNames);
                    markTable(&vm_h.vm.publicGlobals);
                    markTable(&vm_h.vm.strings);
                    markObject(@ptrCast(@alignCast(vm_h.vm.initString)));

                    var upvalue: ?*object_h.ObjUpvalue = vm_h.vm.openUpvalues;

                    while (upvalue) |current| {
                        markObject(@ptrCast(@alignCast(current)));
                        upvalue = current.next;
                    }

                    gcData.state = .GC_TRACING;
                }
            },
            .GC_TRACING => {
                while ((vm_h.vm.grayCount > 0) and (workDone < INCREMENT_LIMIT)) {
                    vm_h.vm.grayCount -= 1;
                    if (vm_h.vm.grayStack) |stack| {
                        const object = stack[@intCast(vm_h.vm.grayCount)];
                        blackenObject(@ptrCast(@alignCast(object)));
                        workDone += 1;
                    }
                }
                if (vm_h.vm.grayCount == 0) {
                    gcData.state = .GC_SWEEPING;
                    gcData.sweepingObject = vm_h.vm.objects;
                }
            },
            .GC_SWEEPING => {
                while ((gcData.sweepingObject != null) and (workDone < INCREMENT_LIMIT)) {
                    if (gcData.sweepingObject) |current| {
                        const next: ?*Obj = current.next;
                        if (!current.isMarked) {
                            freeObject(@ptrCast(@alignCast(current)));
                            vm_h.vm.objects = next;
                        } else {
                            current.isMarked = false;
                        }
                        gcData.sweepingObject = next;
                        workDone += 1;
                    }
                }
                if (gcData.sweepingObject == null) {
                    gcData.state = .GC_IDLE;
                    // Safe calculation of nextGC
                    if (vm_h.vm.bytesAllocated > std.math.maxInt(usize) / 2) {
                        vm_h.vm.nextGC = std.math.maxInt(usize);
                    } else {
                        vm_h.vm.nextGC = vm_h.vm.bytesAllocated * 2;
                    }
                }
            },
        }
        if (gcData.state == .GC_IDLE) {
            break;
        }
    }
}