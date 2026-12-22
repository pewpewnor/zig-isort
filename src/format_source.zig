const std = @import("std");
const build_options = @import("build_options");

const backend = if (build_options.bundled_zls) @import("bundled_zls.zig") else @import("installed_zls.zig");

pub const FormatError = backend.OrganizeError || std.mem.Allocator.Error || error{InvalidSyntax};

pub fn formatSource(io: std.Io, allocator: std.mem.Allocator, environ: *const std.process.Environ.Map, source: []const u8, mode: std.zig.Ast.Mode) FormatError![]u8 {
    var arena: std.heap.ArenaAllocator = .init(allocator);
    defer arena.deinit();

    const scratch_allocator = arena.allocator();
    var tree = try std.zig.Ast.parse(scratch_allocator, try scratch_allocator.dupeSentinel(u8, source, 0), .{ .mode = mode });
    if (tree.errors.len != 0) {
        return error.InvalidSyntax;
    }

    if (mode == .zig and tree.rootDecls().len != 0) {
        const organized = try backend.organizeImports(io, &arena, environ, source);
        if (!std.mem.eql(u8, source, organized)) {
            tree = try std.zig.Ast.parse(scratch_allocator, try scratch_allocator.dupeSentinel(u8, organized, 0), .{ .mode = mode });
            if (tree.errors.len != 0) {
                return error.InvalidSyntax;
            }
        }
    }

    return tree.renderAlloc(allocator);
}
