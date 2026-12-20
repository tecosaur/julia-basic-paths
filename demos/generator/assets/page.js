// The theme: the system's until chosen otherwise, and remembered
const root = document.documentElement, theme = document.getElementById("theme");
const chosen = localStorage.getItem("theme");
if (chosen) root.dataset.theme = chosen;
theme.hidden = false;
theme.addEventListener("click", () => {
  const dark = root.dataset.theme ? root.dataset.theme === "dark" : matchMedia("(prefers-color-scheme: dark)").matches;
  root.dataset.theme = dark ? "light" : "dark";
  localStorage.setItem("theme", root.dataset.theme);
});

// The level of detail is remembered, and changing it keeps what was being read where it was in the window
const visible = element => element.getClientRects().length > 0;
const levels = [...document.querySelectorAll("#detail input")];
const level = levels.find(input => input.value === localStorage.getItem("detail"));
if (level) level.checked = true;
let reading = null;
for (const input of levels) {
  input.addEventListener("pointerdown", () => {
    const headings = [...document.querySelectorAll("main h2, main h3")].filter(visible);
    const heading = headings.findLast(h => h.getBoundingClientRect().top < innerHeight / 2) ?? headings[0];
    reading = { heading, top: heading.getBoundingClientRect().top };
  });
  input.addEventListener("change", () => {
    localStorage.setItem("detail", input.value);
    if (reading) {
      const anchor = visible(reading.heading) ? reading.heading : reading.heading.closest(".chapter").querySelector("h2");
      scrollBy(0, anchor.getBoundingClientRect().top - reading.top);
      reading = null;
    }
    locate();
  });
}

// The contents mark the chapter and section nearest the top of the window, and open that chapter's sections
const sections = [...document.querySelectorAll("section.chapter, section.demo")];
const links = new Map([...document.querySelectorAll("#contents a[href^='#']")].map(a => [a.hash.slice(1), a]));
function locate() {
  const passed = sections.filter(s => visible(s) && s.getBoundingClientRect().top < innerHeight / 3);
  const chapter = passed.findLast(s => s.matches(".chapter")) ?? sections[0];
  const demo = passed.findLast(s => s.matches(".demo") && chapter.contains(s));
  links.forEach((a, id) => a.classList.toggle("here", id === chapter.id || id === demo?.id));
}

// Where the contents are behind a button, following a link or pressing Escape puts them away again
const menu = document.getElementById("drawer");
document.getElementById("contents").addEventListener("click", event => { if (event.target.closest("a")) menu.checked = false; });
addEventListener("keydown", event => { if (event.key === "Escape") menu.checked = false; });
addEventListener("scroll", locate, { passive: true });
locate();

// Each block of code can be copied: what was entered, without the prompts or what it gave
const drawn = name => `<svg class="icon" aria-hidden="true"><use href="#${name}"/></svg>`;
for (const block of document.querySelectorAll(".code")) {
  const copy = document.createElement("button");
  copy.className = "copy";
  copy.type = "button";
  copy.title = "Copy the code";
  copy.setAttribute("aria-label", "Copy the code");
  copy.innerHTML = drawn("copy");
  copy.addEventListener("click", async () => {
    const entered = [...block.querySelectorAll("pre.in")].map(pre => {
      const lines = pre.cloneNode(true);
      lines.querySelectorAll(".prompt").forEach(prompt => prompt.remove());
      return lines.textContent;
    });
    await navigator.clipboard.writeText(entered.join("\n") + "\n");
    copy.innerHTML = drawn("check");
    setTimeout(() => copy.innerHTML = drawn("copy"), 1500);
  });
  block.append(copy);
}

// Pointing at a dot of a plot, or at a name in its legend, picks out all that is of that contender: the rest are dimmed,
// and its dots are brought to the front. Clicking a name hides its dots, or shows them again.
for (const plot of document.querySelectorAll(".plot")) {
  const series = [...plot.querySelectorAll(".series")];
  const number = (part, name) => Number(part.getAttribute(name));
  // The line of each row, in each panel, with the dots that it joins
  const spans = [...plot.querySelectorAll(".span")].map(line => {
    const [from, to, y] = ["x1", "x2", "y1"].map(name => number(line, name));
    const joined = dot => number(dot, "cy") === y && number(dot, "cx") >= from && number(dot, "cx") <= to;
    return { line, dots: [...plot.querySelectorAll(".series circle")].filter(joined) };
  });
  let picked = null;
  const pick = who => {
    if (who === picked) return;
    picked = who;
    plot.classList.toggle("picking", who !== null);
    plot.querySelectorAll("[data-who]").forEach(part => part.classList.toggle("picked", part.dataset.who === who));
    plot.append(...series.filter(dots => dots.dataset.who !== who), ...series.filter(dots => dots.dataset.who === who));
  };
  const toggle = name => {
    const shown = name.getAttribute("aria-pressed") === "false";
    name.setAttribute("aria-pressed", shown);
    series.find(dots => dots.dataset.who === name.dataset.who).toggleAttribute("hidden", !shown);
    for (const { line, dots } of spans) {
      const left = dots.filter(dot => !dot.closest("[hidden]")).map(dot => number(dot, "cx"));
      line.toggleAttribute("hidden", left.length === 0);
      if (left.length === 0) continue;
      line.setAttribute("x1", Math.min(...left));
      line.setAttribute("x2", Math.max(...left));
    }
    pick(shown ? name.dataset.who : null);
  };
  const pointed = event => pick(event.target.closest("[data-who]:not([aria-pressed='false'])")?.dataset.who ?? null);
  plot.addEventListener("pointerover", pointed);
  plot.addEventListener("focusin", pointed);
  plot.addEventListener("pointerleave", () => pick(null));
  plot.addEventListener("focusout", () => pick(null));
  plot.addEventListener("click", event => {
    const name = event.target.closest("[aria-pressed]");
    if (name) toggle(name);
  });
  plot.addEventListener("keydown", event => {
    if (!event.target.matches("[aria-pressed]") || ![" ", "Enter"].includes(event.key)) return;
    event.preventDefault();
    toggle(event.target);
  });
}
