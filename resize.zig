const std = @import("std");
const builtin = @import("builtin");
const oriel = @import("oriel");
const ui = oriel.ui;

const Size = struct { width: c_int, height: c_int };

pub const initial: Size = .{ .width = 652, .height = 448 };
pub const visible_rows = 7;
pub const timer_id = 3;
const duration_ms = 175;
const frame_ms = 16;

pub const Animation = struct {
    current: Size = initial,
    start: Size = initial,
    target: Size = initial,
    started_ms: i64 = 0,
    pending: bool = false,

    pub fn request(self: *Animation, engine: *ui.Engine, io: std.Io, count: usize, clipboard: bool) void {
        const rows = @max(1, @min(count, visible_rows));
        const height: c_int = 168 + 40 * @as(c_int, @intCast(rows));
        const target: Size = if (clipboard)
            .{ .width = 780, .height = @max(408, height) }
        else
            .{ .width = initial.width, .height = height };
        if (std.meta.eql(self.target, target)) return;

        // A new search can change the target while frames are still pending.
        // Resume from the last size sent to the compositor.
        self.start = self.current;
        self.target = target;
        self.started_ms = std.Io.Clock.awake.now(io).toMilliseconds();
        self.schedule(engine, 0);
    }

    pub fn tick(self: *Animation, engine: *ui.Engine, io: std.Io) void {
        self.pending = false;
        const window = oriel.App.getWindow("main") orelse return;
        const elapsed = std.Io.Clock.awake.now(io).toMilliseconds() - self.started_ms;
        const finished = elapsed >= duration_ms or !animations_enabled();
        const size = if (finished) self.target else interpolate(self.start, self.target, elapsed);
        if (!std.meta.eql(size, self.current)) {
            window.setSize(size.width, size.height);
            if (comptime builtin.os.tag == .macos) window.place(.{ .anchor = .center });
            self.current = size;
        }
        if (!finished and !std.meta.eql(self.current, self.target)) self.schedule(engine, frame_ms);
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
