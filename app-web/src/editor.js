import { autocompletion, completionKeymap, startCompletion } from '@codemirror/autocomplete'
import { defaultKeymap, history, historyKeymap, indentWithTab } from '@codemirror/commands'
import { markdown } from '@codemirror/lang-markdown'
import { HighlightStyle, syntaxHighlighting } from '@codemirror/language'
import { searchKeymap, highlightSelectionMatches, search } from '@codemirror/search'
import { Annotation, Compartment, EditorState } from '@codemirror/state'
import { Decoration, EditorView, MatchDecorator, ViewPlugin, drawSelection, keymap, placeholder } from '@codemirror/view'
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

// A link to another note is its title in double square brackets: [[Title]].
const LINK = /\[\[([^\[\]\n]+)\]\]/g
const linkDecorator = new MatchDecorator({
  regexp: LINK,
  decoration: (match) => Decoration.mark({ class: 'cm-notelink', attributes: { 'data-note-link': match[1].trim() } }),
})
const noteLinks = ViewPlugin.fromClass(
  class {
    constructor(view) {
      this.decorations = linkDecorator.createDeco(view)
    }
    update(update) {
      this.decorations = linkDecorator.updateDeco(update, this.decorations)
    }
  },
  { decorations: (plugin) => plugin.decorations },
)

/**
 * A Markdown editor in `parent`.
 * `onChange` fires when the user edits, `onLink(title)` when a note link is
 * clicked, and `linkTargets()` returns the titles that `[[` can complete to.
 */
export function createEditor(parent, { onChange, onLink, linkTargets }) {
  // After "[[", offer the titles of the other notes.
  const completeLink = (context) => {
    const before = context.matchBefore(/\[\[[^\[\]\n]*/)
    if (!before) return null
    const closed = context.state.sliceDoc(context.pos, context.pos + 2) === ']]'
    return {
      from: before.from + 2,
      options: linkTargets().map((title) => ({ label: title, type: 'text', apply: closed ? title : `${title}]]` })),
      validFor: /^[^\[\]\n]*$/,
    }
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
        onLink(link.dataset.noteLink)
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
    /** Starts a link at the cursor and offers the notes to link to. */
    startLink() {
      const { from, to } = view.state.selection.main
      const selected = view.state.sliceDoc(from, to)
      if (selected) {
        view.dispatch({ changes: { from, to, insert: `[[${selected}]]` }, selection: { anchor: from + selected.length + 4 } })
      } else {
        view.dispatch({ changes: { from, insert: '[[' }, selection: { anchor: from + 2 } })
        startCompletion(view)
      }
      view.focus()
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
