const std = @import("std");

pub const OrganizeError = std.process.SpawnError ||
    std.Io.Writer.Error || std.Io.Reader.ReadAllocError ||
    std.json.ParseError(std.json.Scanner) || std.json.ParseFromValueError ||
    std.fmt.ParseIntError || error{
    ZlsNotFoundOnPath,
    UnsupportedZlsPositionEncoding,
    UnexpectedZlsExit,
    StreamTooLong,
    InvalidZlsResponse,
    ZlsResponseTooLarge,
    ZlsRequestFailed,
    MissingEdits,
    InvalidZlsEdit,
};

pub fn organizeImports(io: std.Io, arena: *std.heap.ArenaAllocator, _: *const std.process.Environ.Map, source: []const u8) OrganizeError![]const u8 {
    const allocator = arena.allocator();
    var child = std.process.spawn(io, .{
        .argv = &.{"zls"},
        .stdin = .pipe,
        .stdout = .pipe,
        .stderr = .ignore,
    }) catch |err| switch (err) {
        error.FileNotFound => return error.ZlsNotFoundOnPath,
        else => |other| return other,
    };
    defer child.kill(io);

    var input_buffer: [4096]u8 = undefined;
    var output_buffer: [4096]u8 = undefined;
    var input = child.stdin.?.writerStreaming(io, &input_buffer);
    var output = child.stdout.?.readerStreaming(io, &output_buffer);
    const writer = &input.interface;
    const reader = &output.interface;

    try send(allocator, writer, .{
        .id = 1,
        .method = "initialize",
        .params = .{
            .processId = @as(?u32, null),
            .capabilities = .{
                .general = .{ .positionEncodings = .{"utf-8"} },
                .textDocument = .{ .codeAction = .{
                    .codeActionLiteralSupport = .{ .codeActionKind = .{ .valueSet = .{organize_kind} } },
                } },
            },
        },
    });
    const initialized = try receive(allocator, reader, 1);
    const result = try std.json.parseFromValueLeaky(InitializeResult, allocator, initialized, .{ .ignore_unknown_fields = true });
    if (!std.mem.eql(u8, result.capabilities.positionEncoding orelse "", "utf-8")) {
        return error.UnsupportedZlsPositionEncoding;
    }

    try send(allocator, writer, .{ .method = "initialized", .params = std.json.Value{ .object = .{} } });
    try send(allocator, writer, .{
        .method = "textDocument/didOpen",
        .params = .{ .textDocument = .{
            .uri = document_uri,
            .languageId = "zig",
            .version = 1,
            .text = source,
        } },
    });
    const start: Position = .{ .line = 0, .character = 0 };
    try send(allocator, writer, .{
        .id = 2,
        .method = "textDocument/codeAction",
        .params = .{
            .textDocument = .{ .uri = document_uri },
            .range = Range{ .start = start, .end = start },
            .context = .{ .diagnostics = [0]struct {}{}, .only = .{organize_kind} },
        },
    });
    const response = try receive(allocator, reader, 2);
    if (response == .null) {
        return source;
    }

    const actions = try std.json.parseFromValueLeaky([]const Action, allocator, response, .{ .ignore_unknown_fields = true });
    for (actions) |action| {
        if (!std.mem.eql(u8, action.kind orelse "", organize_kind)) {
            continue;
        }
        const edit = action.edit orelse return error.MissingEdits;
        const changes = edit.changes orelse return error.MissingEdits;
        if (changes != .object) {
            return error.InvalidZlsResponse;
        }
        const document_edits = changes.object.get(document_uri) orelse return error.MissingEdits;
        return applyEdits(allocator, source, document_edits);
    }
    return source;
}

const document_uri = "untitled:///format.zig";
const organize_kind = "source.organizeImports";

const InitializeResult = struct {
    capabilities: struct { positionEncoding: ?[]const u8 = null },
};

const Action = struct {
    kind: ?[]const u8 = null,
    edit: ?struct { changes: ?std.json.Value = null } = null,
};

const Position = struct { line: usize, character: usize };
const Range = struct { start: Position, end: Position };
const TextEdit = struct { range: Range, newText: []const u8 };
const Edit = struct {
    start: usize,
    end: usize,
    text: []const u8,

    fn lessThan(_: void, lhs: Edit, rhs: Edit) bool {
        return lhs.start < rhs.start;
    }
};

fn send(allocator: std.mem.Allocator, writer: *std.Io.Writer, fields: anytype) !void {
    var message: std.Io.Writer.Allocating = .init(allocator);
    defer message.deinit();

    var json: std.json.Stringify = .{ .writer = &message.writer };
    try json.beginObject();
    try json.objectField("jsonrpc");
    try json.write("2.0");
    inline for (@typeInfo(@TypeOf(fields)).@"struct".field_names) |field_name| {
        try json.objectField(field_name);
        try json.write(@field(fields, field_name));
    }
    try json.endObject();
    const bytes = message.written();
    try writer.print("Content-Length: {d}\r\n\r\n", .{bytes.len});
    try writer.writeAll(bytes);
    try writer.flush();
}

fn receive(allocator: std.mem.Allocator, reader: *std.Io.Reader, id: i64) !std.json.Value {
    while (true) {
        var length: ?usize = null;
        while (true) {
            const line = std.mem.trimEnd(u8, (try reader.takeDelimiter('\n')) orelse return error.UnexpectedZlsExit, "\r");
            if (line.len == 0) {
                break;
            }
            const colon = std.mem.findScalar(u8, line, ':') orelse return error.InvalidZlsResponse;
            if (std.ascii.eqlIgnoreCase(line[0..colon], "Content-Length")) {
                length = try std.fmt.parseInt(usize, std.mem.trim(u8, line[colon + 1 ..], " \t"), 10);
            }
        }
        const size = length orelse return error.InvalidZlsResponse;
        if (size > 64 * 1024 * 1024) {
            return error.ZlsResponseTooLarge;
        }
        const body = try reader.readAllocAll(allocator, size);
        const message = try std.json.parseFromSliceLeaky(std.json.Value, allocator, body, .{});
        if (message != .object) {
            return error.InvalidZlsResponse;
        }
        if (message.object.contains("method")) {
            continue;
        }
        const response_id = message.object.get("id") orelse continue;
        if (response_id != .integer or response_id.integer != id) {
            continue;
        }
        return message.object.get("result") orelse error.ZlsRequestFailed;
    }
}

fn applyEdits(allocator: std.mem.Allocator, source: []const u8, value: std.json.Value) ![]const u8 {
    const text_edits = try std.json.parseFromValueLeaky([]const TextEdit, allocator, value, .{ .ignore_unknown_fields = true });
    var line_starts: std.ArrayList(usize) = .empty;
    try line_starts.append(allocator, 0);
    for (source, 0..) |byte, index| {
        if (byte == '\n') {
            try line_starts.append(allocator, index + 1);
        }
    }
    const edits = try allocator.alloc(Edit, text_edits.len);
    for (text_edits, edits) |text_edit, *edit| {
        edit.* = .{
            .start = try offset(source, line_starts.items, text_edit.range.start),
            .end = try offset(source, line_starts.items, text_edit.range.end),
            .text = text_edit.newText,
        };
    }
    std.mem.sort(Edit, edits, {}, Edit.lessThan);

    var output: std.ArrayList(u8) = .empty;
    var cursor: usize = 0;
    for (edits) |edit| {
        if (edit.start < cursor or edit.end < edit.start) {
            return error.InvalidZlsEdit;
        }
        try output.appendSlice(allocator, source[cursor..edit.start]);
        try output.appendSlice(allocator, edit.text);
        cursor = edit.end;
    }
    try output.appendSlice(allocator, source[cursor..]);
    return output.items;
}

fn offset(source: []const u8, line_starts: []const usize, position: Position) !usize {
    if (position.line >= line_starts.len) {
        return error.InvalidZlsEdit;
    }
    const start = line_starts[position.line];
    const end = if (position.line + 1 < line_starts.len) line_starts[position.line + 1] - 1 else source.len;
    if (position.character > end - start) {
        return error.InvalidZlsEdit;
    }
    return start + position.character;
}
