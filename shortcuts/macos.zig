const std = @import("std");
const config = @import("config.zig");

const EventTarget = *opaque {};
const EventHandler = *opaque {};
const EventHotKey = *opaque {};
const Event = *opaque {};
const EventType = extern struct { class: u32, kind: u32 };
const HotKeyID = extern struct { signature: u32, id: u32 };
const Callback = *const fn (?*anyopaque, Event, ?*anyopaque) callconv(.c) i32;

extern "c" fn GetApplicationEventTarget() EventTarget;
extern "c" fn InstallEventHandler(EventTarget, Callback, c_ulong, *const EventType, ?*anyopaque, *?EventHandler) i32;
extern "c" fn RemoveEventHandler(EventHandler) i32;
extern "c" fn RegisterEventHotKey(u32, u32, HotKeyID, EventTarget, u32, *?EventHotKey) i32;
extern "c" fn UnregisterEventHotKey(EventHotKey) i32;
extern "c" fn GetEventParameter(Event, u32, u32, ?*u32, c_ulong, ?*c_ulong, *HotKeyID) i32;
extern "c" fn RunApplicationEventLoop() void;

const event_type: EventType = .{ .class = fourcc("keyb"), .kind = 6 }; // kEventHotKeyReleased
const hotkey_id: HotKeyID = .{ .signature = fourcc("SlJp"), .id = 1 };
const event_not_handled = -9874;
const already_registered = -9878;

const Context = struct { io: std.Io, app: []const u8 };

pub fn validate(shortcut: config.Shortcut) !void {
    _ = try key_code(shortcut.key);
}

pub fn listen(io: std.Io, shortcut: config.Shortcut, app: []const u8) !void {
    if (!std.fs.path.isAbsolute(app)) return error.ExpectedAbsoluteAppPath;
    const key = try key_code(shortcut.key);
    const target = GetApplicationEventTarget();
    var context: Context = .{ .io = io, .app = app };
    var handler: ?EventHandler = null;
    if (InstallEventHandler(target, on_hotkey, 1, &event_type, &context, &handler) != 0) return error.HotKeyHandlerFailed;
    defer if (handler) |ref| {
        _ = RemoveEventHandler(ref);
    };
    var hotkey: ?EventHotKey = null;
    switch (RegisterEventHotKey(key, modifier_mask(shortcut), hotkey_id, target, 0, &hotkey)) {
        0 => {},
        already_registered => return error.HotKeyAlreadyRegistered,
        else => return error.RegisterHotKeyFailed,
    }
    defer if (hotkey) |ref| {
        _ = UnregisterEventHotKey(ref);
    };
    std.log.info("Global shortcut registered", .{});
    RunApplicationEventLoop();
}

fn fourcc(comptime code: *const [4]u8) u32 {
    return std.mem.readInt(u32, code, .big);
}

fn on_hotkey(_: ?*anyopaque, event: Event, data: ?*anyopaque) callconv(.c) i32 {
    var id: HotKeyID = undefined;
    if (GetEventParameter(event, fourcc("----"), fourcc("hkid"), null, @sizeOf(HotKeyID), null, &id) != 0 or
        !std.meta.eql(id, hotkey_id)) return event_not_handled;
    const context: *const Context = @ptrCast(@alignCast(data orelse return event_not_handled));
    // LaunchServices raises the existing instance on repeated invocations.
    run_command(context.io, &.{ "/usr/bin/open", "-a", context.app }) catch |err| {
        std.log.err("Could not open Slatejump: {s}", .{@errorName(err)});
    };
    return 0;
}

fn modifier_mask(shortcut: config.Shortcut) u32 {
    var mask: u32 = 0;
    if (shortcut.modifiers.contains(.super)) mask |= 0x0100;
    if (shortcut.modifiers.contains(.shift)) mask |= 0x0200;
    if (shortcut.modifiers.contains(.alt)) mask |= 0x0800;
    if (shortcut.modifiers.contains(.ctrl)) mask |= 0x1000;
    return mask;
}

fn key_code(name: []const u8) !u32 {
    // Carbon virtual key codes refer to physical keys in the ANSI layout.
    const letters = [_]u8{ 0, 11, 8, 2, 14, 3, 5, 4, 34, 38, 40, 37, 46, 45, 31, 35, 12, 15, 1, 17, 32, 9, 13, 7, 16, 6 };
    const digits = [_]u8{ 29, 18, 19, 20, 21, 23, 22, 26, 28, 25 };
    const functions = [_]u8{ 122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111 };
    if (name.len == 1 and std.ascii.isLower(name[0])) return letters[name[0] - 'a'];
    if (name.len == 1 and std.ascii.isDigit(name[0])) return digits[name[0] - '0'];
    if (name.len > 1 and name[0] == 'F') {
        const number = std.fmt.parseInt(usize, name[1..], 10) catch return error.UnsupportedKey;
        if (number > 0 and number <= functions.len) return functions[number - 1];
    }
    const named = std.StaticStringMap(u32).initComptime(.{
        .{ "Space", 49 }, .{ "Return", 36 }, .{ "Escape", 53 }, .{ "Tab", 48 },
    });
    return named.get(name) orelse error.UnsupportedKey;
}

pub fn manage(init: std.process.Init, operation: []const u8, home: []const u8, path: []const u8) !void {
    const executable = try std.process.executablePathAlloc(init.io, init.arena.allocator());
    const bin = std.fs.path.dirname(executable) orelse return error.ExpectedAppBundle;
    const contents = std.fs.path.dirname(bin) orelse return error.ExpectedAppBundle;
    const app = std.fs.path.dirname(contents) orelse return error.ExpectedAppBundle;
    const inside_bundle = std.mem.eql(u8, std.fs.path.basename(bin), "MacOS") and
        std.mem.eql(u8, std.fs.path.basename(contents), "Contents") and std.mem.endsWith(u8, app, ".app");
    if (!inside_bundle and std.mem.eql(u8, operation, "install")) return error.ExpectedAppBundle;
    return run_command(init.io, &.{ "/bin/sh", "-c", @embedFile("launch-agent.sh"), "slatejump-shortcut", operation, home, executable, path, app });
}

fn run_command(io: std.Io, argv: []const []const u8) !void {
    var child = try std.process.spawn(io, .{ .argv = argv, .stdin = .ignore });
    const term = try child.wait(io);
    if (term != .exited or term.exited != 0) return error.ShortcutCommandFailed;
}

test "macOS uses Carbon key codes and modifier masks" {
    try std.testing.expectEqual(@as(u32, 0x1800), modifier_mask(config.default));
    try std.testing.expectEqual(@as(u32, 49), try key_code("Space"));
    try std.testing.expectEqual(@as(u32, 0), try key_code("a"));
    try std.testing.expectEqual(@as(u32, 111), try key_code("F12"));
    try std.testing.expectError(error.UnsupportedKey, key_code("F0"));
}
