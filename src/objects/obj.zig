pub const Obj = struct {
    type: ObjType,
    isMarked: bool = false,
    // Preserve alignment for objects that contain f64 on wasm32.
    next: ?*Obj align(8) = null,
    gray_next: ?*Obj = null,
};

pub const ObjType = enum(i32) {
    OBJ_CLOSURE = 0,
    OBJ_FUNCTION = 1,
    OBJ_INSTANCE = 2,
    OBJ_NATIVE = 3,
    OBJ_STRING = 4,
    OBJ_UPVALUE = 5,
    OBJ_BOUND_METHOD = 6,
    OBJ_CLASS = 7,
    OBJ_LINKED_LIST = 8,
    OBJ_HASH_TABLE = 9,
    OBJ_RANGE = 11,
    OBJ_PAIR = 12,
    OBJ_MODULE = 15,
    OBJ_TENSOR = 16,
    OBJ_SYMBOL = 17,
};
