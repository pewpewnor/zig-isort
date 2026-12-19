# zig-isort

A Zig build dependency that sorts imports in `.zig` files with ZLS and formats `.zig` and `.zon` files.

## Use from `build.zig`

```zig
const std = @import("std");

const isort = @import("zig-isort");

pub fn build(b: *std.Build) void {
    const paths = &.{ b.path("build.zig"), b.path("src") };
    const fmt = isort.addSortImports(b, .{
        .paths = paths,
    });
    b.step("fmt", "Sort imports and format Zig files").dependOn(&fmt.step);

    const check = isort.addSortImports(b, .{
        .paths = paths,
        .check = true,
    });
    b.step("fmt-check", "Check import ordering and formatting").dependOn(&check.step);
}
```

`addSortImports` returns a run step and formats sources as well as sorting imports.
Paths use `[]const std.Build.LazyPath`.

## API options

| Option             | Default                 | Purpose                                |
| ------------------ | ----------------------- | -------------------------------------- |
| `paths`            | Required                | Files and directories to process.      |
| `check`            | `false`                 | Report changes without writing files.  |
| `dependency`       | Resolved as `zig-isort` | Use an existing or renamed dependency. |
| `zls`              | `null`                  | Select the bundled or system ZLS.      |
| `passthrough_args` | `true`                  | Forward build arguments after `--`.    |

### Custom dependency

```zig
const dependency = b.dependency("sorter", .{ .optimize = .ReleaseSafe });
const run = isort.addSortImports(b, .{
    .dependency = dependency,
    .paths = paths,
});
b.step("sort-imports", "Sort configured paths").dependOn(&run.step);
```

The executable runs on the host, using the consuming project's working directory.

### Selecting a ZLS version

| `zls` value                | Behavior                                                                                     |
| -------------------------- | -------------------------------------------------------------------------------------------- |
| `null` (default)           | Use the bundled release matching the Zig compiler, or use `zls` on `PATH` if no pin matches. |
| `.auto_version`            | Require a matching bundled release.                                                          |
| `.{ .version = "0.17.1" }` | Require the exact bundled release.                                                           |
| `.from_system_path`        | Use `zls` on `PATH` without fetching ZLS packages.                                           |

Automatic selection matches the major, minor, and patch numbers of a stable
Zig release. The bundled pins are `0.17.0` and `0.17.1`. Fetch or compile
errors for a selected pin fail the build. ZLS on `PATH` must support the
`source.organizeImports` code action and UTF-8 positions.

For a custom dependency, configure ZLS on the dependency itself. Pass
`.{ .zls_version = "0.17.1" }` for a pin or
`.{ .zls_mode = .auto_version }` or `.{ .zls_mode = .from_system_path }`
for the other explicit modes.

### Combining with `b.addFmt`

If you need an additional Zig formatter step, run it after the sorter:

```zig
const zig_fmt = b.addFmt(.{ .paths = paths });
zig_fmt.step.dependOn(&fmt.step);
b.step("format", "Sort imports, then format sources").dependOn(&zig_fmt.step);
```

## Commands

```sh
zig build fmt
zig build fmt-check
zig build fmt -- src/example.zig
zig build fmt -- --zig-isort-check src/example.zig
```

### Paths

Explicit paths replace the configured paths. Directories are searched recursively;
hidden entries, `zig-out`, `zig-pkg`, and symlinks found inside directories are skipped.
Other file types are ignored.

### Flags

The run accepts `--zig-isort-write` or `--zig-isort-check` (the default is
write mode). Flags can appear before or after paths. Use
`--` before a path beginning with `-`. Write and check modes cannot be combined.

## Development

Requires Zig 0.17.1 or later. The standalone build uses the matching bundled
release when available and falls back to `zls` on `PATH`.

```sh
zig build test
zig build check
zig build fmt-check
```
