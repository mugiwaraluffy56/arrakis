// Hero canvas: draw with a mouse and your strokes are grouped into numbered marks,
// like the app does (strokes drawn close together in time and space form one mark).
(() => {
  const NS = "http://www.w3.org/2000/svg";
  const svg = document.getElementById("ink");
  const status = document.getElementById("status");
  const bar = status.parentElement;
  const GAP_MS = 1500;   // a pause longer than this starts a new mark
  const NEAR_PX = 220;   // a stroke starting farther than this from the mark starts a new one
  const READ_MS = 1600;  // the "agent" reads after you stop for this long
  const FIRST = 3;       // marks 1 and 2 are already on the canvas

  let marks = [];
  let stroke = null;
  let lastEnd = 0;
  let readTimer = 0;
  let hideTimer = 0;
  let unread = [];

  const canDraw = matchMedia("(hover: hover) and (pointer: fine)");

  function point(e) {
    const r = svg.getBoundingClientRect();
    return [e.clientX - r.left, e.clientY - r.top];
  }

  function pathData(pts) {
    if (pts.length < 2) return `M${pts[0][0]} ${pts[0][1]}l0.01 0`;
    let d = `M${pts[0][0]} ${pts[0][1]}`;
    for (let i = 1; i < pts.length - 1; i++) {
      const [x, y] = pts[i];
      const [nx, ny] = pts[i + 1];
      d += `Q${x} ${y} ${(x + nx) / 2} ${(y + ny) / 2}`;
    }
    const [lx, ly] = pts[pts.length - 1];
    return d + `L${lx} ${ly}`;
  }

  function distanceToBox(b, [x, y]) {
    const dx = Math.max(b.x0 - x, 0, x - b.x1);
    const dy = Math.max(b.y0 - y, 0, y - b.y1);
    return Math.hypot(dx, dy);
  }

  function placeBadge(mark) {
    mark.badge.setAttribute("transform", `translate(${mark.box.x0 - 16} ${mark.box.y0 - 16})`);
  }

  function newMark(p) {
    const n = FIRST + marks.length;
    const g = document.createElementNS(NS, "g");
    g.setAttribute("class", "mark-badge");
    const c = document.createElementNS(NS, "circle");
    c.setAttribute("r", "13");
    const t = document.createElementNS(NS, "text");
    t.textContent = n;
    g.append(c, t);
    const mark = { n, badge: g, box: { x0: p[0], y0: p[1], x1: p[0], y1: p[1] } };
    marks.push(mark);
    return mark;
  }

  svg.addEventListener("pointerdown", (e) => {
    if (!canDraw.matches || e.button !== 0) return;
    e.preventDefault();
    svg.setPointerCapture(e.pointerId);
    const p = point(e);
    let mark = marks[marks.length - 1];
    if (!mark || e.timeStamp - lastEnd > GAP_MS || distanceToBox(mark.box, p) > NEAR_PX) mark = newMark(p);
    const path = document.createElementNS(NS, "path");
    svg.insertBefore(path, svg.firstChild);
    stroke = { path, pts: [p], mark };
    path.setAttribute("d", pathData(stroke.pts));
    clearTimeout(readTimer);
  });

  svg.addEventListener("pointermove", (e) => {
    if (!stroke) return;
    const p = point(e);
    const last = stroke.pts[stroke.pts.length - 1];
    if (Math.hypot(p[0] - last[0], p[1] - last[1]) < 2) return;
    stroke.pts.push(p);
    stroke.path.setAttribute("d", pathData(stroke.pts));
  });

  function endStroke(e) {
    if (!stroke) return;
    const { mark, pts } = stroke;
    for (const [x, y] of pts) {
      mark.box.x0 = Math.min(mark.box.x0, x); mark.box.y0 = Math.min(mark.box.y0, y);
      mark.box.x1 = Math.max(mark.box.x1, x); mark.box.y1 = Math.max(mark.box.y1, y);
    }
    if (!mark.badge.isConnected) svg.append(mark.badge);
    placeBadge(mark);
    if (!unread.includes(mark.n)) unread.push(mark.n);
    stroke = null;
    lastEnd = e.timeStamp;
    readTimer = setTimeout(read, READ_MS);
  }
  svg.addEventListener("pointerup", endStroke);
  svg.addEventListener("pointercancel", endStroke);

  function read() {
    if (!unread.length) return;
    const list = unread.length === 1 ? `mark ${unread[0]}` : `marks ${unread.slice(0, -1).join(", ")} and ${unread[unread.length - 1]}`;
    status.textContent = `Your agent read ${list}`;
    bar.hidden = false;
    clearTimeout(hideTimer);
    hideTimer = setTimeout(() => { bar.hidden = true; }, 4000);
    unread = [];
  }

  document.getElementById("clear").addEventListener("click", () => {
    clearTimeout(readTimer);
    clearTimeout(hideTimer);
    svg.replaceChildren();
    marks = [];
    unread = [];
    status.textContent = "";
    bar.hidden = true;
  });

  document.querySelectorAll(".copy").forEach((button) => {
    button.addEventListener("click", async () => {
      try {
        await navigator.clipboard.writeText(button.dataset.copy);
        button.textContent = "Copied";
      } catch {
        button.textContent = "Select and copy";
      }
      setTimeout(() => { button.textContent = "Copy"; }, 1800);
    });
  });
})();
