const std = @import("std");
const builtin = @import("builtin");
const Allocator = std.mem.Allocator;

pub const default_app = "application-x-executable";
const size_px = 32;

pub fn load(allocator: Allocator, key: []const u8) !?[]u8 {
    return switch (builtin.os.tag) {
        .linux => linux.load(allocator, key),
        .macos => macos.load(allocator, key),
        else => null,
    };
}

const linux = struct {
    const Display = opaque {};
    const Theme = opaque {};
    const Icon = opaque {};
    const Paintable = opaque {};
    const File = opaque {};
    const Stream = opaque {};
    const Pixbuf = opaque {};

    extern "gtk-4" fn gdk_display_get_default() ?*Display;
    extern "gtk-4" fn gtk_icon_theme_get_for_display(*Display) *Theme;
    extern "gtk-4" fn gtk_icon_theme_has_gicon(*Theme, *Icon) c_int;
    extern "gtk-4" fn gtk_icon_theme_lookup_by_gicon(*Theme, *Icon, c_int, c_int, c_uint, c_uint) ?*Paintable;
    extern "gtk-4" fn gtk_icon_theme_lookup_icon(*Theme, [*:0]const u8, ?[*]const [*:0]const u8, c_int, c_int, c_uint, c_uint) ?*Paintable;
    extern "gtk-4" fn gtk_icon_paintable_get_file(*Paintable) ?*File;
    extern "gio-2.0" fn g_icon_new_for_string([*:0]const u8, ?*anyopaque) ?*Icon;
    extern "gio-2.0" fn g_file_is_native(*File) c_int;
    extern "gio-2.0" fn g_file_has_uri_scheme(*File, [*:0]const u8) c_int;
    extern "gio-2.0" fn g_file_read(*File, ?*anyopaque, ?*anyopaque) ?*Stream;
    extern "gdk_pixbuf-2.0" fn gdk_pixbuf_new_from_stream_at_scale(*Stream, c_int, c_int, c_int, ?*anyopaque, ?*anyopaque) ?*Pixbuf;
    extern "gdk_pixbuf-2.0" fn gdk_pixbuf_save_to_bufferv(*Pixbuf, *?[*]u8, *usize, [*:0]const u8, ?*anyopaque, ?*anyopaque, ?*anyopaque) c_int;
    extern "gobject-2.0" fn g_object_unref(*anyopaque) void;
    extern "glib-2.0" fn g_free(?*anyopaque) void;

    fn lookup(allocator: Allocator, theme: *Theme, key: []const u8) !?*Paintable {
        const name = try allocator.dupeZ(u8, key);
        defer allocator.free(name);
        if (g_icon_new_for_string(name, null)) |icon| {
            defer g_object_unref(icon);
            if (gtk_icon_theme_has_gicon(theme, icon) != 0)
                return gtk_icon_theme_lookup_by_gicon(theme, icon, size_px, 1, 0, 0);
        }
        return null;
    }

    fn load(allocator: Allocator, key: []const u8) !?[]u8 {
        const display = gdk_display_get_default() orelse return null;
        const theme = gtk_icon_theme_get_for_display(display);
        if (try lookup(allocator, theme, key)) |picture| {
            defer g_object_unref(picture);
            if (try encode(allocator, picture)) |bytes| return bytes;
        }
        const fallback = gtk_icon_theme_lookup_icon(theme, default_app, null, size_px, 1, 0, 0) orelse return null;
        defer g_object_unref(fallback);
        return encode(allocator, fallback);
    }

    fn encode(allocator: Allocator, picture: *Paintable) !?[]u8 {
        const file = gtk_icon_paintable_get_file(picture) orelse return null;
        defer g_object_unref(file);
        if (g_file_is_native(file) == 0 and g_file_has_uri_scheme(file, "resource") == 0) return null;
        const stream = g_file_read(file, null, null) orelse return null;
        defer g_object_unref(stream);
        const pixbuf = gdk_pixbuf_new_from_stream_at_scale(stream, size_px, size_px, 1, null, null) orelse return null;
        defer g_object_unref(pixbuf);
        var buffer: ?[*]u8 = null;
        var length: usize = 0;
        if (gdk_pixbuf_save_to_bufferv(pixbuf, &buffer, &length, "png", null, null, null) == 0) return null;
        const bytes = buffer orelse return null;
        defer g_free(bytes);
        return try allocator.dupe(u8, bytes[0..length]);
    }
};

const macos = struct {
    const apple = @import("apple.zig");
    const Object = apple.Object;
    const send = apple.send;
    const Point = extern struct { x: f64, y: f64 };
    const Size = extern struct { width: f64, height: f64 };
    const Rect = extern struct { origin: Point, size: Size };

    fn load(allocator: Allocator, path: []const u8) !?[]u8 {
        if (!std.fs.path.isAbsolute(path)) return null;
        const pool = apple.objc_autoreleasePoolPush();
        defer apple.objc_autoreleasePoolPop(pool);
        const name = send(Object, send(Object, apple.objc_getClass("NSString"), "alloc", .{}), "initWithBytes:length:encoding:", .{
            path.ptr, path.len, @as(c_ulong, 4), // UTF-8
        }) orelse return null;
        defer apple.objc_release(name);
        const workspace = send(Object, apple.objc_getClass("NSWorkspace"), "sharedWorkspace", .{});
        const source = send(Object, workspace, "iconForFile:", .{name}) orelse return null;

        const size: Size = .{ .width = size_px, .height = size_px };
        const image = send(Object, send(Object, apple.objc_getClass("NSImage"), "alloc", .{}), "initWithSize:", .{size}) orelse return null;
        defer apple.objc_release(image);
        send(void, image, "lockFocus", .{});
        send(void, source, "drawInRect:", .{@as(Rect, .{ .origin = .{ .x = 0, .y = 0 }, .size = size })});
        send(void, image, "unlockFocus", .{});

        const tiff = send(Object, image, "TIFFRepresentation", .{}) orelse return null;
        const rep = send(Object, apple.objc_getClass("NSBitmapImageRep"), "imageRepWithData:", .{tiff}) orelse return null;
        const png = send(Object, rep, "representationUsingType:properties:", .{
            @as(c_ulong, 4), @as(Object, null), // PNG
        }) orelse return null;
        const bytes = send(?[*]const u8, png, "bytes", .{}) orelse return null;
        return try allocator.dupe(u8, bytes[0..send(usize, png, "length", .{})]);
    }
};
