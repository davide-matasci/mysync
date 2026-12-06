import { defaultKeymap, history, historyKeymap, indentWithTab } from '@codemirror/commands'
import { markdown } from '@codemirror/lang-markdown'
import { HighlightStyle, syntaxHighlighting } from '@codemirror/language'
import { searchKeymap, highlightSelectionMatches, search } from '@codemirror/search'
import { Annotation, Compartment, EditorState } from '@codemirror/state'
import { EditorView, drawSelection, keymap, placeholder } from '@codemirror/view'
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

/** A Markdown editor in `parent`; `onChange` fires when the user edits. */
export function createEditor(parent, onChange) {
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
    keymap.of([...defaultKeymap, ...historyKeymap, ...searchKeymap, indentWithTab]),
    typing.of(typingAttributes()),
    EditorView.updateListener.of((update) => {
      if (update.docChanged && !update.transactions.some((t) => t.annotation(fromOutside))) onChange()
    }),
  ]
  const view = new EditorView({ parent, state: EditorState.create({ doc: '', extensions: extensions() }) })

  return {
    text: () => view.state.doc.toString(),
    focus: () => view.focus(),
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
