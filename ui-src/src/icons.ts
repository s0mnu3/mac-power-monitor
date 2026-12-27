const paths = {
  bolt: '<path d="M14 2 4 14h7l-1 8 10-13h-7z"/>',
  today: '<circle cx="12" cy="12" r="4"/><path d="M12 2v2m0 16v2M2 12h2m16 0h2M5 5l1.5 1.5m11 11L19 19M5 19l1.5-1.5m11-11L19 5"/>',
  week: '<path d="M4 20V10m5 10V4m6 16v-7m5 7V7" stroke-width="3"/>',
  app: '<rect x="3" y="3" width="7" height="7" rx="2"/><rect x="14" y="3" width="7" height="7" rx="2"/><rect x="3" y="14" width="7" height="7" rx="2"/><rect x="14" y="14" width="7" height="7" rx="2"/>',
  calendar: '<rect x="3" y="5" width="18" height="16" rx="3"/><path d="M7 3v4m10-4v4M3 10h18m-13 5h2m4 0h2"/>',
  wave: '<path d="M2 12h5l3-9 4 18 3-9h5"/>',
  sleep: '<path d="M21 14A9 9 0 0 1 10 3a9 9 0 1 0 11 11Z"/>',
  refresh: '<path d="M20 10a8 8 0 1 0-1 7m1-13v6h-6"/>',
  switch: '<path d="M4 8h16l-4-4m4 12H4l4 4"/>',
  search: '<circle cx="10" cy="10" r="7"/><path d="m15 15 6 6"/>',
  right: '<path d="m9 6 6 6-6 6"/>',
  spark: '<path d="M10 4q.5 8 8 9-7.5.5-8 9-.5-8.5-8-9 7.5-1 8-9ZM19 2v6m-3-3h6"/>',
};

export function icon(name: keyof typeof paths): string {
  return `<svg aria-hidden="true" class="icon" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round">${paths[name]}</svg>`;
}
