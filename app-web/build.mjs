// Bundles the web app into dist/. The Rust core must have been compiled to
// src/core first (scripts/build-web.sh does both).
import { build } from 'esbuild'
import { cp, mkdir, rm } from 'node:fs/promises'

await rm('dist', { recursive: true, force: true })
await mkdir('dist', { recursive: true })
await build({
  entryPoints: ['src/main.js'],
  bundle: true,
  format: 'esm',
  minify: true,
  sourcemap: false,
  target: ['es2022'],
  outfile: 'dist/app.js',
  logLevel: 'info',
})
await cp('src/index.html', 'dist/index.html')
await cp('src/style.css', 'dist/style.css')
await cp('src/icon.svg', 'dist/icon.svg')
await cp('src/core/mysync_core_bg.wasm', 'dist/mysync_core_bg.wasm')
