const std = @import("std");
const builtin = @import("builtin");
const windows_native = @import("window_source.zig");
const Allocator = std.mem.Allocator;

const AppInfo = opaque {};
const LaunchContext = opaque {};
const List = extern struct { data: ?*anyopaque, next: ?*List, prev: ?*List };

extern "gio-2.0" fn g_app_info_get_all() ?*List;
extern "gio-2.0" fn g_app_info_should_show(*AppInfo) c_int;
extern "gio-2.0" fn g_app_info_get_id(*AppInfo) ?[*:0]const u8;
extern "gio-2.0" fn g_app_info_get_display_name(*AppInfo) [*:0]const u8;
extern "gio-2.0" fn g_app_info_get_description(*AppInfo) ?[*:0]const u8;
extern "gio-2.0" fn g_app_info_get_icon(*AppInfo) ?*anyopaque;
extern "gio-2.0" fn g_icon_to_string(*anyopaque) ?[*:0]u8;
extern "gio-2.0" fn g_desktop_app_info_get_type() usize;
extern "gio-2.0" fn g_desktop_app_info_get_startup_wm_class(*AppInfo) ?[*:0]const u8;
extern "gobject-2.0" fn g_type_check_instance_is_a(*AppInfo, usize) c_int;
extern "gio-2.0" fn g_desktop_app_info_new([*:0]const u8) ?*AppInfo;
extern "gio-2.0" fn g_app_info_launch(*AppInfo, ?*List, ?*LaunchContext, ?*?*anyopaque) c_int;
extern "gio-2.0" fn g_app_launch_context_new() *LaunchContext;
extern "gio-2.0" fn g_app_launch_context_setenv(*LaunchContext, [*:0]const u8, [*:0]const u8) void;
extern "gio-2.0" fn g_app_launch_context_unsetenv(*LaunchContext, [*:0]const u8) void;
extern "gio-2.0" fn g_content_type_guess(?[*:0]const u8, [*]const u8, usize, ?*c_int) [*:0]u8;
extern "gio-2.0" fn g_content_type_get_mime_type([*:0]const u8) ?[*:0]u8;
extern "glib-2.0" fn g_list_free_full(?*List, *const fn (?*anyopaque) callconv(.c) void) void;
extern "glib-2.0" fn g_free(?*anyopaque) void;
extern "gobject-2.0" fn g_object_unref(?*anyopaque) void;

pub const Mode = enum { apps, clipboard, windows };
pub const has_clipboard_history = builtin.os.tag == .linux;
pub const Entry = struct {
    title: []const u8,
    detail: []const u8 = "",
    app_name: []const u8 = "",
    icon: []const u8 = "",
    desktop_class: []const u8 = "",
    window_id: u32 = 0,
    clipboard_image: bool = false,
    value: []const u8,

    pub fn matches(self: Entry, query: []const u8) bool {
        var words = std.mem.tokenizeAny(u8, query, " \t\r\n");
        while (words.next()) |word| {
            if (std.ascii.findIgnoreCase(self.title, word) == null and
                std.ascii.findIgnoreCase(self.detail, word) == null and
                std.ascii.findIgnoreCase(self.app_name, word) == null) return false;
        }
        return true;
    }
};

pub const Catalog = struct {
    arena: std.heap.ArenaAllocator,
    entries: []const Entry,
    window_source: ?windows_native.Source = null,

    pub fn focus(self: *Catalog, id: u32) !void {
        const source = self.window_source orelse return error.WindowUnavailable;
        try source.focus(id);
    }

    pub fn deinit(self: *Catalog) void {
        if (self.window_source) |*source| source.deinit();
        self.arena.deinit();
        self.* = undefined;
    }
};

const max_entries = 4096;
const max_preview = 280;
const command_timeout: std.Io.Timeout = .{
    .duration = .{ .raw = .fromMilliseconds(1200), .clock = .awake },
};

pub fn load(allocator: Allocator, io: std.Io, mode: Mode, app_entries: []const Entry) !Catalog {
    if (mode == .windows) return load_windows(allocator, app_entries);
    if (comptime builtin.os.tag == .macos) {
        if (mode != .apps) return error.ProviderUnavailable;
        return mac_apps(allocator, io);
    }
    var arena: std.heap.ArenaAllocator = .init(allocator);
    errdefer arena.deinit();
    const entries = switch (mode) {
        .apps => try apps(arena.allocator()),
        .clipboard => blk: {
            const output = try capture(allocator, io, &.{ "cliphist", "list" }, 2 * 1024 * 1024);
            defer allocator.free(output);
            break :blk try clipboard(arena.allocator(), output);
        },
        .windows => unreachable,
    };
    return .{ .arena = arena, .entries = entries };
}

pub fn load_error_message(mode: Mode, err: anyerror) []const u8 {
    if (mode == .clipboard) return "Clipboard history is unavailable";
    if (err == error.AccessibilityNotGranted) return "Allow Slatejump in Privacy & Security → Accessibility";
    if (std.c.getenv("XDG_CURRENT_DESKTOP")) |desktop| {
        if (std.ascii.findIgnoreCase(std.mem.span(desktop), "GNOME") != null)
            return "Enable the Slatejump Window Access extension";
    }
    return "Window switching is unavailable in this session";
}

fn load_windows(allocator: Allocator, app_entries: []const Entry) !Catalog {
    var source = try windows_native.Source.load(allocator);
    errdefer source.deinit();
    var arena: std.heap.ArenaAllocator = .init(allocator);
    errdefer arena.deinit();
    const owned = arena.allocator();
    const entries = try window_entries(owned, try source.list(owned), if (builtin.os.tag == .linux) app_entries else &.{});
    return .{ .arena = arena, .entries = entries, .window_source = source };
}

fn text(source: []const u8, fallback: []const u8) []const u8 {
    var end = @min(source.len, max_preview);
    while (end < source.len and end > 0 and source[end] & 0xc0 == 0x80) end -= 1;
    const preview = std.mem.trim(u8, source[0..end], " \t\n\r");
    return if (preview.len != 0 and std.unicode.utf8ValidateSlice(preview) and
        std.mem.indexOfScalar(u8, preview, 0) == null) preview else fallback;
}

fn apps(arena: Allocator) ![]Entry {
    const list = g_app_info_get_all();
    defer g_list_free_full(list, g_object_unref);
    var entries: std.ArrayList(Entry) = .empty;
    const desktop_type = g_desktop_app_info_get_type();
    var next = list;
    for (0..max_entries) |_| {
        const node = next orelse break;
        next = node.next;
        const app: *AppInfo = @ptrCast(node.data orelse continue);
        if (g_app_info_should_show(app) == 0) continue;
        const desktop_id = std.mem.span(g_app_info_get_id(app) orelse continue);
        const title = text(std.mem.span(g_app_info_get_display_name(app)), desktop_id);
        const description = if (g_app_info_get_description(app)) |value| text(std.mem.span(value), "") else "";
        const serialized_icon = if (g_app_info_get_icon(app)) |icon| g_icon_to_string(icon) else null;
        defer if (serialized_icon) |icon| g_free(icon);
        const desktop_class = if (g_type_check_instance_is_a(app, desktop_type) != 0)
            g_desktop_app_info_get_startup_wm_class(app)
        else
            null;
        try entries.append(arena, .{
            .title = try arena.dupe(u8, title),
            .icon = if (serialized_icon) |icon| try arena.dupe(u8, std.mem.span(icon)) else "",
            .desktop_class = if (desktop_class) |name| try arena.dupe(u8, text(std.mem.span(name), "")) else "",
            .detail = try arena.dupe(u8, description),
            .value = try arena.dupe(u8, desktop_id),
        });
    }
    std.mem.sort(Entry, entries.items, {}, app_order);
    return entries.toOwnedSlice(arena);
}

fn app_order(_: void, a: Entry, b: Entry) bool {
    return std.ascii.lessThanIgnoreCase(a.title, b.title);
}

fn mac_apps(allocator: Allocator, io: std.Io) !Catalog {
    var arena: std.heap.ArenaAllocator = .init(allocator);
    errdefer arena.deinit();
    const owned = arena.allocator();
    var entries: std.ArrayList(Entry) = .empty;
    for ([_][]const u8{ "/Applications", "/Applications/Utilities", "/System/Applications", "/System/Applications/Utilities" }) |path| {
        try append_mac_apps(owned, io, path, &entries);
    }
    if (std.c.getenv("HOME")) |home| {
        const path = try std.fs.path.join(allocator, &.{ std.mem.span(home), "Applications" });
        defer allocator.free(path);
        if (std.fs.path.isAbsolute(path)) try append_mac_apps(owned, io, path, &entries);
    }
    std.mem.sort(Entry, entries.items, {}, app_order);
    const list = try entries.toOwnedSlice(owned);
    return .{ .arena = arena, .entries = list };
}

fn append_mac_apps(arena: Allocator, io: std.Io, path: []const u8, entries: *std.ArrayList(Entry)) !void {
    var dir = std.Io.Dir.openDirAbsolute(io, path, .{ .iterate = true }) catch |err| switch (err) {
        error.FileNotFound, error.AccessDenied => return,
        else => return err,
    };
    defer dir.close(io);
    var iter = dir.iterate();
    for (0..max_entries) |_| {
        if (entries.items.len >= max_entries) return;
        const item = (try iter.next(io)) orelse return;
        const suffix = ".app";
        if (item.kind != .directory and item.kind != .sym_link) continue;
        if (!std.ascii.endsWithIgnoreCase(item.name, suffix) or item.name.len == suffix.len) continue;
        const title = text(item.name[0 .. item.name.len - suffix.len], "Application");
        const bundle = try std.fs.path.join(arena, &.{ path, item.name });
        try entries.append(arena, .{
            .title = try arena.dupe(u8, title),
            .value = bundle,
            .icon = bundle,
        });
    }
}

fn clipboard(arena: Allocator, output: []const u8) ![]Entry {
    var entries: std.ArrayList(Entry) = .empty;
    var lines = std.mem.tokenizeScalar(u8, output, '\n');
    for (0..max_entries) |_| {
        const line = lines.next() orelse break;
        const separator = std.mem.indexOfScalar(u8, line, '\t') orelse continue;
        _ = std.fmt.parseUnsigned(u64, line[0..separator], 10) catch continue;
        const summary = text(line[separator + 1 ..], "Clipboard item");
        const image = clipboard_image_info(summary);
        try entries.append(arena, .{
            .title = if (image) |info|
                try std.fmt.allocPrint(arena, "{s} image", .{try std.ascii.allocUpperString(arena, info.format)})
            else
                try arena.dupe(u8, summary),
            .detail = if (image) |info| try arena.dupe(u8, info.dimensions) else "",
            .value = try arena.dupe(u8, line[0..separator]),
            .clipboard_image = image != null,
        });
    }
    return entries.toOwnedSlice(arena);
}

const ClipboardImageInfo = struct { format: []const u8, dimensions: []const u8 };

fn clipboard_image_info(summary: []const u8) ?ClipboardImageInfo {
    const prefix = "[[ binary data ";
    const suffix = " ]]";
    if (summary.len < prefix.len + suffix.len or
        !std.mem.startsWith(u8, summary, prefix) or !std.mem.endsWith(u8, summary, suffix)) return null;
    const fields = summary[prefix.len .. summary.len - suffix.len];
    const dimensions_at = std.mem.lastIndexOfScalar(u8, fields, ' ') orelse return null;
    const dimensions = fields[dimensions_at + 1 ..];
    const separator = std.mem.indexOfScalar(u8, dimensions, 'x') orelse return null;
    _ = std.fmt.parseUnsigned(u32, dimensions[0..separator], 10) catch return null;
    _ = std.fmt.parseUnsigned(u32, dimensions[separator + 1 ..], 10) catch return null;
    const format_at = std.mem.lastIndexOfScalar(u8, fields[0..dimensions_at], ' ') orelse return null;
    const format = fields[format_at + 1 .. dimensions_at];
    if (format.len == 0 or format.len > 8) return null;
    for (format) |ch| if (!std.ascii.isAlphanumeric(ch)) return null;
    return .{ .format = format, .dimensions = dimensions };
}

fn window_entries(arena: Allocator, windows: []const windows_native.Window, app_entries: []const Entry) ![]Entry {
    const entries = try arena.alloc(Entry, windows.len);
    for (windows, entries) |window, *entry| {
        const app_id = text(window.app, "");
        const app = window_app(app_entries, desktop_key(app_id), false);
        entry.* = .{
            .title = text(window.title, text(window.app, "Window")),
            .detail = app_id,
            .app_name = if (app) |match| try arena.dupe(u8, match.title) else "",
            .value = "",
            .window_id = window.id,
            .icon = window.icon,
        };
    }
    return entries;
}

pub fn window_icon(entries: []const Entry, window: Entry) []const u8 {
    if (window.icon.len != 0) return window.icon;
    const class = desktop_key(window.detail);
    return if (window_app(entries, class, true)) |app| app.icon else class;
}

fn desktop_key(id: []const u8) []const u8 {
    return if (std.ascii.endsWithIgnoreCase(id, ".desktop")) id[0 .. id.len - ".desktop".len] else id;
}

fn window_app(entries: []const Entry, class: []const u8, require_icon: bool) ?Entry {
    if (class.len == 0) return null;
    var class_match: ?Entry = null;
    var suffix_match: ?Entry = null;
    for (entries) |entry| {
        if (require_icon and entry.icon.len == 0) continue;
        const desktop_id = desktop_key(entry.value);
        if (std.ascii.eqlIgnoreCase(class, desktop_id)) return entry;
        if (class_match == null and std.ascii.eqlIgnoreCase(class, entry.desktop_class)) class_match = entry;
        if (suffix_match == null) {
            const separator = std.mem.lastIndexOfScalar(u8, desktop_id, '.') orelse continue;
            if (std.ascii.eqlIgnoreCase(class, desktop_id[separator + 1 ..])) suffix_match = entry;
        }
    }
    return class_match orelse suffix_match;
}

pub fn activate(allocator: Allocator, io: std.Io, mode: Mode, value: []const u8) !void {
    if (comptime builtin.os.tag == .macos) {
        if (mode != .apps or !std.fs.path.isAbsolute(value)) return error.AppUnavailable;
        const output = try capture(allocator, io, &.{ "/usr/bin/open", value }, 8192);
        allocator.free(output);
        return;
    }
    switch (mode) {
        .apps => {
            const id = try allocator.dupeZ(u8, value);
            defer allocator.free(id);
            const app = g_desktop_app_info_new(id) orelse return error.AppUnavailable;
            defer g_object_unref(app);
            const context = launch_context();
            defer if (context) |launch| g_object_unref(launch);
            if (g_app_info_launch(app, null, context, null) == 0) return error.LaunchFailed;
        },
        .clipboard => {
            const data = try decode_clipboard(allocator, io, value, 32 * 1024 * 1024);
            defer allocator.free(data);
            const content_type = g_content_type_guess(null, data.ptr, data.len, null);
            defer g_free(content_type);
            const mime = g_content_type_get_mime_type(content_type);
            defer if (mime) |ptr| g_free(ptr);
            try copy(io, data, if (mime) |ptr| std.mem.span(ptr) else "application/octet-stream");
        },
        .windows => return error.WindowUnavailable,
    }
}

fn launch_context() ?*LaunchContext {
    if (std.c.getenv("SLATEJUMP_SOFTWARE") == null) return null;
    const context = g_app_launch_context_new();
    restore_variable(context, "__GLX_VENDOR_LIBRARY_NAME", "SLATEJUMP_ORIGINAL_GLX");
    restore_variable(context, "GSK_RENDERER", "SLATEJUMP_ORIGINAL_GSK");
    g_app_launch_context_unsetenv(context, "SLATEJUMP_SOFTWARE");
    return context;
}

fn restore_variable(context: *LaunchContext, name: [*:0]const u8, saved: [*:0]const u8) void {
    if (std.c.getenv(saved)) |value| {
        g_app_launch_context_setenv(context, name, value);
    } else {
        g_app_launch_context_unsetenv(context, name);
    }
    g_app_launch_context_unsetenv(context, saved);
}

pub fn decode_clipboard(allocator: Allocator, io: std.Io, key: []const u8, limit: usize) ![]u8 {
    return capture(allocator, io, &.{ "cliphist", "decode", key }, limit);
}

fn capture(allocator: Allocator, io: std.Io, argv: []const []const u8, limit: usize) ![]u8 {
    const result = try std.process.run(allocator, io, .{
        .argv = argv,
        .stdout_limit = .limited(limit),
        .stderr_limit = .limited(8192),
        .timeout = command_timeout,
    });
    defer allocator.free(result.stderr);
    errdefer allocator.free(result.stdout);
    if (result.term != .exited or result.term.exited != 0) return error.CommandFailed;
    return result.stdout;
}

pub fn copy(io: std.Io, bytes: []const u8, mime: []const u8) !void {
    var child = try std.process.spawn(io, .{
        .argv = if (builtin.os.tag == .macos) &.{"/usr/bin/pbcopy"} else &.{ "wl-copy", "--type", mime },
        .stdin = .pipe,
        .stdout = .ignore,
        .stderr = .ignore,
    });
    defer child.kill(io);
    child.stdin.?.writeStreamingAll(io, bytes) catch |err| {
        child.stdin.?.close(io);
        child.stdin = null;
        return err;
    };
    child.stdin.?.close(io);
    child.stdin = null;
    const term = try child.wait(io);
    if (term != .exited or term.exited != 0) return error.ClipboardWriteFailed;
}

test "clipboard catalog releases its entries on allocation failure" {
    try @import("zigward").checkErrorPaths(check_clipboard, .{
        "8\tProject notes\nbad\tInvalid ID\n4\tEarlier item\n",
    });
}

fn check_clipboard(allocator: Allocator, input: []const u8) !void {
    var arena: std.heap.ArenaAllocator = .init(allocator);
    defer arena.deinit();
    const entries = try clipboard(arena.allocator(), input);
    try std.testing.expectEqual(@as(usize, 2), entries.len);
    try std.testing.expectEqualStrings("8", entries[0].value);
    try std.testing.expectEqualStrings("Project notes", entries[0].title);
}

test "window entries preserve the native window ID even when titles match" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const entries = try window_entries(arena.allocator(), &.{
        .{ .id = 11, .title = "Notes", .app = "Editor" },
        .{ .id = 12, .title = "Notes", .app = "Editor" },
    }, &.{});
    try std.testing.expectEqual(@as(u32, 11), entries[0].window_id);
    try std.testing.expectEqual(@as(u32, 12), entries[1].window_id);
}

test "window search matches display name, title, and reported app ID" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const entries = try window_entries(arena.allocator(), &.{
        .{ .id = 11, .title = "Sprint planning", .app = "org.example.Chat.desktop" },
        .{ .id = 12, .title = "Notes", .app = "SketchClass" },
        .{ .id = 13, .title = "Scratchpad", .app = "UnknownClass" },
    }, &.{
        .{ .title = "Other Chat", .value = "other.desktop", .desktop_class = "org.example.Chat" },
        .{ .title = "Team Messages", .value = "org.example.Chat.desktop" },
        .{ .title = "Drawing Board", .value = "org.example.Sketch.desktop", .desktop_class = "SketchClass" },
    });
    try std.testing.expect(entries[0].matches("team messages"));
    try std.testing.expect(entries[0].matches("sprint messages"));
    try std.testing.expect(entries[0].matches("org.example.chat"));
    try std.testing.expect(!entries[0].matches("other chat"));
    try std.testing.expect(!entries[0].matches("planning drawing"));
    try std.testing.expect(entries[1].matches("drawing notes"));
    try std.testing.expect(entries[2].matches("scratchpad unknownclass"));
    try std.testing.expectEqual(@as(u32, 11), entries[0].window_id);
}

test "window icons prefer an exact desktop match over a suffix match" {
    const apps_catalog = [_]Entry{
        .{ .title = "Editor", .value = "org.example.Editor.desktop", .icon = "editor-flatpak" },
        .{ .title = "Editor (native)", .value = "editor.desktop", .icon = "editor-native" },
        .{ .title = "Terminal", .value = "com.example.Terminal.desktop", .desktop_class = "Term", .icon = "terminal" },
    };
    try std.testing.expectEqualStrings("editor-native", window_icon(&apps_catalog, .{ .title = "Notes", .value = "0x1", .detail = "Editor" }));
    try std.testing.expectEqualStrings("terminal", window_icon(&apps_catalog, .{ .title = "Shell", .value = "0x2", .detail = "Term.desktop" }));
    try std.testing.expectEqualStrings("editor-flatpak", window_icon(apps_catalog[0..1], .{ .title = "Notes", .value = "0x3", .detail = "Editor" }));
    try std.testing.expectEqualStrings("unknown", window_icon(&apps_catalog, .{ .title = "Other", .value = "0x4", .detail = "unknown" }));
}

test "clipboard history distinguishes image summaries from generic binary clips" {
    const image = clipboard_image_info("[[ binary data 13 KiB png 1024x1024 ]]").?;
    try std.testing.expectEqualStrings("png", image.format);
    try std.testing.expectEqualStrings("1024x1024", image.dimensions);
    try std.testing.expect(clipboard_image_info("[[ binary data 13 KiB ]]") == null);
    try std.testing.expect(clipboard_image_info("[[ binary data ]]") == null);
}
