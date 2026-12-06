// Bundles the two web apps, each ready for any static host: the notes into
// dist/ and the password vault into dist-vault/. Each gets the account page
// (src/account) as its folder account/. The Rust core must have
// been compiled to src/core first (scripts/build-web.sh does both).
//
// MYSYNC_SERVER, if set, is the server address the sign-in screens start with.
// NOTES_URL and VAULT_URL, if set, are where the apps are published, such
// as https://notes.example.org: the menu of each leads to the other.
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
const wasm = await readFile('src/core/mysync_core_bg.wasm')
const wasmFile = `core-${fingerprint(wasm)}.wasm`
const address = (name) => JSON.stringify((process.env[name] || '').replace(/\/+$/, ''))
const plain = ['icon.svg', 'icon-192.png', 'icon-512.png', 'apple-touch-icon.png', 'manifest.webmanifest']

/**
 * Compiles the script and styles in `src` into `out`, for the app `app`, and
 * writes the page with their names in it. `wasmPath` is where the page finds
 * the WebAssembly file. Returns the two names.
 */
async function compile(src, out, app, wasmPath) {
  await mkdir(out, { recursive: true })
  const result = await build({
    entryPoints: [`${src}/main.js`, `${src}/style.css`],
    bundle: true,
    format: 'esm',
    minify: true,
    target: ['es2022'],
    outdir: out,
    entryNames: '[name]-[hash]',
    metafile: true,
    define: {
      APP: JSON.stringify(app),
      WASM_FILE: JSON.stringify(wasmPath),
      DEFAULT_SERVER: address('MYSYNC_SERVER'),
      NOTES_URL: address('NOTES_URL'),
      VAULT_URL: address('VAULT_URL'),
    },
    logLevel: 'info',
  })
  const built = (entry) =>
    Object.entries(result.metafile.outputs)
      .find(([, output]) => output.entryPoint === entry)[0]
      .slice(out.length + 1)
  const script = built(`${src}/main.js`)
  const styles = built(`${src}/style.css`)
  const page = (await readFile(`${src}/index.html`, 'utf8'))
    .replace('href="style.css"', `href="${styles}"`)
    .replace('src="app.js"', `src="${script}"`)
  await writeFile(`${out}/index.html`, page)
  return { script, styles }
}

/**
 * Builds the app `app`, whose page, script, styles and icons are in `src`,
 * into `out`, and the account page into its folder account/.
 */
async function bundle(app, src, out) {
  await rm(out, { recursive: true, force: true })
  await mkdir(out, { recursive: true })
  await writeFile(`${out}/${wasmFile}`, wasm)
  const { script, styles } = await compile(src, out, app, wasmFile)
  await compile('src/account', `${out}/account`, app, `../${wasmFile}`)
  // What the running app compares itself with, to notice that a newer one is out.
  await writeFile(`${out}/version.json`, JSON.stringify({ build: `${script} ${styles}` }))
  for (const file of plain) await cp(`${src}/${file}`, `${out}/${file}`)

  // The page first: './' is how the service worker knows it.
  const files = ['./', script, styles, wasmFile, ...plain]
  const all = createHash('sha256')
  for (const file of files) all.update(await readFile(`${out}/${file === './' ? 'index.html' : file}`))
  const worker = (await readFile('src/sw.js', 'utf8'))
    .replace("'__BUILD__'", JSON.stringify(all.digest('hex').slice(0, 12)))
    .replace("['__FILES__']", JSON.stringify(files))
  await writeFile(`${out}/sw.js`, worker)
}

await bundle('notes', 'src', 'dist')
await bundle('vault', 'src/vault', 'dist-vault')
