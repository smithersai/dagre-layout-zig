const std = @import("std");
const dagre = @import("dagre_layout");

const Value = std.json.Value;

fn text(value: Value) ![]const u8 {
    return if (value == .string) value.string else error.ExpectedString;
}

fn array(value: Value) ![]const Value {
    return if (value == .array) value.array.items else error.ExpectedArray;
}

fn field(object: Value, name: []const u8) !Value {
    return object.object.get(name) orelse error.MissingField;
}

fn parse(a: std.mem.Allocator, bytes: []const u8, exact: *bool) !dagre.Request {
    var scan = std.json.Scanner.initCompleteInput(a, bytes);
    defer scan.deinit();
    while (try scan.next() != .end_of_document) {
        if (scan.stackHeight() > 3) return error.TooDeep;
    }

    const data = try std.json.parseFromSliceLeaky(Value, a, bytes, .{});
    if (data != .object) return error.ExpectedObject;
    if (data.object.get("exact")) |flag| {
        if (flag != .bool) return error.ExpectedBoolean;
        exact.* = flag.bool;
        if (data.object.count() != 9) return error.InvalidFields;
    } else if (data.object.count() != 8) return error.InvalidFields;
    var req: dagre.Request = undefined;
    inline for (.{ "width", "height", "ranksep", "nodesep", "marginx", "marginy" }) |name| {
        const v = try field(data, name);
        if (v != .integer) return error.ExpectedInteger;
        @field(req, name) = std.math.cast(u32, v.integer) orelse return error.InvalidDimension;
    }
    const labels = try array(try field(data, "nodes"));
    const links = try array(try field(data, "edges"));
    const nodes = try a.alloc([]const u8, labels.len);
    const edges = try a.alloc(dagre.Edge, links.len);
    for (nodes, labels) |*node, label| node.* = try text(label);
    for (edges, links) |*edge, link| {
        const pair = try array(link);
        if (pair.len != 2) return error.ExpectedPair;
        edge.* = .{ try text(pair[0]), try text(pair[1]) };
    }
    req.nodes = nodes;
    req.edges = edges;
    return req;
}

fn run(init: std.process.Init) !void {
    const a = init.arena.allocator();
    if ((try init.minimal.args.toSlice(a)).len != 1) return error.UnexpectedArgument;
    var src: [8192]u8 = undefined;
    var input = std.Io.File.stdin().readerStreaming(init.io, &src);
    var exact = false;
    const req = try parse(a, try input.interface.allocRemaining(a, .limited(1024 * 1024)), &exact);
    var dst: [8192]u8 = undefined;
    var out = std.Io.File.stdout().writerStreaming(init.io, &dst);
    if (exact) return emit(dagre.layoutExact, a, req, &out.interface);
    return emit(dagre.layout, a, req, &out.interface);
}

fn emit(comptime layout: anytype, a: std.mem.Allocator, req: dagre.Request, writer: *std.Io.Writer) !void {
    const positions = layout(a, req) catch |err| switch (err) {
        error.UnsupportedShape => {
            try writer.writeAll("{\"error\":\"UnsupportedShape\"}\n");
            return writer.flush();
        },
        else => return err,
    };
    defer a.free(positions);
    try std.json.Stringify.value(.{ .positions = positions }, .{}, writer);
    try writer.writeByte('\n');
    try writer.flush();
}

pub fn main(init: std.process.Init) u8 {
    run(init) catch |err| {
        std.debug.print("dagre-layout: {s}\n", .{@errorName(err)});
        return 2;
    };
    return 0;
}
