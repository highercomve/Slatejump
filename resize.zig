const std = @import("std");
const builtin = @import("builtin");
const oriel = @import("oriel");
const ui = oriel.ui;

pub const Size = struct { width: c_int, height: c_int };

pub const visible_rows = 7;
pub const initial: Size = target_size(visible_rows, false);
pub const timer_id = 3;
const duration_ms = 175;
const frame_ms = 16;

fn target_size(count: usize, clipboard: bool) Size {
    // The row height and gap come from views/result.oriel and views/launcher.oriel.
    // Leave room for the search, tabs, footer, and shell padding.
    const row_stride = 37 + 3;
    const chrome_height = 168;
    const rows = @max(1, @min(count, visible_rows));
    const height: c_int = chrome_height + row_stride * @as(c_int, @intCast(rows));
    return if (clipboard)
        .{ .width = 780, .height = @max(408, height) }
    else
        .{ .width = 652, .height = height };
}

pub const Animation = struct {
    current: Size = initial,
    start: Size = initial,
    target: Size = initial,
    started_ms: i64 = 0,
    pending: bool = false,

    pub fn request(self: *Animation, engine: *ui.Engine, io: std.Io, count: usize, clipboard: bool) void {
        const target = target_size(count, clipboard);
        if (std.meta.eql(self.target, target)) return;
        self.retarget(target, std.Io.Clock.awake.now(io).toMilliseconds());
        self.schedule(engine, 0);
    }

    fn retarget(self: *Animation, target: Size, now_ms: i64) void {
        // Resume from the last requested size when a search interrupts the animation.
        self.start = self.current;
        self.target = target;
        self.started_ms = now_ms;
    }

    fn size_at(self: Animation, now_ms: i64, animated: bool) Size {
        const elapsed = now_ms - self.started_ms;
        if (!animated or elapsed >= duration_ms) return self.target;
        return interpolate(self.start, self.target, elapsed);
    }

    pub fn tick(self: *Animation, engine: *ui.Engine, io: std.Io) void {
        self.pending = false;
        const window = oriel.App.getWindow("main") orelse {
            self.target = self.current;
            return;
        };
        const size = self.size_at(std.Io.Clock.awake.now(io).toMilliseconds(), animations_enabled());
        if (!std.meta.eql(size, self.current)) {
            window.setSize(size.width, size.height);
            if (comptime builtin.os.tag == .macos) window.place(.{ .anchor = .center });
            self.current = size;
        }
        if (!std.meta.eql(self.current, self.target)) self.schedule(engine, frame_ms);
    }

    fn schedule(self: *Animation, engine: *ui.Engine, delay_ms: u32) void {
        if (self.pending) return;
        self.pending = true;
        engine.backend.add_timer(engine.backend.ctx, engine, timer_id, delay_ms);
    }
};

fn interpolate(from: Size, to: Size, elapsed_ms: i64) Size {
    const progress = @as(f64, @floatFromInt(@max(0, elapsed_ms))) / duration_ms;
    const remaining = 1 - progress;
    const fraction = 1 - remaining * remaining * remaining;
    return .{
        .width = from.width + @as(c_int, @intFromFloat(@round(fraction * @as(f64, @floatFromInt(to.width - from.width))))),
        .height = from.height + @as(c_int, @intFromFloat(@round(fraction * @as(f64, @floatFromInt(to.height - from.height))))),
    };
}

extern "gtk-4" fn gtk_settings_get_default() ?*anyopaque;
extern "gobject-2.0" fn g_object_get(object: *anyopaque, property: [*:0]const u8, ...) void;
extern "gtk-4" fn gdk_display_get_default() ?*anyopaque;
extern "gtk-4" fn gtk_native_get_surface(window: *anyopaque) ?*anyopaque;
extern "gobject-2.0" fn g_type_name_from_instance(instance: *anyopaque) ?[*:0]const u8;
extern "gobject-2.0" fn g_signal_connect_data(instance: *anyopaque, signal: [*:0]const u8, callback: *const anyopaque, data: ?*anyopaque, destroy_data: ?*const anyopaque, flags: c_uint) c_ulong;

var x11_size = initial;

pub fn watch_x11_layout(window: *anyopaque) void {
    const display = gdk_display_get_default() orelse return;
    const name = g_type_name_from_instance(display) orelse return;
    if (!std.mem.eql(u8, std.mem.span(name), "GdkX11Display")) return;
    _ = g_signal_connect_data(window, "map", @ptrCast(&x11_mapped), null, null, 0);
}

fn x11_mapped(window: *anyopaque, _: ?*anyopaque) callconv(.c) void {
    const surface = gtk_native_get_surface(window) orelse return;
    // GTK applies the resize asynchronously. Center after it allocates the new size.
    const connect_after = 1;
    _ = g_signal_connect_data(surface, "layout", @ptrCast(&x11_layout), null, null, connect_after);
}

fn x11_layout(_: *anyopaque, width: c_int, height: c_int, _: ?*anyopaque) callconv(.c) void {
    const size: Size = .{ .width = width, .height = height };
    if (std.meta.eql(x11_size, size)) return;
    const window = oriel.App.getWindow("main") orelse return;
    x11_size = size;
    window.place(.{ .anchor = .center });
}

fn animations_enabled() bool {
    switch (builtin.os.tag) {
        .linux => {
            const settings = gtk_settings_get_default() orelse return true;
            var enabled: c_int = 1;
            g_object_get(settings, "gtk-enable-animations", &enabled, @as(?*anyopaque, null));
            return enabled != 0;
        },
        .macos => {
            const apple = @import("apple.zig");
            const workspace = apple.send(apple.Object, apple.objc_getClass("NSWorkspace"), "sharedWorkspace", .{});
            const Bool = if (builtin.cpu.arch == .aarch64) bool else i8;
            const reduced = apple.send(Bool, workspace, "accessibilityDisplayShouldReduceMotion", .{});
            return if (Bool == bool) !reduced else reduced == 0;
        },
        else => return true,
    }
}

test "target size follows the visible rows and clipboard minimum" {
    try std.testing.expectEqual(Size{ .width = 652, .height = 208 }, target_size(0, false));
    try std.testing.expectEqual(target_size(0, false), target_size(1, false));
    try std.testing.expectEqual(Size{ .width = 652, .height = 448 }, target_size(7, false));
    try std.testing.expectEqual(initial, target_size(8, false));
    try std.testing.expectEqual(Size{ .width = 780, .height = 408 }, target_size(1, true));
    try std.testing.expectEqual(Size{ .width = 780, .height = 448 }, target_size(7, true));
}

test "retargeting starts at the last frame and finishes at the latest size" {
    var animation: Animation = .{};
    const short = target_size(1, false);
    animation.retarget(short, 100);
    animation.current = animation.size_at(150, true);
    try std.testing.expect(animation.current.height < initial.height);
    try std.testing.expect(animation.current.height > short.height);
    const clipboard = target_size(1, true);
    animation.retarget(clipboard, 150);
    try std.testing.expectEqual(animation.current, animation.size_at(150, true));
    try std.testing.expectEqual(clipboard, animation.size_at(150 + duration_ms, true));
}

test "reduced motion jumps directly to the target" {
    var animation: Animation = .{};
    const short = target_size(1, false);
    animation.retarget(short, 100);
    try std.testing.expectEqual(short, animation.size_at(100, false));
}
