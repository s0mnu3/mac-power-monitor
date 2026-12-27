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

// Skip whitespace-only lines inside the SDK's generated validation functions.
const jsCode = result.outputFiles[0].text.replace(/^[ \t]+$/gm, "");

const css = fs.readFileSync(path.join(__dirname, "src/style.css"), "utf8");
const logo = fs.readFileSync(path.join(__dirname, "../plugin/assets/logo.svg"), "base64");

const html = `<!DOCTYPE html>
<html lang="zh-CN">
<head>
<meta charset="UTF-8" />
<meta name="viewport" content="width=device-width, initial-scale=1.0" />
<title>Mac 能耗监控</title>
<style>${css}
.brand-mark { background-image: url(data:image/svg+xml;base64,${logo}); }</style>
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
