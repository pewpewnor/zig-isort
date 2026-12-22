const std = @import("std");

const zls = @import("zls");

pub const OrganizeError = std.Uri.ParseError || std.mem.Allocator.Error || error{
    Canceled,
    Unexpected,
    MissingDocument,
    InvalidSyntax,
    UnexpectedCodeAction,
    MissingEdits,
};

pub fn organizeImports(io: std.Io, arena: *std.heap.ArenaAllocator, environ: *const std.process.Environ.Map, source: []const u8) OrganizeError![]const u8 {
    const allocator = arena.allocator();
    var configuration: zls.configuration.Manager = try .init(io, allocator, environ);
    defer configuration.deinit();

    const server: *zls.Server = try .create(.{
        .io = io,
        .allocator = allocator,
        .transport = null,
        .config_manager = &configuration,
    });
    defer server.destroy();

    const uri: zls.Uri = try .parse(allocator, "untitled:///format.zig");
    try server.document_store.openLspSyncedDocument(uri, source);
    const handle = server.document_store.getHandle(uri) orelse return error.MissingDocument;
    if (handle.tree.errors.len != 0) {
        return error.InvalidSyntax;
    }

    var analyser = server.initAnalyser(allocator, handle);
    defer analyser.deinit();

    var builder: zls.code_actions.Builder = .{
        .arena = allocator,
        .analyser = &analyser,
        .handle = handle,
        .offset_encoding = .@"utf-8",
        .only_kinds = .init(.{ .@"source.organizeImports" = true }),
    };
    try builder.generateCodeAction(.empty);
    if (builder.actions.items.len == 0) {
        return source;
    }
    if (builder.actions.items.len != 1) {
        return error.UnexpectedCodeAction;
    }
    const action = builder.actions.items[0];
    const kind = action.kind orelse return error.UnexpectedCodeAction;
    if (!kind.eql(.@"source.organizeImports")) {
        return error.UnexpectedCodeAction;
    }
    const edit = action.edit orelse return error.MissingEdits;
    const changes = edit.changes orelse return error.MissingEdits;
    const edits = changes.map.get(uri.raw) orelse return error.MissingEdits;
    return zls.diff.applyTextEdits(allocator, source, edits, .@"utf-8");
}
