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
