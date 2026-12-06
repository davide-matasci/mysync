// Searches: a tree of conditions on a note's title, text and tags.
//
//   group:     { kind: 'group', op: 'and' | 'or', not, items: [group | condition] }
//   condition: { kind: 'cond', field: 'any' | 'title' | 'content' | 'tag', not, value }
//
// Title and content match when they contain the value, whatever the case; a
// tag matches when the note carries exactly that tag. A condition without a
// value, and a group without any, is left out rather than matching nothing.

import { h } from './dom.js'
import { cleanTag } from './notes.js'

export const FIELDS = [['any', 'Anywhere'], ['title', 'Title'], ['content', 'Content'], ['tag', 'Tag']]

export const newCondition = () => ({ kind: 'cond', field: 'any', not: false, value: '' })
export const newGroup = () => ({ kind: 'group', op: 'and', not: false, items: [newCondition()] })

/** true or false, or null when the node says nothing. */
function evaluate(node, note) {
  let result
  if (node.kind === 'group') {
    const parts = node.items.map((item) => evaluate(item, note)).filter((part) => part !== null)
    if (!parts.length) return null
    result = node.op === 'or' ? parts.some(Boolean) : parts.every(Boolean)
  } else {
    const value = node.value.trim().toLowerCase()
    if (!value) return null
    if (node.field === 'tag') result = note.tags.includes(cleanTag(value))
    else if (node.field === 'title') result = note.ownTitle.toLowerCase().includes(value)
    else if (node.field === 'content') result = note.text.toLowerCase().includes(value)
    else result = `${note.ownTitle}\n${note.text}\n${note.tags.join('\n')}`.toLowerCase().includes(value)
  }
  return node.not ? !result : result
}

export const matches = (query, note) => evaluate(query, note) !== false

/** Whether the search has no condition with a value yet. */
export const isBlank = (query) => (query.kind === 'group' ? query.items.every(isBlank) : !query.value.trim())

/** The search in words: title: milk AND NOT (tag: weekly OR content: oat). */
export function describe(node, top = true) {
  if (isBlank(node)) return ''
  let text
  if (node.kind === 'group') {
    const parts = node.items.map((item) => describe(item, false)).filter(Boolean)
    text = parts.join(node.op === 'or' ? ' OR ' : ' AND ')
    if (parts.length > 1 && (node.not || !top)) text = `(${text})`
  } else {
    const value = node.value.trim()
    text = node.field === 'any' ? `“${value}”` : `${node.field}: ${node.field === 'tag' ? cleanTag(value) : `“${value}”`}`
  }
  return node.not ? `NOT ${text}` : text
}

/** A stored search, checked; null when it is not one. */
export function parseQuery(json) {
  const tidy = (node, depth) => {
    if (!node || typeof node !== 'object' || depth > 8) return null
    if (node.kind === 'group' && Array.isArray(node.items)) {
      return { kind: 'group', op: node.op === 'or' ? 'or' : 'and', not: !!node.not, items: node.items.map((item) => tidy(item, depth + 1)).filter(Boolean) }
    }
    if (node.kind === 'cond' && typeof node.value === 'string') {
      return { kind: 'cond', field: FIELDS.some(([field]) => field === node.field) ? node.field : 'any', not: !!node.not, value: node.value }
    }
    return null
  }
  try {
    const query = tidy(JSON.parse(json), 0)
    return query?.kind === 'group' ? query : null
  } catch {
    return null
  }
}

/**
 * The form a search is put together in.
 * @param {{ tags: () => string[], onChange: () => void }} options
 */
export function createSearchBuilder({ tags, onChange }) {
  let query = newGroup()
  const element = h('div.query')

  const structure = (change) => () => {
    change()
    render()
    onChange()
  }
  const notButton = (node) =>
    h('button.q-not', { type: 'button', 'aria-pressed': String(node.not), title: 'Match the notes this does not match', onclick: structure(() => { node.not = !node.not }) }, 'NOT')
  const removeButton = (node, parent) =>
    h('button.q-remove', { type: 'button', 'aria-label': 'Remove', title: 'Remove', onclick: structure(() => { parent.items.splice(parent.items.indexOf(node), 1) }) }, '×')

  function condition(node, parent) {
    const field = h('select', { 'aria-label': 'Where to look', onchange: structure(() => { node.field = field.value; node.value = '' }) },
      FIELDS.map(([value, label]) => h('option', { value, selected: value === node.field }, label)))
    let value
    if (node.field === 'tag') {
      const known = tags()
      if (node.value && !known.includes(node.value)) known.unshift(node.value)
      value = h('select.q-value', { 'aria-label': 'Tag', onchange: () => { node.value = value.value; onChange() } },
        h('option', { value: '', selected: !node.value }, known.length ? 'Choose a tag…' : 'No tags yet'),
        known.map((tag) => h('option', { value: tag, selected: tag === node.value }, `#${tag}`)))
    } else {
      value = h('input.q-value', {
        type: 'text', value: node.value, placeholder: 'Text', 'aria-label': 'Text to find',
        autocapitalize: 'none', autocomplete: 'off', autocorrect: 'off', spellcheck: 'false',
        oninput: () => { node.value = value.value; onChange() },
      })
    }
    return h('div.q-cond', {}, notButton(node), field, value, removeButton(node, parent))
  }

  function group(node, parent) {
    const choice = (op) =>
      h('button', { type: 'button', 'aria-pressed': String(node.op === op), title: op === 'and' ? 'Every line below must match' : 'One of the lines below must match', onclick: structure(() => { node.op = op }) }, op.toUpperCase())
    return h(parent ? 'div.q-group.nested' : 'div.q-group', {},
      h('div.q-head', {},
        parent && notButton(node),
        h('span.q-op', { role: 'group', 'aria-label': 'How the lines combine' }, choice('and'), choice('or')),
        h('span.spacer'),
        parent && removeButton(node, parent),
      ),
      node.items.map((item) => (item.kind === 'group' ? group(item, node) : condition(item, node))),
      h('div.q-add', {},
        h('button.link', { type: 'button', onclick: structure(() => { node.items.push(newCondition()) }) }, '+ Condition'),
        h('button.link', { type: 'button', onclick: structure(() => { node.items.push(newGroup()) }) }, '+ Group'),
      ),
    )
  }

  function render() {
    element.replaceChildren(group(query, null))
  }
  render()

  return {
    element,
    get query() {
      return query
    },
    /** Starts over with this search, or with an empty one. */
    open(next) {
      query = next ? structuredClone(next) : newGroup()
      render()
    },
    focus() {
      element.querySelector('.q-value')?.focus()
    },
  }
}
