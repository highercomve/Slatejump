const std = @import("std");
const oriel = @import("oriel");
const roots: []const []const u8 = &.{ "build.zig", "main.zig", "providers.zig", "calculator.zig" };
const generated: []const []const u8 = &.{ "zig-pkg", ".zig-cache", "zig-out" };

pub fn build(b: *std.Build) void {
    const target = oriel.resolveTarget(b, b.standardTargetOptions(.{}));
    const optimize = b.standardOptimizeOption(.{});
    const heap_leak_check = b.option(bool, "heap_leak_check", "Check launcher-owned allocations at shutdown") orelse false;
    const dep = b.dependency("oriel", .{
        .target = target,
        .optimize = optimize,
        .zig_ui = true,
        .heap_leak_check = b.option(bool, "framework_heap_leak_check", "Also check Oriel's framework heap at shutdown") orelse false,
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
        .name = "slatejump",
        .root_source_file = b.path("main.zig"),
        .icon = b.path("assets/icon.png"),
        .frontend = .{ .dir = "views", .dist = ".", .dev = null, .types_path = null, .build_command = null, .install_command = null },
        .package = .{
            .id = "io.github.highercomve.Slatejump",
            .name = "Slatejump",
            .summary = "Keyboard launcher for Hyprland",
            .categories = "Utility;",
            .version = "0.1.0",
        },
    });
    link_gio(launcher.exe.root_module);
    const options = b.addOptions();
    options.addOption(bool, "heap_leak_check", heap_leak_check);
    launcher.exe.root_module.addOptions("launcher_options", options);

    const tests = b.addTest(.{ .root_module = b.createModule(.{
        .root_source_file = b.path("calculator.zig"),
        .target = target,
        .optimize = optimize,
    }) });
    const test_step = b.step("test", "Test expressions and provider ownership");
    test_step.dependOn(&b.addRunArtifact(tests).step);

    if (b.lazyDependency("zigward", .{ .target = target, .optimize = optimize })) |ward| {
        if (heap_leak_check) launcher.exe.root_module.addImport("zigward", ward.module("zigward"));
        const provider_tests = b.addTest(.{ .root_module = b.createModule(.{
            .root_source_file = b.path("providers.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{.{ .name = "zigward", .module = ward.module("zigward") }},
        }) });
        link_gio(provider_tests.root_module);
        test_step.dependOn(&b.addRunArtifact(provider_tests).step);
    }
    if (b.lazyImport(@This(), "zigward")) |ward| ward.addCheckStep(b, .{
        .roots = roots,
        .exclude = generated,
    });
    if (b.lazyImport(@This(), "zigatlas")) |atlas| _ = atlas.addAtlasStep(b, .{
        .roots = roots,
        .exclude = generated,
        .layers = &.{
            .{ .name = "build", .paths = &.{"build.zig"} },
            .{ .name = "ui", .paths = &.{"main.zig"}, .thin = true },
            .{ .name = "providers", .paths = &.{"providers.zig"} },
            .{ .name = "calculator", .paths = &.{"calculator.zig"} },
        },
    });
}

fn link_gio(module: *std.Build.Module) void {
    module.linkSystemLibrary("gio-2.0", .{});
    module.linkSystemLibrary("gobject-2.0", .{});
    module.linkSystemLibrary("glib-2.0", .{});
}
