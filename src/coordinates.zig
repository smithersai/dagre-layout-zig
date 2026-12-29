//! Brandes–Köpf alignment for flat graphs. Coordinates are measured in
//! half pixels until the median of four layouts produces quarter pixels.
const std = @import("std");
const api = @import("root.zig");
const Graph = @import("layers.zig").Graph;
const Allocator = std.mem.Allocator;
const Error = api.Error;
const Conflicts = std.AutoHashMapUnmanaged(api.Arc, void);

// Only an edge between two dummy nodes is an inner segment. Avoid
// aligning a real node through such a segment in the adjacent layer.
fn conflicts(a: Allocator, g: Graph) Error!Conflicts {
    var blocked: Conflicts = .empty;
    for (g.rows[1..], 0..) |row, prev| {
        var lo: usize = 0;
        var start: usize = 0;
        for (row.items, 0..) |v, i| {
            const inner = v >= g.real and g.vertices[v].incoming.items[0] >= g.real;
            if (!inner and i + 1 != row.items.len) continue;
            const hi = if (inner) g.vertices[g.vertices[v].incoming.items[0]].order else g.rows[prev].items.len;
            for (row.items[start .. i + 1]) |w| {
                for (g.vertices[w].incoming.items) |u| {
                    const pos = g.vertices[u].order;
                    if ((u < g.real or w < g.real) and (pos < lo or pos > hi)) {
                        try blocked.put(a, .{ .from = u, .to = w }, {});
                    }
                }
            }
            lo = hi;
            start = i + 1;
        }
    }
    return blocked;
}

fn oriented(index: usize, len: usize, reverse: bool) usize {
    return if (reverse) len - 1 - index else index;
}

fn byOrder(g: Graph, u: usize, v: usize) bool {
    return g.vertices[u].order < g.vertices[v].order;
}

const Direction = struct {
    up: bool,
    right: bool,

    fn roots(d: Direction, g: Graph, blocked: Conflicts, root: []usize) void {
        for (root, 0..) |*slot, v| slot.* = v;
        for (0..g.rows.len) |layer| {
            const row = g.rows[oriented(layer, g.rows.len, d.up)].items;
            var next: usize = 0;
            for (0..row.len) |i| {
                const v = row[oriented(i, row.len, d.right)];
                const node = g.vertices[v];
                const neighbors = if (d.up) node.outgoing.items else node.incoming.items;
                const len = neighbors.len;
                if (len == 0) continue;
                for ((len - 1) / 2..len / 2 + 1) |median| {
                    const u = neighbors[oriented(median, len, d.right)];
                    const peer = g.vertices[u];
                    const pos = oriented(peer.order, g.rows[peer.layer].items.len, d.right);
                    const edge = if (d.up) api.Arc{ .from = v, .to = u } else api.Arc{ .from = u, .to = v };
                    if (pos < next or blocked.contains(edge)) continue;
                    root[v] = root[u];
                    next = pos + 1;
                    break;
                }
            }
        }
    }
};

const Constraint = struct { target: usize, separation: i64 };
const Block = struct {
    incoming: usize = 0,
    outgoing: std.ArrayList(Constraint) = .empty,
    x: i64 = 0,
};

fn pitch(req: api.Request, dummy: bool) i64 {
    // Dagre's default edgesep is 20. The dummy has no physical width.
    return if (dummy) 20 else @as(i64, req.height) + req.nodesep;
}

// Adjacent nodes require a minimum separation between their blocks.
// Topological sweeps first find earliest and then latest feasible centers.
fn compact(a: Allocator, req: api.Request, g: Graph, dir: Direction, root: []const usize, xs: []i64) Error!void {
    const blocks = try a.alloc(Block, root.len);
    @memset(blocks, .{});
    for (g.rows) |row| {
        for (1..row.items.len) |i| {
            const u = row.items[oriented(i - 1, row.items.len, dir.right)];
            const v = row.items[oriented(i, row.items.len, dir.right)];
            try blocks[root[u]].outgoing.append(a, .{
                .target = root[v],
                .separation = pitch(req, u >= g.real) + pitch(req, v >= g.real),
            });
            blocks[root[v]].incoming += 1;
        }
    }
    const queue = try a.alloc(usize, root.len);
    var len: usize = 0;
    for (blocks, 0..) |block, i| {
        if (block.incoming == 0) {
            queue[len] = i;
            len += 1;
        }
    }
    var index: usize = 0;
    while (index < len) : (index += 1) {
        const b = blocks[queue[index]];
        for (b.outgoing.items) |edge| {
            const peer = &blocks[edge.target];
            peer.x = @max(peer.x, b.x + edge.separation);
            peer.incoming -= 1;
            if (peer.incoming == 0) {
                queue[len] = edge.target;
                len += 1;
            }
        }
    }
    if (len != queue.len) return error.UnsupportedShape;
    while (len > 0) {
        len -= 1;
        const b = &blocks[queue[len]];
        if (b.outgoing.items.len == 0) continue;
        var latest: i64 = std.math.maxInt(i64);
        for (b.outgoing.items) |edge| latest = @min(latest, blocks[edge.target].x - edge.separation);
        b.x = @max(b.x, latest);
    }
    for (xs, root) |*x, id| x.* = if (dir.right) -blocks[id].x else blocks[id].x;
}

const Alignment = struct {
    xs: []i64,
    min: i64,
    max: i64,
    span: i64,

    fn measure(xs: []i64, real: usize, height: i64) Alignment {
        var min = xs[0];
        var max = xs[0];
        var lo = min;
        var hi = max;
        for (xs, 0..) |x, id| {
            const radius = if (id < real) height else 0;
            lo = @min(lo, x - radius);
            hi = @max(hi, x + radius);
            min = @min(min, x);
            max = @max(max, x);
        }
        return .{ .xs = xs, .min = min, .max = max, .span = hi - lo };
    }
};

pub fn balance(a: Allocator, req: api.Request, g: Graph) Error![]u64 {
    const blocked = try conflicts(a, g);
    for (g.vertices) |v| {
        std.mem.sort(usize, v.outgoing.items, g, byOrder);
        std.mem.sort(usize, v.incoming.items, g, byOrder);
    }
    const root = try a.alloc(usize, g.vertices.len);
    var layouts: [4]Alignment = undefined;
    var best: usize = 0;
    for (&layouts, 0..) |*layout, i| {
        const dir = Direction{ .up = i >= 2, .right = i % 2 == 1 };
        dir.roots(g, blocked, root);
        const xs = try a.alloc(i64, root.len);
        try compact(a, req, g, dir, root, xs);
        layout.* = Alignment.measure(xs, g.real, req.height);
        if (layout.span < layouts[best].span) best = i;
    }
    for (layouts, 0..) |layout, i| {
        const delta = if (i % 2 == 0) layouts[best].min - layout.min else layouts[best].max - layout.max;
        for (layout.xs) |*x| x.* += delta;
    }
    // Translate after dropping the dummy points. Uniform node heights
    // cancel when subtracting the leftmost (here topmost) real center.
    const centers = try a.alloc(i64, g.real);
    var min: i64 = std.math.maxInt(i64);
    for (centers, 0..) |*center, v| {
        var values: [4]i64 = undefined;
        for (layouts, &values) |layout, *x| x.* = layout.xs[v];
        std.mem.sort(i64, &values, {}, std.sort.asc(i64));
        center.* = values[1] + values[2];
        min = @min(min, center.*);
    }
    const offsets = try a.alloc(u64, g.real);
    for (centers, offsets) |center, *top| top.* = @intCast(center - min);
    return offsets;
}
