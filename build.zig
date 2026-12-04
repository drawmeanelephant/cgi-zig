const std = @import("std");
pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const is_windows = target.result.os.tag == .windows;
    const server_source = if (is_windows) "src/main_windows.zig" else "src/main.zig";
    const exe = b.addExecutable(.{ .name = "cgid", .root_module = b.createModule(.{ .root_source_file = b.path(server_source), .target = target, .optimize = optimize, .link_libc = true }) });
    if (is_windows) {
        exe.root_module.linkSystemLibrary("ws2_32", .{});
        const tray = b.addExecutable(.{ .name = "cgibar", .root_module = b.createModule(.{ .target = target, .optimize = optimize, .link_libc = true }) });
        tray.root_module.addCSourceFile(.{ .file = b.path("src/tray.c"), .flags = &.{} });
        tray.subsystem = .windows;
        for ([_][]const u8{ "user32", "shell32", "gdi32", "advapi32", "ole32" }) |lib| tray.root_module.linkSystemLibrary(lib, .{});
        b.installArtifact(tray);
    } else {
        const c = b.addTranslateC(.{ .root_source_file = b.path("src/platform.h"), .target = target, .optimize = optimize });
        exe.root_module.addImport("c", c.createModule());
    }
    b.installArtifact(exe);

    const wants_menubar = b.option(bool, "menubar", "Build the macOS menu bar controller") orelse (target.result.os.tag == .macos);
    if (wants_menubar and target.result.os.tag == .macos) {
        const compile_menubar = b.addSystemCommand(&.{"sh"});
        compile_menubar.addFileArg(b.path("tools/build-menubar.sh"));
        compile_menubar.addFileArg(b.path("src/menubar.swift"));
        const menubar_output = compile_menubar.addOutputFileArg2("cgibar", .{});
        const install_menubar = b.addInstallFileWithDir(menubar_output, .bin, "cgibar");
        b.getInstallStep().dependOn(&install_menubar.step);

        const bundle = b.addSystemCommand(&.{"sh"});
        bundle.addFileArg(b.path("tools/build-appbundle.sh"));
        bundle.addArtifactArg(exe);
        bundle.addFileArg(menubar_output);
        bundle.addArg("examples");
        bundle.has_side_effects = true;
        const app_output = bundle.addOutputDirectoryArg2("cgi-zig.app", .{});
        const install_app = b.addInstallDirectory(.{ .source_dir = app_output, .install_dir = .prefix, .install_subdir = "cgi-zig.app" });
        b.getInstallStep().dependOn(&install_app.step);
    }
}
