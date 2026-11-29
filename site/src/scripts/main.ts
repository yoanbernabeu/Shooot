// Install tabs and copy buttons (there are two install blocks on the page).
for (const block of document.querySelectorAll<HTMLElement>('[data-install]')) {
  const text = block.querySelector<HTMLElement>('[data-cmd-text]')!;
  const tabs = block.querySelectorAll<HTMLButtonElement>('.tab');
  tabs.forEach((tab) => tab.addEventListener('click', () => {
    tabs.forEach((t) => t.setAttribute('aria-selected', String(t === tab)));
    text.textContent = tab.dataset.cmd ?? '';
  }));
  const copy = block.querySelector<HTMLButtonElement>('[data-copy]')!;
  copy.addEventListener('click', async () => {
    try {
      await navigator.clipboard.writeText(text.textContent ?? '');
      copy.textContent = 'Copied';
      setTimeout(() => (copy.textContent = 'Copy'), 1400);
    } catch {
      const range = document.createRange();
      range.selectNodeContents(text);
      const selection = getSelection();
      selection?.removeAllRanges();
      selection?.addRange(range);
    }
  });
}

// AF brackets "acquire focus" when their screenshot scrolls into view.
// Without JS (or with reduced motion) they are simply shown, locked.
const brackets = document.querySelectorAll<HTMLElement>('[data-af]');
const reduced = matchMedia('(prefers-reduced-motion: reduce)').matches;
if ('IntersectionObserver' in window && !reduced) {
  document.documentElement.classList.add('af-armed');
  const io = new IntersectionObserver((entries) => {
    for (const e of entries) {
      if (!e.isIntersecting) continue;
      e.target.classList.add('is-locked');
      io.unobserve(e.target);
    }
  }, { rootMargin: '0px 0px -25% 0px' });
  brackets.forEach((b) => io.observe(b));
}

// On phones a screenshot is wider than its frame: open it centered on the focus point,
// and make the frame focusable only when it actually scrolls.
const frames = document.querySelectorAll<HTMLElement>('[data-pan]');
function centerFrames() {
  for (const f of frames) {
    const pans = f.scrollWidth > f.clientWidth + 1;
    if (pans) {
      f.tabIndex = 0;
      f.setAttribute('role', 'region');
      f.setAttribute('aria-label', 'Screenshot, scroll sideways to see all of it');
      const fx = Number(f.dataset.fx ?? 50) / 100;
      f.scrollLeft = fx * f.scrollWidth - f.clientWidth / 2;
    } else {
      f.removeAttribute('tabindex');
      f.removeAttribute('role');
      f.removeAttribute('aria-label');
    }
  }
}
centerFrames();
// Layout can shift once fonts and images arrive; center again then.
addEventListener('load', centerFrames, { once: true });
let lastWidth = innerWidth;
addEventListener('resize', () => {
  if (innerWidth === lastWidth) return;
  lastWidth = innerWidth;
  centerFrames();
});

// Runs `fn` once, the first time `el` is well inside the viewport.
function onceInView(el: Element, fn: () => void) {
  if (!('IntersectionObserver' in window)) return;
  const io = new IntersectionObserver((entries) => {
    if (entries.some((e) => e.isIntersecting)) { io.disconnect(); fn(); }
  }, { rootMargin: '0px 0px -30% 0px' });
  io.observe(el);
}

// Redact before/after: the range input drives --pos. On first view the handle
// sweeps once (data visible, then hidden) to show what one click does.
for (const fig of document.querySelectorAll<HTMLElement>('[data-compare]')) {
  const range = fig.querySelector<HTMLInputElement>('.compare-range')!;
  const set = (v: number) => { fig.style.setProperty('--pos', `${v}%`); range.value = String(Math.round(v)); };
  let touched = false;
  range.addEventListener('input', () => { touched = true; set(Number(range.value)); });
  if (reduced) continue;
  set(0);
  onceInView(fig, () => {
    const keys = [[0, 0], [700, 0], [1700, 100], [2500, 100], [3200, 50]];
    const start = performance.now();
    const ease = (t: number) => 1 - Math.pow(1 - t, 3);
    const step = (now: number) => {
      if (touched) return;
      const t = now - start;
      const i = keys.findIndex(([k]) => k > t);
      if (i === -1) return set(50);
      const [t0, v0] = keys[i - 1];
      const [t1, v1] = keys[i];
      set(v0 + (v1 - v0) * ease((t - t0) / (t1 - t0)));
      requestAnimationFrame(step);
    };
    requestAnimationFrame(step);
  });
}

// History: All captures / Search "invoice". Switches to the search once on first view.
for (const fig of document.querySelectorAll<HTMLElement>('[data-swap]')) {
  const buttons = fig.querySelectorAll<HTMLButtonElement>('[data-swap-to]');
  let touched = false;
  const show = (view: string) => {
    fig.classList.toggle('is-search', view === 'search');
    buttons.forEach((b) => b.setAttribute('aria-pressed', String(b.dataset.swapTo === view)));
  };
  buttons.forEach((b) => b.addEventListener('click', () => { touched = true; show(b.dataset.swapTo!); }));
  if (!reduced) onceInView(fig, () => setTimeout(() => { if (!touched) show('search'); }, 1400));
}

// Retouch tools: one before/after per tool, switched by the segmented control.
for (const root of document.querySelectorAll<HTMLElement>('[data-retouch]')) {
  const buttons = [...root.querySelectorAll<HTMLButtonElement>('[data-retouch-to]')];
  const panels = [...root.querySelectorAll<HTMLElement>('[data-retouch-panel]')];
  buttons.forEach((b) => b.addEventListener('click', () => {
    buttons.forEach((x) => x.setAttribute('aria-selected', String(x === b)));
    panels.forEach((p) => { p.hidden = p.dataset.retouchPanel !== b.dataset.retouchTo; });
  }));
}

// Capture modes: tabs with arrow keys; auto-advance while in view until the visitor picks one.
for (const root of document.querySelectorAll<HTMLElement>('[data-modes]')) {
  const tabs = [...root.querySelectorAll<HTMLButtonElement>('.mode-tab')];
  const panels = [...root.querySelectorAll<HTMLElement>('.mode-panel')];
  const dial = root.querySelector<HTMLElement>('.modes-dial')!;
  const ms = 5200;
  let current = 0;
  let timer = 0;
  const select = (i: number, focus = false) => {
    current = (i + tabs.length) % tabs.length;
    tabs.forEach((t, j) => { t.setAttribute('aria-selected', String(j === current)); t.tabIndex = j === current ? 0 : -1; });
    panels.forEach((p, j) => {
      if (j === current) { p.dataset.active = 'true'; p.removeAttribute('aria-hidden'); }
      else { delete p.dataset.active; p.setAttribute('aria-hidden', 'true'); }
    });
    const tab = tabs[current];
    dial.scrollTo({ left: tab.offsetLeft - 16, behavior: reduced ? 'auto' : 'smooth' });
    if (focus) tab.focus();
  };
  const stop = () => { clearInterval(timer); timer = 0; root.classList.remove('is-running'); };
  const run = () => {
    if (reduced || timer) return;
    root.style.setProperty('--mode-ms', `${ms}ms`);
    root.classList.add('is-running');
    // Restart the progress animation on the newly selected tab.
    timer = window.setInterval(() => {
      root.classList.remove('is-running'); void root.offsetWidth; root.classList.add('is-running');
      select(current + 1);
    }, ms);
  };
  tabs.forEach((t, i) => t.addEventListener('click', () => { stop(); select(i); }));
  dial.addEventListener('keydown', (e) => {
    const move = e.key === 'ArrowRight' ? 1 : e.key === 'ArrowLeft' ? -1 : 0;
    if (!move) return;
    e.preventDefault(); stop(); select(current + move, true);
  });
  if ('IntersectionObserver' in window) {
    let stopped = false;
    tabs.forEach((t) => t.addEventListener('click', () => (stopped = true)));
    dial.addEventListener('keydown', () => (stopped = true));
    new IntersectionObserver((entries) => {
      const visible = entries.some((e) => e.isIntersecting);
      if (visible && !stopped) run(); else stop();
    }, { threshold: 0.5 }).observe(root);
  }
}

// Scrolling result strip: pan exactly from the top of the stitched image to its bottom.
const strips = document.querySelectorAll<HTMLElement>('.mode-result-strip');
const sizeStrips = () => strips.forEach((s) => s.style.setProperty('--strip-h', `${s.clientHeight}px`));
sizeStrips();
addEventListener('resize', sizeStrips);
// Panels are laid out while hidden; measure again when a mode is shown.
document.querySelectorAll('.mode-tab').forEach((t) => t.addEventListener('click', () => requestAnimationFrame(sizeStrips)));
