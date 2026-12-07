// Searches: a tree of conditions on a note's title, text and tags.
//
//   group:     { kind: 'group', op: 'and' | 'or', not, items: [group | condition] }
//   condition: { kind: 'cond', field: 'any' | 'title' | 'content' | 'tag', not, value }
//
// This is only the form; what a search finds is decided in the core (notes.rs).

import { h } from '../dom.js'

export const FIELDS = [['any', 'Anywhere'], ['title', 'Title'], ['content', 'Content'], ['tag', 'Tag']]

export const newCondition = () => ({ kind: 'cond', field: 'any', not: false, value: '' })
export const newGroup = () => ({ kind: 'group', op: 'and', not: false, items: [newCondition()] })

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
