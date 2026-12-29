const std = @import("std");
const builtin = @import("builtin");
const oriel = @import("oriel");
const app = @import("oriel_app");
const updater = oriel.updater;
const options = @import("launcher_options");

// The launcher runs these commands on one worker. Shutdown joins it before
// deinit releases the verified manifest.
var pending: ?updater.Update = null;
var installed_path: ?[]u8 = null;

pub fn deinit() void {
    clear_pending();
    if (installed_path) |path| oriel.gpa.free(path);
    installed_path = null;
}

fn clear_pending() void {
    if (pending) |*update| update.deinit();
    pending = null;
}

pub const Commands = struct {
    pub const async_commands = .{ "update_check", "update_install", "update_restart" };

    pub fn update_check(arena: std.mem.Allocator, io: std.Io) !?[]const u8 {
        clear_pending();
        if (updater.runningInFlatpak(io)) return error.ManagedByFlatpak;
        const path = try updater.resolveDestPath(io, arena, null);
        defer arena.free(path);
        if (comptime builtin.os.tag == .macos) {
            if (!std.mem.endsWith(u8, path, ".app/Contents/MacOS/slatejump")) return error.UpdateRequiresApplicationBundle;
        }
        var update = (try updater.checkForUpdate(io, oriel.gpa, .{
            .app_id = options.app_id,
            .manifest_url = "https://github.com/highercomve/Slatejump/releases/latest/download/latest.json",
            .current_version = options.version,
            .public_key_b64 = app.update_public_key.?,
        })) orelse return null;
        errdefer update.deinit();
        const version = try arena.dupe(u8, update.version);
        pending = update;
        return version;
    }

    pub fn update_install(_: std.mem.Allocator, io: std.Io) !void {
        const update = pending orelse return error.NoUpdatePending;
        installed_path = try updater.download(io, oriel.gpa, update, .{});
        clear_pending();
    }

    pub fn update_restart(_: std.mem.Allocator, io: std.Io) !void {
        const path = installed_path orelse return error.NoUpdateInstalled;
        try updater.restart(io, path);
    }
};
