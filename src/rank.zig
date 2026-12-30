//! Network simplex for unit-length, unit-weight arcs. A synthetic root
//! reaches every node with zero weight so isolated components participate
//! in the same ranking. Its offset disappears when we normalize.
const std = @import("std");
const api = @import("root.zig");
const Arc = api.Arc;
const Error = api.Error;
const none = std.math.maxInt(usize);

const Graph = struct {
    arcs: []const Arc,
    incoming: []std.ArrayList(usize),
    outgoing: []std.ArrayList(usize),
    ranks: []i32,

    fn slack(g: Graph, e: Arc) i32 {
        return g.ranks[e.to] - g.ranks[e.from] - 1;
    }

    // Remove sinks in reverse topological order. Any remainder is a cycle.
    fn longestPaths(g: Graph, a: std.mem.Allocator) Error!void {
        const left = try a.alloc(usize, g.ranks.len);
        var queue: std.ArrayList(usize) = .empty;
        for (g.outgoing, 0..) |row, v| {
            left[v] = row.items.len;
            if (left[v] == 0) try queue.append(a, v);
        }
        while (queue.pop()) |v| {
            for (g.incoming[v].items) |i| {
                const u = g.arcs[i].from;
                g.ranks[u] = @min(g.ranks[u], g.ranks[v] - 1);
                left[u] -= 1;
                if (left[u] == 0) try queue.append(a, u);
            }
        }
        for (left) |n| if (n != 0) return error.UnsupportedShape;
    }
};

const Tree = struct {
    nodes: []usize,
    edges: []Arc,
    used: []bool,
    len: usize = 0,

    fn add(t: *Tree, v: usize) void {
        t.nodes[t.len] = v;
        t.used[v] = true;
        t.len += 1;
    }

    // Graphlib visits incoming edges first, preserving insertion order.
    // The recursion is bounded by max_nodes plus the synthetic root.
    fn grow(t: *Tree, g: Graph, v: usize) void {
        for ([_][]const usize{ g.incoming[v].items, g.outgoing[v].items }) |incident| {
            for (incident) |i| {
                const edge = g.arcs[i];
                const u = if (edge.from == v) edge.to else edge.from;
                if (!t.used[u] and g.slack(edge) == 0) {
                    t.edges[t.len - 1] = edge;
                    t.add(u);
                    t.grow(g, u);
                }
            }
        }
    }

    fn build(t: *Tree, g: Graph, numeric: usize) Error!void {
        t.add(0);
        while (t.len < t.nodes.len) {
            const size = t.len;
            // Snapshot the traversal before growing the tree, including
            // the numeric keys that enumerate ahead of ordinary labels.
            var keys: [api.max_nodes]bool = undefined;
            @memcpy(keys[0..numeric], t.used[0..numeric]);
            for (keys[0..numeric], 0..) |used, v| if (used) {
                t.grow(g, v);
            };
            for (t.nodes[0..size]) |v| if (v >= numeric) {
                t.grow(g, v);
            };
            if (t.len == t.nodes.len) break;
            var shift: i32 = std.math.maxInt(i32);
            for (g.arcs) |e| {
                if (t.used[e.from] == t.used[e.to]) continue;
                const gap = g.slack(e);
                if (gap < @as(i32, @intCast(@abs(shift)))) shift = if (t.used[e.from]) gap else -gap;
            }
            if (shift == 0 or shift == std.math.maxInt(i32)) return error.UnsupportedShape;
            for (t.nodes[0..t.len]) |v| g.ranks[v] += shift;
        }
    }

    // The signed sum of outdegree minus indegree over a subtree is
    // the cut value (or its negative, depending on edge orientation).
    // Select the first negative cut in tree-edge insertion order.
    fn improve(t: Tree, g: Graph, a: std.mem.Allocator) Error!void {
        const n = t.nodes.len;
        const balance = try a.alloc(i32, n);
        @memset(balance, 0);
        for (g.arcs) |e| {
            if (e.from == n - 1) continue;
            balance[e.from] += 1;
            balance[e.to] -= 1;
        }
        const cuts = try a.alloc(i32, n);
        const order = try a.alloc(usize, n);
        const parent = try a.alloc(usize, n);
        const headSide = try a.alloc(bool, n);

        // Count exchanges, including zero-slack pivots. Check the cuts
        // once more after the last pivot before requesting fallback.
        var remaining: usize = 2 * n + 32;
        while (true) {
            @memset(parent, none);
            parent[0] = 0;
            order[0] = 0;
            var len: usize = 1;
            for (order) |v| {
                for (t.edges) |e| {
                    if (e.from != v and e.to != v) continue;
                    const other = if (e.from == v) e.to else e.from;
                    if (parent[other] == none) {
                        parent[other] = v;
                        order[len] = other;
                        len += 1;
                    }
                }
            }
            @memcpy(cuts, balance);
            while (len > 1) {
                len -= 1;
                const child = order[len];
                cuts[parent[child]] += cuts[child];
            }
            for (t.edges, 0..) |edge, i| {
                const from_child = parent[edge.from] == edge.to;
                const cut = if (from_child) cuts[edge.from] else -cuts[edge.to];
                if (cut >= 0) continue;
                if (remaining == 0) return error.UnsupportedShape;
                remaining -= 1;
                headSide[0] = from_child;
                for (order[1..]) |v| {
                    headSide[v] = if (v == edge.from) false else if (v == edge.to) true else headSide[parent[v]];
                }
                var min: i32 = std.math.maxInt(i32);
                var next: Arc = undefined;
                for (g.arcs) |candidate| {
                    if (!headSide[candidate.from] or headSide[candidate.to]) continue;
                    const gap = g.slack(candidate);
                    if (gap < min) {
                        min = gap;
                        next = candidate;
                    }
                }
                if (min == std.math.maxInt(i32)) return error.UnsupportedShape;
                for (headSide, g.ranks) |head, *r| {
                    if (head) r.* += min;
                }
                std.mem.copyForwards(Arc, t.edges[i .. t.edges.len - 1], t.edges[i + 1 ..]);
                t.edges[t.edges.len - 1] = next;
                break;
            } else return;
        }
    }
};

pub fn assign(a: std.mem.Allocator, count: usize, numeric: usize, original: []const Arc) Error![]usize {
    const n = count + 1;
    const arcs = try a.alloc(Arc, original.len + count);
    @memcpy(arcs[0..original.len], original);
    for (arcs[original.len..], 0..) |*edge, v| edge.* = .{ .from = count, .to = v };
    const g: Graph = .{
        .arcs = arcs,
        .incoming = try a.alloc(std.ArrayList(usize), n),
        .outgoing = try a.alloc(std.ArrayList(usize), n),
        .ranks = try a.alloc(i32, n),
    };
    @memset(g.incoming, .empty);
    @memset(g.outgoing, .empty);
    @memset(g.ranks, 0);
    for (arcs, 0..) |e, i| {
        try g.incoming[e.to].append(a, i);
        try g.outgoing[e.from].append(a, i);
    }
    try g.longestPaths(a);
    var tree = Tree{
        .nodes = try a.alloc(usize, n),
        .edges = try a.alloc(Arc, n - 1),
        .used = try a.alloc(bool, n),
    };
    @memset(tree.used, false);
    try tree.build(g, numeric);
    try tree.improve(g, a);
    var min: i32 = g.ranks[0];
    for (g.ranks[0..count]) |r| min = @min(min, r);
    const result = try a.alloc(usize, count);
    for (result, 0..) |*dst, v| dst.* = @intCast(g.ranks[v] - min);
    return result;
}
