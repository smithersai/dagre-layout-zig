# Changelog

## Unreleased

- Return coordinates when ranking converges on the final allowed exchange.
  A graph that needs another exchange still requests host fallback.

## 0.1.0

- Add the Zig 0.17.1 module and JSON CLI for left-to-right workflow card placement.
- Expose rounded and exact top-left coordinates, including quarter-pixel offsets.
- Signal host fallback for unsupported shapes. Add native regression tests and
  comparisons against Dagre 0.8.5 using the Flows Proto force fixture.
