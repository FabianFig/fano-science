const std = @import("std");

pub fn build(b: *std.Build) void {
    if (!std.mem.eql(u8, @import("builtin").zig_version_string, "0.17.1"))
        @panic("fano-sci 0.2.1-alpha is qualified only with Zig 0.17.1");

    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    // Experimental public Zig package module (`fano_sci`).
    // Consumers import only `@import("fano_sci")`; no CLI build options or C++ headers leak.
    const fano_sci_mod = b.addModule("fano_sci", .{
        .root_source_file = b.path("src/fano_sci.zig"),
        .target = target,
        .optimize = optimize,
    });
    attachEigen(b, fano_sci_mod, target);
    attachGraphics(b, fano_sci_mod, target);

    const pkg_version = @import("build.zig.zon").version;

    // Optional CLI build options (not required for `fano_sci` library consumers).
    const cli_options = b.addOptions();
    cli_options.addOption(bool, "matrix", true);
    cli_options.addOption([]const u8, "version", pkg_version);

    const figure_exe = b.addExecutable(.{
        .name = "fanosci-figure",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/figure_cli.zig"),
            .target = target,
            .optimize = optimize,
        }),
    });
    figure_exe.root_module.addOptions("build_options", cli_options);
    attachEigen(b, figure_exe.root_module, target);
    attachGraphics(b, figure_exe.root_module, target);
    const install_figure = b.addInstallArtifact(figure_exe, .{});
    b.getInstallStep().dependOn(&install_figure.step);

    const cli_step = b.step("cli", "Build and install fanosci-figure CLI");
    cli_step.dependOn(&install_figure.step);

    const figure_safe = b.addExecutable(.{
        .name = "fanosci-figure-safe",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/figure_cli.zig"),
            .target = target,
            .optimize = .Debug,
        }),
    });
    figure_safe.root_module.addOptions("build_options", cli_options);
    attachEigen(b, figure_safe.root_module, target);
    attachGraphics(b, figure_safe.root_module, target);
    const install_figure_safe = b.addInstallArtifact(figure_safe, .{});

    // Legacy CSV/matrix CLI retained for parity testing.
    const matrix_cli = b.option(bool, "matrix", "Enable matrix command in fanosci CLI") orelse true;
    const legacy_options = b.addOptions();
    legacy_options.addOption(bool, "matrix", matrix_cli);
    legacy_options.addOption([]const u8, "version", pkg_version);
    const fanosci_exe = b.addExecutable(.{
        .name = "fanosci",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/main.zig"),
            .target = target,
            .optimize = optimize,
        }),
    });
    fanosci_exe.root_module.addOptions("build_options", legacy_options);
    if (matrix_cli) attachEigen(b, fanosci_exe.root_module, target);
    const install_fanosci = b.addInstallArtifact(fanosci_exe, .{});
    b.step("fanosci", "Build and install fanosci CSV/matrix CLI").dependOn(&install_fanosci.step);

    // Graphics specimen helper executable.
    const specimen = b.addExecutable(.{
        .name = "fanosci-graphics-specimen",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/graphics_specimen.zig"),
            .target = target,
            .optimize = optimize,
        }),
    });
    specimen.root_module.addOptions("build_options", cli_options);
    attachGraphics(b, specimen.root_module, target);
    specimen.root_module.link_libc = true;
    specimen.root_module.link_libcpp = true;
    const install_specimen = b.addInstallArtifact(specimen, .{});

    // In-tree consumer smoke executable.
    const consumer_mod = b.createModule(.{
        .root_source_file = b.path("examples/fano_consumer/main.zig"),
        .target = target,
        .optimize = optimize,
    });
    consumer_mod.addImport("fano_sci", fano_sci_mod);
    const consumer = b.addExecutable(.{
        .name = "fano-consumer-smoke",
        .root_module = consumer_mod,
    });
    const install_consumer = b.addInstallArtifact(consumer, .{});
    b.step("consumer-smoke", "Build in-tree fano_sci consumer smoke executable").dependOn(&install_consumer.step);

    // S07: Stable versioned C ABI shared library (`fano_sci.dll` / `libfano_sci.so`)
    // for external language consumers (e.g. Python ctypes / NumPy).
    const c_abi_mod = b.createModule(.{
        .root_source_file = b.path("src/fano_sci_c.zig"),
        .target = target,
        .optimize = optimize,
        .pic = true,
    });
    attachEigen(b, c_abi_mod, target);
    attachGraphics(b, c_abi_mod, target);
    const shared_lib = b.addLibrary(.{
        .name = "fano_sci",
        .linkage = .dynamic,
        .root_module = c_abi_mod,
    });
    shared_lib.installHeader(b.path("src/backend/fano_sci_c.h"), "fano_sci_c.h");
    const install_shared = b.addInstallArtifact(shared_lib, .{});
    b.step("shared-lib", "Build and install fano_sci C ABI shared library and header").dependOn(&install_shared.step);

    // Convenience step for the standalone v0.2.1-alpha release install set.
    const all_step = b.step("all", "Build fanosci-figure, fanosci-figure-safe, specimen, and consumer-smoke");
    all_step.dependOn(&install_figure.step);
    all_step.dependOn(&install_figure_safe.step);
    all_step.dependOn(&install_specimen.step);
    all_step.dependOn(&install_consumer.step);

    // Unit and regression test suites.
    const unit_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/tests.zig"),
            .target = target,
            .optimize = optimize,
        }),
    });
    b.step("test", "Run CSV/statistics safety and allocation-failure regressions").dependOn(&b.addRunArtifact(unit_tests).step);

    const matrix_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/matrix_tests.zig"),
            .target = target,
            .optimize = optimize,
        }),
    });
    attachEigen(b, matrix_tests.root_module, target);
    b.step("test-matrix", "Run matrix and retained CSV regressions").dependOn(&b.addRunArtifact(matrix_tests).step);
    b.step("matrix-test-binary", "Install matrix test binary").dependOn(&b.addInstallArtifact(matrix_tests, .{}).step);

    const graphics_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/graphics_tests.zig"),
            .target = target,
            .optimize = optimize,
        }),
    });
    attachEigen(b, graphics_tests.root_module, target);
    attachGraphics(b, graphics_tests.root_module, target);
    b.step("test-graphics", "Run scene, typography, stats, fields, telemetry, image, session, and protocol regressions").dependOn(&b.addRunArtifact(graphics_tests).step);
    b.step("graphics-test-binary", "Install graphics test binary").dependOn(&b.addInstallArtifact(graphics_tests, .{}).step);
}

fn attachGraphics(b: *std.Build, m: *std.Build.Module, target: std.Build.ResolvedTarget) void {
    m.link_libc = true;
    m.link_libcpp = true;
    m.addIncludePath(b.path("third_party/blend2d"));
    m.addCSourceFile(.{
        .file = b.path("src/graphics/native.cpp"),
        .flags = &.{ "-std=c++17", "-O2", "-DBL_STATIC", "-fno-fast-math", "-ffp-contract=off" },
    });
    m.addObjectFile(b.path(if (target.result.os.tag == .windows)
        "third_party/blend2d/build/windows/blend2d.a"
    else
        "third_party/blend2d/build/linux/blend2d.a"));
}

fn attachEigen(b: *std.Build, m: *std.Build.Module, target: std.Build.ResolvedTarget) void {
    m.link_libc = true;
    m.link_libcpp = true;
    m.addIncludePath(b.path("third_party/eigen-5.0.1"));
    m.addCSourceFile(.{
        .file = b.path("src/backend/eigen.cpp"),
        .flags = &.{ "-std=c++17", "-O2", "-fno-fast-math", "-ffp-contract=off", "-DEIGEN_DONT_PARALLELIZE", "-DEIGEN_MPL2_ONLY" },
    });
    if (target.result.os.tag == .linux) {
        // Pinned GCC 13 runtime objects supply the SysV _Complex long double
        // return ABI. Zig's compiler_rt extern-struct complex return is incompatible.
        m.addObjectFile(b.path("third_party/gcc-runtime/_divxc3.o"));
        m.addObjectFile(b.path("third_party/gcc-runtime/_mulxc3.o"));
    }
}
