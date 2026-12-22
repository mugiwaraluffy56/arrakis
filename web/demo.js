// Arrakis landing demo: a scripted sketch, what the agent reads, its reply in blue, then the visitor draws.
// Marks group like the real app: strokes drawn within 2 s and close together form one numbered mark.
(() => {
  const SVG = "http://www.w3.org/2000/svg";
  const board = document.getElementById("board");
  const inkLayer = document.getElementById("ink");
  const agentLayer = document.getElementById("agent");
  const badgeLayer = document.getElementById("badges");
  const term = document.getElementById("term");
  const hint = document.getElementById("hint");
  if (!board || !term) return;

  const reduced = window.matchMedia("(prefers-reduced-motion: reduce)").matches;
  const GROUP_MS = 2000;
  const GROUP_GAP = 110; // board units; the app uses 250 canvas pt on a much larger canvas

  let run = 0;          // bumps on replay so a running script stops
  let marks = [];       // {number, bounds, strokes, els, end, isNew, user}
  let reportTimer = null;

  const sleep = (ms) => new Promise((r) => setTimeout(r, reduced ? 0 : ms));
  const el = (name, attrs, parent) => {
    const n = document.createElementNS(SVG, name);
    for (const [k, v] of Object.entries(attrs)) n.setAttribute(k, v);
    if (parent) parent.appendChild(n);
    return n;
  };
  const r0 = (v) => Math.round(v);

  // Terminal

  function line(parts) {
    const row = document.createElement("span");
    for (const [cls, text] of parts) {
      const s = document.createElement("span");
      if (cls) s.className = cls;
      s.textContent = text;
      row.appendChild(s);
    }
    row.appendChild(document.createTextNode("\n"));
    term.appendChild(row);
    term.scrollTop = term.scrollHeight;
  }

  const describe = (m) => {
    const b = m.bounds;
    return `x ${r0(b.x)} y ${r0(b.y)} w ${r0(b.w)} h ${r0(b.h)}, ${m.strokes} stroke${m.strokes === 1 ? "" : "s"}`;
  };

  // Geometry

  function boundsOf(node) {
    const b = node.getBBox();
    return { x: b.x, y: b.y, w: b.width, h: b.height };
  }
  function union(a, b) {
    const x = Math.min(a.x, b.x), y = Math.min(a.y, b.y);
    return { x, y, w: Math.max(a.x + a.w, b.x + b.w) - x, h: Math.max(a.y + a.h, b.y + b.h) - y };
  }
  function gap(a, b) {
    const dx = Math.max(0, Math.max(a.x, b.x) - Math.min(a.x + a.w, b.x + b.w));
    const dy = Math.max(0, Math.max(a.y, b.y) - Math.min(a.y + a.h, b.y + b.h));
    return Math.hypot(dx, dy);
  }

  // Badges: numbered in drawing order, orange with a dashed outline while new.

  function drawBadge(m) {
    if (m.badge) m.badge.remove();
    const g = el("g", { class: m.isNew ? "is-new" : "" }, badgeLayer);
    const b = m.bounds;
    if (m.isNew) el("rect", { class: "outline", x: b.x - 8, y: b.y - 8, width: b.w + 16, height: b.h + 16, rx: 10 }, g);
    const cx = Math.max(14, b.x - 6), cy = Math.max(14, b.y - 6);
    el("circle", { cx, cy, r: 13 }, g);
    const t = el("text", { x: cx, y: cy + 5, "text-anchor": "middle" }, g);
    t.textContent = String(m.number);
    m.badge = g;
  }

  // Strokes

  function animateStroke(path, ms) {
    if (reduced) return Promise.resolve();
    const len = path.getTotalLength();
    path.style.strokeDasharray = `${len}`;
    const a = path.animate([{ strokeDashoffset: len }, { strokeDashoffset: 0 }], { duration: ms, easing: "ease-in-out", fill: "both" });
    return a.finished.then(() => { path.style.strokeDasharray = ""; }, () => {});
  }

  function reveal(node, ms) {
    if (reduced) return Promise.resolve();
    const a = node.animate([{ clipPath: "inset(0 100% 0 0)" }, { clipPath: "inset(0 0 0 0)" }], { duration: ms, easing: "linear", fill: "both" });
    return a.finished.catch(() => {});
  }

  // The scripted round: circle Save, arrow to the header, "move it up here", agent reads, agent answers.

  async function intro() {
    const me = ++run;
    const alive = () => me === run;
    inkLayer.replaceChildren(); agentLayer.replaceChildren(); badgeLayer.replaceChildren(); term.replaceChildren();
    marks = [];
    hint.classList.remove("show");

    await sleep(500); if (!alive()) return;
    const circle = el("path", { d: "M300 372c-2-22-34-36-70-35-40 1-70 18-68 41 2 22 34 34 72 32 34-2 62-15 64-36 1-9-6-18-16-24" }, inkLayer);
    await animateStroke(circle, 900); if (!alive()) return;
    const m1 = { number: 1, bounds: boundsOf(circle), strokes: 1, els: [circle], isNew: false, user: false };
    marks.push(m1); drawBadge(m1);

    await sleep(350); if (!alive()) return;
    const arrow = el("path", { d: "M312 352C380 310 430 250 470 190s50-60 62-74" }, inkLayer);
    await animateStroke(arrow, 750); if (!alive()) return;
    const head = el("path", { d: "M506 120l28-6-4 29" }, inkLayer);
    await animateStroke(head, 220); if (!alive()) return;
    const text = el("text", { x: 430, y: 268, transform: "rotate(-14 430 268)" }, inkLayer);
    text.textContent = "move it up here";
    await reveal(text, 700); if (!alive()) return;
    const m2 = { number: 2, bounds: [arrow, head, text].map(boundsOf).reduce(union), strokes: 3, els: [arrow, head, text], isNew: false, user: false };
    marks.push(m2); drawBadge(m2);

    await sleep(600); if (!alive()) return;
    const script = [
      [["you", "› implement my sketch"]],
      [["call", "  get_sketch()"]],
      [["dim", "  Image 1: Whole sketch, 1600×1120 px"]],
      [["dim", "  Annotates a screenshot of your app."]],
      [["dim", "  Marks in drawing order:"]],
      [["", `  1: ${describe(m1)}`]],
      [["", `  2: ${describe(m2)}`]],
      [["dim", "  Ink: Save circled (1), arrow to the header, \"move it up here\" (2)."]],
    ];
    for (const parts of script) { line(parts); await sleep(260); if (!alive()) return; }

    await sleep(400); if (!alive()) return;
    line([["call", "  draw_on_canvas(rectangle, \"here, next to the title?\")"]]);
    const target = el("rect", { x: 448, y: 94, width: 128, height: 42, rx: 9, class: "fillish" }, agentLayer);
    await animateStroke(target, 500); if (!alive()) return;
    const label = "here, next to the title?";
    const pill = el("rect", { x: 448, y: 146, height: 30, rx: 9, class: "pill" }, agentLayer);
    const t = el("text", { x: 460, y: 166 }, agentLayer);
    t.textContent = label;
    pill.setAttribute("width", String(t.getComputedTextLength() + 24));
    line([["dim", "  Drew 1 mark on your canvas. Ending my reply."]]);

    await sleep(500); if (!alive()) return;
    line([["dim", "  Your turn: draw on the canvas above."]]);
    hint.classList.add("show");
  }

  // Visitor drawing

  let current = null;

  function toBoard(e) {
    const p = board.createSVGPoint();
    p.x = e.clientX; p.y = e.clientY;
    const m = board.getScreenCTM();
    return m ? p.matrixTransform(m.inverse()) : { x: 0, y: 0 };
  }

  board.addEventListener("pointerdown", (e) => {
    if (e.button !== 0 && e.pointerType === "mouse") return;
    hint.classList.remove("show");
    board.setPointerCapture(e.pointerId);
    const p = toBoard(e);
    current = { id: e.pointerId, d: `M${r0(p.x)} ${r0(p.y)}`, count: 1, path: el("path", { d: `M${r0(p.x)} ${r0(p.y)}l0 0` }, inkLayer) };
    e.preventDefault();
  });

  board.addEventListener("pointermove", (e) => {
    if (!current || e.pointerId !== current.id) return;
    const events = e.getCoalescedEvents ? e.getCoalescedEvents() : [e];
    for (const ev of events.length ? events : [e]) {
      const p = toBoard(ev);
      current.d += `L${r0(p.x)} ${r0(p.y)}`;
      current.count++;
    }
    current.path.setAttribute("d", current.d);
  });

  function finish(e) {
    if (!current || e.pointerId !== current.id) return;
    const path = current.path;
    current = null;
    const b = boundsOf(path);
    const now = performance.now();
    const last = marks[marks.length - 1];
    if (last && last.user && last.isNew && now - last.end < GROUP_MS && gap(last.bounds, b) < GROUP_GAP) {
      last.bounds = union(last.bounds, b);
      last.strokes++;
      last.els.push(path);
      last.end = now;
      drawBadge(last);
    } else {
      const m = { number: marks.length + 1, bounds: b, strokes: 1, els: [path], end: now, isNew: true, user: true };
      marks.push(m);
      drawBadge(m);
    }
    clearTimeout(reportTimer);
    reportTimer = setTimeout(report, 1400);
  }
  board.addEventListener("pointerup", finish);
  board.addEventListener("pointercancel", finish);

  // What wait_for_changes would hand the agent once the visitor pauses.
  let lastReported = 0;
  function report() {
    const fresh = marks.filter((m) => m.user && m.isNew && m.number > lastReported);
    if (!fresh.length) return;
    line([["call", "  wait_for_changes()"], ["dim", "  you paused"]]);
    line([["dim", "  New since my last look:"]]);
    for (const m of fresh) line([["new", `  ${m.number}: NEW `], ["", describe(m)]]);
    lastReported = fresh[fresh.length - 1].number;
    // Seen now: the next look will show these in gray, like the app does.
    setTimeout(() => {
      for (const m of fresh) { m.isNew = false; drawBadge(m); }
    }, reduced ? 0 : 2200);
  }

  document.getElementById("clear")?.addEventListener("click", () => {
    const keep = marks.filter((m) => !m.user);
    for (const m of marks) if (m.user) { m.els.forEach((n) => n.remove()); m.badge?.remove(); }
    if (keep.length !== marks.length) line([["dim", "  (you cleared your marks)"]]);
    marks = keep;
    lastReported = marks.length;
  });

  document.getElementById("replay")?.addEventListener("click", () => {
    clearTimeout(reportTimer);
    lastReported = 0;
    intro().then(() => { lastReported = marks.length; });
  });

  // Copy buttons in the install steps.
  for (const b of document.querySelectorAll(".copy")) {
    b.addEventListener("click", async () => {
      const text = b.getAttribute("data-copy") || "";
      try {
        await navigator.clipboard.writeText(text);
        b.textContent = "Copied";
      } catch {
        b.textContent = "Select and copy";
      }
      setTimeout(() => { b.textContent = "Copy"; }, 1800);
    });
  }

  intro().then(() => { lastReported = marks.length; });
})();
