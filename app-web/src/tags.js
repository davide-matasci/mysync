/** Tidies a tag as typed: lower case, no leading #, no commas. */
export function cleanTag(text) {
  return text.trim().replace(/^#+/, '').replace(/[,\s]+/g, '-').toLowerCase().slice(0, 40)
}
