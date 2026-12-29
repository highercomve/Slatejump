pub const Object = ?*anyopaque;
pub extern "objc" fn objc_getClass([*:0]const u8) Object;
extern "objc" fn sel_registerName([*:0]const u8) Object;
extern "objc" fn objc_msgSend() void;
pub extern "objc" fn objc_release(Object) void;
pub extern "objc" fn objc_autoreleasePoolPush() Object;
pub extern "objc" fn objc_autoreleasePoolPop(Object) void;

pub fn send(comptime Result: type, receiver: Object, selector: [*:0]const u8, args: anytype) Result {
    const fields = @typeInfo(@TypeOf(args)).@"struct".fields;
    const Fn = comptime blk: {
        var types: [2 + fields.len]type = undefined;
        types[0] = Object;
        types[1] = Object;
        for (fields, 2..) |field, i| types[i] = field.type;
        break :blk @Fn(&types, &@splat(.{}), Result, .{ .@"callconv" = .c });
    };
    const invoke: *const Fn = @ptrCast(&objc_msgSend);
    return @call(.auto, invoke, .{ receiver, sel_registerName(selector) } ++ args);
}
