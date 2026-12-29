const std = @import("std");
const builtin = @import("builtin");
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
pub const has_hyprland_providers = builtin.os.tag == .linux;
pub const Entry = struct {
    title: []const u8,
    detail: []const u8 = "",
    icon: []const u8 = "",
    desktop_class: []const u8 = "",
    value: []const u8,
};

pub const Catalog = struct {
    arena: std.heap.ArenaAllocator,
    entries: []const Entry,

    pub fn deinit(self: *Catalog) void {
        self.arena.deinit();
        self.* = undefined;
    }
};

const max_entries = 4096;
const max_preview = 280;
const command_timeout: std.Io.Timeout = .{
    .duration = .{ .raw = .fromMilliseconds(1200), .clock = .awake },
};

const Source = union(Mode) { apps: void, clipboard: []const u8, windows: []const u8 };

pub fn load(allocator: Allocator, io: std.Io, mode: Mode) !Catalog {
    if (comptime builtin.os.tag == .macos) {
        if (mode != .apps) return error.ProviderUnavailable;
        return mac_apps(allocator, io);
    }
    if (mode == .apps) return build_catalog(allocator, .apps);
    const output = switch (mode) {
        .apps => unreachable,
        .clipboard => try capture(allocator, io, &.{ "cliphist", "list" }, 2 * 1024 * 1024),
        .windows => try capture(allocator, io, &.{ "hyprctl", "-j", "clients" }, 4 * 1024 * 1024),
    };
    defer allocator.free(output);
    return build_catalog(allocator, if (mode == .clipboard) .{ .clipboard = output } else .{ .windows = output });
}

fn build_catalog(allocator: Allocator, source: Source) !Catalog {
    var arena: std.heap.ArenaAllocator = .init(allocator);
    errdefer arena.deinit();
    const entries = switch (source) {
        .apps => if (comptime has_hyprland_providers) try apps(arena.allocator()) else return error.ProviderUnavailable,
        .clipboard => |output| try clipboard(arena.allocator(), output),
        .windows => |output| try windows(allocator, arena.allocator(), output),
    };
    return .{ .arena = arena, .entries = entries };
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
        try entries.append(arena, .{
            .title = try arena.dupe(u8, text(line[separator + 1 ..], "Clipboard item")),
            .value = try arena.dupe(u8, line[0..separator]),
        });
    }
    return entries.toOwnedSlice(arena);
}

const Window = struct {
    address: []const u8,
    title: []const u8,
    class: []const u8,
    initialClass: []const u8 = "",
    mapped: bool,
    hidden: bool,
};

fn windows(allocator: Allocator, arena: Allocator, output: []const u8) ![]Entry {
    const parsed = try std.json.parseFromSlice([]Window, allocator, output, .{ .ignore_unknown_fields = true });
    defer parsed.deinit();
    var entries: std.ArrayList(Entry) = .empty;
    for (parsed.value[0..@min(parsed.value.len, max_entries)]) |window| {
        if (!window.mapped or window.hidden or !std.mem.startsWith(u8, window.address, "0x")) continue;
        _ = std.fmt.parseUnsigned(u64, window.address[2..], 16) catch continue;
        try entries.append(arena, .{
            .title = try arena.dupe(u8, text(window.title, text(window.class, "Window"))),
            .detail = try arena.dupe(u8, text(window.class, "")),
            .desktop_class = try arena.dupe(u8, text(window.initialClass, "")),
            .value = try arena.dupe(u8, window.address),
        });
    }
    return entries.toOwnedSlice(arena);
}

pub fn window_icon(entries: []const Entry, window: Entry) []const u8 {
    const class = if (window.desktop_class.len != 0) window.desktop_class else window.detail;
    if (class.len == 0) return "";
    var suffix_match: []const u8 = "";
    for (entries) |entry| {
        if (entry.icon.len == 0) continue;
        const desktop_id = if (std.ascii.endsWithIgnoreCase(entry.value, ".desktop"))
            entry.value[0 .. entry.value.len - ".desktop".len]
        else
            entry.value;
        if (std.ascii.eqlIgnoreCase(class, desktop_id) or std.ascii.eqlIgnoreCase(class, entry.desktop_class))
            return entry.icon;
        if (suffix_match.len == 0) {
            const separator = std.mem.lastIndexOfScalar(u8, desktop_id, '.') orelse continue;
            if (std.ascii.eqlIgnoreCase(class, desktop_id[separator + 1 ..])) suffix_match = entry.icon;
        }
    }
    return if (suffix_match.len != 0) suffix_match else class;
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
            const data = try capture(allocator, io, &.{ "cliphist", "decode", value }, 32 * 1024 * 1024);
            defer allocator.free(data);
            const content_type = g_content_type_guess(null, data.ptr, data.len, null);
            defer g_free(content_type);
            const mime = g_content_type_get_mime_type(content_type);
            defer if (mime) |ptr| g_free(ptr);
            try copy(io, data, if (mime) |ptr| std.mem.span(ptr) else "application/octet-stream");
        },
        .windows => try focus_window(allocator, io, value),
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

fn focus_window(allocator: Allocator, io: std.Io, address: []const u8) !void {
    // Only encode a validated numeric address in the Lua dispatcher.
    if (!std.mem.startsWith(u8, address, "0x")) return error.InvalidWindow;
    const numeric = try std.fmt.parseUnsigned(u64, address[2..], 16);
    var buffer: [96]u8 = undefined;
    const lua = try std.fmt.bufPrint(&buffer, "hl.dsp.focus({{window = \"address:0x{x}\"}})", .{numeric});
    const modern = capture(allocator, io, &.{ "hyprctl", "dispatch", lua }, 8192) catch |err| if (err == error.CommandFailed) null else return err;
    if (modern) |response| {
        defer allocator.free(response);
        if (std.mem.eql(u8, std.mem.trim(u8, response, " \r\n"), "ok")) return;
    }
    const legacy = try std.fmt.bufPrint(&buffer, "address:0x{x}", .{numeric});
    const response = try capture(allocator, io, &.{ "hyprctl", "dispatch", "focuswindow", legacy }, 8192);
    defer allocator.free(response);
    if (!std.mem.eql(u8, std.mem.trim(u8, response, " \r\n"), "ok")) return error.FocusFailed;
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
    try @import("zigward").checkErrorPaths(check_catalog, .{
        @as(Source, .{ .clipboard = "8\tProject notes\nbad\tInvalid ID\n4\tEarlier item\n" }),
        "8",
        "Project notes",
        @as(usize, 2),
    });
}

test "window catalog releases temporary JSON and entries on allocation failure" {
    const json =
        \\[{"address":"0x123","title":"Notes","class":"editor","mapped":true,"hidden":false},
        \\ {"address":"0x234","title":"Hidden","class":"editor","mapped":true,"hidden":true}]
    ;
    try @import("zigward").checkErrorPaths(check_catalog, .{
        @as(Source, .{ .windows = json }),
        "0x123",
        "Notes",
        @as(usize, 1),
    });
}

fn check_catalog(allocator: Allocator, source: Source, value: []const u8, title: []const u8, count: usize) !void {
    var catalog = try build_catalog(allocator, source);
    defer catalog.deinit();
    try std.testing.expectEqual(count, catalog.entries.len);
    try std.testing.expectEqualStrings(value, catalog.entries[0].value);
    try std.testing.expectEqualStrings(title, catalog.entries[0].title);
}

test "window icons prefer an exact desktop match over a suffix match" {
    const apps_catalog = [_]Entry{
        .{ .title = "Editor", .value = "org.example.Editor.desktop", .icon = "editor-flatpak" },
        .{ .title = "Editor (native)", .value = "editor.desktop", .icon = "editor-native" },
        .{ .title = "Terminal", .value = "com.example.Terminal.desktop", .desktop_class = "Term", .icon = "terminal" },
    };
    try std.testing.expectEqualStrings("editor-native", window_icon(&apps_catalog, .{ .title = "Notes", .value = "0x1", .detail = "Editor" }));
    try std.testing.expectEqualStrings("terminal", window_icon(&apps_catalog, .{ .title = "Shell", .value = "0x2", .detail = "Shell", .desktop_class = "Term" }));
    try std.testing.expectEqualStrings("editor-flatpak", window_icon(apps_catalog[0..1], .{ .title = "Notes", .value = "0x3", .detail = "Editor" }));
    try std.testing.expectEqualStrings("unknown", window_icon(&apps_catalog, .{ .title = "Other", .value = "0x4", .detail = "unknown" }));
}
