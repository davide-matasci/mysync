import assert from 'node:assert/strict'
import { execFileSync } from 'node:child_process'
import { mkdtempSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { test } from 'node:test'
import { exportZip, fileNames, noteFile } from '../src/export.js'

const A = '11111111-1111-4111-8111-111111111111'
const B = '22222222-2222-4222-8222-222222222222'
const note = (id, ownTitle, text, more = {}) => ({ id, ownTitle, text, tags: [], createdAt: Date.UTC(2024, 0, 2), updatedAt: Date.UTC(2024, 5, 6, 7, 8, 10), ...more })

test('file names are safe and never the same twice', () => {
  const names = fileNames([note('1', 'Plan: a/b?'), note('2', 'plan  a b'), note('3', ''), note('4', '  '), note('5', '..')])
  assert.deepEqual([...names.values()], ['Plan a b', 'plan a b (2)', 'Untitled', 'Untitled (2)', 'Untitled (3)'])
})

test('a note becomes Markdown with its title, tags and dates on top', () => {
  const notes = [note(A, 'Shop "now"', `milk\nsee [[${B}]] and [[99999999-9999-4999-8999-999999999999]]`, { tags: ['food', 'home'] }), note(B, 'Other', '')]
  assert.equal(noteFile(notes[0], fileNames(notes)), [
    '---',
    'title: "Shop \\"now\\""',
    'tags: ["food", "home"]',
    'created: 2024-01-02T00:00:00.000Z',
    'updated: 2024-06-06T07:08:10.000Z',
    `id: ${A}`,
    '---',
    '',
    'milk',
    'see [[Other]] and [[99999999-9999-4999-8999-999999999999]]',
    '',
  ].join('\n'))
})

test('the zip opens with an ordinary unzipper', async () => {
  const dir = mkdtempSync(join(tmpdir(), 'mysync-export-'))
  try {
    const blob = exportZip([note(A, 'Größe ✓', 'ünïcode\n'), note(B, 'Second', 'two')])
    writeFileSync(join(dir, 'notes.zip'), Buffer.from(await blob.arrayBuffer()))
    const script = 'import sys, zipfile, json; z = zipfile.ZipFile(sys.argv[1]); assert z.testzip() is None; print(json.dumps({n: z.read(n).decode() for n in z.namelist()}))'
    const files = JSON.parse(execFileSync('python3', ['-c', script, join(dir, 'notes.zip')], { encoding: 'utf8' }))
    assert.deepEqual(Object.keys(files), ['Größe ✓.md', 'Second.md'])
    assert.ok(files['Größe ✓.md'].endsWith('---\n\nünïcode\n'))
    assert.ok(files['Second.md'].endsWith('---\n\ntwo\n'))
  } finally {
    rmSync(dir, { recursive: true, force: true })
  }
})
