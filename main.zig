const std = @import("std");
const oriel = @import("oriel");
const app = @import("oriel_app");
const calculator = @import("calculator.zig");
const providers = @import("providers.zig");
const ui = oriel.ui;

const Shell = ui.View(@embedFile("views/launcher.oriel"));
const Row = ui.View(@embedFile("views/result.oriel"));
const base = 100;
const shell_style = 1000;
const row_style = 2000;
const row_base = 3000;
const visible_rows = 7;
const active_color: ui.Color = .{ 40, 62, 57, 1 };
const row_color: ui.Color = .{ 37, 53, 58, 1 };
const spacing = " \t\r\n";

const State = struct {
    io: std.Io,
    allocator: std.mem.Allocator,
    apps_arena: std.heap.ArenaAllocator,
    mode_arena: std.heap.ArenaAllocator,
    apps: []providers.Entry = &.{},
    entries: []providers.Entry = &.{},
    matches: std.ArrayList(usize) = .empty,
    mode: providers.Mode = .apps,
    query: [calculator.max_input]u8 = undefined,
    query_len: usize = 0,
    query_truncated: bool = false,
    selected: usize = 0,
    offset: usize = 0,
    result: [64]u8 = undefined,
    result_len: usize = 0,
    message: []const u8 = "",

    fn count(self: *const State) usize {
        return self.matches.items.len + @intFromBool(self.result_len != 0);
    }
};

var state: State = undefined;

pub fn main(init: std.process.Init) !u8 {
    state = .{ .io = init.io, .allocator = init.gpa, .apps_arena = .init(init.gpa), .mode_arena = .init(init.gpa) };
    defer state.apps_arena.deinit();
    defer state.mode_arena.deinit();
    defer state.matches.deinit(init.gpa);
    ui.configure(.{ .boot = boot, .event = event, .timer = focus_search });
    return oriel.main(init, .{ .commands = struct {} }, .{
        .app = app.build,
        .command_workers = 1,
        .window = .{
            .title = "Oriel Launcher",
            .width = 652,
            .height = 448,
            .decorations = false,
            .resizable = false,
            .transparent = true,
            .always_on_top = true,
            .skip_taskbar = true,
            .placement = .{ .anchor = .center },
        },
    });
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
    });
    engine.tree.root = engine.tree.get(base);
    state.apps = try providers.load(state.apps_arena.allocator(), state.io, .apps);
    state.entries = state.apps;
    try search(engine);
    engine.backend.add_timer(engine.backend.ctx, engine, 1, 10);
}

fn focus_search(engine: *ui.Engine, _: u32) !void {
    const input = engine.tree.get(id("search")).?;
    engine.focus.id = input.id;
    engine.backend.focus(engine.backend.ctx, input);
}

fn select_mode(engine: *ui.Engine, mode: providers.Mode) !void {
    if (mode == state.mode) return;
    state.mode = mode;
    state.message = "";
    state.entries = &.{};
    _ = state.mode_arena.reset(.free_all);
    state.entries = if (mode == .apps) state.apps else providers.load(state.mode_arena.allocator(), state.io, mode) catch |err| blk: {
        if (err == error.OutOfMemory) return err;
        std.log.warn("launcher source: {s}", .{@errorName(err)});
        state.message = if (mode == .clipboard) "Clipboard history is unavailable" else "Window list is unavailable";
        break :blk &.{};
    };
    var field = engine.tree.get(id("search")).?.props;
    field.ph = switch (mode) {
        .apps => "Search apps or enter a calculation",
        .clipboard => "Search clipboard history",
        .windows => "Search open windows",
    };
    field.al = field.ph;
    try engine.tree.updateUiProps(id("search"), field);
    try search(engine);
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
        try state.matches.ensureTotalCapacity(state.allocator, state.entries.len);
        // Rank name prefixes first for applications. Preserve source order for
        // clipboard history so the newest matching item stays at the top.
        const rank_apps = state.mode == .apps and query.len != 0;
        if (rank_apps) for (state.entries, 0..) |entry, index| {
            if (std.ascii.startsWithIgnoreCase(entry.title, query)) state.matches.appendAssumeCapacity(index);
        };
        for (state.entries, 0..) |entry, index| {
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
    });
    try ui.setVisible(&engine.tree, id("empty"), total == 0);
    try color(engine, id("apps"), if (state.mode == .apps) active_color else null);
    try color(engine, id("clipboard"), if (state.mode == .clipboard) active_color else null);
    try color(engine, id("windows"), if (state.mode == .windows) active_color else null);
    try render_rows(engine, total);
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
            state.entries[state.matches.items[index - @intFromBool(state.result_len != 0)]];
        const tag = if (calc) "=" else switch (state.mode) {
            .apps => "APP",
            .clipboard => "CLIP",
            .windows => "WIN",
        };
        const bindings: []const ui.Binding = &.{
            .{ .name = "tag", .value = tag },
            .{ .name = "title", .value = entry.title },
            .{ .name = "detail", .value = entry.detail },
        };
        row.* = row_base + @as(i64, @intCast(slot * Row.node_count));
        if (engine.tree.get(row.*) == null) {
            _ = try Row.mount(&engine.tree, row.*, row_style, bindings);
        } else try Row.update(&engine.tree, row.*, bindings);
        try color(engine, row.*, if (index == state.selected) row_color else null);
    }
    if (!try engine.tree.stampKids(id("results"), ids[0..count])) return error.InvalidResultsView;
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

fn activate(engine: *ui.Engine) !void {
    if (state.selected >= state.count()) return;
    if (state.result_len != 0 and state.selected == 0) {
        try providers.copy(state.io, state.result[0..state.result_len], "text/plain;charset=utf-8");
    } else {
        const index = state.matches.items[state.selected - @intFromBool(state.result_len != 0)];
        try providers.activate(engine.gpa, state.io, state.mode, state.entries[index].value);
    }
    oriel.App.quit(0);
}

fn event(engine: *ui.Engine, node: i64, kind: []const u8, payload: []const u8) bool {
    return handle_event(engine, node, kind, payload) catch |err| {
        std.log.warn("launcher action: {s}", .{@errorName(err)});
        Shell.update(&engine.tree, base, &.{
            .{ .name = "message", .value = "" },
            .{ .name = "count", .value = "Action failed" },
            .{ .name = "action", .value = if (is_copy()) "Copy" else if (state.mode == .windows) "Focus" else "Open" },
        }) catch |update_error| std.log.err("launcher view: {s}", .{@errorName(update_error)});
        return true;
    };
}

fn handle_event(engine: *ui.Engine, node: i64, kind: []const u8, payload: []const u8) !bool {
    const eq = std.mem.eql;
    if (eq(u8, kind, "input") and node == id("search")) {
        const input = try std.json.parseFromSlice([]const u8, engine.gpa, payload, .{});
        defer input.deinit();
        state.query_truncated = input.value.len > state.query.len;
        state.query_len = if (state.query_truncated) 0 else input.value.len;
        @memcpy(state.query[0..state.query_len], input.value[0..state.query_len]);
        try search(engine);
        return true;
    }
    if (eq(u8, kind, "key")) return handle_key(engine, payload);
    if (!eq(u8, kind, "click")) return false;
    if (node == id("apps")) try select_mode(engine, .apps) else if (node == id("clipboard"))
        try select_mode(engine, .clipboard)
    else if (node == id("windows"))
        try select_mode(engine, .windows)
    else {
        const start = node - row_base;
        if (start < 0 or @mod(start, Row.node_count) != 0) return false;
        const index = state.offset + @as(usize, @intCast(@divTrunc(start, Row.node_count)));
        if (index >= state.count() or index - state.offset >= visible_rows) return false;
        state.selected = index;
        try activate(engine);
    }
    return true;
}

fn handle_key(engine: *ui.Engine, payload: []const u8) !bool {
    const parsed = try std.json.parseFromSlice(std.json.Value, engine.gpa, payload, .{});
    defer parsed.deinit();
    if (parsed.value != .array or parsed.value.array.items.len == 0) return false;
    const key = parsed.value.array.items[0];
    if (key != .string) return false;
    const eq = std.mem.eql;
    if (eq(u8, key.string, "Escape")) oriel.App.quit(0) else if (eq(u8, key.string, "Enter"))
        try activate(engine)
    else if (eq(u8, key.string, "ArrowDown") or eq(u8, key.string, "ArrowUp"))
        try move_selection(engine, eq(u8, key.string, "ArrowDown"))
    else if (eq(u8, key.string, "F1")) try select_mode(engine, .apps) else if (eq(u8, key.string, "F2"))
        try select_mode(engine, .clipboard)
    else if (eq(u8, key.string, "F3"))
        try select_mode(engine, .windows)
    else
        return false;
    return true;
}
