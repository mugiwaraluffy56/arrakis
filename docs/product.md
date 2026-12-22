# Product: workflows and UI contract

## Primary workflows

### A. Sketch → agent

1. Launch the iPad app. The current canvas opens immediately, even if the Mac is offline.
2. Draw with pressure-sensitive ink, add typed notes; pan and zoom. Finger pans by default; finger drawing is opt-in.
3. Optionally type a note for the agent in the Done bar.
4. Tap **Done**. The iPad freezes a snapshot (composite PNG + note + native ink) and sends it to the Mac. Status shows *Saved on iPad → On Mac*.
5. On the Mac, the user prompts their agent: "implement my sketch".
6. The agent calls `get_sketch` and receives the composite image as real image content plus the note and metadata.

### B. Agent → iPad → agent (review)

1. The agent captures a screenshot (e.g. Playwright) and calls `send_to_ipad` with the image file and an optional message. The tool returns at once; the agent finishes its reply.
2. The iPad downloads the image and opens it right away as a locked base layer at its native aspect ratio, with an empty ink layer on top (also listed in the Inbox).
3. User circles, crosses out, draws replacements and writes notes. The canvas streams live to the Mac; **Done** is optional and saves a receipted version.
4. User prompts the agent: "check it out". The agent calls `get_sketch` and receives the annotated composite, and the original when requested, in the same coordinate system.
5. The new snapshot records which sent image it answers (`replyTo`), so history shows before/after pairs.

### C. Mac → iPad without an agent

Mac app **Send Image…** (PNG/JPEG file) or **Capture Window…** (system content picker, one window or display, still image only). The iPad can also import from Photos or Files with **+**.

### D. Multiple projects

Start each agent's MCP server with `--project <tag>`. Tags are announced to the iPad, which offers them as a Project picker in the Send sheet. An agent scoped to a project sees that project's sketches plus untagged ones, never another project's. Images an agent sends carry its project, and annotations of them inherit it.

### E. Motion storyboard

**+ → New storyboard** creates numbered frames (states) with durations and easing, editable in the frames sheet. Done sends one contact sheet plus timing; the agent can zoom into a step with `frame_id`.

## iPad information architecture

- **Canvas** (home): full-screen infinite dot-grid canvas, edge to edge with no top bar. Floating: a left rail (undo/redo, tools, color, width); a bottom-left card with the Arrakis menu (current canvas actions, canvas list, new/import, Inbox with unread dot, History, Settings) and the status chip (opens connection details: Mac, live state, last send, queue, project); a zoom chip and **Done** at the bottom right (no note bar; an optional note can still be typed in the Done sheet); zoom chip (tap to fit, hold for steps; pinch to zoom). Monochrome chrome in DM Sans; color only where it means something (status dot, unread dot, ink, errors). Light and dark follow the system or Settings → Appearance. PencilKit shows dark ink inverted on dark paper (also over screenshots); the agent always gets dark ink on white.
- **Inbox**: images sent by the agent, newest first, unread badge. Tapping one opens it as a review canvas.
- **History**: committed snapshots and sent images, paired by `replyTo`.
- **Settings**: pairing, storage usage, export/clear.

Rules:

- No sidebar or top bar: Inbox, History and Settings open as sheets from the Arrakis menu; opening an inbox image closes the sheet. Content and zoom survive rotation.
- Tools: PencilKit ink only (pencil, marker, eraser, lasso, pan; system color picker; per-tool width presets plus a slider, remembered across canvases), Pencil double-tap per system setting, undo/redo, zoom chip. No shape, text or frame tools (removed 2026-12-23 after device testing: ink is faster and clearer).
- Review canvas: locked base image, independent ink layer, original/annotated toggle.
- **Done** shows a preview of the exact image the agent will see.
- Status distinguishes *Saved on iPad*, *Sending*, *On Mac*. Never claims the agent has seen anything until the agent actually read it (`readAt` from the Mac).
- Offline banner is non-blocking: "Saved on iPad. Will send when the Mac reconnects."
- Inbox updates in the foreground; missed items are fetched on reopen. No background push promised.
- Accessibility: VoiceOver labels, Dynamic Type for chrome, keyboard focus, sufficient contrast, 44pt targets, color never the only signal. Typed notes and import work without a Pencil.
- External keyboard: ⌘Z / ⇧⌘Z undo/redo, ⌘↩ Done.

## Mac menu bar

Same panel in the menu bar (ghost template icon, dimmed while no iPad is connected) and in a window: status pill (device, Live), preview of the newest canvas (live or Done; click opens it in Preview) with when an agent last looked, **Send Image…** and **Capture Window…**, iPad pairing (QR, pair again, unpair and rotate key), Agents (Claude Code and Codex shown as connected when their config points at the installed `arrakis-mcp`, otherwise one-click copy of the command/config), open at login, storage folder, quit. No IDE features.

## Visual style

Restrained monochrome native controls, one annotation accent, no decorative chrome. Drawing never waits on network or image processing.
