const std = @import("std");

const whitespace = " \t\r";

pub const Modifier = enum { ctrl, alt, shift, super };
pub const Format = enum { display, gtk, hyprland, hyprland_lua, sway };

pub const Shortcut = struct {
    modifiers: std.EnumSet(Modifier) = .{},
    key: []const u8 = "Space",

    pub fn write(self: Shortcut, writer: *std.Io.Writer, format: Format) !void {
        var modifiers = self.modifiers.iterator();
        var first = true;
        while (modifiers.next()) |modifier| {
            const index = @intFromEnum(modifier);
            const names = switch (format) {
                .display => [_][]const u8{ "Ctrl+", "Alt+", "Shift+", "Super+" },
                .gtk => [_][]const u8{ "<Control>", "<Alt>", "<Shift>", "<Super>" },
                .hyprland, .hyprland_lua => [_][]const u8{ "CTRL", "ALT", "SHIFT", "SUPER" },
                .sway => [_][]const u8{ "Ctrl+", "Mod1+", "Shift+", "Mod4+" },
            };
            if (!first) switch (format) {
                .hyprland => try writer.writeByte(' '),
                .hyprland_lua => try writer.writeAll(" + "),
                else => {},
            };
            try writer.writeAll(names[index]);
            first = false;
        }
        if (format == .hyprland) try writer.writeAll(", ");
        if (format == .hyprland_lua) try writer.writeAll(" + ");
        if (format != .display and std.mem.eql(u8, self.key, "Space")) return writer.writeAll("space");
        try writer.writeAll(self.key);
    }
};

pub const default: Shortcut = .{ .modifiers = .initMany(&.{ .ctrl, .alt }) };

pub fn parse(contents: []const u8) !Shortcut {
    var shortcut: ?Shortcut = null;
    var lines = std.mem.splitScalar(u8, contents, '\n');
    while (lines.next()) |line| {
        const stripped = std.mem.trim(u8, line, whitespace);
        if (stripped.len == 0 or stripped[0] == '#') continue;
        const equals = std.mem.indexOfScalar(u8, stripped, '=') orelse return error.InvalidShortcutConfig;
        const field = std.mem.trim(u8, stripped[0..equals], whitespace);
        if (!std.mem.eql(u8, field, "open") or shortcut != null) return error.InvalidShortcutConfig;
        shortcut = try parse_trigger(stripped[equals + 1 ..]);
    }
    return shortcut orelse default;
}

fn parse_trigger(text: []const u8) !Shortcut {
    var shortcut: Shortcut = .{};
    var parts = std.mem.splitScalar(u8, text, '+');
    var part = parts.next().?;
    while (parts.next()) |next| {
        const token = std.mem.trim(u8, part, whitespace);
        const name = if (std.ascii.eqlIgnoreCase(token, "Control")) "Ctrl" else token;
        const modifier = parse_modifier(name) orelse return error.InvalidShortcut;
        if (shortcut.modifiers.contains(modifier)) return error.InvalidShortcut;
        shortcut.modifiers.insert(modifier);
        part = next;
    }
    if (shortcut.modifiers.count() == 0) return error.InvalidShortcut;
    shortcut.key = try key_name(std.mem.trim(u8, part, whitespace));
    return shortcut;
}

fn parse_modifier(name: []const u8) ?Modifier {
    inline for (@typeInfo(Modifier).@"enum".fields) |field| {
        if (std.ascii.eqlIgnoreCase(name, field.name)) return @enumFromInt(field.value);
    }
    return null;
}

fn key_name(key: []const u8) ![]const u8 {
    const letters = "abcdefghijklmnopqrstuvwxyz";
    if (key.len == 1) {
        if (std.ascii.isDigit(key[0])) return key;
        if (std.ascii.isAlphabetic(key[0])) {
            const index = std.ascii.toLower(key[0]) - 'a';
            return letters[index..][0..1];
        }
    }
    for ([_][]const u8{ "Space", "Return", "Escape", "Tab", "F1", "F2", "F3", "F4", "F5", "F6", "F7", "F8", "F9", "F10", "F11", "F12" }) |named| {
        if (std.ascii.eqlIgnoreCase(key, named)) return named;
    }
    return error.InvalidShortcut;
}

test "parse and format a custom global shortcut" {
    const shortcut = try parse("# Slatejump\nopen = Super + Shift + Space\r\n");
    var buf: [64]u8 = undefined;
    var writer: std.Io.Writer = .fixed(&buf);
    try shortcut.write(&writer, .gtk);
    try std.testing.expectEqualStrings("<Shift><Super>space", writer.buffered());
    writer = .fixed(&buf);
    try shortcut.write(&writer, .hyprland);
    try std.testing.expectEqualStrings("SHIFT SUPER, space", writer.buffered());
}

test "default and invalid shortcuts" {
    try std.testing.expectEqual(default, try parse("# No shortcut override\n"));
    try std.testing.expectError(error.InvalidShortcutConfig, parse("open = Ctrl+P\nopen = Super+P"));
    try std.testing.expectError(error.InvalidShortcut, parse("open = Ctrl++P"));
    try std.testing.expectError(error.InvalidShortcut, parse("open = Ctrl+Control+P"));
    try std.testing.expectError(error.InvalidShortcut, parse("open = Space"));
}
