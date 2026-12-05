//! Three-way merge of an item's fields.
//!
//! Given the version both sides started from (`base`) and the two edited
//! versions, a field changed on one side only takes that side's value. A text
//! field changed on both sides is merged line by line. Anything that cannot be
//! merged without choosing between the two edits is reported as a conflict,
//! and the caller keeps both versions.

use serde_json::{Map, Value};

pub type Fields = Map<String, Value>;

/// `Some(merged)` if the edits combine cleanly, `None` if they collide.
pub fn merge_fields(base: &Fields, ours: &Fields, theirs: &Fields) -> Option<Fields> {
    let mut out = Fields::new();
    let mut keys: Vec<&String> = base.keys().chain(ours.keys()).chain(theirs.keys()).collect();
    keys.sort();
    keys.dedup();
    for key in keys {
        let (b, o, t) = (base.get(key), ours.get(key), theirs.get(key));
        let merged = if o == t || t == b {
            o.cloned()
        } else if o == b {
            t.cloned()
        } else {
            match (b, o, t) {
                (Some(Value::String(b)), Some(Value::String(o)), Some(Value::String(t))) => {
                    Some(Value::String(merge_text(b, o, t)?))
                }
                _ => return None,
            }
        };
        if let Some(value) = merged {
            out.insert(key.clone(), value);
        }
    }
    Some(out)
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
    fn non_text_fields_changed_on_both_sides_collide() {
        let base = fields(json!({"n": 1}));
        assert_eq!(merge_fields(&base, &fields(json!({"n": 2})), &fields(json!({"n": 3}))), None);
    }
}
