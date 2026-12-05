export function duplicateGroups(tabs) {
  const groups = new Map();
  for (const tab of tabs) {
    if (!tab.url || !Number.isInteger(tab.id)) continue;
    const list = groups.get(tab.url) ?? [];
    list.push(tab.id);
    groups.set(tab.url, list);
  }
  return [...groups.values()].filter(ids => ids.length > 1);
}
export function eligibleForDiscard(tab) {
  return Number.isInteger(tab.id) && !tab.active && !tab.pinned && !tab.discarded;
}
