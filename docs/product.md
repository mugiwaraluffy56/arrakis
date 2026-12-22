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
2. The iPad downloads the image in the background and shows it in its inbox with the message and an unread badge. It never steals focus from the current canvas.
3. User taps it. The image opens as a locked base layer at its native aspect ratio, with an empty ink layer on top.
4. User circles, crosses out, draws replacements and writes notes, then taps **Done**.
5. User prompts the agent: "check it out". The agent calls `get_sketch` and receives the annotated composite, and the original when requested, in the same coordinate system.
6. The new snapshot records which sent image it answers (`replyTo`), so history shows before/after pairs.

### C. Mac → iPad without an agent

Menu bar **Send image to iPad…** (PNG/JPEG file) or **Capture window to iPad…** (system content picker, one window or display, still image only). The iPad can also import from Photos or Files with **+**.

### D. Multiple projects

Start each agent's MCP server with `--project <tag>`. Tags are announced to the iPad, which offers them as a Project picker in the Send sheet. An agent scoped to a project sees that project's sketches plus untagged ones, never another project's. Images an agent sends carry its project, and annotations of them inherit it.

### E. Motion storyboard

**+ → New storyboard** creates numbered frames (states) with durations and easing, editable in the frames sheet. Done sends one contact sheet plus timing; the agent can zoom into a step with `frame_id`. Any sketch can carry a push-to-talk voice note, transcribed on device and editable before sending.

## iPad information architecture

- **Canvas** (home): full-screen drawing surface, compact toolbar, connection indicator, **Done** button with optional note field.
- **Inbox**: images sent by the agent, newest first, unread badge. Tapping one opens it as a review canvas.
- **History**: committed snapshots and sent images, paired by `replyTo`.
- **Settings**: pairing, storage usage, export/clear.

Rules:

- Sidebar collapsible in landscape; sheet/overlay in portrait. Content and zoom survive rotation.
- Tools: pencil, marker, eraser, lasso, undo/redo, color/width, text; zoom to fit. Shapes and rulers come in F07.
- Review canvas: locked base image, independent ink layer, original/annotated toggle.
- **Done** shows a preview of the exact image the agent will see.
- Status distinguishes *Saved on iPad*, *Sending*, *On Mac*. Never claims the agent has seen anything until the agent actually read it (`readAt` from the Mac).
- Offline banner is non-blocking: "Saved on iPad. Will send when the Mac reconnects."
- Inbox updates in the foreground; missed items are fetched on reopen. No background push promised.
- Accessibility: VoiceOver labels, Dynamic Type for chrome, keyboard focus, sufficient contrast, 44pt targets, color never the only signal. Typed notes and import work without a Pencil.
- External keyboard: ⌘Z / ⇧⌘Z undo/redo, ⌘↩ Done.

## Mac menu bar

Connection state, pairing QR, last snapshot received, last image sent, open storage folder, MCP setup instructions (copyable config for Codex and Claude Code), quit. A small window for diagnostics. No IDE features.

## Visual style

Restrained monochrome native controls, one annotation accent, no decorative chrome. Drawing never waits on network or image processing.
