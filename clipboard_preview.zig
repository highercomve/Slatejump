const std = @import("std");
const builtin = @import("builtin");
const ui = @import("oriel").ui;
const providers = @import("providers.zig");
const Allocator = std.mem.Allocator;

const View = ui.View(@embedFile("views/clipboard-preview.oriel"));
const preview_base = 8000;
const preview_style = 2600;
pub const request_id = 20;
pub const timer_id = 2;
const preview_delay_ms = 100;
const max_input_bytes = 16 * 1024 * 1024;
const max_text_bytes = 4096;
const max_decoded_pixels = 40_000_000;
const max_preview_side_px = 384;

const Result = struct {
    kind: []const u8,
    detail: []const u8 = "",
    body: []const u8 = "",
    image_b64: ?[]const u8 = null,
};

pub const Pane = struct {
    desired: ?u64 = null,
    active: ?u64 = null,
    timer_pending: bool = false,

    pub fn sync(self: *Pane, engine: *ui.Engine, container: i64, list: i64, visible: bool, selection: ?u64) !void {
        const fresh = engine.tree.get(preview_base) == null;
        if (!visible) {
            self.desired = null;
            if (!fresh) {
                if (!try engine.tree.stampKids(container, &.{list})) return error.InvalidPreviewContainer;
                engine.tree.destroy(preview_base);
            }
            return;
        }
        if (fresh) {
            try View.prepare(&engine.tree, preview_style);
            _ = try View.mount(&engine.tree, preview_base, preview_style, &bindings(.{ .kind = "Clipboard" }));
        }
        if (!try engine.tree.stampKids(container, &.{ list, preview_base })) return error.InvalidPreviewContainer;
        if (!fresh and self.desired == selection) return;
        self.desired = selection;
        try show(engine, .{
            .kind = "Clipboard",
            .body = if (selection != null) "Loading preview…" else "Select a clip to preview it.",
        });
        self.schedule(engine);
    }

    fn schedule(self: *Pane, engine: *ui.Engine) void {
        if (self.desired == null or self.active != null or self.timer_pending) return;
        self.timer_pending = true;
        engine.backend.add_timer(engine.backend.ctx, engine, timer_id, preview_delay_ms);
    }

    pub fn timer(self: *Pane, engine: *ui.Engine) !void {
        self.timer_pending = false;
        const selection = self.desired orelse return;
        if (self.active != null) return;
        self.active = selection;
        errdefer self.active = null;
        try ui.invoke(engine, request_id, "clipboard_preview", .{ .id = selection });
    }

    pub fn resolved(self: *Pane, engine: *ui.Engine, allocator: Allocator, ok: bool, payload: []const u8) !void {
        const completed = self.active orelse return;
        self.active = null;
        if (self.desired != completed) {
            self.schedule(engine);
            return;
        }
        if (!ok) {
            try show(engine, .{ .kind = "Clipboard", .body = "Preview unavailable for this clip." });
            return;
        }
        const parsed = try std.json.parseFromSlice(Result, allocator, payload, .{});
        defer parsed.deinit();
        if (parsed.value.image_b64) |encoded| {
            const decoder = std.base64.standard.Decoder;
            const bytes = try allocator.alloc(u8, try decoder.calcSizeForSlice(encoded));
            defer allocator.free(bytes);
            try decoder.decode(bytes, encoded);
            try apply(engine, parsed.value, bytes);
        } else try show(engine, parsed.value);
    }
};

fn bindings(result: Result) [3]ui.Binding {
    return .{
        .{ .name = "kind", .value = result.kind },
        .{ .name = "detail", .value = result.detail },
        .{ .name = "body", .value = result.body },
    };
}

fn show(engine: *ui.Engine, result: Result) !void {
    try apply(engine, result, null);
}

fn apply(engine: *ui.Engine, result: Result, image: ?[]const u8) !void {
    try View.update(&engine.tree, preview_base, &bindings(result));
    const image_id = View.id("preview-image", preview_base);
    try engine.tree.setImageData(image_id, image);
    try ui.setVisible(&engine.tree, image_id, image != null);
    try ui.setVisible(&engine.tree, View.id("preview-text", preview_base), image == null);
}

const Args = struct { id: u64 };

pub fn load(arena: Allocator, io: std.Io, args: Args) !Result {
    if (comptime builtin.os.tag != .linux) return error.ProviderUnavailable;
    var id: [20]u8 = undefined;
    const key = try std.fmt.bufPrint(&id, "{d}", .{args.id});
    const data = try providers.decode_clipboard(arena, io, key, max_input_bytes);
    const size = try std.fmt.allocPrint(arena, "{B}", .{data.len});
    if (linux.is_image(data)) {
        return linux.image(arena, data) catch .{
            .kind = "Image",
            .detail = size,
            .body = "This image is too large or could not be decoded.",
        };
    }
    if (!std.unicode.utf8ValidateSlice(data) or std.mem.indexOfScalar(u8, data, 0) != null)
        return .{ .kind = "Binary", .detail = size, .body = "Preview unavailable for this file type." };

    var cutoff = @min(data.len, max_text_bytes);
    while (cutoff < data.len and data[cutoff] & 0xc0 == 0x80) cutoff -= 1;
    const body = if (cutoff == data.len) data else try std.fmt.allocPrint(arena, "{s}\n…", .{data[0..cutoff]});
    return .{ .kind = "Text", .detail = size, .body = if (body.len == 0) "(Empty text)" else body };
}

const linux = struct {
    const Loader = opaque {};
    const Pixbuf = opaque {};
    const Dimensions = struct { width: c_int = 0, height: c_int = 0, too_large: bool = false };

    extern "gio-2.0" fn g_content_type_guess(?[*:0]const u8, [*]const u8, usize, ?*c_int) ?[*:0]u8;
    extern "gio-2.0" fn g_content_type_get_mime_type([*:0]const u8) ?[*:0]u8;
    extern "glib-2.0" fn g_free(?*anyopaque) void;
    extern "gobject-2.0" fn g_object_unref(*anyopaque) void;
    extern "gobject-2.0" fn g_signal_connect_data(*anyopaque, [*:0]const u8, *const anyopaque, *anyopaque, ?*anyopaque, c_uint) c_ulong;
    extern "gdk_pixbuf-2.0" fn gdk_pixbuf_loader_new() ?*Loader;
    extern "gdk_pixbuf-2.0" fn gdk_pixbuf_loader_write(*Loader, [*]const u8, usize, ?*anyopaque) c_int;
    extern "gdk_pixbuf-2.0" fn gdk_pixbuf_loader_close(*Loader, ?*anyopaque) c_int;
    extern "gdk_pixbuf-2.0" fn gdk_pixbuf_loader_set_size(*Loader, c_int, c_int) void;
    extern "gdk_pixbuf-2.0" fn gdk_pixbuf_loader_get_pixbuf(*Loader) ?*Pixbuf;
    extern "gdk_pixbuf-2.0" fn gdk_pixbuf_save_to_bufferv(*Pixbuf, *?[*]u8, *usize, [*:0]const u8, ?*anyopaque, ?*anyopaque, ?*anyopaque) c_int;

    fn is_image(data: []const u8) bool {
        const content = g_content_type_guess(null, data.ptr, @min(data.len, 4096), null) orelse return false;
        defer g_free(content);
        const mime = g_content_type_get_mime_type(content) orelse return false;
        defer g_free(mime);
        return std.mem.startsWith(u8, std.mem.span(mime), "image/");
    }

    fn image(allocator: Allocator, data: []const u8) !Result {
        const loader = gdk_pixbuf_loader_new() orelse return error.OutOfMemory;
        defer g_object_unref(loader);
        var closed = false;
        defer if (!closed) {
            _ = gdk_pixbuf_loader_close(loader, null);
        };
        var dims: Dimensions = .{};
        _ = g_signal_connect_data(loader, "size-prepared", @ptrCast(&size_prepared), &dims, null, 0);
        var offset: usize = 0;
        while (offset < data.len) {
            const chunk = data[offset..][0..@min(16 * 1024, data.len - offset)];
            if (gdk_pixbuf_loader_write(loader, chunk.ptr, chunk.len, null) == 0) return error.InvalidImage;
            if (dims.too_large) return error.PreviewTooLarge;
            offset += chunk.len;
        }
        const valid = gdk_pixbuf_loader_close(loader, null) != 0;
        closed = true;
        if (!valid or dims.too_large) return error.InvalidImage;
        const pixbuf = gdk_pixbuf_loader_get_pixbuf(loader) orelse return error.InvalidImage;
        return .{
            .kind = "Image",
            .detail = try std.fmt.allocPrint(allocator, "{d} × {d} px", .{ dims.width, dims.height }),
            .image_b64 = try encode(allocator, pixbuf),
        };
    }

    fn size_prepared(loader: *Loader, width: c_int, height: c_int, data: *anyopaque) callconv(.c) void {
        const dims: *Dimensions = @ptrCast(@alignCast(data));
        dims.* = .{ .width = width, .height = height };
        if (width <= 0 or height <= 0 or @as(i64, width) * @as(i64, height) > max_decoded_pixels) {
            dims.too_large = true;
            gdk_pixbuf_loader_set_size(loader, 1, 1);
            return;
        }
        const longest = @max(width, height);
        if (longest <= max_preview_side_px) return;
        gdk_pixbuf_loader_set_size(
            loader,
            @intCast(@max(1, @divTrunc(@as(i64, width) * max_preview_side_px, longest))),
            @intCast(@max(1, @divTrunc(@as(i64, height) * max_preview_side_px, longest))),
        );
    }

    fn encode(allocator: Allocator, pixbuf: *Pixbuf) ![]const u8 {
        var buffer: ?[*]u8 = null;
        var length: usize = 0;
        if (gdk_pixbuf_save_to_bufferv(pixbuf, &buffer, &length, "png", null, null, null) == 0) return error.EncodeFailed;
        const bytes = buffer orelse return error.EncodeFailed;
        defer g_free(bytes);
        const encoder = std.base64.standard.Encoder;
        const encoded = try allocator.alloc(u8, encoder.calcSize(length));
        return encoder.encode(encoded, bytes[0..length]);
    }
};
