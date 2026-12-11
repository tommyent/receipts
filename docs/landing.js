const appearance = document.querySelector('#appearance');
const preview = document.querySelector('#preview');
const source = preview.querySelector('source');
const lightbox = document.querySelector('#lightbox');
const enlarged = lightbox.querySelector('img');
const systemDark = matchMedia('(prefers-color-scheme: dark)');
const storageKey = 'receipts-appearance';

function applyTheme() {
  const mode = appearance.value;
  if (mode === 'auto') delete document.documentElement.dataset.theme;
  else document.documentElement.dataset.theme = mode;
  const dark = mode === 'dark' || (mode === 'auto' && systemDark.matches);
  source.media = dark ? 'all' : 'not all';
  preview.href = dark ? source.srcset : preview.querySelector('img').getAttribute('src');
  if (lightbox.open) enlarged.src = preview.href;
}

try {
  const saved = localStorage.getItem(storageKey);
  if (saved === 'dark' || saved === 'light') appearance.value = saved;
} catch { /* The system appearance still works without storage. */ }
applyTheme();
appearance.hidden = false;
appearance.addEventListener('change', () => {
  applyTheme();
  try { localStorage.setItem(storageKey, appearance.value); } catch { /* Optional preference. */ }
});
systemDark.addEventListener('change', applyTheme);

preview.addEventListener('click', event => {
  if (event.metaKey || event.ctrlKey || event.shiftKey || event.altKey) return;
  event.preventDefault();
  enlarged.src = preview.href;
  lightbox.showModal();
  lightbox.scrollTop = 0;
});
lightbox.addEventListener('click', event => {
  if (event.target === lightbox) lightbox.close();
});
lightbox.addEventListener('close', () => preview.focus({ preventScroll: true }));
