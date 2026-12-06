// All notes as Markdown files in one zip, for a copy that depends on nothing
// of mysync: each file starts with the note's title, tags and dates.

const UUID = /\[\[([0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12})\]\]/g

/** A file name for each note: its title, made safe, and never the same twice. */
export function fileNames(notes) {
  const names = new Map()
  const taken = new Set()
  for (const note of notes) {
    const base = (note.ownTitle || 'Untitled').replace(/[\\/:*?"<>|\u0000-\u001f]/g, ' ').replace(/\s+/g, ' ').replace(/^[. ]+|[. ]+$/g, '').slice(0, 80) || 'Untitled'
    let name = base
    for (let n = 2; taken.has(name.toLowerCase()); n++) name = `${base} (${n})`
    taken.add(name.toLowerCase())
    names.set(note.id, name)
  }
  return names
}

/** One note as a Markdown file. Links to other notes name their files. */
export function noteFile(note, names) {
  const date = (ms) => new Date(ms).toISOString()
  const head = [
    '---',
    `title: ${JSON.stringify(note.ownTitle)}`,
    `tags: [${note.tags.map((tag) => JSON.stringify(tag)).join(', ')}]`,
    `created: ${date(note.createdAt)}`,
    `updated: ${date(note.updatedAt)}`,
    `id: ${note.id}`,
    '---',
    '',
  ].join('\n')
  const text = note.text.replace(UUID, (whole, id) => (names.has(id) ? `[[${names.get(id)}]]` : whole))
  return `${head}\n${text}${text.endsWith('\n') ? '' : '\n'}`
}

/** @returns {Blob} a zip with one .md file per note */
export function exportZip(notes) {
  // Oldest first, so that of two notes with one title the older keeps the plain name.
  const sorted = [...notes].sort((a, b) => a.createdAt - b.createdAt || a.id.localeCompare(b.id))
  const names = fileNames(sorted)
  return zip(sorted.map((note) => ({ name: `${names.get(note.id)}.md`, data: new TextEncoder().encode(noteFile(note, names)), at: new Date(note.updatedAt) })))
}

const CRC_TABLE = Array.from({ length: 256 }, (_, n) => {
  for (let k = 0; k < 8; k++) n = n & 1 ? 0xedb88320 ^ (n >>> 1) : n >>> 1
  return n >>> 0
})
function crc32(bytes) {
  let crc = 0xffffffff
  for (const byte of bytes) crc = CRC_TABLE[(crc ^ byte) & 0xff] ^ (crc >>> 8)
  return (crc ^ 0xffffffff) >>> 0
}

/** A zip of files stored as they are (notes are small; this needs no compressor). */
function zip(files) {
  const parts = []
  const directory = []
  let offset = 0
  for (const file of files) {
    const name = new TextEncoder().encode(file.name)
    const at = file.at.getFullYear() < 1980 ? new Date(1980, 0, 1) : file.at
    const time = (at.getHours() << 11) | (at.getMinutes() << 5) | (at.getSeconds() >> 1)
    const day = ((at.getFullYear() - 1980) << 9) | ((at.getMonth() + 1) << 5) | at.getDate()
    // Shared by the entry before the file and the one in the directory:
    // version 2.0, names in UTF-8, stored, time, date, checksum, sizes, name length.
    const common = new DataView(new ArrayBuffer(26))
    common.setUint16(0, 20, true)
    common.setUint16(2, 0x0800, true)
    common.setUint16(4, 0, true)
    common.setUint16(6, time, true)
    common.setUint16(8, day, true)
    common.setUint32(10, crc32(file.data), true)
    common.setUint32(14, file.data.length, true)
    common.setUint32(18, file.data.length, true)
    common.setUint16(22, name.length, true)
    common.setUint16(24, 0, true)
    const local = new DataView(new ArrayBuffer(4))
    local.setUint32(0, 0x04034b50, true)
    parts.push(local, common, name, file.data)
    const central = new DataView(new ArrayBuffer(6))
    central.setUint32(0, 0x02014b50, true)
    central.setUint16(4, 20, true)
    const rest = new DataView(new ArrayBuffer(14))
    rest.setUint32(10, offset, true)
    directory.push(central, common, rest, name)
    offset += 30 + name.length + file.data.length
  }
  const size = directory.reduce((sum, part) => sum + part.byteLength, 0)
  const end = new DataView(new ArrayBuffer(22))
  end.setUint32(0, 0x06054b50, true)
  end.setUint16(8, files.length, true)
  end.setUint16(10, files.length, true)
  end.setUint32(12, size, true)
  end.setUint32(16, offset, true)
  return new Blob([...parts, ...directory, end], { type: 'application/zip' })
}
