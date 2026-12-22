const std = @import("std");
const builtin = @import("builtin");

pub const Zls = union(enum) {
    version: []const u8,
    auto_version,
    from_system_path,
};

pub const Options = struct {
    paths: []const std.Build.LazyPath,
    check: bool = false,
    dependency: ?*std.Build.Dependency = null,
    zls: ?Zls = null,
    passthrough_args: bool = true,
};

pub fn build(b: *std.Build) void {
    const optimize = b.standardOptimizeOption(.{});
    const requested_version = b.option([]const u8, "zls_version", "exact ZLS release to bundle");
    const mode = if (b.dep_prefix.len != 0)
        b.option(ZlsMode, "zls_mode", "require automatic selection or use ZLS from PATH")
    else
        null;
    if (requested_version != null and mode != null) {
        std.process.fatal("set only one of zls_version and zls_mode", .{});
    }
    const zig_version = builtin.zig_version;
    const version = requested_version orelse if (mode != .from_system_path and zig_version.pre == null)
        b.fmt("{d}.{d}.{d}", .{ zig_version.major, zig_version.minor, zig_version.patch })
    else
        null;
    const dependency_name = if (version) |candidate| zlsDependencyName(b, candidate) else null;
    if (dependency_name == null) {
        if (requested_version) |requested| {
            const supported = std.mem.join(b.allocator, ", ", &supported_zls_releases) catch @panic("out of memory");
            std.process.fatal("unsupported ZLS version '{s}'; supported releases: {s}", .{ requested, supported });
        }
        if (mode == .auto_version) {
            std.process.fatal("no bundled ZLS release matches Zig {s}; select a version or use ZLS from PATH", .{builtin.zig_version_string});
        }
    }
    const source = b.addModule("formatter", .{
        .root_source_file = b.path("src/main.zig"),
        .target = b.graph.host,
        .optimize = optimize,
    });
    const build_options = b.addOptions();
    build_options.addOption(bool, "bundled_zls", dependency_name != null);
    source.addOptions("build_options", build_options);
    if (dependency_name) |name| {
        const zls = b.dependency(name, .{ .target = b.graph.host, .optimize = optimize });
        source.addImport("zls", zls.module("zls"));
    }
    const executable = b.addExecutable(.{ .name = "zig-isort", .root_module = source });
    b.installArtifact(executable);
    const tests = b.addTest(.{ .root_module = source });
    const test_step = b.step("test", "test import sorting, formatting, and CLI behavior");
    test_step.dependOn(&b.addRunArtifact(tests).step);
    addCliTests(b, executable, test_step);
    const check = b.step("check", "compile the formatter and its tests");
    check.dependOn(&executable.step);
    check.dependOn(&tests.step);
    const paths = &.{ b.path("build.zig"), b.path("build.zig.zon"), b.path("src") };
    const fmt = createRun(b, executable, .{ .paths = paths });
    const zig_fmt = b.addFmt(.{ .paths = paths });
    zig_fmt.step.dependOn(&fmt.step);
    b.step("fmt", "organize imports and format Zig sources").dependOn(&zig_fmt.step);
    const fmt_check = createRun(b, executable, .{ .paths = paths, .check = true });
    const zig_fmt_check = b.addFmt(.{ .paths = paths, .check = true });
    const fmt_check_step = b.step("fmt-check", "check import ordering and Zig source formatting");
    fmt_check_step.dependOn(&fmt_check.step);
    fmt_check_step.dependOn(&zig_fmt_check.step);
}

pub fn addSortImports(b: *std.Build, options: Options) *std.Build.Step.Run {
    if (options.dependency != null and options.zls != null) {
        std.process.fatal("configure ZLS when creating the custom dependency", .{});
    }
    const dependency = options.dependency orelse if (options.zls) |zls| switch (zls) {
        .version => |version| b.dependency("zig-isort", .{ .zls_version = version }),
        .auto_version => b.dependency("zig-isort", .{ .zls_mode = ZlsMode.auto_version }),
        .from_system_path => b.dependency("zig-isort", .{ .zls_mode = ZlsMode.from_system_path }),
    } else b.dependency("zig-isort", .{});
    const executable = dependency.artifact("zig-isort");
    return createRun(b, executable, options);
}

const supported_zls_releases = [_][]const u8{
    "0.17.0",
    "0.17.1",
};

const ZlsMode = enum { auto_version, from_system_path };

fn zlsDependencyName(b: *std.Build, version: []const u8) ?[]const u8 {
    for (supported_zls_releases) |supported| {
        if (std.mem.eql(u8, version, supported)) {
            return b.fmt("zls_{s}", .{supported});
        }
    }
    return null;
}

fn createRun(b: *std.Build, executable: *std.Build.Step.Compile, options: Options) *std.Build.Step.Run {
    const run = b.addRunArtifact(executable);
    run.has_side_effects = true;
    run.setCwd(b.path("."));
    for (options.paths) |path| {
        run.addArg("--default-path");
        run.addDirectoryArg2(path, .{});
    }
    if (options.check) {
        run.addArg("--zig-isort-check");
    }
    if (options.passthrough_args) {
        run.addPassthruArgs();
    }
    return run;
}

fn addCliTests(b: *std.Build, executable: *std.Build.Step.Compile, test_step: *std.Build.Step) void {
    const cases = [_]struct { args: []const []const u8, exit_code: u8 }{
        .{ .args = &.{}, .exit_code = 0 },
        .{ .args = &.{"--unknown"}, .exit_code = 2 },
        .{ .args = &.{"--default-path"}, .exit_code = 2 },
        .{ .args = &.{ "--zig-isort-write", "--zig-isort-check" }, .exit_code = 2 },
    };
    for (cases) |case| {
        const run = b.addRunArtifact(executable);
        run.addArgs(case.args);
        run.expectExitCode(case.exit_code);
        if (case.exit_code != 0) {
            run.expectStdErrMatch("error:");
        }
        test_step.dependOn(&run.step);
    }
    const fixtures = b.addWriteFiles();
    const dirty = fixtures.add("dirty.zig", "const zebra = @import(\"zebra\");\nconst alpha = @import(\"alpha\");\n");
    const clean = fixtures.add("clean.zon", ".{ .value = 42 }\n");
    for ([_]struct { path: std.Build.LazyPath, exit_code: u8 }{
        .{ .path = dirty, .exit_code = 1 },
        .{ .path = clean, .exit_code = 0 },
    }) |case| {
        const run = createRun(b, executable, .{ .paths = &.{case.path}, .check = true, .passthrough_args = false });
        run.expectExitCode(case.exit_code);
        if (case.exit_code != 0) {
            run.expectStdErrMatch("error:");
        }
        test_step.dependOn(&run.step);
    }
}
