//! Left-to-right placement of uniform workflow cards. All arrays in the
//! public request are borrowed. Only the output positions survive a call.
const std = @import("std");
const rank = @import("rank.zig");
const layers = @import("layers.zig");

pub const Edge = [2][]const u8;
pub const Request = struct {
    width: u32,
    height: u32,
    ranksep: u32,
    nodesep: u32,
    marginx: u32,
    marginy: u32,
    nodes: []const []const u8,
    edges: []const Edge,
};
pub const Position = struct { x: u64, y: u64 };
pub const ExactPosition = struct { x: f64, y: f64 };
pub const Error = error{ InvalidDimension, DuplicateNode, UnknownNode, InvalidLabel, UnsupportedShape, OutOfMemory };

pub const max_nodes = 512;
pub const max_edges = 2048;
pub const max_expanded = 4096;

pub const Arc = struct { from: usize, to: usize };

// JavaScript enumerates integer keys before other properties. Keep each
// original index to restore the caller's order after the layout passes.
const Label = struct {
    input: usize,
    key: u32,

    fn less(_: void, lhs: Label, rhs: Label) bool {
        return lhs.key < rhs.key;
    }
};

fn arrayIndex(id: []const u8) u32 {
    const ordinary = std.math.maxInt(u32);
    if (id.len > 10 or (id.len > 1 and id[0] == '0')) return ordinary;
    for (id) |ch| if (!std.ascii.isDigit(ch)) return ordinary;
    return std.fmt.parseInt(u32, id, 10) catch ordinary;
}

fn checkLabel(id: []const u8) Error!void {
    if (!std.unicode.utf8ValidateSlice(id)) return error.InvalidLabel;
    if (id.len == 0 or std.mem.indexOfAny(u8, id, "\x00\x01") != null) return error.UnsupportedShape;
    // Plain-object keys with special meaning in Graphlib or Dagre.
    for ([_][]const u8{
        "__proto__",        "constructor",   "prototype",            "toString",         "toLocaleString",   "valueOf",
        "hasOwnProperty",   "isPrototypeOf", "propertyIsEnumerable", "__defineGetter__", "__defineSetter__", "__lookupGetter__",
        "__lookupSetter__",
    }) |key| if (std.mem.eql(u8, id, key)) return error.UnsupportedShape;
}

/// Free the returned array with allocator.free. UnsupportedShape is a
/// request for the host to lay out the complete graph with Dagre instead.
pub fn layout(allocator: std.mem.Allocator, request: Request) Error![]Position {
    return compute(Position, allocator, request);
}

/// As layout, preserving half- and quarter-pixel coordinates.
pub fn layoutExact(allocator: std.mem.Allocator, request: Request) Error![]ExactPosition {
    return compute(ExactPosition, allocator, request);
}

fn compute(comptime Point: type, allocator: std.mem.Allocator, request: Request) Error![]Point {
    const count = request.nodes.len;
    if (request.width == 0 or request.height == 0) return error.InvalidDimension;
    if (count > max_nodes or request.edges.len > max_edges) return error.UnsupportedShape;
    var scratch = std.heap.ArenaAllocator.init(allocator);
    defer scratch.deinit();
    const a = scratch.allocator();

    const labels = try a.alloc(Label, count);
    for (request.nodes, labels, 0..) |name, *slot, i| {
        try checkLabel(name);
        slot.* = .{ .input = i, .key = arrayIndex(name) };
    }
    std.mem.sort(Label, labels, {}, Label.less);
    var ids: std.StringHashMapUnmanaged(usize) = .empty;
    for (labels, 0..) |label, i| {
        const entry = try ids.getOrPut(a, request.nodes[label.input]);
        if (entry.found_existing) return error.DuplicateNode;
        entry.value_ptr.* = i;
    }

    var arcs: std.ArrayList(Arc) = .empty;
    var seen: std.AutoHashMapUnmanaged(Arc, void) = .empty;
    for (request.edges) |pair| {
        const edge: Arc = .{
            .from = ids.get(pair[0]) orelse return error.UnknownNode,
            .to = ids.get(pair[1]) orelse return error.UnknownNode,
        };
        if (edge.from == edge.to) return error.UnsupportedShape;
        if (!(try seen.getOrPut(a, edge)).found_existing) try arcs.append(a, edge);
    }
    if (count == 0) return allocator.alloc(Point, 0);
    var numeric: usize = 0;
    while (numeric < count and labels[numeric].key != std.math.maxInt(u32)) numeric += 1;
    const ranks = try rank.assign(a, count, numeric, arcs.items);
    const ys = try layers.place(a, request, arcs.items, ranks);
    const result = try allocator.alloc(Point, count);
    for (labels, ranks, ys) |label, column, top| {
        const x = request.marginx + column * (@as(u64, request.width) + request.ranksep);
        const y4 = @as(u64, request.marginy) * 4 + top;
        result[label.input] = if (Point == Position)
            .{ .x = x, .y = (y4 + 2) / 4 }
        else
            .{ .x = @floatFromInt(x), .y = @as(f64, @floatFromInt(y4)) / 4 };
    }
    return result;
}

const test_alloc = std.testing.allocator;
const card: Request = .{
    .width = 240,
    .height = 84,
    .ranksep = 120,
    .nodesep = 36,
    .marginx = 24,
    .marginy = 24,
    .nodes = &.{ "a", "b", "c", "d" },
    .edges = &.{ .{ "a", "b" }, .{ "a", "c" }, .{ "b", "d" }, .{ "c", "d" } },
};

fn check(req: Request, expected: []const [2]u64) !void {
    const actual = try layout(test_alloc, req);
    defer test_alloc.free(actual);
    try std.testing.expectEqual(expected.len, actual.len);
    for (expected, actual) |pair, pos| {
        try std.testing.expectEqual(pair[0], pos.x);
        try std.testing.expectEqual(pair[1], pos.y);
    }
}

test "empty input and a single card" {
    var req = card;
    req.nodes = &.{};
    req.edges = &.{};
    try check(req, &.{});
    req.nodes = &.{"only"};
    try check(req, &.{.{ 24, 24 }});
}

test "diamond preserves input order and repeated links coalesce" {
    try check(card, &.{ .{ 24, 84 }, .{ 384, 24 }, .{ 384, 144 }, .{ 744, 84 } });
    var req = card;
    req.edges = &.{ .{ "a", "b" }, .{ "a", "b" }, .{ "a", "c" }, .{ "b", "d" }, .{ "c", "d" } };
    try check(req, &.{ .{ 24, 84 }, .{ 384, 24 }, .{ 384, 144 }, .{ 744, 84 } });
}

test "disconnected chains and isolated card share a rank" {
    var req = card;
    req.nodes = &.{ "a", "b", "c", "d", "e" };
    req.edges = &.{ .{ "a", "b" }, .{ "c", "d" } };
    try check(req, &.{ .{ 24, 24 }, .{ 384, 24 }, .{ 24, 144 }, .{ 384, 144 }, .{ 24, 264 } });
}

test "numeric IDs enumerate like graphlib but output follows input" {
    var req = card;
    req.nodes = &.{ "5", "4", "3", "2", "1" };
    req.edges = &.{ .{ "5", "2" }, .{ "5", "3" }, .{ "5", "4" } };
    try check(req, &.{ .{ 24, 144 }, .{ 384, 264 }, .{ 384, 144 }, .{ 384, 24 }, .{ 24, 24 } });
}

// Dagre 0.8.5 and Graphlib 2.1.8 place a below b despite their insertion
// order. The long b to e edge competes with the two shared children.
test "shared children and a long edge require a rank pivot and crossing sweeps" {
    var req = card;
    req.nodes = &.{ "a", "b", "c", "d", "e", "f" };
    req.edges = &.{
        .{ "a", "c" }, .{ "a", "d" }, .{ "a", "f" },
        .{ "b", "c" }, .{ "b", "e" }, .{ "b", "f" },
        .{ "d", "e" },
    };
    try check(req, &.{
        .{ 24, 239 },  .{ 24, 24 },   .{ 384, 94 },
        .{ 384, 334 }, .{ 744, 184 }, .{ 384, 214 },
    });
}

test "long edges pass through dummy ranks" {
    var req = card;
    req.nodes = &.{ "a", "b", "c", "d", "e", "f", "g" };
    req.edges = &.{
        .{ "a", "b" }, .{ "a", "c" }, .{ "b", "d" }, .{ "b", "e" },
        .{ "d", "f" }, .{ "e", "g" }, .{ "f", "g" }, .{ "a", "f" },
    };
    try check(req, &.{
        .{ 24, 179 },  .{ 384, 59 },   .{ 384, 179 },  .{ 744, 119 },
        .{ 1104, 24 }, .{ 1104, 214 }, .{ 1464, 154 },
    });
}

test "round only at the end and retain quarter pixels in exact mode" {
    var req = card;
    req.width = 121;
    req.height = 77;
    req.ranksep = 31;
    req.nodesep = 12;
    req.marginx = 5;
    req.marginy = 5;
    req.edges = &.{ .{ "a", "b" }, .{ "b", "c" }, .{ "a", "c" } };
    const exact = try layoutExact(test_alloc, req);
    defer test_alloc.free(exact);
    try std.testing.expectEqual(32.25, exact[0].y);
    try std.testing.expectEqual(121.25, exact[3].y);
    try check(req, &.{ .{ 5, 32 }, .{ 157, 5 }, .{ 309, 32 }, .{ 5, 121 } });
    req.nodes = req.nodes[0..3];
    req.edges = &.{ .{ "a", "b" }, .{ "a", "c" } };
    try check(req, &.{ .{ 5, 50 }, .{ 157, 5 }, .{ 157, 94 } });
}

test "Canvas transposition preserves fractional horizontal offsets" {
    const req: Request = .{
        .width = 88,
        .height = 228,
        .ranksep = 54,
        .nodesep = 30,
        .marginx = 48,
        .marginy = 48,
        .nodes = card.nodes,
        .edges = &.{ .{ "a", "b" }, .{ "b", "c" }, .{ "a", "c" } },
    };
    const exact = try layoutExact(test_alloc, req);
    defer test_alloc.free(exact);
    try std.testing.expectEqual(117.5, exact[0].y);
    try std.testing.expectEqual(332.0, exact[2].x);
    try std.testing.expectEqual(375.5, exact[3].y);
}

test "cycles, loops and reserved IDs trigger fallback" {
    var req = card;
    req.edges = &.{ .{ "a", "b" }, .{ "b", "c" }, .{ "c", "a" } };
    try std.testing.expectError(error.UnsupportedShape, layout(test_alloc, req));
    req.edges = &.{.{ "b", "b" }};
    try std.testing.expectError(error.UnsupportedShape, layout(test_alloc, req));
    req.edges = &.{};
    for ([_][]const u8{ "", "constructor", "__proto__", "a\x01b", "a\x00b" }) |name| {
        req.nodes = &.{name};
        try std.testing.expectError(error.UnsupportedShape, layout(test_alloc, req));
    }
}

test "reject malformed inputs separately from unsupported shapes" {
    var req = card;
    req.nodes = &.{ "a", "a" };
    try std.testing.expectError(error.DuplicateNode, layout(test_alloc, req));
    req.nodes = &.{"a"};
    try std.testing.expectError(error.UnknownNode, layout(test_alloc, req));
    req.nodes = &.{"\xff"};
    try std.testing.expectError(error.InvalidLabel, layout(test_alloc, req));
    req.width = 0;
    try std.testing.expectError(error.InvalidDimension, layout(test_alloc, req));
}

test "resource caps return fallback before expansion" {
    var req = card;
    var too_many: [max_nodes + 1][]const u8 = undefined;
    @memset(&too_many, "n");
    req.nodes = &too_many;
    try std.testing.expectError(error.UnsupportedShape, layout(test_alloc, req));
    req = card;
    var pairs: [max_edges + 1]Edge = undefined;
    @memset(&pairs, .{ "a", "b" });
    req.edges = &pairs;
    try std.testing.expectError(error.UnsupportedShape, layout(test_alloc, req));
}

test "rank optimizer may converge on its last allowed pivot" {
    // The insertion order determines how the optimizer breaks ties.
    // This DAG takes 130 pivots. One more edge makes it require 131.
    const Graph = struct { nodes: [48][]const u8, edges: [131]Edge };
    const fixture = try std.json.parseFromSlice(Graph, test_alloc, @embedFile("pivot-limit.json"), .{});
    defer fixture.deinit();
    var req = card;
    req.nodes = &fixture.value.nodes;
    req.edges = &fixture.value.edges;
    const points = try layout(test_alloc, req);
    defer test_alloc.free(points);
    try std.testing.expectEqual(req.nodes.len, points.len);

    const over = fixture.value.edges ++ [1]Edge{.{ "0", "18" }};
    req.edges = &over;
    try std.testing.expectError(error.UnsupportedShape, layout(test_alloc, req));
    try std.testing.expectError(error.UnsupportedShape, layoutExact(test_alloc, req));
}

fn allocationExercise(allocator: std.mem.Allocator) !void {
    const points = try layout(allocator, card);
    defer allocator.free(points);
    try std.testing.expectEqual(4, points.len);
}

test "partial work and returned arrays release all allocations" {
    try std.testing.checkAllAllocationFailures(test_alloc, allocationExercise, .{});
}
