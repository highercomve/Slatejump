const std = @import("std");
const builtin = @import("builtin");
const oriel = @import("oriel");
const app = @import("oriel_app");
const calculator = @import("calculator.zig");
const providers = @import("providers.zig");
const updates = @import("updates.zig");
const icons = @import("icons.zig");
const previews = @import("clipboard_preview.zig");
const resize = @import("resize.zig");
const ui = oriel.ui;
const heap_leak_check = @import("launcher_options").heap_leak_check;
const LauncherHeap = if (heap_leak_check) @import("zigward").Ward(.{ .track_leaks = true }) else void;

const Shell = ui.View(@embedFile("views/launcher.oriel"));
const Row = ui.View(@embedFile("views/result.oriel"));
const base = 100;
const shell_style = 1000;
const row_style = 2000;
const row_base = 3000;
const visible_rows = resize.visible_rows;
const active_color: ui.Color = .{ 40, 62, 57, 1 };
const row_color: ui.Color = .{ 37, 53, 58, 1 };
const spacing = " \t\r\n";
const UpdatePhase = enum { idle, checking, ready, installing, installed, restarting, restart_failed, current, failed };
const UpdateRequest = enum(u32) { check = 10, install, restart };
const Commands = struct {
    pub const async_commands = updates.Commands.async_commands ++ .{"clipboard_preview"};
    pub const update_check = updates.Commands.update_check;
    pub const update_install = updates.Commands.update_install;
    pub const update_restart = updates.Commands.update_restart;
    pub const clipboard_preview = previews.load;
};

const State = struct {
    io: std.Io,
    allocator: std.mem.Allocator,
    apps: ?providers.Catalog = null,
    other: ?providers.Catalog = null,
    matches: std.ArrayList(usize) = .empty,
    mode: providers.Mode = .apps,
    query: [calculator.max_input]u8 = undefined,
    query_len: usize = 0,
    query_truncated: bool = false,
    selected: usize = 0,
    offset: usize = 0,
    result: [64]u8 = undefined,
    result_len: usize = 0,
    row_icons: [visible_rows]?[]u8 = .{null} ** visible_rows,
    message: []const u8 = "",
    preview: previews.Pane = .{},
    exclusive_layer: bool = false,
    resize_animation: resize.Animation = .{},
    update_phase: UpdatePhase = .idle,
    update_text: [64]u8 = undefined,
    update_text_len: usize = 0,

    fn count(self: *const State) usize {
        return self.matches.items.len + @intFromBool(self.result_len != 0);
    }

    fn entries(self: *const State) []const providers.Entry {
        const catalog = if (self.mode == .apps) self.apps else self.other;
        return if (catalog) |value| value.entries else &.{};
    }

    fn change_mode(self: *State, mode: providers.Mode) !void {
        var message: []const u8 = "";
        var other: ?providers.Catalog = if (mode == .apps) null else providers.load(self.allocator, self.io, mode) catch |err| blk: {
            if (err == error.OutOfMemory) return err;
            std.log.warn("launcher source: {s}", .{@errorName(err)});
            message = providers.load_error_message(mode, err);
            break :blk null;
        };
        errdefer if (other) |*catalog| catalog.deinit();
        const next = if (mode == .apps) self.apps else other;
        try self.matches.ensureTotalCapacity(self.allocator, if (next) |catalog| catalog.entries.len else 0);

        if (self.other) |*catalog| catalog.deinit();
        self.other = other;
        self.mode = mode;
        self.message = message;
    }
};

var state: State = undefined;

pub fn main(init: std.process.Init) !u8 {
    const status = try run(init);
    if (comptime heap_leak_check) {
        if (LauncherHeap.reportLeaks() != 0) return error.LauncherHeapLeak;
        std.log.info("Zigward: no live launcher allocations", .{});
    }
    if (comptime oriel.options.heap_leak_check) try oriel.checkHeapLeaks();
    return status;
}

fn run(init: std.process.Init) !u8 {
    const allocator = if (heap_leak_check) LauncherHeap.allocator else oriel.gpa;
    state = .{ .io = init.io, .allocator = allocator };
    defer state.matches.deinit(allocator);
    defer if (state.apps) |*catalog| catalog.deinit();
    defer if (state.other) |*catalog| catalog.deinit();
    defer updates.deinit();
    defer for (state.row_icons) |key| {
        if (key) |owned| allocator.free(owned);
    };
    if (comptime builtin.os.tag == .linux) {
        try oriel.hooks.subscribe(.{ .window_created = focus_layer_window });
    }
    ui.configure(.{ .boot = boot, .event = event, .timer = timer_fired, .resolved = command_resolved });
    return oriel.main(init, .{ .commands = Commands }, .{
        .app = app.build,
        .command_workers = 1,
        .window = .{
            .title = "Slatejump",
            .width = resize.initial.width,
            .height = resize.initial.height,
            .decorations = false,
            .resizable = false,
            .transparent = true,
            .always_on_top = true,
            .skip_taskbar = true,
            .placement = .{ .anchor = .center },
        },
    });
}

fn focus_layer_window(window: oriel.hooks.Window) void {
    if (window.native != .gtk or !std.mem.eql(u8, window.label, "main")) return;
    resize.watch_x11_layout(window.native.gtk);
    const is_layer: *const fn (*anyopaque) callconv(.c) c_int =
        @ptrCast(@alignCast(std.c.dlsym(null, "gtk_layer_is_layer_window") orelse return));
    if (is_layer(window.native.gtk) == 0) return;
    const set_keyboard: *const fn (*anyopaque, c_int) callconv(.c) void =
        @ptrCast(@alignCast(std.c.dlsym(null, "gtk_layer_set_keyboard_mode") orelse return));

    // Oriel's native window hook runs after layer setup and before mapping.
    // The compositor gives keyboard focus back when this launcher closes.
    const GTK_LAYER_SHELL_KEYBOARD_MODE_EXCLUSIVE = 1;
    set_keyboard(window.native.gtk, GTK_LAYER_SHELL_KEYBOARD_MODE_EXCLUSIVE);
    state.exclusive_layer = true;
}

fn id(comptime name: []const u8) i64 {
    return Shell.id(name, base);
}

fn boot(engine: *ui.Engine) !void {
    try Shell.prepare(&engine.tree, shell_style);
    try Row.prepare(&engine.tree, row_style);
    _ = try Shell.mount(&engine.tree, base, shell_style, &.{
        .{ .name = "message", .value = "" },
        .{ .name = "count", .value = "" },
        .{ .name = "action", .value = "Open" },
        .{ .name = "update_label", .value = update_label() },
    });
    engine.tree.root = engine.tree.get(base);
    if (comptime !providers.has_clipboard_history) {
        try ui.setVisible(&engine.tree, id("clipboard"), false);
    }
    state.apps = try providers.load(state.allocator, state.io, .apps);
    try state.matches.ensureTotalCapacity(state.allocator, state.entries().len);
    try search(engine);
    engine.backend.add_timer(engine.backend.ctx, engine, 1, 10);
}

fn timer_fired(engine: *ui.Engine, timer: u32) !void {
    if (timer == resize.timer_id) return state.resize_animation.tick(engine, state.io);
    if (comptime providers.has_clipboard_history) {
        if (timer == previews.timer_id) return state.preview.timer(engine);
    }
    try focus_search(engine, timer);
}

fn focus_search(engine: *ui.Engine, _: u32) !void {
    const input = engine.tree.get(id("search")).?;
    engine.focus.id = input.id;
    engine.backend.focus(engine.backend.ctx, input);
}

fn select_mode(engine: *ui.Engine, mode: providers.Mode) !void {
    if (!providers.has_clipboard_history and mode == .clipboard) return;
    if (mode == state.mode) return;
    try state.change_mode(mode);
    try search(engine);

    var field = engine.tree.get(id("search")).?.props;
    field.ph = switch (mode) {
        .apps => "Search apps or enter a calculation",
        .clipboard => "Search clipboard history",
        .windows => "Search open windows",
    };
    field.al = field.ph;
    try engine.tree.updateUiProps(id("search"), field);
    try focus_search(engine, 0);
}

fn matches(entry: providers.Entry, query: []const u8) bool {
    var words = std.mem.tokenizeAny(u8, query, spacing);
    while (words.next()) |word| {
        if (std.ascii.findIgnoreCase(entry.title, word) == null and
            std.ascii.findIgnoreCase(entry.detail, word) == null) return false;
    }
    return true;
}

fn search(engine: *ui.Engine) !void {
    const query = std.mem.trim(u8, state.query[0..state.query_len], spacing);
    state.matches.clearRetainingCapacity();
    if (!state.query_truncated) {
        const entries = state.entries();
        std.debug.assert(state.matches.capacity >= entries.len);
        // Rank name prefixes first for applications. Preserve source order for
        // clipboard history so the newest matching item stays at the top.
        const rank_apps = state.mode == .apps and query.len != 0;
        if (rank_apps) for (entries, 0..) |entry, index| {
            if (std.ascii.startsWithIgnoreCase(entry.title, query)) state.matches.appendAssumeCapacity(index);
        };
        for (entries, 0..) |entry, index| {
            if (rank_apps and std.ascii.startsWithIgnoreCase(entry.title, query)) continue;
            if (matches(entry, query)) state.matches.appendAssumeCapacity(index);
        }
    }
    state.result_len = 0;
    if (!state.query_truncated and state.mode == .apps) {
        if (calculator.evaluate(query)) |value| {
            const magnitude = @abs(value);
            const rendered = if (magnitude >= 1e15 or (magnitude != 0 and magnitude < 1e-7))
                try std.fmt.bufPrint(&state.result, "{e}", .{value})
            else
                try std.fmt.bufPrint(&state.result, "{d}", .{value});
            state.result_len = rendered.len;
        }
    }
    state.selected = 0;
    state.offset = 0;
    try render(engine);
}

fn render(engine: *ui.Engine) !void {
    const total = state.count();
    var counter: [48]u8 = undefined;
    const count = if (total == 0) "0 results" else try std.fmt.bufPrint(&counter, "{d} / {d}", .{ state.selected + 1, total });
    const message = if (state.query_truncated) "Search is too long" else if (state.message.len != 0) state.message else "No matching results";
    try Shell.update(&engine.tree, base, &.{
        .{ .name = "message", .value = message },
        .{ .name = "count", .value = count },
        .{ .name = "action", .value = if (is_copy()) "Copy" else if (state.mode == .windows) "Focus" else "Open" },
        .{ .name = "update_label", .value = update_label() },
    });
    try ui.setVisible(&engine.tree, id("empty"), total == 0);
    try color(engine, id("apps"), if (state.mode == .apps) active_color else null);
    try color(engine, id("clipboard"), if (state.mode == .clipboard) active_color else null);
    try color(engine, id("windows"), if (state.mode == .windows) active_color else null);
    try render_rows(engine, total);
    if (comptime providers.has_clipboard_history) try render_preview(engine);
    state.resize_animation.request(engine, state.io, total, state.mode == .clipboard);
}

fn render_preview(engine: *ui.Engine) !void {
    const visible = state.mode == .clipboard;
    const selection = if (visible and state.matches.items.len != 0)
        try std.fmt.parseUnsigned(u64, state.entries()[state.matches.items[state.selected]].value, 10)
    else
        null;
    try state.preview.sync(engine, id("results-body"), id("result-list"), visible, selection);
}

fn render_rows(engine: *ui.Engine, total: usize) !void {
    std.debug.assert(state.offset <= total);
    var ids: [visible_rows]i64 = undefined;
    const count = @min(ids.len, total - state.offset);
    for (ids[0..count], 0..) |*row, slot| {
        const index = state.offset + slot;
        const calc = state.result_len != 0 and index == 0;
        const entry = if (calc)
            providers.Entry{ .title = state.result[0..state.result_len], .detail = "Calculation", .value = "" }
        else
            state.entries()[state.matches.items[index - @intFromBool(state.result_len != 0)]];
        const tag = if (calc) "=" else switch (state.mode) {
            .apps => "APP",
            .clipboard => if (entry.clipboard_image) "IMG" else "CLIP",
            .windows => "WIN",
        };
        const bindings: []const ui.Binding = &.{
            .{ .name = "tag", .value = tag },
            .{ .name = "title", .value = entry.title },
            .{ .name = "detail", .value = entry.detail },
        };
        row.* = row_base + @as(i64, @intCast(slot * Row.node_count));
        if (engine.tree.get(row.*) == null) {
            if (state.row_icons[slot]) |key| state.allocator.free(key);
            state.row_icons[slot] = null;
            _ = try Row.mount(&engine.tree, row.*, row_style, bindings);
        } else try Row.update(&engine.tree, row.*, bindings);
        try render_icon(engine, row.*, slot, row_icon_key(entry, calc));
        try color(engine, row.*, if (index == state.selected) row_color else null);
    }
    if (!try engine.tree.stampKids(id("results"), ids[0..count])) return error.InvalidResultsView;
}

fn row_icon_key(entry: providers.Entry, calc: bool) []const u8 {
    if (calc or state.mode == .clipboard) return "";
    const icon = if (state.mode == .windows)
        providers.window_icon(if (state.apps) |catalog| catalog.entries else &.{}, entry)
    else
        entry.icon;
    return if (icon.len != 0) icon else icons.default_app;
}

fn render_icon(engine: *ui.Engine, row: i64, slot: usize, key: []const u8) !void {
    const prior = state.row_icons[slot];
    if (prior) |previous| {
        if (std.mem.eql(u8, previous, key)) return;
    }
    const owned = try state.allocator.dupe(u8, key);
    errdefer state.allocator.free(owned);
    const data = if (key.len != 0) try icons.load(state.allocator, key) else null;
    defer if (data) |bytes| state.allocator.free(bytes);
    const image = Row.id("icon", row);
    try engine.tree.setImageData(image, data);
    try ui.setVisible(&engine.tree, image, data != null);
    try ui.setVisible(&engine.tree, Row.id("badge", row), data == null);
    if (prior) |previous| state.allocator.free(previous);
    state.row_icons[slot] = owned;
}

fn color(engine: *ui.Engine, node: i64, background: ?ui.Color) !void {
    var props = engine.tree.get(node).?.props;
    const prior = if (props.bg) |fill| fill.color else null;
    if (std.meta.eql(prior, background)) return;
    props.bg = if (background) |fill| .{ .color = fill } else null;
    try engine.tree.updateUiProps(node, props);
}

fn is_copy() bool {
    return state.mode == .clipboard or (state.result_len != 0 and state.selected == 0);
}

fn move_selection(engine: *ui.Engine, down: bool) !void {
    if (state.count() == 0) return;
    state.selected = if (down) @min(state.selected + 1, state.count() - 1) else state.selected -| 1;
    if (state.selected < state.offset) state.offset = state.selected;
    if (state.selected - state.offset >= visible_rows) state.offset = state.selected - visible_rows + 1;
    try render(engine);
}

fn activate() !void {
    if (state.selected >= state.count()) return;
    if (state.result_len != 0 and state.selected == 0) {
        try providers.copy(state.io, state.result[0..state.result_len], "text/plain;charset=utf-8");
    } else {
        const index = state.matches.items[state.selected - @intFromBool(state.result_len != 0)];
        const entry = state.entries()[index];
        if (state.mode == .windows) {
            if (state.other) |*catalog| try focus_window(catalog, entry.window_id) else return;
        } else try providers.activate(state.allocator, state.io, state.mode, entry.value);
    }
    oriel.App.quit(0);
}

extern "gtk-4" fn gdk_display_get_default() ?*anyopaque;
extern "gtk-4" fn gdk_display_sync(display: *anyopaque) void;

fn focus_window(catalog: *providers.Catalog, window_id: u32) !void {
    if (comptime builtin.os.tag == .linux) {
        if (state.exclusive_layer) {
            if (oriel.App.getWindow("main")) |window| {
                // Release the layer-shell grab before asking the compositor
                // to activate another window. Sync flushes the unmap first.
                window.hide();
                errdefer window.show();
                if (gdk_display_get_default()) |display| gdk_display_sync(display);
                try catalog.focus(window_id);
                return;
            }
        }
    }
    try catalog.focus(window_id);
}

fn event(engine: *ui.Engine, node: i64, kind: []const u8, payload: []const u8) bool {
    return handle_event(engine, node, kind, payload) catch |err| {
        std.log.warn("launcher action: {s}", .{@errorName(err)});
        Shell.update(&engine.tree, base, &.{
            .{ .name = "message", .value = "" },
            .{ .name = "count", .value = "Action failed" },
            .{ .name = "action", .value = if (is_copy()) "Copy" else if (state.mode == .windows) "Focus" else "Open" },
            .{ .name = "update_label", .value = update_label() },
        }) catch |update_error| std.log.err("launcher view: {s}", .{@errorName(update_error)});
        return true;
    };
}

fn handle_event(engine: *ui.Engine, node: i64, kind: []const u8, payload: []const u8) !bool {
    const eq = std.mem.eql;
    if (eq(u8, kind, "input") and node == id("search")) {
        const input = try std.json.parseFromSlice([]const u8, state.allocator, payload, .{});
        defer input.deinit();
        state.query_truncated = input.value.len > state.query.len;
        state.query_len = if (state.query_truncated) 0 else input.value.len;
        @memcpy(state.query[0..state.query_len], input.value[0..state.query_len]);
        try search(engine);
        return true;
    }
    if (eq(u8, kind, "key")) return handle_key(engine, payload);
    if (!eq(u8, kind, "click")) return false;
    const target = click_target(engine, node) orelse return false;
    if (target == id("updates")) {
        try request_update(engine);
        return true;
    }
    if (target == id("apps")) try select_mode(engine, .apps) else if (target == id("clipboard"))
        try select_mode(engine, .clipboard)
    else if (target == id("windows"))
        try select_mode(engine, .windows)
    else {
        const start = target - row_base;
        if (start < 0 or @mod(start, Row.node_count) != 0) return false;
        const index = state.offset + @as(usize, @intCast(@divTrunc(start, Row.node_count)));
        if (index >= state.count() or index - state.offset >= visible_rows) return false;
        state.selected = index;
        if (state.mode == .clipboard) {
            try render(engine);
            try focus_search(engine, 0);
        } else try activate();
    }
    return true;
}

fn click_target(engine: *ui.Engine, id_clicked: i64) ?i64 {
    var cursor = engine.tree.get(id_clicked);
    while (cursor) |node| : (cursor = node.parent) {
        if (node.props.click) return node.id;
    }
    return null;
}

fn handle_key(engine: *ui.Engine, payload: []const u8) !bool {
    const parsed = try std.json.parseFromSlice(std.json.Value, state.allocator, payload, .{});
    defer parsed.deinit();
    if (parsed.value != .array or parsed.value.array.items.len == 0) return false;
    const key = parsed.value.array.items[0];
    if (key != .string) return false;
    const eq = std.mem.eql;
    if (eq(u8, key.string, "Tab")) {
        const args = parsed.value.array.items;
        const modifiers = if (args.len > 1 and args[1] == .integer) args[1].integer else 0;
        if (modifiers & ~@as(i64, 1) != 0) return false;
        const modes: []const providers.Mode = if (providers.has_clipboard_history)
            &.{ .apps, .clipboard, .windows }
        else
            &.{ .apps, .windows };
        const index = std.mem.indexOfScalar(providers.Mode, modes, state.mode) orelse unreachable;
        const step: usize = if (modifiers & 1 != 0) modes.len - 1 else 1;
        try select_mode(engine, modes[(index + step) % modes.len]);
        return true;
    }
    if (eq(u8, key.string, "Escape")) oriel.App.quit(0) else if (eq(u8, key.string, "Enter"))
        try activate()
    else if (eq(u8, key.string, "ArrowDown") or eq(u8, key.string, "ArrowUp"))
        try move_selection(engine, eq(u8, key.string, "ArrowDown"))
    else if (eq(u8, key.string, "F1")) try select_mode(engine, .apps) else if (eq(u8, key.string, "F2"))
        try select_mode(engine, .clipboard)
    else if (eq(u8, key.string, "F3"))
        try select_mode(engine, .windows)
    else if (eq(u8, key.string, "F4"))
        try request_update(engine)
    else
        return false;
    return true;
}

fn update_label() []const u8 {
    return switch (state.update_phase) {
        .idle => "Check for updates",
        .checking => "Checking…",
        .ready => state.update_text[0..state.update_text_len],
        .installing => "Installing…",
        .installed => "Restart to update",
        .restarting => "Restarting…",
        .restart_failed => "Restart failed · Retry",
        .current => "Up to date",
        .failed => "Update failed · Retry",
    };
}

fn request_update(engine: *ui.Engine) !void {
    switch (state.update_phase) {
        .checking, .installing, .restarting => return,
        .ready => {
            try ui.invoke(engine, @intFromEnum(UpdateRequest.install), "update_install", .{});
            state.update_phase = .installing;
        },
        .installed, .restart_failed => {
            try ui.invoke(engine, @intFromEnum(UpdateRequest.restart), "update_restart", .{});
            state.update_phase = .restarting;
        },
        .idle, .current, .failed => {
            try ui.invoke(engine, @intFromEnum(UpdateRequest.check), "update_check", .{});
            state.update_phase = .checking;
        },
    }
    try render(engine);
}

fn command_resolved(engine: *ui.Engine, request: u32, ok: bool, payload: []const u8) !void {
    if (comptime providers.has_clipboard_history) {
        if (request == previews.request_id)
            return state.preview.resolved(engine, state.allocator, ok, payload);
    }
    try update_resolved(engine, request, ok, payload);
}

fn update_resolved(engine: *ui.Engine, request: u32, ok: bool, payload: []const u8) !void {
    if (!ok) {
        std.log.warn("launcher update: {s}", .{payload});
        state.update_phase = if (request == @intFromEnum(UpdateRequest.restart)) .restart_failed else .failed;
    } else switch (request) {
        @intFromEnum(UpdateRequest.check) => {
            const parsed = try std.json.parseFromSlice(?[]const u8, state.allocator, payload, .{});
            defer parsed.deinit();
            state.update_phase = if (parsed.value) |version| blk: {
                const label = std.fmt.bufPrint(&state.update_text, "Install {s}", .{version}) catch
                    std.fmt.bufPrint(&state.update_text, "Install update", .{}) catch unreachable;
                state.update_text_len = label.len;
                break :blk .ready;
            } else .current;
        },
        @intFromEnum(UpdateRequest.install) => state.update_phase = .installed,
        else => return,
    }
    try render(engine);
}
