# Canvas model and storage

## Coordinate contract

- Each canvas has a logical size in points; origin top-left, x right, y down.
- A base image keeps its natural pixel size. Its transform from image pixels to canvas points is stored numerically.
- Viewport zoom and pan are presentation only and never affect stored coordinates.
- Imported EXIF orientation is normalized once on import.
- Agent-sent images may carry capture metadata (CSS viewport, DPR, scroll, crop origin, timestamp). Keep it verbatim and return it with the snapshot; do not map screenshot pixels to CSS pixels without DPR.
- The mapping must be invertible so a region on the composite maps back to base-image pixels.

## Ink

- PencilKit `PKDrawing` is the source of truth for strokes. Persist `dataRepresentation()` as an opaque blob.
- Undo/erase are whole-drawing state changes; no per-stroke ID inference.
- Autosave on stroke end (debounced ~250ms) and on backgrounding.
- The model never receives `PKDrawing` data, only rendered PNGs.

## Rendering

One render path produces both the on-screen view and the exported composite: base image, then ink, then text, in z-order. Selection handles and toolbars are never included. Explicit background color, sRGB, scale chosen so text in screenshots stays legible. Large canvases are cropped to content bounds; no unbounded full-board PNG.

## Layers (V1)

| Layer | Notes |
|---|---|
| base image | optional, locked; from agent `send_to_ipad` or user import |
| ink | PencilKit drawing |
| text | typed notes (F07 adds shapes and measurements) |

| agent marks | `draw_on_canvas`: rectangles, ellipses, arrows, lines and text labels in canvas points, drawn above the ink at constant on-screen size in the agent color. Never exported, never mixed with ink; the top card shows the agent's message with hide and remove. Moved with the content when the canvas grows left/up |

Agent images are never edited; annotating one creates a new canvas whose base layer is that image.

## Interpretation

Freehand meaning is inferred by the model's vision, not asserted. Typed labels like "12px" are intent and take precedence over measured gaps. Exact dimensions come only from the F07 measurement tool.

## Snapshot package

Created on the iPad when the user taps Done and confirms the preview; immutable afterward. While the user draws, the same manifest shape is rendered for the whole canvas (debounced 350 ms, at least every 1.5 s) and streamed as a live update; live frames are not stored on the iPad. `SnapshotManifest` in `Sources/ArrakisCore/Models.swift`.

```json
{
  "schema": 1,
  "snapshotId": "uuid",
  "createdAt": "2026-12-22T18:00:00.250Z",
  "note": "move the save button to the top right",
  "canvas": { "width": 1360, "height": 880 },
  "exportRect": { "x": 0, "y": 0, "width": 1360, "height": 880 },
  "exportScale": 2,
  "replyTo": "imageId or null",
  "project": "web or null",
  "intent": "layout | storyboard",
  "base": {
    "sha256": "…", "pixelWidth": 2560, "pixelHeight": 1600,
    "transform": [0.5, 0, 0, 0.5, 40, 40],
    "capture": { "url": "http://localhost:3000/", "viewport": [1280, 800], "dpr": 2, "scroll": [0, 0] },
    "elements": [{ "selector": "[data-testid=\"save\"]", "label": "Save", "rect": { "x": 100, "y": 900, "width": 80, "height": 32 } }],
    "sourceImageId": "imageId"
  },
  "shapes": [{ "id": "…", "kind": "measure", "from": [10, 10], "to": [22, 10], "value": 12, "unit": "px", "z": 1 }],
  "inkRegions": [{ "x": 90, "y": 890, "width": 100, "height": 50 }],
  "frames": [{ "id": "…", "title": "Open", "rect": { … }, "order": 1, "durationMs": 250, "easing": "easeInOut" }],
  "selectedFrameId": null,
  "canvasId": "uuid of the iPad canvas",
  "viewport": { "x": 1594, "y": 4056, "width": 4720, "height": 3280 },
  "strokes": [{ "id": "3896269007-1797973421266", "bounds": { … }, "createdAt": "…", "tool": "pen", "color": "#22221f" }],
  "files": { "composite.png": "sha256…", "original.png": "sha256…" }
}
```

- `exportRect` and `exportScale` define the composite: canvas point `p` maps to composite pixel `(p - exportRect.origin) * exportScale`. Blank sketches export their content bounds plus 32 pt; review canvases always include the whole base image; a selected frame exports just that frame.
- `exportScale` is 2, or the base image's native resolution (up to 4) so screenshot text stays legible, reduced to stay under 16 MP.
- Review canvases map 1 canvas point to 1 CSS pixel when the capture has a DPR (transform scale `1/dpr`); the base image is centered with at least 4000 pt of room on each side.
- New canvases are 8192×8192 pt and open at their center. A canvas grows by 4000 pt on any side where content comes within 1500 pt of the edge (checked on every stroke and on open). Growing left/up shifts ink, base image, frames, shapes and the saved viewport by the added amount and clears the undo stack. The dot grid is display only and never exported. An empty canvas exports a 1024×768 pt area at its center.
- `inkRegions` are stroke clusters used for DOM anchoring; shapes inside a frame get that frame's ID as `group`.
- `canvasId` is stable across live updates and Done. `viewport` is the canvas rect on the iPad screen (clipped to the canvas); a pan or zoom re-streams the live canvas. `strokes` lists the newest 600 strokes in drawing order with iPad-clock creation times, light-mode color and `tool` (`pen`, `marker`, `pencil`, …); the oldest are dropped further if the manifest would exceed 180 KB (it travels in one 256 KB control frame). All three are optional: older iPad apps omit them.
- `drawing.data` (PencilKit) stays on the iPad only.

## Outbox image (agent → iPad)

```json
{
  "schema": 1,
  "imageId": "uuid",
  "createdAt": "…",
  "message": "Here is the current dashboard. Mark what to change.",
  "sha256": "…",
  "pixelWidth": 2560,
  "pixelHeight": 1600,
  "capture": { "url": "…", "viewport": [1280, 800], "dpr": 2 }
}
```

## Storage rules

- iPad and Mac directory layouts: see [architecture.md](architecture.md).
- Every write: temp file → verify size and SHA-256 → fsync → atomic rename. A snapshot directory appears only when complete.
- The Mac ACKs a snapshot only after its directory is renamed into place.
- Startup recovery deletes leftover temp files.
- Never log image contents. Retention: keep everything; the user can export or clear history from Settings. Pending snapshots are never deleted to free space.

## Authority

- The iPad owns drafts and pending snapshots until the Mac ACKs.
- The Mac owns committed snapshots, outbox and read receipts.
- Snapshots are never coalesced, modified or silently dropped. A re-upload with the same ID and hash returns the original ACK; same ID with a different hash is rejected.
- Schema versions live in every manifest; incompatible versions fail closed with an upgrade message and leave local drafts intact.
