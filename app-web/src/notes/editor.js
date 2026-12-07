import { autocompletion, completionKeymap, startCompletion } from '@codemirror/autocomplete'
import { defaultKeymap, history, historyKeymap, indentWithTab } from '@codemirror/commands'
import { markdown } from '@codemirror/lang-markdown'
import { HighlightStyle, syntaxHighlighting } from '@codemirror/language'
import { searchKeymap, highlightSelectionMatches, search, openSearchPanel, closeSearchPanel, searchPanelOpen } from '@codemirror/search'
import { Annotation, Compartment, EditorState, StateEffect, StateField } from '@codemirror/state'
import { Decoration, EditorView, MatchDecorator, ViewPlugin, WidgetType, drawSelection, keymap, placeholder } from '@codemirror/view'
import { tags } from '@lezer/highlight'
import { table_layout, table_row, table_skeleton } from '../core/mysync_core.js'

const fromOutside = Annotation.define()

const highlight = HighlightStyle.define([
  { tag: tags.heading1, fontSize: '1.5em', fontWeight: '700' },
  { tag: tags.heading2, fontSize: '1.3em', fontWeight: '700' },
  { tag: [tags.heading3, tags.heading4, tags.heading5, tags.heading6], fontSize: '1.1em', fontWeight: '700' },
  { tag: tags.strong, fontWeight: '700' },
  { tag: tags.emphasis, fontStyle: 'italic' },
  { tag: tags.strikethrough, textDecoration: 'line-through' },
  { tag: [tags.link, tags.url], color: 'var(--accent)' },
  { tag: tags.monospace, fontFamily: 'var(--mono)', fontSize: '0.92em' },
  { tag: [tags.processingInstruction, tags.meta, tags.quote], color: 'var(--muted)' },
])

// A link to another note is that note's id in double square brackets. The
// text keeps the id, so the link survives a rename; the editor shows the
// note's current title in its place.
const LINK = /\[\[([0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12})\]\]/g
const titlesChanged = StateEffect.define()

class LinkWidget extends WidgetType {
  constructor(id, title) {
    super()
    this.id = id
    this.title = title
  }
  eq(other) {
    return other.id === this.id && other.title === this.title
  }
  toDOM() {
    const link = document.createElement('span')
    link.className = this.title == null ? 'cm-notelink missing' : 'cm-notelink'
    link.dataset.noteLink = this.id
    link.textContent = this.title ?? 'deleted note'
    link.title = this.title == null ? 'The note this pointed to no longer exists' : 'Open this note'
    return link
  }
  ignoreEvent() {
    return false
  }
}

// What typing "/" offers. `prefix` commands mark the whole line; the others
// insert `before` and `after` around the cursor (or around `sample`, selected
// so that typing replaces it).
const SLASH_COMMANDS = [
  { label: 'Heading 1', detail: '#', prefix: '# ' },
  { label: 'Heading 2', detail: '##', prefix: '## ' },
  { label: 'Heading 3', detail: '###', prefix: '### ' },
  { label: 'Bold', detail: '**text**', before: '**', after: '**' },
  { label: 'Italic', detail: '*text*', before: '*', after: '*' },
  { label: 'Strikethrough', detail: '~~text~~', before: '~~', after: '~~' },
  { label: 'Bullet list', detail: '-', prefix: '- ' },
  { label: 'Numbered list', detail: '1.', prefix: '1. ' },
  { label: 'Checklist', detail: '- [ ]', prefix: '- [ ] ' },
  { label: 'Quote', detail: '>', prefix: '> ' },
  { label: 'Link to a note', detail: '[[', noteLink: true },
  { label: 'Web link', detail: '[text](url)', before: '[', sample: 'text', after: '](https://)' },
  { label: 'Code', detail: '`code`', before: '`', after: '`' },
  { label: 'Code block', detail: '```', before: '```\n', after: '\n```' },
  { label: 'Divider', detail: '---', before: '---\n', after: '' },
  { label: 'Table', detail: '| a | b |', table: true },
]

function runSlashCommand(command) {
  return (view, _completion, from, to) => {
    // `from` is just after the slash: the slash and what was typed after it go.
    const start = from - 1
    if (command.noteLink) {
      view.dispatch({ changes: { from: start, to, insert: '[[' }, selection: { anchor: start + 2 } })
      setTimeout(() => startCompletion(view))
    } else if (command.table) {
      // A table starts on a line of its own; the cursor goes to its first cell.
      const lead = start > view.state.doc.lineAt(start).from ? '\n' : ''
      view.dispatch({ changes: { from: start, to, insert: lead + table_skeleton(2) }, selection: { anchor: start + lead.length + 2 } })
    } else if (command.prefix) {
      const line = view.state.doc.lineAt(start)
      // Replace a heading, list or quote marker the line already has.
      const existing = /^(#{1,6} |[-*+] \[[ xX]\] |[-*+] |\d+\. |> )/.exec(line.text)?.[0] ?? ''
      const prefixEnd = Math.min(line.from + existing.length, start)
      view.dispatch({
        changes: [{ from: line.from, to: prefixEnd, insert: command.prefix }, { from: start, to }],
        selection: { anchor: start + command.prefix.length - (prefixEnd - line.from) },
      })
    } else {
      const sample = command.sample ?? ''
      const anchor = start + command.before.length
      view.dispatch({
        changes: { from: start, to, insert: command.before + sample + command.after },
        selection: { anchor, head: anchor + sample.length },
      })
    }
  }
}

// Tables stay the Markdown they are; the editor only makes them readable.
// Their lines are set in a fixed-width type, and each cell is followed by as
// much empty room as its column needs to line up. None of that is text: the
// note is not changed by looking at it. Where the tables and their cells are
// is the core's business (tables.rs).
class PadWidget extends WidgetType {
  constructor(width) {
    super()
    this.width = width
  }
  eq(other) {
    return other.width === this.width
  }
  toDOM() {
    const pad = document.createElement('span')
    pad.className = 'cm-table-pad'
    pad.style.width = `${this.width}ch`
    return pad
  }
}

const TABLE_LINES = ['cm-table cm-table-head', 'cm-table cm-table-rule', 'cm-table']

function readTables(state) {
  const tables = JSON.parse(table_layout(state.doc.toString()))
  const marks = []
  for (const table of tables) {
    table.rows.forEach((cells, row) => {
      const line = state.doc.line(table.line + row + 1)
      marks.push(Decoration.line({ class: TABLE_LINES[Math.min(row, 2)] }).range(line.from))
      const pipe = (at) => line.text[at] === '|' && marks.push(Decoration.mark({ class: 'cm-table-pipe' }).range(line.from + at, line.from + at + 1))
      if (cells.length) pipe(cells[0].from - 1)
      for (const cell of cells) {
        pipe(cell.to)
        if (cell.pad) marks.push(Decoration.widget({ widget: new PadWidget(cell.pad), side: -1 }).range(line.from + cell.to))
      }
    })
  }
  return { tables, decorations: Decoration.set(marks, true) }
}

const tableField = StateField.define({
  create: readTables,
  update: (value, transaction) => (transaction.docChanged ? readTables(transaction.state) : value),
  provide: (field) => EditorView.decorations.from(field, (value) => value.decorations),
})

/** The table the cursor is in: `{ table, row, cells, line }`, or null. */
function tableAt(state) {
  const line = state.doc.lineAt(state.selection.main.head)
  for (const table of state.field(tableField).tables) {
    const row = line.number - 1 - table.line
    if (row >= 0 && row < table.rows.length) return { table, row, cells: table.rows[row], line }
  }
  return null
}

/** Tab goes to the next cell, and past the last one starts a new row; Shift-Tab goes back. */
function moveCell(step) {
  return (view) => {
    const here = tableAt(view.state)
    if (!here || !view.state.selection.main.empty) return false
    const { table, line } = here
    const offset = view.state.selection.main.head - line.from
    let row = here.row
    let cell = here.cells.findIndex((each) => offset <= each.to)
    if (cell < 0) cell = here.cells.length - 1
    cell += step
    // Off the end of a row: on to the next one, over the line of dashes.
    while (cell < 0 || cell >= table.rows[row].length) {
      row += step
      if (row === 1) row += step
      if (row < 0) return true
      if (row >= table.rows.length) {
        const last = view.state.doc.line(table.line + table.rows.length)
        view.dispatch({ changes: { from: last.to, insert: `\n${table_row(table.rows[0].length)}` }, selection: { anchor: last.to + 3 }, scrollIntoView: true })
        return true
      }
      cell = step > 0 ? 0 : table.rows[row].length - 1
    }
    const target = view.state.doc.line(table.line + row + 1)
    view.dispatch({ selection: { anchor: target.from + table.rows[row][cell].text_to }, scrollIntoView: true })
    return true
  }
}

/**
 * Enter in a table starts a new row below rather than breaking the row in
 * two. In a last row that is still empty it ends the table instead.
 */
function newTableRow(view) {
  const here = tableAt(view.state)
  const { main } = view.state.selection
  if (!here || !main.empty || main.head === here.line.from) return false
  const { table, row, cells, line } = here
  const blank = cells.every((cell) => cell.text_from === cell.text_to)
  if (blank && row > 1 && row === table.rows.length - 1) {
    view.dispatch({ changes: { from: line.from, to: line.to }, selection: { anchor: line.from } })
    return true
  }
  // Under the heading, the new row goes below the line of dashes.
  const after = view.state.doc.line(table.line + Math.max(row, 1) + 1)
  view.dispatch({ changes: { from: after.to, insert: `\n${table_row(table.rows[0].length)}` }, selection: { anchor: after.to + 3 }, scrollIntoView: true })
  return true
}

const tableKeymap = [
  { key: 'Tab', run: moveCell(1), shift: moveCell(-1) },
  { key: 'Enter', run: newTableRow },
]

/** After a "/" at the start of a line or after a space, offer the formatting commands. */
function completeSlash(context) {
  const before = context.matchBefore(/\/[\w ]*/)
  if (!before) return null
  const previous = context.state.sliceDoc(before.from - 1, before.from)
  if (previous && !/\s/.test(previous)) return null
  return {
    from: before.from + 1,
    options: SLASH_COMMANDS.map((command, i) => ({ label: command.label, detail: command.detail, boost: -i, apply: runSlashCommand(command) })),
    validFor: /^[\w ]*$/,
  }
}

/**
 * A Markdown editor in `parent`.
 * `onChange` fires when the user edits. `links` connects it to the other notes:
 *   links.targets()   the notes that can be linked: [{ id, title, detail }]
 *   links.title(id)   a note's current title, or null if it is gone
 *   links.create(t)   makes a note titled t and returns its id
 *   links.open(id)    called when a link is clicked
 */
export function createEditor(parent, { onChange, links }) {
  const linkDecorator = new MatchDecorator({
    regexp: LINK,
    decoration: (match) => Decoration.replace({ widget: new LinkWidget(match[1], links.title(match[1])) }),
  })
  const noteLinks = ViewPlugin.fromClass(
    class {
      constructor(view) {
        this.decorations = linkDecorator.createDeco(view)
      }
      update(update) {
        const renamed = update.transactions.some((t) => t.effects.some((e) => e.is(titlesChanged)))
        this.decorations = renamed ? linkDecorator.createDeco(update.view) : linkDecorator.updateDeco(update, this.decorations)
      }
    },
    {
      decorations: (plugin) => plugin.decorations,
      // The cursor steps over a link as one character; Backspace removes it whole.
      provide: (plugin) => EditorView.atomicRanges.of((view) => view.plugin(plugin)?.decorations || Decoration.none),
    },
  )

  // After "[[", offer the other notes by title; choosing one inserts its id.
  const completeLink = (context) => {
    const before = context.matchBefore(/\[\[[^\[\]\n]*/)
    if (!before) return null
    const typed = before.text.slice(2).trim()
    const insert = (id) => (view, _completion, from, to) => {
      const closed = view.state.sliceDoc(to, to + 2) === ']]'
      view.dispatch({ changes: { from, to: closed ? to + 2 : to, insert: `${id}]]` }, selection: { anchor: from + id.length + 2 } })
    }
    const targets = links.targets()
    const options = targets.map(({ id, title, detail }) => ({ label: title, detail, apply: insert(id) }))
    if (typed && !targets.some(({ title }) => title.toLowerCase() === typed.toLowerCase())) {
      // Labelled so that it never outranks an existing note that matches what was typed.
      options.push({ label: `New note “${typed}”`, boost: -99, apply: (...args) => insert(links.create(typed))(...args) })
    }
    return { from: before.from + 2, options, validFor: /^[^\[\]\n]*$/ }
  }
  // Whether the browser checks spelling and corrects while typing.
  let assist = true
  const typing = new Compartment()
  const typingAttributes = () =>
    EditorView.contentAttributes.of({
      'aria-label': 'Note',
      spellcheck: String(assist),
      autocorrect: assist ? 'on' : 'off',
      autocapitalize: assist ? 'sentences' : 'off',
    })
  const extensions = () => [
    history(),
    drawSelection(),
    EditorView.lineWrapping,
    markdown(),
    syntaxHighlighting(highlight),
    search({ top: true }),
    EditorState.phrases.of({
      next: 'Next', previous: 'Previous', all: 'All', replace: 'Replace', 'replace all': 'Replace all',
      'match case': 'Match case', regexp: 'Regex', 'by word': 'Whole word',
    }),
    highlightSelectionMatches(),
    placeholder('Write something, or type / for formatting…'),
    noteLinks,
    tableField,
    autocompletion({ override: [completeLink, completeSlash], icons: false }),
    EditorView.domEventHandlers({
      click(event) {
        const link = event.target.closest?.('[data-note-link]')
        if (!link || event.altKey) return false
        event.preventDefault()
        links.open(link.dataset.noteLink)
        return true
      },
    }),
    keymap.of([...completionKeymap, ...tableKeymap, ...defaultKeymap, ...historyKeymap, ...searchKeymap, indentWithTab]),
    typing.of(typingAttributes()),
    EditorView.updateListener.of((update) => {
      if (update.docChanged && !update.transactions.some((t) => t.annotation(fromOutside))) onChange()
    }),
  ]
  const view = new EditorView({ parent, state: EditorState.create({ doc: '', extensions: extensions() }) })

  return {
    text: () => view.state.doc.toString(),
    focus: () => view.focus(),
    /** Opens the search within the note, or closes it when it is open. */
    toggleSearch() {
      if (searchPanelOpen(view.state)) { closeSearchPanel(view); view.focus() } else openSearchPanel(view)
    },
    /** Titles of other notes may have changed: redraw the links. */
    refreshLinks() {
      view.dispatch({ effects: titlesChanged.of(null) })
    },
    setTypingAssistance(on) {
      if (assist === on) return
      assist = on
      view.dispatch({ effects: typing.reconfigure(typingAttributes()) })
    },
    /** Opens another note: replaces everything and forgets the undo history. */
    open(text) {
      view.setState(EditorState.create({ doc: text, extensions: extensions() }))
    },
    /**
     * Brings in a change made elsewhere. Only the part that differs is
     * replaced, so the cursor and the scroll position stay where they are.
     */
    merge(text) {
      const current = view.state.doc.toString()
      if (current === text) return
      let start = 0
      const limit = Math.min(current.length, text.length)
      while (start < limit && current[start] === text[start]) start++
      let endCurrent = current.length
      let endText = text.length
      while (endCurrent > start && endText > start && current[endCurrent - 1] === text[endText - 1]) {
        endCurrent--
        endText--
      }
      view.dispatch({
        changes: { from: start, to: endCurrent, insert: text.slice(start, endText) },
        annotations: fromOutside.of(true),
      })
    },
  }
}
