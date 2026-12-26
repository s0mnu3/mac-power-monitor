import * as esbuild from "esbuild";
import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";

const __dirname = path.dirname(fileURLToPath(import.meta.url));

const result = await esbuild.build({
  entryPoints: [path.join(__dirname, "src/main.ts")],
  bundle: true,
  minify: true,
  format: "iife",
  target: ["es2022"],
  write: false,
});

const jsCode = result.outputFiles[0].text;

const css = `
:root {
  color-scheme: light dark;
  --bg-page: var(--color-background-primary, #0f1117);
  --bg-card: var(--color-background-secondary, #161922);
  --bg-subtle: var(--color-background-tertiary, #1e2330);
  --text-main: var(--color-text-primary, #e6eaf2);
  --text-sub: var(--color-text-secondary, #98a2b3);
  --text-muted: var(--color-text-tertiary, #667085);
  --border: var(--color-border-secondary, rgba(148, 163, 184, 0.18));
  --border-strong: var(--color-border-primary, rgba(148, 163, 184, 0.3));
  --accent-green: var(--color-text-success, #10b981);
  --accent-blue: var(--color-text-info, #3b82f6);
  --accent-amber: var(--color-text-warning, #f59e0b);
  --accent-red: var(--color-text-danger, #ef4444);
  --accent-purple: #a855f7;
  --radius: 12px;
  --font: var(--font-sans, -apple-system, BlinkMacSystemFont, "SF Pro Text", "PingFang SC", "Helvetica Neue", sans-serif);
}

[data-theme="light"] {
  --bg-page: var(--color-background-primary, #f7f8fa);
  --bg-card: var(--color-background-secondary, #ffffff);
  --bg-subtle: var(--color-background-tertiary, #eef1f6);
  --text-main: var(--color-text-primary, #111827);
  --text-sub: var(--color-text-secondary, #4b5563);
  --text-muted: var(--color-text-tertiary, #6b7280);
  --border: var(--color-border-secondary, rgba(15, 23, 42, 0.1));
  --border-strong: var(--color-border-primary, rgba(15, 23, 42, 0.18));
}

* { box-sizing: border-box; }
html, body {
  margin: 0; padding: 0;
  background: var(--bg-page);
  color: var(--text-main);
  font-family: var(--font);
  font-size: 13px;
  line-height: 1.45;
  -webkit-font-smoothing: antialiased;
}

.shell {
  max-width: 1120px;
  margin: 0 auto;
  padding: 14px 16px 24px;
  display: flex;
  flex-direction: column;
  gap: 12px;
}

.loading-shell, .error-shell {
  min-height: 220px;
  display: flex; flex-direction: column; align-items: center; justify-content: center;
  gap: 10px; color: var(--text-sub); padding: 24px; text-align: center;
}
.spinner {
  width: 22px; height: 22px;
  border: 2.5px solid var(--border-strong);
  border-top-color: var(--accent-blue);
  border-radius: 50%;
  animation: spin 0.8s linear infinite;
}
@keyframes spin { to { transform: rotate(360deg); } }

.topbar {
  display: flex; flex-wrap: wrap; align-items: center; justify-content: space-between; gap: 10px;
}
.brand-title { font-size: 16px; font-weight: 700; letter-spacing: -0.01em; }
.brand-sub { font-size: 11.5px; color: var(--text-sub); }
.controls { display: flex; flex-wrap: wrap; align-items: center; gap: 6px; }

.status-pill {
  display: inline-flex; align-items: center; gap: 5px;
  padding: 3px 9px; border-radius: 999px; font-size: 11px; font-weight: 500;
  border: 1px solid var(--border); background: var(--bg-card);
}
.status-pill .sdot { width: 7px; height: 7px; border-radius: 50%; display: inline-block; }
.status-pill.ok .sdot { background: var(--accent-green); box-shadow: 0 0 6px var(--accent-green); }
.status-pill.warn .sdot { background: var(--accent-amber); }

.seg {
  display: inline-flex; background: var(--bg-subtle); padding: 2px;
  border-radius: 8px; border: 1px solid var(--border);
}
.seg-btn {
  appearance: none; border: 0; background: transparent; color: var(--text-sub);
  font-size: 11.5px; font-weight: 500; padding: 4px 9px; border-radius: 6px;
  cursor: pointer; transition: all 0.12s ease;
}
.seg-btn:hover { color: var(--text-main); }
.seg-btn.active { background: var(--bg-card); color: var(--text-main); box-shadow: 0 1px 2px rgba(0,0,0,0.12); }

.chip-btn {
  appearance: none; border: 1px solid var(--border); background: var(--bg-card);
  color: var(--text-sub); font-size: 11.5px; padding: 4px 9px; border-radius: 8px;
  cursor: pointer; transition: all 0.12s ease;
}
.chip-btn:hover { border-color: var(--border-strong); color: var(--text-main); }
.chip-btn.active { color: var(--accent-green); border-color: var(--accent-green); }
.chip-btn.accent { background: var(--accent-blue); color: #fff; border-color: transparent; font-weight: 600; }

.price-form {
  display: inline-flex; align-items: center; gap: 3px;
  background: var(--bg-card); border: 1px solid var(--accent-blue);
  border-radius: 8px; padding: 2px 6px; font-size: 11.5px;
}
.price-form input {
  width: 48px; border: 0; background: transparent; color: var(--text-main);
  font-size: 12px; outline: none; font-variant-numeric: tabular-nums;
}
.btn-xs {
  border: 0; border-radius: 5px; padding: 2px 7px; font-size: 11px; cursor: pointer;
  background: var(--accent-blue); color: #fff;
}

.kpi-grid {
  display: grid; grid-template-columns: repeat(4, minmax(0, 1fr)); gap: 10px;
}
@media (max-width: 820px) { .kpi-grid { grid-template-columns: repeat(2, minmax(0, 1fr)); } }
@media (max-width: 420px) { .kpi-grid { grid-template-columns: 1fr; } }

.kpi-card {
  background: var(--bg-card); border: 1px solid var(--border);
  border-radius: var(--radius); padding: 12px 14px;
  display: flex; flex-direction: column; gap: 5px; min-width: 0;
}
.kpi-card.clickable { cursor: pointer; transition: border-color 0.15s; }
.kpi-card.clickable:hover { border-color: var(--accent-blue); }
.kpi-head {
  display: flex; align-items: center; justify-content: space-between;
  font-size: 11.5px; color: var(--text-sub); gap: 6px;
}
.kpi-badge {
  font-size: 10.5px; padding: 1px 6px; border-radius: 999px;
  background: var(--bg-subtle); color: var(--text-sub); white-space: nowrap;
}
.mini-switch {
  border: 1px solid var(--border); background: var(--bg-subtle); color: var(--text-sub);
  font-size: 10.5px; padding: 1px 7px; border-radius: 999px; cursor: pointer;
}
.mini-switch:hover { color: var(--text-main); border-color: var(--border-strong); }

.kpi-value {
  font-size: 24px; font-weight: 700; letter-spacing: -0.02em;
  font-variant-numeric: tabular-nums; white-space: nowrap; overflow: hidden; text-overflow: ellipsis;
}
.kpi-value small { font-size: 13px; font-weight: 600; opacity: 0.78; }
.kpi-value.small-val { font-size: 18px; line-height: 1.4; }
.kpi-foot {
  display: flex; flex-wrap: wrap; gap: 4px 8px;
  font-size: 11.5px; color: var(--text-sub); font-variant-numeric: tabular-nums;
}
.kpi-foot b { color: var(--text-main); font-weight: 600; }

.kpi-sleep {
  display: flex; align-items: center; flex-wrap: wrap; gap: 4px;
  font-size: 11px; color: var(--text-sub); font-variant-numeric: tabular-nums;
  padding-top: 4px; border-top: 1px dashed var(--border);
}
.kpi-sleep b { color: var(--accent-purple); font-weight: 600; }
.kpi-sleep.muted { color: var(--text-muted); }
.sleep-tag {
  font-size: 10px; padding: 0 5px; border-radius: 4px;
  background: rgba(168, 85, 247, 0.16); color: var(--accent-purple); font-weight: 600;
}
.sleep-tag.dim { background: var(--bg-subtle); color: var(--text-muted); }

.panel {
  background: var(--bg-card); border: 1px solid var(--border);
  border-radius: var(--radius); padding: 12px 14px;
  display: flex; flex-direction: column; gap: 10px;
}
.panel-head {
  display: flex; align-items: center; justify-content: space-between; gap: 10px; flex-wrap: wrap;
}
.panel-title-group { display: flex; align-items: center; gap: 10px; flex-wrap: wrap; }
.panel-title { font-size: 13.5px; font-weight: 650; }
.chart-tip { font-size: 11.5px; color: var(--text-sub); font-variant-numeric: tabular-nums; min-height: 16px; }
.svg-wrap { width: 100%; }
.chart-svg { width: 100%; height: 190px; display: block; overflow: visible; }
.grid-line { stroke: var(--border); stroke-width: 1; }
.axis-label { font-size: 10.5px; fill: var(--text-muted); font-variant-numeric: tabular-nums; }
.chart-hit { fill: transparent; cursor: crosshair; }
.chart-legend {
  display: flex; gap: 14px; font-size: 11px; color: var(--text-sub); padding-left: 48px; margin-top: 2px;
}
.chart-legend .dot {
  display: inline-block; width: 8px; height: 8px; border-radius: 50%; margin-right: 5px; vertical-align: middle;
}
.chart-empty {
  height: 150px; display: flex; align-items: center; justify-content: center;
  color: var(--text-sub); font-size: 12px;
}

.sleep-list { display: flex; flex-direction: column; gap: 4px; }
.sleep-row {
  display: grid; grid-template-columns: 1fr auto auto; gap: 12px; align-items: center;
  padding: 6px 8px; border-radius: 7px; background: var(--bg-subtle);
  font-size: 11.5px; font-variant-numeric: tabular-nums;
}
.sleep-time { color: var(--text-main); font-weight: 500; }
.sleep-dur { color: var(--text-sub); }
.sleep-val b { color: var(--accent-purple); }

.search-input {
  background: var(--bg-subtle); border: 1px solid var(--border); border-radius: 8px;
  padding: 5px 10px; font-size: 12px; color: var(--text-main); outline: none; min-width: 150px;
}
.search-input:focus { border-color: var(--accent-blue); }

.app-list { display: flex; flex-direction: column; }
.app-row {
  border-top: 1px solid var(--border); padding: 9px 6px;
  cursor: pointer; border-radius: 8px; transition: background 0.12s ease;
}
.app-row:first-child { border-top: 0; }
.app-row:hover, .app-row.expanded { background: var(--bg-subtle); }

.app-row-main { display: grid; grid-template-columns: 24px minmax(0, 1fr) auto; gap: 10px; align-items: center; }
.app-rank { font-size: 11.5px; font-weight: 600; color: var(--text-muted); text-align: center; font-variant-numeric: tabular-nums; }
.app-info { min-width: 0; display: flex; flex-direction: column; gap: 4px; }
.app-name-line { display: flex; align-items: baseline; justify-content: space-between; gap: 8px; }
.app-name { font-weight: 600; font-size: 12.5px; white-space: nowrap; overflow: hidden; text-overflow: ellipsis; }
.app-share { font-size: 11.5px; color: var(--text-sub); font-variant-numeric: tabular-nums; flex-shrink: 0; }
.bar-track { height: 5px; background: var(--border); border-radius: 999px; overflow: hidden; }
.bar-fill { height: 100%; background: linear-gradient(90deg, var(--accent-blue), var(--accent-green)); border-radius: 999px; transition: width 0.25s ease; }
.app-meta { font-size: 11px; color: var(--text-muted); font-variant-numeric: tabular-nums; }
.app-metrics { text-align: right; font-variant-numeric: tabular-nums; white-space: nowrap; }
.cell-strong { font-size: 13px; font-weight: 700; }
.cell-sub { font-size: 11px; color: var(--text-sub); }

.app-detail { margin-top: 8px; padding: 10px 12px 8px 34px; border-top: 1px dashed var(--border-strong); }
.app-detail-loading { font-size: 11.5px; color: var(--text-sub); }
.app-detail-metrics { display: flex; flex-wrap: wrap; gap: 6px 14px; font-size: 11.5px; color: var(--text-sub); margin-bottom: 8px; }
.app-detail-metrics b { color: var(--text-main); }
.mini-bars { display: flex; align-items: flex-end; gap: 4px; height: 44px; }
.mini-bar-col { flex: 1; max-width: 24px; height: 100%; display: flex; align-items: flex-end; }
.mini-bar { width: 100%; background: var(--accent-blue); opacity: 0.85; border-radius: 3px 3px 0 0; }
.empty-row { padding: 20px; text-align: center; color: var(--text-sub); }

.footnote { font-size: 11px; color: var(--text-muted); line-height: 1.5; padding: 2px 4px; }
.footnote code {
  font-family: ui-monospace, SFMono-Regular, Menlo, monospace;
  font-size: 10.5px; background: var(--bg-subtle); padding: 1px 4px; border-radius: 4px;
}
`;

const html = `<!DOCTYPE html>
<html lang="zh-CN">
<head>
<meta charset="UTF-8" />
<meta name="viewport" content="width=device-width, initial-scale=1.0" />
<title>Mac 能耗监控</title>
<style>${css}</style>
</head>
<body>
<div id="root"></div>
<script>${jsCode}</script>
</body>
</html>
`;

const outPath = path.resolve(__dirname, "../plugin/ui/app.html");
fs.mkdirSync(path.dirname(outPath), { recursive: true });
fs.writeFileSync(outPath, html, "utf8");
console.log(`Built ${outPath} (${(Buffer.byteLength(html, "utf8") / 1024).toFixed(1)} KB)`);
