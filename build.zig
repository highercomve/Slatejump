const std = @import("std");
const oriel = @import("oriel");

pub fn build(b: *std.Build) void {
    const target = oriel.resolveTarget(b, b.standardTargetOptions(.{}));
    const optimize = b.standardOptimizeOption(.{});
    const dep = b.dependency("oriel", .{
        .target = target,
        .optimize = optimize,
        .zig_ui = true,
        .layer_shell = true,
        .tray = false,
        .updater = false,
        .media_server = false,
        .sql = false,
        .fs_watch = false,
        .dialog = false,
        .notification = false,
        .store = false,
        .menu = false,
        .network = false,
        .share = false,
        .video = false,
        .global_shortcut = false,
        .input = false,
        .clipboard = false,
    });
    const launcher = oriel.addApp(b, dep, .{
        .name = "oriel-launcher",
        .root_source_file = b.path("main.zig"),
        .frontend = .{ .dir = "views", .dist = ".", .dev = null, .types_path = null, .build_command = null, .install_command = null },
        .package = .{ .id = "dev.oriel.Launcher", .name = "Oriel Launcher", .version = "0.1.0" },
    });
    launcher.exe.root_module.linkSystemLibrary("gio-2.0", .{});
    launcher.exe.root_module.linkSystemLibrary("gobject-2.0", .{});
    launcher.exe.root_module.linkSystemLibrary("glib-2.0", .{});

    const tests = b.addTest(.{ .root_module = b.createModule(.{
        .root_source_file = b.path("calculator.zig"),
        .target = target,
        .optimize = optimize,
    }) });
    b.step("test", "Test calculator expressions").dependOn(&b.addRunArtifact(tests).step);
}
