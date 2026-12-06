// Bundles the web app into dist/, ready for any static host. The Rust core
// must have been compiled to src/core first (scripts/build-web.sh does both).
//
// MYSYNC_SERVER, if set, is the server address the sign-in screen starts with.
//
// Scripts, styles and the WebAssembly file get a fingerprint in their name,
// so a browser never mixes files from two versions; only index.html keeps
// its name.
//
// sw.js gets the list of all of them, so that the browser keeps a copy and
// the app opens with no connection.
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
const plain = ['icon.svg', 'icon-192.png', 'icon-512.png', 'apple-touch-icon.png', 'manifest.webmanifest']
for (const file of plain) await cp(`src/${file}`, `dist/${file}`)

// The page first: './' is how the service worker knows it.
const files = ['./', built('src/main.js'), built('src/style.css'), wasmFile, ...plain]
const all = createHash('sha256')
for (const file of files) all.update(await readFile(`dist/${file === './' ? 'index.html' : file}`))
const worker = (await readFile('src/sw.js', 'utf8'))
  .replace("'__BUILD__'", JSON.stringify(all.digest('hex').slice(0, 12)))
  .replace("['__FILES__']", JSON.stringify(files))
await writeFile('dist/sw.js', worker)
