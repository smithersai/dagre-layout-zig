//! Split each rank interval in two, add zero-sized vertices along each
//! edge, then minimize crossings by alternating barycenter sweeps.
const std = @import("std");
const api = @import("root.zig");
const coordinates = @import("coordinates.zig");
const Allocator = std.mem.Allocator;
const Error = api.Error;
const List = std.ArrayList(usize);
const unseen = std.math.maxInt(usize);

pub const Vertex = struct {
    incoming: List = .empty,
    outgoing: List = .empty,
    layer: usize,
    order: usize = unseen,
};

pub const Graph = struct {
    vertices: []Vertex,
    rows: []List,
    real: usize,

    fn connect(g: Graph, a: Allocator, u: usize, v: usize) !void {
        try g.vertices[u].outgoing.append(a, v);
        try g.vertices[v].incoming.append(a, u);
    }

    fn expand(a: Allocator, arcs: []const api.Arc, ranks: []const usize) Error!Graph {
        var size = ranks.len;
        for (arcs) |edge| {
            if (ranks[edge.to] <= ranks[edge.from]) return error.UnsupportedShape;
            size += 2 * (ranks[edge.to] - ranks[edge.from]) - 1;
            if (size > api.max_expanded) return error.UnsupportedShape;
        }
        var last: usize = 0;
        for (ranks) |r| last = @max(last, r);
        const g = Graph{
            .vertices = try a.alloc(Vertex, size),
            .rows = try a.alloc(List, 2 * last + 1),
            .real = ranks.len,
        };
        @memset(g.rows, .empty);
        for (ranks, 0..) |rank, v| g.vertices[v] = .{ .layer = 2 * rank };
        var id = ranks.len;
        for (arcs) |edge| {
            var u = edge.from;
            for (2 * ranks[edge.from] + 1..2 * ranks[edge.to]) |r| {
                g.vertices[id] = .{ .layer = r };
                try g.connect(a, u, id);
                u = id;
                id += 1;
            }
            try g.connect(a, u, edge.to);
        }
        for (g.vertices, 0..) |v, index| try g.rows[v.layer].append(a, index);
        return g;
    }

    fn visit(g: Graph, v: usize, lengths: []usize) void {
        const node = &g.vertices[v];
        if (node.order != unseen) return;
        node.order = lengths[node.layer];
        lengths[node.layer] += 1;
        for (node.outgoing.items) |w| g.visit(w, lengths);
    }

    const Entry = struct {
        id: usize,
        sum: usize,
        count: usize,

        fn less(reverse: bool, left: Entry, right: Entry) bool {
            const lhs = left.sum * right.count;
            const rhs = right.sum * left.count;
            if (lhs == rhs) return if (reverse) left.id > right.id else left.id < right.id;
            return lhs < rhs;
        }
    };

    // Entries without an incident edge in the sweep direction retain
    // their original insertion slots, even when ties are reversed.
    fn sweep(g: Graph, row: []const usize, down: bool, reverse: bool, buffer: []Entry) void {
        var used: usize = 0;
        for (row, 0..) |id, slot| {
            const v = &g.vertices[id];
            const neighbors = if (down) v.incoming.items else v.outgoing.items;
            if (neighbors.len == 0) {
                v.order = slot;
                continue;
            }
            var sum: usize = 0;
            for (neighbors) |u| sum += g.vertices[u].order;
            buffer[used] = .{ .id = id, .sum = sum, .count = neighbors.len };
            used += 1;
        }
        std.mem.sort(Entry, buffer[0..used], reverse, Entry.less);
        var index: usize = 0;
        for (row, 0..) |id, slot| {
            const v = g.vertices[id];
            if ((if (down) v.incoming else v.outgoing).items.len == 0) continue;
            g.vertices[buffer[index].id].order = slot;
            index += 1;
        }
    }

    // Count inversions in consecutive layers with a Fenwick tree.
    // Delay inserting all edges of one vertex so they never cross each other.
    fn crossings(g: Graph, tree: []usize, sorted: []usize) usize {
        var total: usize = 0;
        for (g.rows[0 .. g.rows.len - 1], 1..) |row, next| {
            for (row.items) |id| sorted[g.vertices[id].order] = id;
            const size = g.rows[next].items.len;
            @memset(tree[0 .. size + 1], 0);
            var inserted: usize = 0;
            for (sorted[0..row.items.len]) |id| {
                const outgoing = g.vertices[id].outgoing.items;
                for (outgoing) |u| {
                    var before: usize = 0;
                    var i = g.vertices[u].order + 1;
                    while (i > 0) : (i &= i - 1) before += tree[i];
                    total += inserted - before;
                }
                for (outgoing) |u| {
                    var i = g.vertices[u].order + 1;
                    while (i <= size) : (i += i & -%i) tree[i] += 1;
                }
                inserted += outgoing.len;
            }
        }
        return total;
    }

    fn order(g: Graph, a: Allocator) Error!void {
        const lengths = try a.alloc(usize, g.rows.len);
        @memset(lengths, 0);
        for (g.rows) |row| for (row.items) |id| g.visit(id, lengths);

        const best = try a.alloc(usize, g.vertices.len);
        const buffer = try a.alloc(Entry, g.vertices.len);
        const sorted = try a.alloc(usize, g.vertices.len);
        const tree = try a.alloc(usize, g.vertices.len + 1);
        var minimum: usize = std.math.maxInt(usize);
        var stale: usize = 0;
        var pass: usize = 0;
        while (stale < 4) : ({
            pass += 1;
            stale += 1;
        }) {
            if (pass == 128) return error.UnsupportedShape;
            const down = pass % 2 == 1;
            for (1..g.rows.len) |i| {
                const r = if (down) i else g.rows.len - 1 - i;
                g.sweep(g.rows[r].items, down, pass % 4 >= 2, buffer);
            }
            const cost = g.crossings(tree, sorted);
            if (cost < minimum) {
                stale = 0;
                minimum = cost;
                for (best, g.vertices) |*slot, v| slot.* = v.order;
                if (minimum == 0) break;
            }
        }
        for (best, g.vertices, 0..) |index, *v, id| {
            v.order = index;
            g.rows[v.layer].items[index] = id;
        }
    }
};

pub fn place(a: Allocator, req: api.Request, arcs: []const api.Arc, ranks: []const usize) Error![]u64 {
    const g = try Graph.expand(a, arcs, ranks);
    try g.order(a);
    return coordinates.balance(a, req, g);
}
