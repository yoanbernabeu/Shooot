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
