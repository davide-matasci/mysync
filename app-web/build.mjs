// Bundles the web app into dist/, ready for any static host. The Rust core
// must have been compiled to src/core first (scripts/build-web.sh does both).
//
// MYSYNC_SERVER, if set, is the server address the sign-in screen starts with.
//
// Scripts, styles and the WebAssembly file get a fingerprint in their name,
// so a browser never mixes files from two versions; only index.html keeps
// its name.
import { build } from 'esbuild'
import { createHash } from 'node:crypto'
import { cp, mkdir, readFile, rm, writeFile } from 'node:fs/promises'

const fingerprint = (bytes) => createHash('sha256').update(bytes).digest('hex').slice(0, 12)

await rm('dist', { recursive: true, force: true })
await mkdir('dist', { recursive: true })

const wasm = await readFile('src/core/mysync_core_bg.wasm')
const wasmFile = `core-${fingerprint(wasm)}.wasm`
await writeFile(`dist/${wasmFile}`, wasm)

const result = await build({
  entryPoints: ['src/main.js', 'src/style.css'],
  bundle: true,
  format: 'esm',
  minify: true,
  target: ['es2022'],
  outdir: 'dist',
  entryNames: '[name]-[hash]',
  metafile: true,
  define: {
    WASM_FILE: JSON.stringify(wasmFile),
    DEFAULT_SERVER: JSON.stringify((process.env.MYSYNC_SERVER || '').replace(/\/+$/, '')),
  },
  logLevel: 'info',
})
const built = (entry) =>
  Object.entries(result.metafile.outputs)
    .find(([, output]) => output.entryPoint === entry)[0]
    .replace(/^dist\//, '')

const page = (await readFile('src/index.html', 'utf8'))
  .replace('href="style.css"', `href="${built('src/style.css')}"`)
  .replace('src="app.js"', `src="${built('src/main.js')}"`)
await writeFile('dist/index.html', page)
// What the running app compares itself with, to notice that a newer one is out.
await writeFile('dist/version.json', JSON.stringify({ build: `${built('src/main.js')} ${built('src/style.css')}` }))
await cp('src/icon.svg', 'dist/icon.svg')
