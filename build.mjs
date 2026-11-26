/**
 * Builds the Antigravity Token Monitor plugin into ~/.gemini/config/plugins/agy-token-monitor.
 * Steps:
 *   1. Bundle Node MCP server (dist/server.mjs)
 *   2. Bundle single-file MCP App HTML (dist/app.html)
 *   3. Compile native desktop HUD:
 *      - macOS: swiftc -> bin/agy-token-hud
 *      - Windows: built-in .NET Framework csc.exe -> bin/agy-token-hud.exe
 *   4. Copy plugin manifest, skills, assets, and launcher scripts
 */
import { execFileSync } from 'node:child_process';
import { build } from 'esbuild';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';

const OUT = process.env.PLUGIN_OUT
  ? path.resolve(process.env.PLUGIN_OUT)
  : path.join(os.homedir(), '.gemini', 'config', 'plugins', 'agy-token-monitor');
const SKIP_HUD = process.argv.includes('--skip-hud');

function findWindowsCsc() {
  const winDir = process.env.SystemRoot || 'C:\\Windows';
  const candidates = [
    path.join(winDir, 'Microsoft.NET', 'Framework64', 'v4.0.30319', 'csc.exe'),
    path.join(winDir, 'Microsoft.NET', 'Framework', 'v4.0.30319', 'csc.exe'),
  ];
  return candidates.find((p) => fs.existsSync(p)) || null;
}

fs.mkdirSync(path.join(OUT, 'dist'), { recursive: true });
fs.mkdirSync(path.join(OUT, 'bin'), { recursive: true });

await build({
  entryPoints: ['src/server.mjs'],
  bundle: true,
  platform: 'node',
  format: 'esm',
  target: 'node18',
  outfile: path.join(OUT, 'dist', 'server.mjs'),
  banner: {
    js: "import { createRequire as __cr } from 'node:module'; const require = __cr(import.meta.url);",
  },
  logLevel: 'warning',
});

const jsBundle = await build({
  entryPoints: ['src/app.js'],
  bundle: true,
  format: 'esm',
  target: 'es2022',
  minify: true,
  write: false,
  logLevel: 'warning',
});

const safeScript = jsBundle.outputFiles[0].text.replace(/<\/script/gi, '<\\/script');
const css = fs.readFileSync('src/app.css', 'utf8');
const html = [
  '<!doctype html>',
  '<html lang="zh-CN">',
  '<head>',
  '<meta charset="utf-8">',
  '<meta name="viewport" content="width=device-width,initial-scale=1">',
  '<title>Token 监视器</title>',
  `<style>${css}</style>`,
  '</head>',
  '<body>',
  '<div id="root"></div>',
  `<script type="module">${safeScript}</script>`,
  '</body>',
  '</html>',
].join('');

fs.writeFileSync(path.join(OUT, 'dist', 'app.html'), html);

for (const file of ['plugin.json', 'mcp_config.json', 'README.md']) {
  fs.copyFileSync(path.join('plugin', file), path.join(OUT, file));
}
for (const dir of ['bin', 'assets', 'skills']) {
  fs.cpSync(path.join('plugin', dir), path.join(OUT, dir), { recursive: true });
}

if (process.platform !== 'win32') {
  const hudScript = path.join(OUT, 'bin', 'hud.sh');
  if (fs.existsSync(hudScript)) fs.chmodSync(hudScript, 0o755);
}

let hudNote = 'skipped';
if (!SKIP_HUD && process.platform === 'darwin') {
  const hudOut = path.join(OUT, 'bin', 'agy-token-hud');
  execFileSync(
    'swiftc',
    [
      '-O',
      '-framework',
      'AppKit',
      '-framework',
      'Foundation',
      'macos/TokenMonitorHUD.swift',
      '-o',
      hudOut,
    ],
    { stdio: 'inherit' },
  );
  fs.chmodSync(hudOut, 0o755);
  const sizeKb = (fs.statSync(hudOut).size / 1024).toFixed(0);
  hudNote = `macOS compiled (${sizeKb} KB)`;
} else if (!SKIP_HUD && process.platform === 'win32') {
  const csc = findWindowsCsc();
  if (csc) {
    const hudOut = path.join(OUT, 'bin', 'agy-token-hud.exe');
    execFileSync(
      csc,
      [
        '/nologo',
        '/target:winexe',
        '/optimize+',
        `/out:${hudOut}`,
        '/r:System.Windows.Forms.dll',
        '/r:System.Drawing.dll',
        '/r:System.Web.Extensions.dll',
        'windows\\TokenMonitorHUD.cs',
      ],
      { stdio: 'inherit' },
    );
    const sizeKb = (fs.statSync(hudOut).size / 1024).toFixed(0);
    hudNote = `Windows compiled (${sizeKb} KB)`;
  } else {
    hudNote = 'Windows csc.exe not found (skipped)';
  }
}

console.log(
  `built -> ${OUT} (app.html ${(html.length / 1024).toFixed(0)} KB, HUD: ${hudNote})`,
);
