const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const fano_sci_dep = b.dependency("fano_sci", .{
        .target = target,
        .optimize = optimize,
    });
    const fano_sci_mod = fano_sci_dep.module("fano_sci");

    const exe = b.addExecutable(.{
        .name = "external-consumer",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/main.zig"),
            .target = target,
            .optimize = optimize,
        }),
    });
    exe.root_module.addImport("fano_sci", fano_sci_mod);
    b.installArtifact(exe);
}
