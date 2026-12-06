import { autocompletion, completionKeymap, startCompletion } from '@codemirror/autocomplete'
import { defaultKeymap, history, historyKeymap, indentWithTab } from '@codemirror/commands'
import { markdown } from '@codemirror/lang-markdown'
import { HighlightStyle, syntaxHighlighting } from '@codemirror/language'
import { searchKeymap, highlightSelectionMatches, search } from '@codemirror/search'
import { Annotation, Compartment, EditorState, StateEffect } from '@codemirror/state'
import { Decoration, EditorView, MatchDecorator, ViewPlugin, WidgetType, drawSelection, keymap, placeholder } from '@codemirror/view'
import { tags } from '@lezer/highlight'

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
    highlightSelectionMatches(),
    placeholder('Write something…'),
    noteLinks,
    autocompletion({ override: [completeLink], icons: false }),
    EditorView.domEventHandlers({
      click(event) {
        const link = event.target.closest?.('[data-note-link]')
        if (!link || event.altKey) return false
        event.preventDefault()
        links.open(link.dataset.noteLink)
        return true
      },
    }),
    keymap.of([...completionKeymap, ...defaultKeymap, ...historyKeymap, ...searchKeymap, indentWithTab]),
    typing.of(typingAttributes()),
    EditorView.updateListener.of((update) => {
      if (update.docChanged && !update.transactions.some((t) => t.annotation(fromOutside))) onChange()
    }),
  ]
  const view = new EditorView({ parent, state: EditorState.create({ doc: '', extensions: extensions() }) })

  return {
    text: () => view.state.doc.toString(),
    focus: () => view.focus(),
    /** Starts a link at the cursor and offers the notes to link to; selected text becomes the search. */
    startLink() {
      const { from, to } = view.state.selection.main
      const selected = view.state.sliceDoc(from, to).replace(/[\[\]\n]/g, ' ')
      view.dispatch({ changes: { from, to, insert: `[[${selected}` }, selection: { anchor: from + 2 + selected.length } })
      view.focus()
      startCompletion(view)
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
