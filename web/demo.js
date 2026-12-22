// Landing demo: switch the iPad mock between the three steps of one Arrakis loop.
(() => {
  const app = document.querySelector(".app");
  const tabs = [...document.querySelectorAll(".seg [role=tab]")];
  const caption = document.getElementById("caption");

  const stages = [
    {
      file: "Happy Mac", state: "Live on your Mac", note: "Keep the little stars",
      caption: "You draw and leave a note. Your agent reads the canvas with each mark numbered.",
      label: "Arrakis on iPad: a hand-drawn computer, its marks numbered 1 and 2, with a note asking for pixel art",
    },
    {
      file: "Happy Mac.png", state: "From your agent", note: "Add a note",
      caption: "The agent sends a screenshot of what it built. It opens on the iPad as a new canvas.",
      label: "Arrakis on iPad: the pixel-art build the agent sent back, opened as a new canvas",
    },
    {
      file: "Happy Mac.png", state: "Live on your Mac", note: "Add a note",
      caption: "You mark up the result. The agent circles what it thinks you mean, in blue.",
      label: "Arrakis on iPad: a handwritten note asking for a bigger smile, and the agent's blue circle asking which one",
    },
  ];

  let current = 0;

  function show(index) {
    current = index;
    const s = stages[index];
    document.getElementById("file").textContent = s.file;
    document.getElementById("state").textContent = s.state;
    document.getElementById("note").textContent = s.note;
    caption.textContent = s.caption;
    caption.setAttribute("aria-labelledby", tabs[index].id);
    app.dataset.stage = index;
    app.setAttribute("aria-label", s.label);
    tabs.forEach((tab, i) => {
      tab.setAttribute("aria-selected", i === index);
      tab.tabIndex = i === index ? 0 : -1;
    });
  }

  tabs.forEach((tab, i) => {
    tab.addEventListener("click", () => show(i));
    tab.addEventListener("keydown", (e) => {
      const step = { ArrowRight: 1, ArrowLeft: -1 }[e.key];
      if (!step) return;
      e.preventDefault();
      const next = (current + step + tabs.length) % tabs.length;
      show(next);
      tabs[next].focus();
    });
  });

  show(0);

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
