const std = @import("std");
const oriel = @import("oriel");
const roots: []const []const u8 = &.{ "build.zig", "main.zig", "providers.zig", "calculator.zig", "updates.zig", "icons.zig", "window_source.zig", "apple.zig", "clipboard_preview.zig", "resize.zig", "shortcuts" };
const generated: []const []const u8 = &.{ "zig-pkg", ".zig-cache", "zig-out" };

pub fn build(b: *std.Build) void {
    const package = @import("build.zig.zon");
    const target = oriel.resolveTarget(b, b.standardTargetOptions(.{}));
    const optimize = b.standardOptimizeOption(.{});
    const heap_leak_check = b.option(bool, "heap_leak_check", "Check launcher-owned allocations at shutdown") orelse false;
    const dep = b.dependency("oriel", .{
        .target = target,
        .optimize = optimize,
        .zig_ui = true,
        .heap_leak_check = b.option(bool, "framework_heap_leak_check", "Also check Oriel's framework heap at shutdown") orelse false,
        .layer_shell = target.result.os.tag == .linux,
        .tray = false,
        .updater = true,
        .media_server = false,
        .sql = false,
        .fs_watch = false,
        .dialog = false,
        .notification = false,
        .store = false,
        .menu = false,
        .network = false,
        .share = target.result.os.tag == .macos,
        .video = false,
        .global_shortcut = false,
        .input = false,
        .clipboard = false,
    });
    const app_id = "io.github.highercomve.Slatejump";
    const options = b.addOptions();
    options.addOption(bool, "heap_leak_check", heap_leak_check);
    options.addOption([]const u8, "version", package.version);
    options.addOption([]const u8, "app_id", app_id);
    const ward = b.lazyDependency("zigward", .{ .target = target, .optimize = optimize });
    var imports: std.ArrayList(std.Build.Module.Import) = .empty;
    imports.append(b.allocator, .{ .name = "launcher_options", .module = options.createModule() }) catch @panic("out of memory");
    if (heap_leak_check) {
        if (ward) |ward_dep| imports.append(b.allocator, .{ .name = "zigward", .module = ward_dep.module("zigward") }) catch @panic("out of memory");
    }
    const shortcut = add_shortcut(b, target, optimize);
    const launcher = oriel.addApp(b, dep, .{
        .name = "slatejump",
        .root_source_file = b.path("main.zig"),
        .imports = imports.items,
        .icon = b.path("assets/icon.png"),
        .frontend = .{ .dir = "views", .dist = ".", .dev = null, .types_path = null, .build_command = null, .install_command = null },
        .package = .{
            .id = app_id,
            .name = "Slatejump",
            .summary = "Keyboard launcher for Linux and macOS",
            .categories = "Utility;",
            .version = package.version,
            .contents = .{ .executables = b.allocator.dupe(*std.Build.Step.Compile, &.{shortcut}) catch @panic("out of memory") },
        },
        .update_public_key = std.mem.trim(u8, @embedFile("assets/update-public-key.txt"), " \t\r\n"),
    });
    if (target.result.os.tag == .linux) {
        link_gio(launcher.exe.root_module);
        launcher.exe.root_module.linkSystemLibrary("gtk4", .{});
        launcher.exe.root_module.linkSystemLibrary("gdk-pixbuf-2.0", .{});
        add_linux_windows(b, launcher.exe.root_module);
    }

    const test_step = b.step("test", "Test expressions, resize behavior, and provider ownership");
    for ([_][]const u8{ "calculator.zig", "resize.zig", "shortcuts/config.zig", "shortcuts/macos.zig" }) |source| {
        const tests = b.addTest(.{ .root_module = b.createModule(.{
            .root_source_file = b.path(source),
            .target = target,
            .optimize = optimize,
        }) });
        test_step.dependOn(&b.addRunArtifact(tests).step);
    }

    if (ward) |ward_dep| {
        const provider_tests = b.addTest(.{ .root_module = b.createModule(.{
            .root_source_file = b.path("providers.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{.{ .name = "zigward", .module = ward_dep.module("zigward") }},
        }) });
        if (target.result.os.tag == .linux) link_gio(provider_tests.root_module);
        test_step.dependOn(&b.addRunArtifact(provider_tests).step);
    }
    if (b.lazyImport(@This(), "zigward")) |ward_build| ward_build.addCheckStep(b, .{
        .roots = roots,
        .exclude = generated,
    });
    if (b.lazyImport(@This(), "zigatlas")) |atlas| _ = atlas.addAtlasStep(b, .{
        .roots = roots,
        .exclude = generated,
        .layers = &.{
            .{ .name = "build", .paths = &.{"build.zig"} },
            .{ .name = "ui", .paths = &.{"main.zig"}, .thin = true },
            .{ .name = "resize", .paths = &.{"resize.zig"} },
            .{ .name = "shortcuts", .paths = &.{"shortcuts/"} },
            .{ .name = "clipboard-preview", .paths = &.{"clipboard_preview.zig"} },
            .{ .name = "providers", .paths = &.{"providers.zig"} },
            .{ .name = "icons", .paths = &.{"icons.zig"} },
            .{ .name = "windows", .paths = &.{"window_source.zig"} },
            .{ .name = "apple", .paths = &.{"apple.zig"} },
            .{ .name = "updater", .paths = &.{"updates.zig"} },
            .{ .name = "calculator", .paths = &.{"calculator.zig"} },
        },
    });
}

fn add_shortcut(b: *std.Build, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode) *std.Build.Step.Compile {
    const module = b.createModule(.{
        .root_source_file = b.path("shortcuts/main.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });
    const exe = b.addExecutable(.{ .name = "slatejump-shortcut", .root_module = module });
    switch (target.result.os.tag) {
        .linux => link_gio(module),
        .macos => {
            if (macos_sdk(b)) |sdk| {
                module.addSystemFrameworkPath(.{ .cwd_relative = b.pathJoin(&.{ sdk, "System/Library/Frameworks" }) });
                module.addLibraryPath(.{ .cwd_relative = b.pathJoin(&.{ sdk, "usr/lib" }) });
            }
            module.linkFramework("Carbon", .{});
        },
        else => {},
    }
    b.installArtifact(exe);
    const check = b.step("check-shortcut", "Compile-check the global shortcut helper");
    check.dependOn(&b.addObject(.{
        .name = "shortcut-check",
        .root_module = b.createModule(.{
            .root_source_file = module.root_source_file,
            .target = target,
            .optimize = optimize,
            .link_libc = true,
        }),
    }).step);
    return exe;
}

fn macos_sdk(b: *std.Build) ?[]const u8 {
    if (b.graph.environ_map.get("SDKROOT")) |root| {
        const name = std.fs.path.basename(std.mem.trimEnd(u8, root, "/"));
        if (std.mem.startsWith(u8, name, "MacOSX") and std.mem.endsWith(u8, name, ".sdk")) return root;
    }
    if (b.graph.host.result.os.tag != .macos) return null;
    var code: u8 = 0;
    const output = b.runAllowFail(&.{ "xcrun", "--sdk", "macosx", "--show-sdk-path" }, &code, .ignore) catch return null;
    const path = std.mem.trim(u8, output, " \t\r\n");
    return if (path.len != 0) path else null;
}

fn link_gio(module: *std.Build.Module) void {
    module.linkSystemLibrary("gio-2.0", .{});
    module.linkSystemLibrary("gobject-2.0", .{});
    module.linkSystemLibrary("glib-2.0", .{});
}

fn add_linux_windows(b: *std.Build, module: *std.Build.Module) void {
    const protocol = b.path("native/wlr-foreign-toplevel-management.xml");
    const header = b.addSystemCommand(&.{ "wayland-scanner", "client-header" });
    header.addFileArg(protocol);
    const include = header.addOutputFileArg("wlr-foreign-toplevel-management.h");
    const code = b.addSystemCommand(&.{ "wayland-scanner", "private-code" });
    code.addFileArg(protocol);
    const generated_code = code.addOutputFileArg("wlr-foreign-toplevel-management.c");

    module.addIncludePath(include.dirname());
    module.addCSourceFile(.{ .file = generated_code, .flags = &.{} });
    module.addCSourceFile(.{ .file = b.path("native/windows-linux.c"), .flags = &.{ "-Wall", "-Wextra" } });
    module.linkSystemLibrary("wayland-client", .{});
    module.linkSystemLibrary("xcb", .{});
}
