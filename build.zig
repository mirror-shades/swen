const std = @import("std");
const sdl = @import("sdl");
const builtin = @import("builtin");

pub fn build(b: *std.Build) void {
    const default_target: std.Target.Query = if (builtin.os.tag == .windows)
        .{ .abi = .msvc }
    else
        .{};
    const target = b.standardTargetOptions(.{ .default_target = default_target });
    const optimize = b.standardOptimizeOption(.{});

    const target_info = target.result;
    const is_windows = target_info.os.tag == .windows;

    const backend = b.option([]const u8, "backend", "Rendering backend: sdl_renderer|skia_gl") orelse "sdl_renderer";

    const sdl_config_path = b.option([]const u8, "sdl_config_path", "Path to SDL.zig config JSON") orelse ".build_config/sdl.json";
    ensureSdlConfig(b, sdl_config_path, is_windows);

    const skia_root = b.option([]const u8, "skia_root", "Path to Skia source root (for headers)") orelse "";
    const skia_lib = b.option([]const u8, "skia_lib", "Path to Skia library (typically libskia.a)") orelse "";

    const exe = b.addExecutable(.{
        .name = "swen",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/main.zig"),
            .target = target,
            .optimize = optimize,
        }),
    });

    const sdk = sdl.init(b, .{ .maybe_config_path = sdl_config_path });

    sdk.link(exe, .dynamic, sdl.Library.SDL2);
    exe.root_module.addImport("sdl", sdk.getWrapperModule());

    const options = b.addOptions();
    options.addOption([]const u8, "backend", backend);
    exe.root_module.addOptions("build_options", options);

    exe.linkLibC();

    if (std.mem.eql(u8, backend, "skia_gl")) {
        if (skia_root.len == 0) @panic("backend=skia_gl requires -Dskia_root=/path/to/skia");
        if (skia_lib.len == 0) @panic("backend=skia_gl requires -Dskia_lib=/path/to/libskia.a");

        exe.addIncludePath(.{ .cwd_relative = skia_root });
        exe.addCSourceFile(.{
            .file = b.path("src/render/skia_shim.cpp"),
            .flags = &[_][]const u8{ "-std=c++17" },
        });
        exe.linkLibCpp();
        switch (target_info.os.tag) {
            .windows => exe.linkSystemLibrary("opengl32"),
            .macos => exe.linkFramework("OpenGL"),
            else => exe.linkSystemLibrary("GL"),
        }
        exe.addObjectFile(.{ .cwd_relative = skia_lib });
    }

    if (is_windows) {
        const sdl_dll: std.Build.LazyPath = .{
            .cwd_relative = "C:/Users/User/scoop/apps/sdl2/current/lib/SDL2.dll",
        };
        const dll_install = b.addInstallFileWithDir(sdl_dll, .bin, "SDL2.dll");
        b.getInstallStep().dependOn(&dll_install.step);
    }

    b.installArtifact(exe);

    const run_cmd = b.addRunArtifact(exe);
    run_cmd.step.dependOn(b.getInstallStep());
    if (b.args) |args| {
        run_cmd.addArgs(args);
    }
    const run_step = b.step("run", "Run the program");
    run_step.dependOn(&run_cmd.step);
}

fn ensureSdlConfig(b: *std.Build, config_path: []const u8, is_windows: bool) void {
    _ = b;
    var cwd = std.fs.cwd();
    const dir = std.fs.path.dirname(config_path) orelse ".";
    cwd.makePath(dir) catch @panic("failed to create SDL config directory");

    // If the config exists, respect it.
    const existing = cwd.openFile(config_path, .{}) catch |err| switch (err) {
        error.FileNotFound => blk: {
            var file = cwd.createFile(config_path, .{ .truncate = true }) catch @panic("failed to create SDL config file");
            defer file.close();

            const windows_fallback =
                // Prefer an env-var override on Windows. SDL.zig expects a JSON config; we can't
                // reliably infer the user's SDL2 install location otherwise.
                // If unset, fallback to the old path so existing setups keep working.
                "{\"x86_64-windows-msvc\":{\"include\":\"C:/Users/User/scoop/apps/sdl2/current/include\",\"libs\":\"C:/Users/User/scoop/apps/sdl2/current/lib\",\"bin\":\"C:/Users/User/scoop/apps/sdl2/current/lib\"}}";

            const json = if (is_windows)
                windows_fallback
            else
                "{\"x86_64-linux-gnu\":{\"include\":\"/usr/include/SDL2\",\"libs\":\"/usr/lib\",\"bin\":\"/usr/lib\"}}";

            file.writeAll(json) catch @panic("failed to write SDL config");
            break :blk null;
        },
        else => @panic("failed to read SDL config"),
    };
    if (existing) |f| f.close();
}
