//! Three-way merge of an item's fields.
//!
//! Given the version both sides started from (`base`) and the two edited
//! versions, a field changed on one side only takes that side's value. A text
//! field changed on both sides is merged line by line, and a list (such as a
//! note's tags) entry by entry. Anything that cannot be
//! merged without choosing between the two edits is reported as a conflict,
//! and the caller keeps both versions.

use serde_json::{Map, Value};

pub type Fields = Map<String, Value>;

/// The field that puts a note or a login in the bin: when it went there.
pub(crate) const TRASHED: &str = "trashed";

/// `Some(merged)` if the edits combine cleanly, `None` if they collide.
pub fn merge_fields(base: &Fields, ours: &Fields, theirs: &Fields) -> Option<Fields> {
    merge_fields_later(base, ours, theirs, &[])
}

/// The same, for items with fields of which the later value is the right one
/// when both sides changed it (`later`): a task's due date after it was
/// ticked off on two devices, for one. A value beats none.
pub fn merge_fields_later(base: &Fields, ours: &Fields, theirs: &Fields, later: &[&str]) -> Option<Fields> {
    let mut out = Fields::new();
    let mut keys: Vec<&String> = base.keys().chain(ours.keys()).chain(theirs.keys()).collect();
    keys.sort();
    keys.dedup();
    for &key in &keys {
        let (b, o, t) = (base.get(key), ours.get(key), theirs.get(key));
        let merged = if o == t || t == b {
            o.cloned()
        } else if o == b {
            t.cloned()
        } else if key == TRASHED {
            // Binned on both sides at different moments: it is in the bin,
            // as of the later one. Taken out again on one side: it is out.
            match (o.and_then(Value::as_i64), t.and_then(Value::as_i64)) {
                (Some(o), Some(t)) => Some(o.max(t).into()),
                _ => None,
            }
        } else if later.contains(&key.as_str()) {
            match (o, t) {
                (Some(Value::Number(o)), Some(Value::Number(t))) => Some(o.as_i64()?.max(t.as_i64()?).into()),
                (Some(Value::String(o)), Some(Value::String(t))) => Some(Value::String(o.max(t).clone())),
                (Some(_), Some(_)) => return None,
                (one, other) => one.or(other).cloned(),
            }
        } else {
            match (b, o, t) {
                (Some(Value::String(b)), Some(Value::String(o)), Some(Value::String(t))) => {
                    Some(Value::String(merge_text(b, o, t)?))
                }
                (b, Some(Value::Array(o)), Some(Value::Array(t))) => {
                    let empty = Vec::new();
                    let b = match b {
                        Some(Value::Array(b)) => b,
                        None => &empty,
                        Some(_) => return None,
                    };
                    Some(Value::Array(merge_list(b, o, t)))
                }
                _ => return None,
            }
        };
        if let Some(value) = merged {
            out.insert(key.clone(), value);
        }
    }
    // An edit beats a deletion, and the bin is where a deletion starts:
    // binned on one side and edited on the other, it stays out of the bin.
    let binned = |side: &Fields| !base.contains_key(TRASHED) && side.contains_key(TRASHED);
    let edited = |side: &Fields| keys.iter().any(|&key| key != TRASHED && side.get(key) != base.get(key));
    if (binned(ours) && !binned(theirs) && edited(theirs)) || (binned(theirs) && !binned(ours) && edited(ours)) {
        out.remove(TRASHED);
    }
    Some(out)
}

/// Merges two edited lists as sets: an entry either side added is kept, an
/// entry either side removed is gone. Always possible. Our order comes first.
pub fn merge_list(base: &[Value], ours: &[Value], theirs: &[Value]) -> Vec<Value> {
    let mut out: Vec<Value> = ours.iter().filter(|v| theirs.contains(v) || !base.contains(v)).cloned().collect();
    for value in theirs {
        if !base.contains(value) && !out.contains(value) {
            out.push(value.clone());
        }
    }
    out
}

/// Line-based three-way merge; `None` when both sides changed the same lines.
pub fn merge_text(base: &str, ours: &str, theirs: &str) -> Option<String> {
    diffy::merge(base, ours, theirs).ok()
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    fn fields(v: Value) -> Fields {
        v.as_object().unwrap().clone()
    }

    #[test]
    fn edits_to_different_lines_merge() {
        let base = "one\ntwo\nthree\nfour\nfive\n";
        let ours = "ONE\ntwo\nthree\nfour\nfive\n";
        let theirs = "one\ntwo\nthree\nfour\nFIVE\nsix\n";
        assert_eq!(merge_text(base, ours, theirs).unwrap(), "ONE\ntwo\nthree\nfour\nFIVE\nsix\n");
    }

    #[test]
    fn edits_to_the_same_line_collide() {
        assert_eq!(merge_text("a\nb\n", "a\nours\n", "a\ntheirs\n"), None);
    }

    #[test]
    fn identical_edits_are_not_a_conflict() {
        assert_eq!(merge_text("a\n", "b\n", "b\n").unwrap(), "b\n");
    }

    #[test]
    fn fields_merge_independently() {
        let base = fields(json!({"text": "a\nb\nc\n", "pinned": false}));
        let ours = fields(json!({"text": "A\nb\nc\n", "pinned": false}));
        let theirs = fields(json!({"text": "a\nb\nc\n", "pinned": true, "color": "red"}));
        assert_eq!(
            merge_fields(&base, &ours, &theirs).unwrap(),
            fields(json!({"text": "A\nb\nc\n", "pinned": true, "color": "red"}))
        );
    }

    #[test]
    fn a_field_removed_on_one_side_stays_removed() {
        let base = fields(json!({"text": "a", "tag": "x"}));
        let ours = fields(json!({"text": "a"}));
        let theirs = fields(json!({"text": "b", "tag": "x"}));
        assert_eq!(merge_fields(&base, &ours, &theirs).unwrap(), fields(json!({"text": "b"})));
    }

    #[test]
    fn lists_changed_on_both_sides_merge_entry_by_entry() {
        let base = fields(json!({"tags": ["home", "todo"]}));
        let ours = fields(json!({"tags": ["home", "todo", "urgent"]}));
        let theirs = fields(json!({"tags": ["todo", "garden"]}));
        assert_eq!(merge_fields(&base, &ours, &theirs).unwrap(), fields(json!({"tags": ["todo", "urgent", "garden"]})));
        // A list that appeared on both sides at once.
        let merged =
            merge_fields(&Fields::new(), &fields(json!({"tags": ["a"]})), &fields(json!({"tags": ["b", "a"]})));
        assert_eq!(merged.unwrap(), fields(json!({"tags": ["a", "b"]})));
    }

    #[test]
    fn the_later_value_wins_where_that_is_the_rule() {
        let base = fields(json!({"due": "2026-01-05", "done": 1, "n": 1}));
        let ours = fields(json!({"due": "2026-01-12", "done": 5, "n": 1}));
        let theirs = fields(json!({"due": "2026-01-19", "done": 3, "n": 1}));
        let merged = merge_fields_later(&base, &ours, &theirs, &["due", "done"]).unwrap();
        assert_eq!(merged, fields(json!({"due": "2026-01-19", "done": 5, "n": 1})));
        // Without the rule the two dates collide, and a value beats none.
        assert_eq!(merge_fields(&base, &ours, &theirs), None);
        let cleared = fields(json!({"done": 1, "n": 1}));
        assert_eq!(merge_fields_later(&base, &cleared, &theirs, &["due", "done"]).unwrap()["due"], "2026-01-19");
    }

    #[test]
    fn non_text_fields_changed_on_both_sides_collide() {
        let base = fields(json!({"n": 1}));
        assert_eq!(merge_fields(&base, &fields(json!({"n": 2})), &fields(json!({"n": 3}))), None);
    }
}
