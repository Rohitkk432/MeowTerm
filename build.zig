const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{
        .default_target = .{ .cpu_arch = .aarch64, .os_tag = .macos, .os_version_min = .{ .semver = .{ .major = 15, .minor = 0, .patch = 0 } } },
    });
    const optimize = b.standardOptimizeOption(.{});
    // The E2E suite's test mode (docs/dev-notes/e2e/E2E-SPEC.md): socket commands that deliver events inside the
    // app. Off by default; a build with it on is for scripts/e2e/run.sh only.
    const test_mode = b.option(bool, "test-mode", "Build the E2E test mode (off by default)") orelse false;
    // The dev variant (docs/fix-ac-probe.md): a normal app with its own bundle id, folders, log and web-view store, so it
    // runs beside the main MeowTerm. Build it with `--prefix zig-out-dev`.
    const dev = b.option(bool, "dev", "Build the MeowTerm Dev variant that runs beside the main app (off by default)") orelse false;
    // The version is the single source in build.zig.zon. The build number (CFBundleVersion) defaults
    // to 1; scripts/release.sh passes the commit count.
    const zon = @import("build.zig.zon");
    const build_number = b.option([]const u8, "build-number", "CFBundleVersion of the app bundle (default 1)") orelse "1";
    const opts = b.addOptions();
    opts.addOption([]const u8, "version", zon.version);
    opts.addOption([]const u8, "build_number", build_number);
    opts.addOption(bool, "test_mode", test_mode);
    opts.addOption(bool, "dev", dev);

    // ghostty.h is Ghostty's internal embedding API; see docs/DESIGN.md section 3.1.
    const tc = b.addTranslateC(.{
        .root_source_file = b.path("vendor/ghostty/ghostty.h"),
        .target = target,
        .optimize = optimize,
    });
    tc.addSystemIncludePath(.{ .cwd_relative = "/usr/include" });

    const root = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
        .link_libcpp = true,
    });
    root.addImport("ghostty_c", tc.createModule());
    root.addImport("build_options", opts.createModule());
    if (b.lazyDependency("zig_objc", .{ .target = target, .optimize = optimize })) |dep| {
        root.addImport("objc", dep.module("objc"));
    }
    root.addObjectFile(b.path("vendor/ghostty/libghostty-internal.a"));
    for ([_][]const u8{
        "AppKit",      "Foundation", "QuartzCore", "Metal",    "MetalKit",
        "CoreText",    "CoreGraphics", "CoreFoundation", "IOSurface", "Carbon",
        "CoreVideo",   "UserNotifications", "UniformTypeIdentifiers", "IOKit",
        "PDFKit",      "AVKit", "AVFoundation", "CoreServices", "WebKit", "Quartz",
    }) |f| root.linkFramework(f, .{});

    const exe = b.addExecutable(.{ .name = "meowterm", .root_module = root });
    b.installArtifact(exe);

    // Notifications need a bundle id and a signature, so every build makes an ad-hoc signed
    // zig-out/MeowTerm.app.
    const bundle = b.addSystemCommand(&.{ "sh", "scripts/bundle.sh" });
    bundle.addArtifactArg(exe);
    bundle.setEnvironmentVariable("MEOWTERM_VERSION", zon.version);
    bundle.setEnvironmentVariable("MEOWTERM_BUILD", build_number);
    // A test-mode app is a different app: its own folder and bundle id, so it never shares a
    // preferences domain or a path with the one in use.
    if (test_mode) {
        bundle.setEnvironmentVariable("MEOWTERM_E2E", "1");
    }
    if (dev) bundle.setEnvironmentVariable("MEOWTERM_DEV", "1");
    b.getInstallStep().dependOn(&bundle.step);

    // The release signing tool (scripts/update_sign.zig), built with the app so a compile error shows up in `zig build`.
    const sign_mod = b.createModule(.{ .root_source_file = b.path("scripts/update_sign.zig"), .target = target, .optimize = optimize, .link_libc = true });
    sign_mod.addImport("updsig", b.createModule(.{ .root_source_file = b.path("src/model/updsig.zig"), .target = target, .optimize = optimize }));
    b.installArtifact(b.addExecutable(.{ .name = "meowterm-update-sign", .root_module = sign_mod }));

    const run = b.addRunArtifact(exe);
    run.step.dependOn(b.getInstallStep());
    const unit_mod = b.createModule(.{ .root_source_file = b.path("src/tests.zig"), .target = target, .optimize = optimize });
    unit_mod.addImport("build_options", opts.createModule());
    const unit = b.addTest(.{ .root_module = unit_mod });
    b.step("test", "Unit tests for pure-Zig modules").dependOn(&b.addRunArtifact(unit).step);
    b.step("run", "Run MeowTerm").dependOn(&run.step);
}
