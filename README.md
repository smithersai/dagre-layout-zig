# Dagre workflow layout in Zig

Place equal-sized cards in a left-to-right workflow graph. The Zig module and
CLI return top-left points in the same order as the input nodes. The default
mode rounds each coordinate like `Math.round`. Exact mode preserves fractional
pixels. The native code has no runtime dependencies.

## Place two cards

Use Git, Bash and Zig 0.17.1 on Linux x86-64. Building and running the native
tests after cloning works offline with ordinary user permissions.

```sh
git clone https://github.com/smithersai/dagre-layout-zig.git
cd dagre-layout-zig
zig build
zig build test --summary all
echo '{"width":240,"height":84,"ranksep":120,"nodesep":36,"marginx":24,"marginy":24,"nodes":["a","b"],"edges":[["a","b"]]}' | zig-out/bin/dagre-layout
```

Expect this single line on standard output.

```json
{"positions":[{"x":24,"y":24},{"x":384,"y":24}]}
```

Send one JSON object on stdin, up to 1 MiB, then close the stream. The six
geometry fields are required unsigned 32-bit integers in pixels. Width and
height must be positive. `ranksep` is the gap between columns and `nodesep`
the gap between adjacent cards in one column. The two margins offset the
top-left corner of the layout. Add `"exact":true` for unrounded results.

Provide distinct UTF-8 string identifiers in `nodes` and directed pairs of
those identifiers in `edges`. Preserve insertion order for both lists.
Duplicate pairs coalesce as in a default non-multigraph Graphlib graph.
Numeric identifiers such as `"2"` and `"10"` follow JavaScript property
enumeration inside the layout. Returned points always follow your list.

## Import the module

Run `zig init` in an empty sibling directory next to `dagre-layout-zig`.
Add this entry inside `.dependencies` in the generated `build.zig.zon`.

```zig
.dagre_layout = .{ .path = "../dagre-layout-zig" },
```

Insert the following immediately after creating `exe` in `build.zig`.

```zig
const dep = b.dependency("dagre_layout", .{ .target = target, .optimize = optimize });
exe.root_module.addImport("dagre_layout", dep.module("dagre_layout"));
```

Replace `src/main.zig` with this program.

```zig
const std = @import("std");
const dagre = @import("dagre_layout");

pub fn main() !void {
    const allocator = std.heap.page_allocator;
    const points = try dagre.layout(allocator, .{
        .width = 240,
        .height = 84,
        .ranksep = 120,
        .nodesep = 36,
        .marginx = 24,
        .marginy = 24,
        .nodes = &.{ "a", "b" },
        .edges = &.{.{ "a", "b" }},
    });
    defer allocator.free(points);
    std.debug.print("b at {d},{d}\n", .{ points[1].x, points[1].y });
}
```

Run `zig build run`. Expect `b at 384,24` on standard error. Inputs are
borrowed for the call. Free the returned `[]Position` with the same allocator.
Use `dagre.layoutExact` with the same arguments for `[]ExactPosition`
with `f64` coordinates.

## Using the coordinates in a UI

| Caller | Direction | Card size | Rank gap | Node gap | Margins | Output |
| --- | --- | --- | --- | --- | --- | --- |
| Flows Proto GraphCard | LR | 240 × 84 | 120 | 36 | 24, 24 | Rounded |
| Flows Proto cw-graph | LR | 220 × 96 | 130 | 90 | 32, 32 | Rounded |
| Smithers Canvas | TB | 228 × 88 | 54 | 30 | 48, 48 | Exact, transposed |

The API lays out **LR** only. For a top-to-bottom graph, exchange width with
height and marginx with marginy before calling. Then exchange x with y in
each result. For Canvas, pass width 88, height 228 and exact mode. Preserve
both gaps. A series a → b → c with a direct a → c edge and an isolated d
returns a top-left point of (117.5, 48) for a after transposition.

The compatibility target is the node geometry from Dagre 0.8.5 with
Graphlib 2.1.8, flat directed acyclic graphs, uniform rectangles, no edge
labels and default ranking, ordering, alignment, weights and edge separation.
The layout handles chains, branches, joins, crossings, skipped ranks and
disconnected components. It assigns ranks by network simplex, inserts dummy
nodes for long edges, minimizes crossings and balances four Brandes–Köpf
alignments. Drawing cards, routing edges, picking a viewport and managing
UI state remain with the host.

## Fallback and errors

If another graph feature is needed, use Dagre for the entire graph. Examples
include compound nodes, different card dimensions, custom weights, parallel
named edges and edge labels. The input protocol has no fields for them.

- Cycles, self-edges, unsupported identifiers or complexity limits return
  `error.UnsupportedShape`. The CLI exits successfully with
  `{"error":"UnsupportedShape"}`. Never mix fallback points with native points.
- The limits are 512 cards, 2,048 input pairs and 4,096 vertices including
  dummy nodes. An edge spanning k columns introduces 2k − 1 dummy vertices.
  Ranking allows `2 × (card count + 1) + 32` tree exchanges, including
  exchanges that leave all ranks unchanged. The optimizer checks whether
  the final exchange was enough. A graph that needs another falls back
  even if it is acyclic. Crossing sweeps also have an iteration limit.
- Empty labels, NUL, U+0001 and special JavaScript object keys such as
  `__proto__` are unsupported. Map such IDs to distinct ordinary names before
  calling either layout engine.
- Invalid requests fail with exit status 2 and a diagnostic on standard
  error. For `UnknownNode`, add the missing endpoint to `nodes` or filter out
  its edges. Repeated labels, invalid UTF-8 and zero dimensions are errors.
  An empty graph returns an empty array.

## Reproduce the comparison

For the optional checks use Node.js 24.22.2, npm, curl and sha256sum.
The consumer test builds the three README snippets in a disposable project.
The fetch step installs a locked test-only dependency tree with scripts
disabled and checks the SHA-256 of the public
[Flows Proto force graph](https://github.com/smithersai/flows-proto/blob/f2c2ab63d14c72a805d36f7d05939cec6c50b9c4/apps/shared/fixtures/force/graph.json).

```sh
zig fmt --check build.zig build.zig.zon src tests
zig build
bash tests/redirect.sh
zig build test -Doptimize=ReleaseSafe --summary all
node tests/consumer.mjs
bash tests/fetch.sh
node tests/compare.mjs
```

Both native test runs should report 13 tests passed. The comparison
script ends with this line on the pinned reference versions.

```text
194 Dagre comparisons, 1509 positions, 200 fractional, negative controls passed
```

The comparison checks the 82-node, 94-edge fixture, its private-helper variant,
a workflow chain, transposed Canvas examples and seeded DAGs against the npm
reference. The [48-card graph](src/pivot-limit.json) converges on its
130th exchange. Appending the edge from 2 to 6 needs 129 exchanges.
Appending 0 to 18 instead requires 131 and triggers fallback. The script
also checks deliberate geometry changes and malformed requests. Any mismatch exits with an error.

For cleanup run `rm -rf .zig-cache zig-out tests/node_modules tests/force.json tests/force.json.tmp`
in the checkout. Remove the disposable sibling project if you created one.
This initial release has no prior upgrade or persistent state. Pin a tested Git
revision, rerun the checks when updating, and restore the previous pin and
rebuild to roll back.

See the [MIT license](LICENSE) and [Dagre attribution](licenses/dagre.txt).
