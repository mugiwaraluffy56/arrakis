// Landing demo: three steps of one Arrakis loop, shown on the iPad mock and in the agent console below it.
(() => {
  const app = document.querySelector(".app");
  const tabs = [...document.querySelectorAll(".tabs [role=tab]")];
  const tabBar = document.querySelector(".tabs");
  const log = document.getElementById("log");
  const BEAT = 6000;

  const stages = [
    {
      file: "Happy Mac", state: "Live on your Mac", note: "Keep the little stars",
      label: "Arrakis on iPad: a hand-drawn computer, its marks numbered 1 and 2, with a note asking for pixel art",
      lines: [
        ["you", "you", "implement my sketch"],
        ["tool", "tool", "get_sketch"],
        ["", "out", "2 marks: ① the computer, ② “make it pixel art”"],
        ["", "out", "note: “Keep the little stars”"],
      ],
    },
    {
      file: "Happy Mac.png", state: "From your agent", note: "Add a note",
      label: "Arrakis on iPad: the pixel-art build the agent sent back, opened as a new canvas",
      lines: [
        ["claude", "you", "Built it as pixel art. Sending a screenshot."],
        ["tool", "tool", "send_to_ipad happy-mac.png"],
        ["", "out", "opened on the iPad as a new canvas"],
      ],
    },
    {
      file: "Happy Mac.png", state: "Live on your Mac", note: "Add a note",
      label: "Arrakis on iPad: a handwritten note asking for a bigger smile, and the agent's blue circle asking which one",
      lines: [
        ["tool", "tool", "wait_for_changes"],
        ["", "out", "1 new mark: “bigger smile!”"],
        ["tool", "agent-tool", "draw_on_canvas ellipse “this one?”"],
        ["", "out", "shown on the iPad in blue, on its own layer"],
      ],
    },
  ];

  let current = 0;
  let timer = 0;
  let auto = !matchMedia("(prefers-reduced-motion: reduce)").matches;
  let visible = true;

  function show(index) {
    current = index;
    const s = stages[index];
    document.getElementById("file").textContent = s.file;
    document.getElementById("state").textContent = s.state;
    document.getElementById("note").textContent = s.note;
    app.dataset.stage = index;
    app.setAttribute("aria-label", s.label);
    tabs.forEach((tab, i) => {
      tab.setAttribute("aria-selected", i === index);
      tab.tabIndex = i === index ? 0 : -1;
    });
    log.setAttribute("aria-labelledby", tabs[index].id);
    log.replaceChildren(...s.lines.map(([who, kind, text]) => {
      const li = document.createElement("li");
      const b = document.createElement("b");
      b.textContent = who;
      const span = document.createElement("span");
      span.className = kind;
      span.textContent = text;
      li.append(b, span);
      return li;
    }));
    schedule();
  }

  function schedule() {
    clearTimeout(timer);
    tabBar.classList.remove("playing");
    if (!auto || !visible) return;
    void tabBar.offsetWidth; // restart the progress bar animation
    tabBar.style.setProperty("--beat", BEAT + "ms");
    tabBar.classList.add("playing");
    timer = setTimeout(() => show((current + 1) % stages.length), BEAT);
  }

  function stopAuto() {
    auto = false;
    schedule();
  }

  tabs.forEach((tab, i) => {
    tab.addEventListener("click", () => { stopAuto(); show(i); });
    tab.addEventListener("keydown", (e) => {
      const step = { ArrowRight: 1, ArrowLeft: -1 }[e.key];
      if (!step) return;
      e.preventDefault();
      const next = (current + step + tabs.length) % tabs.length;
      stopAuto();
      show(next);
      tabs[next].focus();
    });
  });

  new IntersectionObserver(([entry]) => {
    visible = entry.isIntersecting;
    schedule();
  }).observe(app);

  show(0);

  const range = document.querySelector(".compare input");
  range.addEventListener("input", () => {
    range.parentElement.style.setProperty("--cut", range.value + "%");
    range.setAttribute("aria-valuetext", range.value + "% sketch");
  });

  document.querySelectorAll(".copy-btn").forEach((button) => {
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
