import {duplicateGroups, eligibleForDiscard} from './tab-model.mjs';
let tabs = [];
let busy = false;
const selected = new Set();
const $ = id => document.getElementById(id);
function controls() {
  $('refresh').disabled = busy;
  $('discard').disabled = busy || selected.size === 0;
  $('close').disabled = busy || selected.size === 0;
}
function render() {
  const duplicates = new Set(duplicateGroups(tabs).flat());
  const query = $('search').value.toLocaleLowerCase();
  $('tabs').replaceChildren();
  const visible = tabs.filter(tab => (!$('duplicates').checked || duplicates.has(tab.id)) && `${tab.title ?? ''} ${tab.url ?? ''}`.toLocaleLowerCase().includes(query));
  for (const tab of visible) {
    const li = document.createElement('li'), label = document.createElement('label');
    const check = document.createElement('input'); check.type = 'checkbox'; check.checked = selected.has(tab.id);
    check.addEventListener('change', () => { if (check.checked) selected.add(tab.id); else selected.delete(tab.id); controls(); });
    const info = document.createElement('span'); info.className = 'info';
    info.textContent = `${tab.title || 'Untitled'}${tab.pinned ? ' · pinned' : ''}${tab.discarded ? ' · discarded' : ''}`;
    const url = document.createElement('span'); url.className = 'url'; url.textContent = tab.url || 'URL unavailable';
    info.append(url); label.append(check, info); li.append(label); $('tabs').append(li);
  }
  $('status').textContent = `${visible.length} shown · ${tabs.length} total · ${duplicates.size} tabs in duplicate groups`;
  controls();
}
async function refresh() { try { tabs = await chrome.tabs.query({}); selected.clear(); render(); } catch (e) { tabs = []; selected.clear(); render(); $('status').textContent = e.message; } }
$('search').addEventListener('input', render); $('duplicates').addEventListener('change', render);
$('refresh').addEventListener('click', async () => { if (busy) return; busy = true; controls(); try { await refresh(); } finally { busy = false; controls(); } });
$('discard').addEventListener('click', async () => {
  if (busy) return;
  busy = true; controls();
  try {
  const targets = tabs.filter(tab => selected.has(tab.id) && eligibleForDiscard(tab));
  const results = await Promise.allSettled(targets.map(tab => chrome.tabs.discard(tab.id)));
  const failures = results.filter(r => r.status === 'rejected');
  await refresh(); $('status').textContent = `${results.filter(r => r.status === 'fulfilled').length} tabs discarded. Active, pinned and already discarded tabs were skipped.${failures.length ? ` ${failures.length} failed: ${failures.map(r => r.reason?.message || String(r.reason)).join('; ')}` : ''}`;
  } finally { busy = false; controls(); }
});
$('close').addEventListener('click', async () => {
  if (busy) return;
  const ids = tabs.filter(tab => selected.has(tab.id)).map(tab => tab.id);
  if (!ids.length || !confirm(`Close ${ids.length} selected tabs? Unsaved form data may be lost.`)) return;
  busy = true; controls();
  try { await chrome.tabs.remove(ids); await refresh(); } catch (e) { $('status').textContent = e.message; } finally { busy = false; controls(); }
});
await refresh();
