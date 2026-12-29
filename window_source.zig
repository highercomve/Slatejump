const std = @import("std");
const builtin = @import("builtin");
const Allocator = std.mem.Allocator;
const max_windows = 512;

pub const Window = struct {
    id: u32,
    title: []const u8,
    app: []const u8,
    icon: []const u8 = "",
};

pub const Source = switch (builtin.os.tag) {
    .linux => Linux,
    .macos => Mac,
    else => @compileError("window browsing requires Linux or macOS"),
};

const Linux = struct {
    const Session = opaque {};
    const Visitor = *const fn (*anyopaque, u32, [*:0]const u8, [*:0]const u8) callconv(.c) bool;

    extern fn slatejump_windows_open() ?*Session;
    extern fn slatejump_windows_close(*Session) void;
    extern fn slatejump_windows_visit(*Session, Visitor, *anyopaque) void;
    extern fn slatejump_windows_focus(*Session, u32) bool;

    session: *Session,

    pub fn load(_: Allocator) !Linux {
        return .{ .session = slatejump_windows_open() orelse return error.WindowProviderUnavailable };
    }

    pub fn deinit(self: *Linux) void {
        slatejump_windows_close(self.session);
    }

    pub fn list(self: Linux, arena: Allocator) ![]const Window {
        var collect: Collect = .{ .arena = arena };
        slatejump_windows_visit(self.session, Collect.visit, &collect);
        if (collect.failure) |err| return err;
        return collect.windows.toOwnedSlice(arena);
    }

    pub fn focus(self: Linux, id: u32) !void {
        if (!slatejump_windows_focus(self.session, id)) return error.WindowUnavailable;
    }

    const Collect = struct {
        arena: Allocator,
        windows: std.ArrayList(Window) = .empty,
        failure: ?error{OutOfMemory} = null,

        fn visit(context: *anyopaque, id: u32, title: [*:0]const u8, app: [*:0]const u8) callconv(.c) bool {
            const self: *Collect = @ptrCast(@alignCast(context));
            const app_name = std.mem.span(app);
            if (std.ascii.eqlIgnoreCase(app_name, "io.github.highercomve.Slatejump") or
                std.ascii.eqlIgnoreCase(app_name, "io.github.highercomve.Slatejump.desktop")) return true;
            self.append(id, std.mem.span(title), app_name) catch |err| {
                self.failure = err;
                return false;
            };
            return true;
        }

        fn append(self: *Collect, id: u32, title: []const u8, app: []const u8) !void {
            try self.windows.append(self.arena, .{
                .id = id,
                .title = try self.arena.dupe(u8, title),
                .app = try self.arena.dupe(u8, app),
            });
        }
    };
};

const Mac = struct {
    const apple = @import("apple.zig");
    const Object = apple.Object;
    const send = apple.send;
    const AXError = i32;
    const CFIndex = isize;

    extern fn AXIsProcessTrusted() bool;
    extern fn AXUIElementCreateApplication(pid: c_int) Object;
    extern fn AXUIElementSetMessagingTimeout(Object, f32) AXError;
    extern fn AXUIElementCopyAttributeValue(Object, Object, *Object) AXError;
    extern fn AXUIElementSetAttributeValue(Object, Object, Object) AXError;
    extern fn AXUIElementPerformAction(Object, Object) AXError;
    extern fn CFArrayGetCount(Object) CFIndex;
    extern fn CFArrayGetValueAtIndex(Object, CFIndex) Object;
    extern fn CFRetain(Object) Object;
    extern fn CFRelease(Object) void;
    extern const kCFBooleanTrue: Object;
    extern const kCFBooleanFalse: Object;

    const Handle = struct {
        element: Object,
        app: Object,
    };
    allocator: Allocator,
    handles: std.ArrayList(Handle) = .empty,

    pub fn load(allocator: Allocator) !Mac {
        if (!AXIsProcessTrusted()) return error.AccessibilityNotGranted;
        return .{ .allocator = allocator };
    }

    pub fn deinit(self: *Mac) void {
        for (self.handles.items) |handle| {
            CFRelease(handle.element);
            CFRelease(handle.app);
        }
        self.handles.deinit(self.allocator);
    }

    pub fn list(self: *Mac, arena: Allocator) ![]const Window {
        const pool = apple.objc_autoreleasePoolPush();
        defer apple.objc_autoreleasePoolPop(pool);
        const workspace = send(Object, apple.objc_getClass("NSWorkspace"), "sharedWorkspace", .{});
        const running = send(Object, workspace, "runningApplications", .{});
        const own = send(Object, apple.objc_getClass("NSRunningApplication"), "currentApplication", .{});
        const own_pid = send(c_int, own, "processIdentifier", .{});
        var windows: std.ArrayList(Window) = .empty;
        const count = @min(send(usize, running, "count", .{}), max_windows);
        for (0..count) |i| {
            const app = send(Object, running, "objectAtIndex:", .{i});
            if (send(isize, app, "activationPolicy", .{}) != 0) continue;
            const pid = send(c_int, app, "processIdentifier", .{});
            if (pid <= 0 or pid == own_pid) continue;
            try self.append_app(arena, &windows, app, pid);
            if (windows.items.len == max_windows) break;
        }
        return windows.toOwnedSlice(arena);
    }

    fn append_app(self: *Mac, arena: Allocator, windows: *std.ArrayList(Window), app: Object, pid: c_int) !void {
        const ax_app = AXUIElementCreateApplication(pid) orelse return;
        defer CFRelease(ax_app);
        _ = AXUIElementSetMessagingTimeout(ax_app, 0.15);
        var array: Object = null;
        if (AXUIElementCopyAttributeValue(ax_app, ax_name("AXWindows"), &array) != 0 or array == null) return;
        defer CFRelease(array);
        const name = try arena.dupe(u8, string(send(Object, app, "localizedName", .{})));
        const url = send(Object, app, "bundleURL", .{});
        const icon = try arena.dupe(u8, string(send(Object, url, "path", .{})));
        const room: CFIndex = @intCast(max_windows - windows.items.len);
        const count: usize = @intCast(@max(0, @min(room, CFArrayGetCount(array))));
        for (0..count) |index| {
            const element = CFArrayGetValueAtIndex(array, @intCast(index)) orelse continue;
            var value: Object = null;
            const title = blk: {
                if (AXUIElementCopyAttributeValue(element, ax_name("AXTitle"), &value) != 0 or value == null) break :blk name;
                defer CFRelease(value);
                const raw = string(value);
                break :blk if (raw.len != 0) try arena.dupe(u8, raw) else name;
            };
            const id: u32 = @intCast(self.handles.items.len);
            try self.handles.ensureUnusedCapacity(self.allocator, 1);
            try windows.append(arena, .{ .id = id, .title = title, .app = name, .icon = icon });
            self.handles.appendAssumeCapacity(.{ .element = CFRetain(element), .app = CFRetain(app) });
        }
    }

    // AX attribute and action names are CFSTR macros in the SDK. An
    // autoreleased NSString bridges to the CFStringRef those APIs take.
    fn ax_name(name: [*:0]const u8) Object {
        return send(Object, apple.objc_getClass("NSString"), "stringWithUTF8String:", .{name});
    }

    fn string(value: Object) []const u8 {
        const cstr = send(?[*:0]const u8, value, "UTF8String", .{}) orelse return "";
        return std.mem.span(cstr);
    }

    pub fn focus(self: Mac, id: u32) !void {
        if (id >= self.handles.items.len) return error.WindowUnavailable;
        const pool = apple.objc_autoreleasePoolPush();
        defer apple.objc_autoreleasePoolPop(pool);
        const handle = self.handles.items[id];
        _ = AXUIElementSetAttributeValue(handle.element, ax_name("AXMinimized"), kCFBooleanFalse);
        const Bool = if (builtin.cpu.arch == .aarch64) bool else i8;
        _ = send(Bool, handle.app, "activateWithOptions:", .{@as(usize, 2)});
        _ = AXUIElementSetAttributeValue(handle.element, ax_name("AXMain"), kCFBooleanTrue);
        if (AXUIElementPerformAction(handle.element, ax_name("AXRaise")) != 0) return error.WindowUnavailable;
    }
};
