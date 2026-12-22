# zig-isort

A Zig build dependency that sorts imports in `.zig` files with ZLS and formats `.zig` and `.zon` files.

## Use from `build.zig`

Assuming the dependency name is `zig-isort` in your project's `build.zig.zon`.

```zig
const std = @import("std");

const isort = @import("zig-isort");

pub fn build(b: *std.Build) void {
    const paths = &.{ b.path("build.zig"), b.path("src") };
    const fmt = isort.addSortImports(b, .{ .paths = paths });
    b.step("fmt", "Sort imports and format Zig files").dependOn(&fmt.step);

    const check = isort.addSortImports(b, .{
        .paths = paths,
        .check = true,
    });
    b.step("fmt-check", "Check import ordering and formatting").dependOn(&check.step);
}
```

Run `zig build fmt` to apply changes or `zig build fmt-check` to check them.

## API options

| Option             | Default                 | Purpose                                                |
| ------------------ | ----------------------- | ------------------------------------------------------ |
| `paths`            | Required                | Files and directories as `[]const std.Build.LazyPath`. |
| `check`            | `false`                 | Report changes without writing files.                  |
| `dependency`       | Resolved as `zig-isort` | Use an existing or renamed dependency.                 |
| `zls`              | `null`                  | Select a bundled or system ZLS.                        |
| `passthrough_args` | `true`                  | Forward build arguments after `--`.                    |

### Selecting a ZLS version

Set `zls` on the `addSortImports` call in your project's `build.zig`.

```zig
const check = isort.addSortImports(b, .{
    .paths = paths,
    .check = true,
    .zls = .{ .version = "0.17.1" },
});
```

| `zls` value                | Behavior                                            |
| -------------------------- | --------------------------------------------------- |
| `null` (default)           | Try the bundled release matching the Zig compiler.  |
| `.auto_version`            | Require a matching bundled release.                 |
| `.{ .version = "0.17.1" }` | Use the specified bundled release.                  |
| `.from_system_path`        | Use `zls` on `PATH` without fetching a ZLS package. |

Automatic selection matches the major, minor, and patch numbers of a stable Zig
release. Bundled versions are listed in [build.zig.zon](build.zig.zon). A system
ZLS must support the `source.organizeImports` code action and UTF-8 positions.

Run `zig build fmt-check` after setting `zls`. To allow a command-line override,
declare a build option in the consuming project's `build.zig` and pass its value
through `zls`. The helper registers no `-Dzls_version` or `-Dzls_mode` flags on
the consuming build.

### Custom dependency

```zig
const dependency = b.dependency("sorter", .{ .zls_version = "0.17.1" });
const run = isort.addSortImports(b, .{
    .dependency = dependency,
    .paths = paths,
});
b.step("sort-imports", "Sort configured paths").dependOn(&run.step);
```

For a custom dependency, set `zls_version` or `zls_mode` in `b.dependency`
and leave `zls` unset in `addSortImports`. The `zls_mode` values are
`.auto_version` and `.from_system_path`.

The executable runs on the host in the consuming project's working directory.

### Combining with `b.addFmt`

To run an additional Zig formatter step, make it depend on the sorter.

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

Requires Zig 0.17.1 or later.

```sh
zig build test
zig build check
zig build fmt-check
```

Use `zig build test -Dzls_version=0.17.1` to test an explicit bundled version.

The `Update bundled ZLS` workflow checks for stable ZLS releases weekly and can
also run manually from the default branch. It tests new pins with a compatible
stable Zig compiler and opens or updates a pull request. Enable **Allow GitHub
Actions to create and approve pull requests** in the repository's Actions settings.
