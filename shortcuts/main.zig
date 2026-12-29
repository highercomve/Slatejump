const std = @import("std");
const builtin = @import("builtin");
const config = @import("config.zig");
const macos = @import("macos.zig");
const gnome = @import("gnome.zig");

pub fn main(init: std.process.Init) u8 {
    run(init) catch |err| {
        std.log.err("Slatejump shortcut: {s}", .{@errorName(err)});
        return 1;
    };
    return 0;
}

fn run(init: std.process.Init) !void {
    var args = try init.minimal.args.iterateAllocator(init.gpa);
    defer args.deinit();
    _ = args.next();
    const command = args.next() orelse "show";
    if (std.mem.eql(u8, command, "listen") and builtin.os.tag == .macos) {
        const path = args.next() orelse return error.MissingConfigPath;
        const app = args.next() orelse return error.MissingAppPath;
        if (args.next() != null) return error.UnexpectedArgument;
        return macos.listen(init.io, try load(init, path), app);
    }
    if (args.next() != null) return error.UnexpectedArgument;
    const home = init.environ_map.get("HOME") orelse return error.MissingHome;
    if (!std.fs.path.isAbsolute(home)) return error.ExpectedAbsoluteHome;
    const path = try config_path(init, home);

    if (std.mem.eql(u8, command, "init")) return create_config(init.io, path);
    if (std.mem.eql(u8, command, "show")) return show(init.io, path, try load(init, path));
    if (comptime builtin.os.tag == .macos) {
        if (std.mem.eql(u8, command, "install")) {
            const shortcut = try load(init, path);
            try macos.validate(shortcut);
            return macos.manage(init, "install", home, path);
        }
        for ([_][]const u8{ "remove", "status" }) |operation| {
            if (std.mem.eql(u8, command, operation)) return macos.manage(init, operation, home, path);
        }
    } else if (comptime builtin.os.tag == .linux) {
        if (std.mem.eql(u8, command, "apply-gnome")) {
            const launcher = try std.fs.path.joinZ(init.arena.allocator(), &.{ home, ".local", "bin", "slatejump" });
            try std.Io.Dir.accessAbsolute(init.io, launcher, .{ .execute = true });
            return gnome.apply(init, launcher, try load(init, path));
        }
        if (std.mem.eql(u8, command, "remove-gnome")) return gnome.remove(init);
    }
    return error.UnknownShortcutCommand;
}

fn config_path(init: std.process.Init, home: []const u8) ![]const u8 {
    const allocator = init.arena.allocator();
    if (init.environ_map.get("XDG_CONFIG_HOME")) |config_home| {
        if (std.fs.path.isAbsolute(config_home)) return std.fs.path.join(allocator, &.{ config_home, "slatejump", "config.conf" });
    }
    return std.fs.path.join(allocator, &.{ home, ".config", "slatejump", "config.conf" });
}

fn create_config(io: std.Io, path: []const u8) !void {
    var file = try std.Io.Dir.cwd().createFileAtomic(io, path, .{ .make_path = true });
    defer file.deinit(io);
    try file.file.writeStreamingAll(io, "# Global shortcut for opening Slatejump\nopen = Ctrl+Alt+Space\n");
    file.link(io) catch |err| switch (err) {
        error.PathAlreadyExists => return,
        else => return err,
    };
}

fn load(init: std.process.Init, path: []const u8) !config.Shortcut {
    const contents = std.Io.Dir.cwd().readFileAlloc(init.io, path, init.arena.allocator(), .limited(4096)) catch |err| switch (err) {
        error.FileNotFound => return config.default,
        else => return err,
    };
    return config.parse(contents) catch |err| {
        std.log.err("Invalid shortcut in {s}. Use open = Ctrl+Alt+Space.", .{path});
        return err;
    };
}

fn show(io: std.Io, path: []const u8, shortcut: config.Shortcut) !void {
    var buffer: [1024]u8 = undefined;
    var output = std.Io.File.stdout().writer(io, &buffer);
    const writer = &output.interface;
    try writer.print("Config: {s}\nOpen: ", .{path});
    try shortcut.write(writer, .display);
    try writer.writeByte('\n');
    if (comptime builtin.os.tag == .linux) {
        try writer.writeAll("Hyprland (Hyprlang): bind = ");
        try shortcut.write(writer, .hyprland);
        try writer.writeAll(", exec, ~/.local/bin/slatejump\nHyprland (Lua): hl.bind(\"");
        try shortcut.write(writer, .hyprland_lua);
        try writer.writeAll("\", hl.dsp.exec_cmd(\"~/.local/bin/slatejump\"))\nSway: bindsym ");
        try shortcut.write(writer, .sway);
        try writer.writeAll(" exec ~/.local/bin/slatejump\n");
    }
    try writer.flush();
}
