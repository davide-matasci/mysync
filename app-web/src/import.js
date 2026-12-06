// Reads the notes out of a Standard Notes backup: the decrypted
// "Standard Notes Backup and Import File.txt", or the zip that holds it.
// Nothing here writes anything; `Notes.importNotes` does that.


/** Notes that came over as they were, but are not Markdown, get this tag. */
export const CHECK_TAG = 'import-check'

/**
 * @param {string} json the backup file's text
 * @param {(text: string) => string} cleanTag how a tag is tidied (the core's rule)
 * @returns {{ notes: Array, counts: object }} where each note is
 *   `{ source, title, tags, createdAt, updatedAt, text(idOf) }`; `text` wants a
 *   function that gives the new id of another imported note, by its `source`.
 */
export function readStandardNotes(json, cleanTag) {
  let backup
  try {
    backup = JSON.parse(json)
  } catch {
    throw new Error('This is not a Standard Notes backup file.')
  }
  const items = Array.isArray(backup?.items) ? backup.items : null
  if (!items) throw new Error('This is not a Standard Notes backup file.')
  if (items.some((item) => typeof item?.content === 'string')) {
    throw new Error('This backup is encrypted. In Standard Notes, export a decrypted backup instead.')
  }
  const live = items.filter((item) => item && !item.deleted && item.content && typeof item.content === 'object')
  const sourceOf = (uuid) => `standardnotes:${uuid}`

  // A tag names the notes it holds, and the tag it is nested in.
  const tags = new Map(live.filter((item) => item.content_type === 'Tag').map((tag) => [tag.uuid, tag]))
  const namesOf = (tag, seen = new Set()) => {
    if (!tag || seen.has(tag.uuid)) return []
    seen.add(tag.uuid)
    const parents = (tag.content.references ?? []).filter((ref) => ref.content_type === 'Tag').flatMap((ref) => namesOf(tags.get(ref.uuid), seen))
    return [cleanTag(String(tag.content.title ?? '')), ...parents].filter(Boolean)
  }
  const tagsOfNote = new Map()
  for (const tag of tags.values()) {
    const names = namesOf(tag)
    for (const ref of tag.content.references ?? []) {
      if (ref.content_type !== 'Note') continue
      if (!tagsOfNote.has(ref.uuid)) tagsOfNote.set(ref.uuid, new Set())
      for (const name of names) tagsOfNote.get(ref.uuid).add(name)
    }
  }

  const counts = { notes: 0, trashed: 0, converted: 0, toCheck: 0, files: live.filter((item) => item.content_type === 'SN|File').length, tags: 0 }
  const notes = []
  const usedTags = new Set()
  const all = live.filter((item) => item.content_type === 'Note')
  const known = new Set(all.filter((item) => !item.content.trashed).map((item) => item.uuid))
  for (const item of all) {
    const content = item.content
    if (content.trashed) {
      counts.trashed += 1
      continue
    }
    const noteTags = new Set(tagsOfNote.get(item.uuid) ?? [])
    if (content.appData?.['org.standardnotes.sn']?.archived || content.archived) noteTags.add('archived')
    const raw = typeof content.text === 'string' ? content.text : ''
    const kind = noteKind(content, raw)
    let body = () => raw
    if (kind === 'super') {
      try {
        const root = JSON.parse(raw).root
        body = (idOf) => superToMarkdown(root, (uuid) => (known.has(uuid) ? idOf(sourceOf(uuid)) : null))
        counts.converted += 1
      } catch {
        noteTags.add(CHECK_TAG)
      }
    } else if (kind === 'other') {
      noteTags.add(CHECK_TAG)
    }
    if (noteTags.has(CHECK_TAG)) counts.toCheck += 1
    // Notes linked in Standard Notes without the link being part of the text.
    const linked = (content.references ?? []).filter((ref) => ref.content_type === 'Note' && ref.uuid !== item.uuid && known.has(ref.uuid)).map((ref) => ref.uuid)
    const text = (idOf) => {
      let result = body(idOf).replace(/\r\n?/g, '\n')
      const missing = linked.map((uuid) => idOf(sourceOf(uuid))).filter((id) => id && !result.includes(`[[${id}]]`))
      if (missing.length) result = `${result.trimEnd()}\n\n${missing.map((id) => `[[${id}]]`).join(' ')}\n`
      return result
    }
    const created = Date.parse(item.created_at) || Date.now()
    const updated = Date.parse(content.appData?.['org.standardnotes.sn']?.client_updated_at ?? '') || Date.parse(item.updated_at) || created
    for (const tag of noteTags) usedTags.add(tag)
    notes.push({ source: sourceOf(item.uuid), title: String(content.title ?? '').slice(0, 200), tags: [...noteTags].sort(), createdAt: created, updatedAt: updated, text })
  }
  counts.notes = notes.length
  counts.tags = usedTags.size
  return { notes, counts }
}

/** 'text' (Markdown, plain text, code), 'super' (the block editor's own format) or 'other'. */
function noteKind(content, raw) {
  const type = content.noteType
  if (type === 'super') return 'super'
  if (['rich-text', 'spreadsheet', 'task', 'authentication'].includes(type)) return 'other'
  if (type) return 'text'
  // Older notes do not say; tell by the look of the text.
  const start = raw.trimStart()
  if (start.startsWith('{"root":{')) return 'super'
  if (/^<(p|div|h[1-6]|ul|ol|table|span|br)[\s>/]/i.test(start)) return 'other'
  return 'text'
}

// Text formats of the block editor, as bits.
const BOLD = 1, ITALIC = 2, STRIKE = 4, CODE = 16

/** The block editor's document as Markdown. `linkTo(uuid)` gives the id for a link to another note. */
export function superToMarkdown(root, linkTo = () => null) {
  const inline = (nodes = []) => nodes.map(span).join('')
  function span(node) {
    switch (node.type) {
      case 'text': {
        let text = String(node.text ?? '')
        if (!text.trim()) return text
        const [, lead, core, trail] = /^(\s*)([\s\S]*?)(\s*)$/.exec(text)
        text = core
        if (node.format & CODE) text = `\`${text}\``
        if (node.format & BOLD) text = `**${text}**`
        if (node.format & ITALIC) text = `*${text}*`
        if (node.format & STRIKE) text = `~~${text}~~`
        return lead + text + trail
      }
      case 'linebreak':
        return '\n'
      case 'tab':
        return '\t'
      case 'link':
      case 'autolink': {
        const label = inline(node.children)
        return !node.url || label === node.url ? label || node.url || '' : `[${label}](${node.url})`
      }
      case 'snbubble': {
        const id = linkTo(node.itemUuid)
        return id ? `[[${id}]]` : ''
      }
      default:
        return node.children ? inline(node.children) : String(node.text ?? '')
    }
  }
  function list(node, depth) {
    const lines = []
    let number = Number(node.start) || 1
    for (const item of node.children ?? []) {
      const nested = (item.children ?? []).filter((child) => child.type === 'list')
      const own = (item.children ?? []).filter((child) => child.type !== 'list')
      if (own.length || !nested.length) {
        const marker = node.listType === 'number' ? `${number++}. ` : node.listType === 'check' ? `- [${item.checked ? 'x' : ' '}] ` : '- '
        lines.push('  '.repeat(depth) + marker + inline(own).replace(/\n/g, ' '))
      }
      for (const child of nested) lines.push(list(child, depth + 1))
    }
    return lines.join('\n')
  }
  function block(node) {
    switch (node.type) {
      case 'heading':
        return `${'#'.repeat(Number(String(node.tag).slice(1)) || 1)} ${inline(node.children).replace(/\n/g, ' ')}`
      case 'quote':
        return inline(node.children).split('\n').map((line) => `> ${line}`).join('\n')
      case 'list':
        return list(node, 0)
      case 'code':
        return `\`\`\`${node.language ?? ''}\n${(node.children ?? []).map((child) => (child.type === 'linebreak' ? '\n' : String(child.text ?? ''))).join('')}\n\`\`\``
      case 'horizontalrule':
        return '---'
      case 'table': {
        const rows = (node.children ?? []).map((row) => (row.children ?? []).map((cell) => blocks(cell.children).replace(/\s*\n\s*/g, ' ').replace(/\|/g, '\\|')))
        if (!rows.length) return ''
        const line = (cells) => `| ${cells.join(' | ')} |`
        return [line(rows[0]), line(rows[0].map(() => '---')), ...rows.slice(1).map(line)].join('\n')
      }
      case 'paragraph':
        return inline(node.children)
      default:
        // Containers such as collapsible sections: what is in them, one after the other.
        if (node.children?.some((child) => BLOCKS.has(child.type))) return blocks(node.children)
        return span(node)
    }
  }
  const blocks = (nodes = []) => nodes.map(block).filter((text) => text !== '').join('\n\n')
  const text = blocks(root?.children)
  return text ? `${text}\n` : ''
}

const BLOCKS = new Set(['paragraph', 'heading', 'quote', 'list', 'code', 'horizontalrule', 'table', 'collapsible-container', 'collapsible-title', 'collapsible-content'])

/**
 * The backup file's text, from the file the user chose: the file itself, or
 * the zip Standard Notes makes, which has it inside.
 * @param {Blob} file
 */
export async function backupText(file) {
  const bytes = new Uint8Array(await file.arrayBuffer())
  const isZip = bytes[0] === 0x50 && bytes[1] === 0x4b
  if (!isZip) return new TextDecoder().decode(bytes)
  const entries = zipEntries(bytes)
  const entry = entries.find((each) => /Standard Notes Backup and Import File.*\.txt$/i.test(each.name)) ?? entries.find((each) => /\.(txt|json)$/i.test(each.name) && !each.name.includes('/'))
  if (!entry) throw new Error('There is no Standard Notes backup file in this zip.')
  return new TextDecoder().decode(await entry.read())
}

/** The files in a zip, read from its directory at the end. */
function zipEntries(bytes) {
  const view = new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength)
  let end = bytes.length - 22
  while (end >= 0 && view.getUint32(end, true) !== 0x06054b50) end -= 1
  if (end < 0) throw new Error('This zip file cannot be read.')
  const entries = []
  let at = view.getUint32(end + 16, true)
  for (let i = view.getUint16(end + 10, true); i > 0 && view.getUint32(at, true) === 0x02014b50; i--) {
    const method = view.getUint16(at + 10, true)
    const size = view.getUint32(at + 20, true)
    const nameLength = view.getUint16(at + 28, true)
    const local = view.getUint32(at + 42, true)
    const name = new TextDecoder().decode(bytes.subarray(at + 46, at + 46 + nameLength))
    entries.push({
      name,
      async read() {
        const start = local + 30 + view.getUint16(local + 26, true) + view.getUint16(local + 28, true)
        const data = bytes.subarray(start, start + size)
        if (method === 0) return data
        if (method !== 8) throw new Error('This zip file cannot be read.')
        return new Uint8Array(await new Response(new Blob([data]).stream().pipeThrough(new DecompressionStream('deflate-raw'))).arrayBuffer())
      },
    })
    at += 46 + nameLength + view.getUint16(at + 30, true) + view.getUint16(at + 32, true)
  }
  return entries
}
