import assert from 'node:assert/strict'
import { deflateRawSync } from 'node:zlib'
import { test } from 'node:test'
import { backupText, readStandardNotes, superToMarkdown, CHECK_TAG } from '../src/import.js'

const text = (type, text, format = 0) => ({ type, text, format })
const superNote = {
  root: {
    children: [
      { type: 'heading', tag: 'h2', children: [text('text', 'Plan')] },
      { type: 'paragraph', children: [text('text', 'Some '), text('text', 'bold', 1), text('text', ' and '), text('text', 'code', 16), text('text', ', see '), { type: 'link', url: 'https://example.org', children: [text('text', 'here')] }, text('text', ' and '), { type: 'snbubble', itemUuid: 'n-plain' }] },
      { type: 'list', listType: 'check', children: [
        { type: 'listitem', checked: true, children: [text('text', 'done')] },
        { type: 'listitem', checked: false, children: [text('text', 'open')] },
        { type: 'listitem', children: [{ type: 'list', listType: 'number', children: [{ type: 'listitem', children: [text('text', 'inner')] }] }] },
      ] },
      { type: 'quote', children: [text('text', 'said')] },
      { type: 'code', language: 'js', children: [text('code-highlight', 'let a'), { type: 'linebreak' }, text('code-highlight', 'a = 1')] },
      { type: 'horizontalrule' },
      { type: 'table', children: [
        { type: 'tablerow', children: [{ type: 'tablecell', children: [{ type: 'paragraph', children: [text('text', 'A')] }] }, { type: 'tablecell', children: [{ type: 'paragraph', children: [text('text', 'B')] }] }] },
        { type: 'tablerow', children: [{ type: 'tablecell', children: [{ type: 'paragraph', children: [text('text', '1')] }] }, { type: 'tablecell', children: [{ type: 'paragraph', children: [text('text', '2')] }] }] },
      ] },
    ],
  },
}
const backup = {
  version: '004',
  items: [
    { uuid: 'n-plain', content_type: 'Note', created_at: '2021-03-04T05:06:07.000Z', updated_at: '2024-01-01T00:00:00.000Z', content: { title: 'Plain', text: 'one\r\ntwo', references: [], appData: { 'org.standardnotes.sn': { client_updated_at: '2022-02-02T02:02:02.000Z' } } } },
    { uuid: 'n-super', content_type: 'Note', created_at: '2023-01-01T00:00:00.000Z', updated_at: '2023-01-02T00:00:00.000Z', content: { title: 'Super', noteType: 'super', text: JSON.stringify(superNote), references: [{ uuid: 'n-plain', content_type: 'Note' }, { uuid: 'n-html', content_type: 'Note' }] } },
    { uuid: 'n-html', content_type: 'Note', created_at: '2023-01-01T00:00:00.000Z', updated_at: '2023-01-02T00:00:00.000Z', content: { title: 'Html', text: '<p>hello</p>', references: [], appData: { 'org.standardnotes.sn': { archived: true } } } },
    { uuid: 'n-trash', content_type: 'Note', created_at: '2023-01-01T00:00:00.000Z', updated_at: '2023-01-02T00:00:00.000Z', content: { title: 'Gone', text: 'x', trashed: true, references: [] } },
    { uuid: 'n-deleted', content_type: 'Note', deleted: true },
    { uuid: 't-work', content_type: 'Tag', content: { title: 'Work', references: [] } },
    { uuid: 't-proj', content_type: 'Tag', content: { title: 'Big Project', references: [{ uuid: 't-work', content_type: 'Tag' }, { uuid: 'n-plain', content_type: 'Note' }, { uuid: 'n-trash', content_type: 'Note' }] } },
    { uuid: 'f-1', content_type: 'SN|File', content: { name: 'a.pdf' } },
    { uuid: 'v-1', content_type: 'SN|SmartView', content: { title: 'x' } },
  ],
}

// Stands in for the core's rule, which the app passes in.
const cleanTag = (text) => text.trim().toLowerCase().replace(/\s+/g, '-')

test('reads notes, tags, dates and links from a backup', () => {
  const { notes, counts } = readStandardNotes(JSON.stringify(backup), cleanTag)
  assert.deepEqual(counts, { notes: 3, trashed: 1, converted: 1, toCheck: 1, files: 1, tags: 4 })
  const ids = { 'standardnotes:n-plain': 'ID-PLAIN', 'standardnotes:n-html': 'ID-HTML', 'standardnotes:n-super': 'ID-SUPER' }
  const idOf = (source) => ids[source] ?? null
  const [plain, superN, html] = notes
  assert.equal(plain.source, 'standardnotes:n-plain')
  assert.equal(plain.title, 'Plain')
  assert.equal(plain.text(idOf), 'one\ntwo')
  assert.deepEqual(plain.tags, ['big-project', 'work'])
  assert.equal(plain.createdAt, Date.parse('2021-03-04T05:06:07.000Z'))
  assert.equal(plain.updatedAt, Date.parse('2022-02-02T02:02:02.000Z'))
  assert.deepEqual(html.tags, ['archived', CHECK_TAG])
  assert.equal(html.text(idOf), '<p>hello</p>')
  assert.equal(superN.text(idOf), [
    '## Plan',
    'Some **bold** and `code`, see [here](https://example.org) and [[ID-PLAIN]]',
    '- [x] done\n- [ ] open\n  1. inner',
    '> said',
    '```js\nlet a\na = 1\n```',
    '---',
    '| A | B |\n| --- | --- |\n| 1 | 2 |',
    '[[ID-HTML]]',
  ].join('\n\n') + '\n')
})

test('refuses what is not a decrypted backup', () => {
  assert.throws(() => readStandardNotes('hello'), /not a Standard Notes backup/)
  assert.throws(() => readStandardNotes('{"a":1}'), /not a Standard Notes backup/)
  assert.throws(() => readStandardNotes(JSON.stringify({ items: [{ uuid: 'a', content_type: 'Note', content: '004:abc' }] })), /encrypted/)
})

test('an empty document becomes an empty note', () => {
  assert.equal(superToMarkdown({ children: [{ type: 'paragraph', children: [] }] }), '')
})

test('finds the backup file inside the zip', async () => {
  const name = Buffer.from('Standard Notes Backup and Import File.txt')
  const body = Buffer.from(JSON.stringify(backup))
  const packed = deflateRawSync(body)
  const local = Buffer.alloc(30)
  local.writeUInt32LE(0x04034b50, 0); local.writeUInt16LE(8, 8); local.writeUInt32LE(packed.length, 18); local.writeUInt32LE(body.length, 22); local.writeUInt16LE(name.length, 26)
  const central = Buffer.alloc(46)
  central.writeUInt32LE(0x02014b50, 0); central.writeUInt16LE(8, 10); central.writeUInt32LE(packed.length, 20); central.writeUInt32LE(body.length, 24); central.writeUInt16LE(name.length, 28); central.writeUInt32LE(0, 42)
  const end = Buffer.alloc(22)
  end.writeUInt32LE(0x06054b50, 0); end.writeUInt16LE(1, 8); end.writeUInt16LE(1, 10); end.writeUInt32LE(46 + name.length, 12); end.writeUInt32LE(30 + name.length + packed.length, 16)
  const zip = new Blob([local, name, packed, central, name, end])
  assert.equal(await backupText(zip), JSON.stringify(backup))
  assert.equal(await backupText(new Blob(['{"items":[]}'])), '{"items":[]}')
})
