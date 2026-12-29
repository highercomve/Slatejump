const std = @import("std");
const config = @import("config.zig");

const Settings = opaque {};
const Schema = opaque {};
const SchemaSource = opaque {};
const Strings = [*:null]const ?[*:0]const u8;

extern "gio-2.0" fn g_settings_schema_source_get_default() ?*SchemaSource;
extern "gio-2.0" fn g_settings_schema_source_lookup(*SchemaSource, [*:0]const u8, c_int) ?*Schema;
extern "gio-2.0" fn g_settings_schema_unref(*Schema) void;
extern "gio-2.0" fn g_settings_new_full(*Schema, ?*anyopaque, ?[*:0]const u8) ?*Settings;
extern "gio-2.0" fn g_settings_delay(*Settings) void;
extern "gio-2.0" fn g_settings_apply(*Settings) void;
extern "gio-2.0" fn g_settings_get_strv(*Settings, [*:0]const u8) Strings;
extern "gio-2.0" fn g_settings_set_strv(*Settings, [*:0]const u8, Strings) c_int;
extern "gio-2.0" fn g_settings_set_string(*Settings, [*:0]const u8, [*:0]const u8) c_int;
extern "gio-2.0" fn g_settings_is_writable(*Settings, [*:0]const u8) c_int;
extern "gio-2.0" fn g_settings_sync() void;
extern "gobject-2.0" fn g_object_unref(*anyopaque) void;
extern "glib-2.0" fn g_strfreev(Strings) void;
extern "glib-2.0" fn g_shell_quote([*:0]const u8) ?[*:0]const u8;
extern "glib-2.0" fn g_free(*const anyopaque) void;

const media_keys = "org.gnome.settings-daemon.plugins.media-keys";
const custom_schema = media_keys ++ ".custom-keybinding";
const setting = "custom-keybindings";
const slatejump_path = "/org/gnome/settings-daemon/plugins/media-keys/custom-keybindings/slatejump/";

fn settings_for(schema_id: [:0]const u8, path: ?[*:0]const u8) !*Settings {
    const source = g_settings_schema_source_get_default() orelse return error.GnomeShortcutSettingsUnavailable;
    const schema = g_settings_schema_source_lookup(source, schema_id, 1) orelse return error.GnomeShortcutSettingsUnavailable;
    defer g_settings_schema_unref(schema);
    return g_settings_new_full(schema, null, path) orelse error.GnomeShortcutSettingsUnavailable;
}

pub fn apply(init: std.process.Init, launcher: [:0]const u8, shortcut: config.Shortcut) !void {
    const settings = try settings_for(media_keys, null);
    defer g_object_unref(settings);
    const custom = try settings_for(custom_schema, slatejump_path);
    defer g_object_unref(custom);
    if (g_settings_is_writable(settings, setting) == 0) return error.GnomeShortcutSettingsLocked;
    var binding: [64]u8 = undefined;
    var writer: std.Io.Writer = .fixed(binding[0 .. binding.len - 1]);
    try shortcut.write(&writer, .gtk);
    const len = writer.buffered().len;
    binding[len] = 0;
    const command = g_shell_quote(launcher) orelse return error.OutOfMemory;
    defer g_free(command);
    g_settings_delay(custom);
    if (g_settings_set_string(custom, "name", "Slatejump") == 0 or
        g_settings_set_string(custom, "command", command) == 0 or
        g_settings_set_string(custom, "binding", binding[0..len :0]) == 0)
        return error.GnomeShortcutSettingsLocked;
    g_settings_apply(custom);
    defer g_settings_sync();
    try update_list(init, settings, true);
}

pub fn remove(init: std.process.Init) !void {
    const settings = try settings_for(media_keys, null);
    defer g_object_unref(settings);
    try update_list(init, settings, false);
}

fn update_list(init: std.process.Init, settings: *Settings, enabled: bool) !void {
    const paths = g_settings_get_strv(settings, setting);
    defer g_strfreev(paths);
    var updated: std.ArrayList(?[*:0]const u8) = .empty;
    const allocator = init.arena.allocator();
    var found = false;
    for (std.mem.span(paths)) |entry| {
        if (std.mem.eql(u8, std.mem.span(entry.?), slatejump_path)) {
            if (found or !enabled) continue;
            found = true;
        }
        try updated.append(allocator, entry);
    }
    if (enabled and !found) try updated.append(allocator, slatejump_path);
    if (updated.items.len == std.mem.span(paths).len and found == enabled) return;
    try updated.append(allocator, null);
    const data: Strings = @ptrCast(updated.items.ptr);
    if (g_settings_set_strv(settings, setting, data) == 0) return error.GnomeShortcutSettingsLocked;
    g_settings_sync();
}
