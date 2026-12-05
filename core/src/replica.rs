//! A device's copy of the account, and the rules for syncing it.
//!
//! The rules exist to make one promise: **an edit is never silently lost.**
//!
//! * The server never overwrites on a hunch. A change is applied only if the
//!   item is still at the revision the edit started from; otherwise it comes
//!   back as a conflict, together with the version that got there first.
//! * A conflict is resolved here, on the device, where the data can be read:
//!   edits that touch different fields or different lines are merged; edits
//!   that collide are both kept, the losing one as a separate "conflict copy".
//! * An edit beats a deletion made elsewhere.
//! * Local changes stay marked as unsent until the server confirms them, so a
//!   lost connection or a crash at any point only means sending them again.
//!
//! The replica does no input or output. The caller hands it the server's
//! response and stores the records it asks to have stored, which is what lets
//! the same code run in a browser, in a native app and in tests.

use crate::crypto::{self, Key};
use crate::merge::{merge_fields, Fields};
use crate::protocol::{Change, ServerItem, SyncRequest, SyncResponse};
use crate::{Error, Result};
use serde::{Deserialize, Serialize};
use std::collections::{BTreeMap, BTreeSet};

/// The readable part of an item. This is what gets encrypted.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Content {
    /// "note" today; "event", "contact" and others later.
    #[serde(rename = "type")]
    pub kind: String,
    /// Milliseconds since 1970, by the clock of the device that wrote it.
    pub created_at: i64,
    pub updated_at: i64,
    /// Set on a conflict copy: the id of the item it collided with.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub conflict_of: Option<String>,
    pub fields: Fields,
}

impl Content {
    /// Same meaning, ignoring timestamps.
    fn same_as(&self, other: &Content) -> bool {
        self.kind == other.kind && self.conflict_of == other.conflict_of && self.fields == other.fields
    }
}

#[derive(Debug, Clone, Serialize, Deserialize)]
struct Entry {
    /// The server revision this entry is based on; 0 if never synced.
    server_rev: u64,
    /// For a deleted entry, the content it had (kept until the server knows).
    content: Content,
    deleted: bool,
    /// Changed here and not yet confirmed by the server.
    dirty: bool,
    /// While dirty: the content at `server_rev`, the common ancestor for a
    /// merge. `None` if the item did not exist there.
    base: Option<Content>,
}

/// What was sent in the sync that is under way.
#[derive(Debug, Clone)]
struct Pushed {
    content: Content,
    deleted: bool,
}

#[derive(Debug, Clone, PartialEq, Serialize)]
pub struct ItemView {
    pub id: String,
    pub content: Content,
    /// Not yet on the server.
    pub dirty: bool,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct Conflict {
    /// The item, which now holds the other device's version.
    pub id: String,
    /// A new item holding this device's version.
    pub copy_id: String,
}

/// What a sync changed, for the interface to show.
#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize)]
pub struct SyncOutcome {
    /// Changes of ours the server confirmed.
    pub pushed: usize,
    /// Items whose content changed because of another device.
    pub changed: Vec<String>,
    /// Items edited on both sides and merged automatically.
    pub merged: Vec<String>,
    /// Items edited on both sides that could not be merged; both versions kept.
    pub conflicts: Vec<Conflict>,
    /// Items from the server that this device could not decrypt (left alone).
    pub unreadable: Vec<String>,
    /// The server knows less than it did last time, as after restoring an
    /// old backup. Nothing was removed here; everything is being sent again.
    pub server_rolled_back: bool,
    /// Local changes are still waiting (made while this sync was under way).
    pub more_to_push: bool,
}

/// A record for the device's own storage. `value: None` means remove it.
#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct PersistOp {
    pub key: String,
    pub value: Option<String>,
}

#[derive(Serialize, Deserialize)]
struct Meta {
    cursor: u64,
}

const META_KEY: &str = "meta";
const ITEM_PREFIX: &str = "item:";

pub struct Replica {
    key: Key,
    cursor: u64,
    entries: BTreeMap<String, Entry>,
    pending: Option<BTreeMap<String, Pushed>>,
    touched: BTreeSet<String>,
    meta_touched: bool,
}

impl Replica {
    /// An empty replica, as on a device that has just signed in.
    pub fn new(key: Key) -> Self {
        Self { key, cursor: 0, entries: BTreeMap::new(), pending: None, touched: BTreeSet::new(), meta_touched: false }
    }

    /// Rebuilds a replica from the records `drain_persist` produced earlier.
    pub fn load<'a>(key: Key, records: impl IntoIterator<Item = (&'a str, &'a str)>) -> Result<Self> {
        let mut replica = Self::new(key);
        for (name, value) in records {
            let plain = crypto::open_text(&key, name.as_bytes(), value)?;
            if name == META_KEY {
                let meta: Meta = serde_json::from_slice(&plain).map_err(invalid)?;
                replica.cursor = meta.cursor;
            } else if let Some(id) = name.strip_prefix(ITEM_PREFIX) {
                replica.entries.insert(id.to_string(), serde_json::from_slice(&plain).map_err(invalid)?);
            }
        }
        Ok(replica)
    }

    /// The records to write to the device's storage since the last call.
    /// Write them together, in one transaction.
    pub fn drain_persist(&mut self) -> Result<Vec<PersistOp>> {
        let mut ops = Vec::new();
        for id in std::mem::take(&mut self.touched) {
            let key = format!("{ITEM_PREFIX}{id}");
            let value = match self.entries.get(&id) {
                Some(entry) => {
                    let plain = serde_json::to_vec(entry).map_err(invalid)?;
                    Some(crypto::seal_text(&self.key, key.as_bytes(), &plain)?)
                }
                None => None,
            };
            ops.push(PersistOp { key, value });
        }
        if std::mem::take(&mut self.meta_touched) {
            let plain = serde_json::to_vec(&Meta { cursor: self.cursor }).map_err(invalid)?;
            let value = Some(crypto::seal_text(&self.key, META_KEY.as_bytes(), &plain)?);
            ops.push(PersistOp { key: META_KEY.into(), value });
        }
        Ok(ops)
    }

    pub fn list(&self) -> Vec<ItemView> {
        self.entries.iter().filter(|(_, e)| !e.deleted).map(|(id, e)| view(id, e)).collect()
    }

    pub fn get(&self, id: &str) -> Option<ItemView> {
        self.entries.get(id).filter(|e| !e.deleted).map(|e| view(id, e))
    }

    /// Number of changes not yet confirmed by the server.
    pub fn unsent(&self) -> usize {
        self.entries.values().filter(|e| e.dirty).count()
    }

    pub fn create(&mut self, kind: &str, fields: Fields, now: i64) -> Result<String> {
        let id = crypto::new_id()?;
        let content = Content { kind: kind.into(), created_at: now, updated_at: now, conflict_of: None, fields };
        self.entries.insert(id.clone(), Entry { server_rev: 0, content, deleted: false, dirty: true, base: None });
        self.touched.insert(id.clone());
        Ok(id)
    }

    /// Replaces an item's fields. Returns whether anything changed.
    pub fn update(&mut self, id: &str, fields: Fields, now: i64) -> Result<bool> {
        let entry = self.entries.get_mut(id).ok_or_else(|| Error::NotFound(id.into()))?;
        if !entry.deleted && entry.content.fields == fields {
            return Ok(false);
        }
        if !entry.dirty {
            entry.base = Some(entry.content.clone());
            entry.dirty = true;
        }
        entry.deleted = false;
        entry.content.fields = fields;
        entry.content.updated_at = now;
        self.touched.insert(id.into());
        Ok(true)
    }

    pub fn delete(&mut self, id: &str, now: i64) -> Result<()> {
        let in_flight = self.pending.as_ref().is_some_and(|p| p.contains_key(id));
        let entry = self.entries.get_mut(id).ok_or_else(|| Error::NotFound(id.into()))?;
        if entry.server_rev == 0 && !in_flight {
            // The server has never heard of it; there is nothing to tell.
            self.entries.remove(id);
        } else if !entry.deleted {
            if !entry.dirty {
                entry.base = Some(entry.content.clone());
                entry.dirty = true;
            }
            entry.deleted = true;
            entry.content.updated_at = now;
        }
        self.touched.insert(id.into());
        Ok(())
    }

    /// Starts a sync: returns what to send to the server. Follow with
    /// `finish_sync` (with the response) or `abort_sync` (if none came).
    pub fn begin_sync(&mut self) -> Result<SyncRequest> {
        if self.pending.is_some() {
            return Err(Error::SyncInProgress);
        }
        let mut changes = Vec::new();
        let mut pending = BTreeMap::new();
        for (id, entry) in self.entries.iter().filter(|(_, e)| e.dirty) {
            let blob = if entry.deleted { String::new() } else { self.encrypt(id, &entry.content)? };
            changes.push(Change { id: id.clone(), base_rev: entry.server_rev, deleted: entry.deleted, blob });
            pending.insert(id.clone(), Pushed { content: entry.content.clone(), deleted: entry.deleted });
        }
        self.pending = Some(pending);
        Ok(SyncRequest { since: self.cursor, changes })
    }

    /// The request got no usable answer. Nothing is lost: every change is
    /// still marked unsent and goes out again with the next sync.
    pub fn abort_sync(&mut self) {
        self.pending = None;
    }

    pub fn finish_sync(&mut self, response: &SyncResponse) -> Result<SyncOutcome> {
        let pending = self.pending.take().ok_or(Error::NoSyncInProgress)?;
        let mut outcome = SyncOutcome::default();

        for accepted in &response.accepted {
            let (Some(pushed), Some(entry)) = (pending.get(&accepted.id), self.entries.get_mut(&accepted.id)) else {
                continue;
            };
            outcome.pushed += 1;
            entry.server_rev = accepted.rev;
            let unchanged_since = entry.deleted == pushed.deleted && (entry.deleted || entry.content == pushed.content);
            if !unchanged_since {
                // Edited again while the request was under way: what the
                // server now has becomes the ancestor of the newer edit.
                entry.base = (!pushed.deleted).then(|| pushed.content.clone());
            } else if entry.deleted {
                self.entries.remove(&accepted.id);
            } else {
                entry.dirty = false;
                entry.base = None;
            }
            self.touched.insert(accepted.id.clone());
        }

        let mut remote: BTreeMap<&str, &ServerItem> = BTreeMap::new();
        for item in response.conflicts.iter().chain(&response.items) {
            let newest = remote.entry(&item.id).or_insert(item);
            if item.rev > newest.rev {
                *newest = item;
            }
        }
        for item in remote.into_values() {
            self.apply_remote(item, &mut outcome)?;
        }

        let behind = |item: &ServerItem| self.entries.get(&item.id).is_some_and(|e| item.rev < e.server_rev);
        if response.cursor < self.cursor || response.conflicts.iter().any(behind) {
            outcome.server_rolled_back = true;
            self.offer_everything_again();
        } else if response.cursor != self.cursor {
            self.cursor = response.cursor;
            self.meta_touched = true;
        }
        outcome.more_to_push = self.unsent() > 0;
        Ok(outcome)
    }

    /// The server has gone back in time. Forget what it was believed to know
    /// and send everything again; where it holds something different, the
    /// usual rules apply and both versions are kept.
    fn offer_everything_again(&mut self) {
        self.cursor = 0;
        self.meta_touched = true;
        for (id, entry) in self.entries.iter_mut() {
            entry.server_rev = 0;
            entry.dirty = true;
            entry.base = None;
            self.touched.insert(id.clone());
        }
    }

    fn apply_remote(&mut self, item: &ServerItem, outcome: &mut SyncOutcome) -> Result<()> {
        let id = &item.id;
        if self.entries.get(id).is_some_and(|e| e.server_rev >= item.rev) {
            return Ok(());
        }
        let theirs = if item.deleted {
            None
        } else {
            match self.decrypt(id, &item.blob) {
                Ok(content) => Some(content),
                Err(_) => {
                    outcome.unreadable.push(id.clone());
                    return Ok(());
                }
            }
        };
        let clean =
            |content: Content| Entry { server_rev: item.rev, content, deleted: false, dirty: false, base: None };

        let Some(ours) = self.entries.get(id).cloned() else {
            if let Some(content) = theirs {
                self.entries.insert(id.clone(), clean(content));
                self.touched.insert(id.clone());
                outcome.changed.push(id.clone());
            }
            return Ok(());
        };
        self.touched.insert(id.clone());

        if !ours.dirty {
            match theirs {
                Some(content) => self.entries.insert(id.clone(), clean(content)),
                None => self.entries.remove(id),
            };
            outcome.changed.push(id.clone());
            return Ok(());
        }

        // Changed here and on another device.
        match (ours.deleted, theirs) {
            // Deleted on both sides.
            (true, None) => {
                self.entries.remove(id);
            }
            // Deleted here, edited there: the edit wins.
            (true, Some(theirs)) => {
                self.entries.insert(id.clone(), clean(theirs));
                outcome.changed.push(id.clone());
            }
            // Edited here, deleted there: the edit wins, and goes back up.
            (false, None) => {
                self.entries.insert(id.clone(), Entry { server_rev: item.rev, base: None, ..ours });
            }
            (false, Some(theirs)) if ours.content.same_as(&theirs) => {
                self.entries.insert(id.clone(), clean(theirs));
            }
            (false, Some(theirs)) => match merged(&ours, &theirs) {
                Some(content) if content.same_as(&theirs) => {
                    self.entries.insert(id.clone(), clean(theirs));
                    outcome.changed.push(id.clone());
                }
                Some(content) => {
                    let entry =
                        Entry { server_rev: item.rev, content, deleted: false, dirty: true, base: Some(theirs) };
                    self.entries.insert(id.clone(), entry);
                    outcome.merged.push(id.clone());
                    outcome.changed.push(id.clone());
                }
                None => {
                    let copy_id = crypto::new_id()?;
                    let content = Content { conflict_of: Some(id.clone()), ..ours.content };
                    let copy = Entry { server_rev: 0, content, deleted: false, dirty: true, base: None };
                    self.entries.insert(copy_id.clone(), copy);
                    self.touched.insert(copy_id.clone());
                    self.entries.insert(id.clone(), clean(theirs));
                    outcome.changed.push(id.clone());
                    outcome.conflicts.push(Conflict { id: id.clone(), copy_id });
                }
            },
        }
        Ok(())
    }

    fn encrypt(&self, id: &str, content: &Content) -> Result<String> {
        let plain = serde_json::to_vec(content).map_err(invalid)?;
        crypto::seal_text(&self.key, id.as_bytes(), &plain)
    }

    /// Decrypts a blob as the server holds it (also used to read old revisions).
    pub fn decrypt(&self, id: &str, blob: &str) -> Result<Content> {
        let plain = crypto::open_text(&self.key, id.as_bytes(), blob)?;
        serde_json::from_slice(&plain).map_err(|_| Error::Decrypt)
    }
}

/// Both sides edited: combine them if that takes no choosing.
fn merged(ours: &Entry, theirs: &Content) -> Option<Content> {
    let base = ours.base.as_ref()?;
    if ours.content.kind != theirs.kind || ours.content.conflict_of != theirs.conflict_of {
        return None;
    }
    Some(Content {
        kind: theirs.kind.clone(),
        created_at: ours.content.created_at.min(theirs.created_at),
        updated_at: ours.content.updated_at.max(theirs.updated_at),
        conflict_of: theirs.conflict_of.clone(),
        fields: merge_fields(&base.fields, &ours.content.fields, &theirs.fields)?,
    })
}

fn view(id: &str, entry: &Entry) -> ItemView {
    ItemView { id: id.into(), content: entry.content.clone(), dirty: entry.dirty }
}

fn invalid(e: serde_json::Error) -> Error {
    Error::Invalid(e.to_string())
}

/// A minimal in-memory server with the real server's rules, for tests here
/// and in the crates that build on this one.
#[doc(hidden)]
pub mod testing {
    use crate::protocol::{Accepted, ServerItem, SyncRequest, SyncResponse};
    use std::collections::BTreeMap;

    #[derive(Default, Clone)]
    pub struct MemoryServer {
        pub seq: u64,
        pub items: BTreeMap<String, ServerItem>,
        /// Every version ever accepted, oldest first.
        pub history: Vec<ServerItem>,
    }

    impl MemoryServer {
        pub fn sync(&mut self, request: &SyncRequest) -> SyncResponse {
            let mut response = SyncResponse {
                items: self.items.values().filter(|i| i.rev > request.since).cloned().collect(),
                ..Default::default()
            };
            for change in &request.changes {
                let current = self.items.get(&change.id);
                if current.map_or(0, |i| i.rev) == change.base_rev {
                    self.seq += 1;
                    let item = ServerItem {
                        id: change.id.clone(),
                        rev: self.seq,
                        deleted: change.deleted,
                        blob: change.blob.clone(),
                    };
                    self.history.push(item.clone());
                    self.items.insert(change.id.clone(), item);
                    response.accepted.push(Accepted { id: change.id.clone(), rev: self.seq });
                } else {
                    response.conflicts.push(current.cloned().unwrap_or(ServerItem {
                        id: change.id.clone(),
                        rev: 0,
                        deleted: true,
                        blob: String::new(),
                    }));
                }
            }
            response.cursor = self.seq;
            response
        }
    }
}

#[cfg(test)]
mod tests {
    use super::testing::MemoryServer;
    use super::*;
    use serde_json::json;

    const KEY: Key = [7; 32];

    fn text(s: &str) -> Fields {
        json!({ "text": s }).as_object().unwrap().clone()
    }

    fn text_of(replica: &Replica, id: &str) -> String {
        replica.get(id).unwrap().content.fields["text"].as_str().unwrap().to_string()
    }

    fn sync(replica: &mut Replica, server: &mut MemoryServer) -> SyncOutcome {
        let request = replica.begin_sync().unwrap();
        let response = server.sync(&request);
        replica.finish_sync(&response).unwrap()
    }

    /// Syncs until nothing is left to send.
    fn settle(replica: &mut Replica, server: &mut MemoryServer) -> SyncOutcome {
        let mut total = sync(replica, server);
        while total.more_to_push {
            let next = sync(replica, server);
            total.more_to_push = next.more_to_push;
            total.conflicts.extend(next.conflicts);
            total.merged.extend(next.merged);
        }
        total
    }

    fn all_texts(replica: &Replica) -> Vec<String> {
        let mut texts: Vec<String> =
            replica.list().iter().map(|i| i.content.fields["text"].as_str().unwrap().to_string()).collect();
        texts.sort();
        texts
    }

    #[test]
    fn a_note_travels_between_devices() {
        let (mut server, mut a, mut b) = (MemoryServer::default(), Replica::new(KEY), Replica::new(KEY));
        let id = a.create("note", text("hello"), 1).unwrap();
        assert_eq!(a.unsent(), 1);
        assert_eq!(sync(&mut a, &mut server).pushed, 1);
        assert_eq!(a.unsent(), 0);
        assert_eq!(sync(&mut b, &mut server).changed, vec![id.clone()]);
        assert_eq!(text_of(&b, &id), "hello");

        b.update(&id, text("hello world"), 2).unwrap();
        sync(&mut b, &mut server);
        sync(&mut a, &mut server);
        assert_eq!(text_of(&a, &id), "hello world");
    }

    #[test]
    fn the_server_only_sees_ciphertext() {
        let (mut server, mut a) = (MemoryServer::default(), Replica::new(KEY));
        a.create("note", text("a very secret sentence"), 1).unwrap();
        sync(&mut a, &mut server);
        let stored = serde_json::to_string(&server.items).unwrap();
        assert!(!stored.contains("secret") && !stored.contains("note"));
    }

    #[test]
    fn edits_to_different_lines_merge() {
        let (mut server, mut a, mut b) = (MemoryServer::default(), Replica::new(KEY), Replica::new(KEY));
        let id = a.create("note", text("one\ntwo\nthree\nfour\nfive\n"), 1).unwrap();
        sync(&mut a, &mut server);
        sync(&mut b, &mut server);

        a.update(&id, text("ONE\ntwo\nthree\nfour\nfive\n"), 2).unwrap();
        b.update(&id, text("one\ntwo\nthree\nfour\nFIVE\n"), 3).unwrap();
        sync(&mut a, &mut server);
        let outcome = settle(&mut b, &mut server);
        assert_eq!(outcome.merged, vec![id.clone()]);
        assert!(outcome.conflicts.is_empty());
        sync(&mut a, &mut server);
        for replica in [&a, &b] {
            assert_eq!(text_of(replica, &id), "ONE\ntwo\nthree\nfour\nFIVE\n");
            assert_eq!(replica.list().len(), 1);
        }
    }

    #[test]
    fn colliding_edits_keep_both_versions() {
        let (mut server, mut a, mut b) = (MemoryServer::default(), Replica::new(KEY), Replica::new(KEY));
        let id = a.create("note", text("shopping: milk"), 1).unwrap();
        sync(&mut a, &mut server);
        sync(&mut b, &mut server);

        a.update(&id, text("shopping: milk, eggs"), 2).unwrap();
        b.update(&id, text("shopping: bread"), 3).unwrap();
        sync(&mut a, &mut server);
        let outcome = settle(&mut b, &mut server);
        assert_eq!(outcome.conflicts.len(), 1);
        let copy_id = &outcome.conflicts[0].copy_id;
        assert_eq!(text_of(&b, &id), "shopping: milk, eggs");
        assert_eq!(text_of(&b, copy_id), "shopping: bread");
        assert_eq!(b.get(copy_id).unwrap().content.conflict_of, Some(id.clone()));

        sync(&mut a, &mut server);
        assert_eq!(all_texts(&a), all_texts(&b));
        assert_eq!(all_texts(&a), vec!["shopping: bread", "shopping: milk, eggs"]);
    }

    #[test]
    fn an_edit_beats_a_deletion_made_elsewhere() {
        let (mut server, mut a, mut b) = (MemoryServer::default(), Replica::new(KEY), Replica::new(KEY));
        let id = a.create("note", text("keep me"), 1).unwrap();
        sync(&mut a, &mut server);
        sync(&mut b, &mut server);

        // Deleted on A first, edited on B.
        a.delete(&id, 2).unwrap();
        b.update(&id, text("keep me, edited"), 3).unwrap();
        sync(&mut a, &mut server);
        settle(&mut b, &mut server);
        sync(&mut a, &mut server);
        assert_eq!(text_of(&a, &id), "keep me, edited");
        assert_eq!(text_of(&b, &id), "keep me, edited");

        // Edited on A first, deleted on B.
        a.update(&id, text("edited again"), 4).unwrap();
        b.delete(&id, 5).unwrap();
        sync(&mut a, &mut server);
        settle(&mut b, &mut server);
        assert_eq!(text_of(&b, &id), "edited again");
    }

    #[test]
    fn deleting_on_both_devices_is_not_a_conflict() {
        let (mut server, mut a, mut b) = (MemoryServer::default(), Replica::new(KEY), Replica::new(KEY));
        let id = a.create("note", text("x"), 1).unwrap();
        sync(&mut a, &mut server);
        sync(&mut b, &mut server);
        a.delete(&id, 2).unwrap();
        b.delete(&id, 2).unwrap();
        sync(&mut a, &mut server);
        let outcome = settle(&mut b, &mut server);
        assert!(outcome.conflicts.is_empty());
        assert!(a.list().is_empty() && b.list().is_empty());
        assert_eq!(b.unsent(), 0);
    }

    #[test]
    fn a_lost_response_does_not_create_a_conflict() {
        let (mut server, mut a) = (MemoryServer::default(), Replica::new(KEY));
        let id = a.create("note", text("v1"), 1).unwrap();
        sync(&mut a, &mut server);
        a.update(&id, text("v2"), 2).unwrap();

        // The server applies the change, but the answer never arrives.
        let request = a.begin_sync().unwrap();
        server.sync(&request);
        a.abort_sync();
        assert_eq!(a.unsent(), 1);

        let outcome = settle(&mut a, &mut server);
        assert!(outcome.conflicts.is_empty());
        assert_eq!(a.unsent(), 0);
        assert_eq!(a.list().len(), 1);
        assert_eq!(text_of(&a, &id), "v2");
    }

    #[test]
    fn an_edit_made_during_a_sync_is_sent_by_the_next_one() {
        let (mut server, mut a, mut b) = (MemoryServer::default(), Replica::new(KEY), Replica::new(KEY));
        let id = a.create("note", text("v1"), 1).unwrap();
        let request = a.begin_sync().unwrap();
        a.update(&id, text("v2"), 2).unwrap();
        let outcome = a.finish_sync(&server.sync(&request)).unwrap();
        assert!(outcome.more_to_push);
        assert_eq!(text_of(&a, &id), "v2");
        sync(&mut a, &mut server);
        sync(&mut b, &mut server);
        assert_eq!(text_of(&b, &id), "v2");
    }

    #[test]
    fn an_unsynced_item_can_be_deleted_without_a_trace() {
        let (mut server, mut a) = (MemoryServer::default(), Replica::new(KEY));
        let id = a.create("note", text("draft"), 1).unwrap();
        a.delete(&id, 2).unwrap();
        assert_eq!(a.unsent(), 0);
        sync(&mut a, &mut server);
        assert!(server.items.is_empty());
    }

    #[test]
    fn the_replica_survives_being_stored_and_reloaded() {
        let (mut server, mut a) = (MemoryServer::default(), Replica::new(KEY));
        let synced = a.create("note", text("synced"), 1).unwrap();
        sync(&mut a, &mut server);
        let unsent = a.create("note", text("unsent"), 2).unwrap();
        a.update(&synced, text("synced, then edited"), 3).unwrap();

        let mut disk: BTreeMap<String, String> = BTreeMap::new();
        for op in a.drain_persist().unwrap() {
            match op.value {
                Some(value) => disk.insert(op.key, value),
                None => disk.remove(&op.key),
            };
        }
        assert!(a.drain_persist().unwrap().is_empty());
        assert!(!serde_json::to_string(&disk).unwrap().contains("synced"), "stored encrypted");

        let mut reloaded = Replica::load(KEY, disk.iter().map(|(k, v)| (k.as_str(), v.as_str()))).unwrap();
        assert_eq!(reloaded.unsent(), 2);
        assert_eq!(text_of(&reloaded, &unsent), "unsent");
        let outcome = settle(&mut reloaded, &mut server);
        assert!(outcome.conflicts.is_empty());
        assert_eq!(server.items.len(), 2);
        assert!(Replica::load([8; 32], disk.iter().map(|(k, v)| (k.as_str(), v.as_str()))).is_err());
    }

    #[test]
    fn a_crash_after_the_server_accepted_is_harmless() {
        // The device stores its state, syncs, and loses power before storing
        // the result: it restarts from the earlier state.
        let (mut server, mut a) = (MemoryServer::default(), Replica::new(KEY));
        let id = a.create("note", text("v1"), 1).unwrap();
        let ops = a.drain_persist().unwrap();
        sync(&mut a, &mut server);

        let records: Vec<(String, String)> = ops.into_iter().map(|op| (op.key, op.value.unwrap())).collect();
        let mut restarted = Replica::load(KEY, records.iter().map(|(k, v)| (k.as_str(), v.as_str()))).unwrap();
        let outcome = settle(&mut restarted, &mut server);
        assert!(outcome.conflicts.is_empty());
        assert_eq!(restarted.list().len(), 1);
        assert_eq!(text_of(&restarted, &id), "v1");
        assert_eq!(restarted.unsent(), 0);
    }

    #[test]
    fn an_undecryptable_item_is_reported_and_left_alone() {
        let (mut server, mut a, mut stranger) = (MemoryServer::default(), Replica::new(KEY), Replica::new([9; 32]));
        a.create("note", text("mine"), 1).unwrap();
        sync(&mut a, &mut server);
        let outcome = sync(&mut stranger, &mut server);
        assert_eq!(outcome.unreadable.len(), 1);
        assert!(stranger.list().is_empty());
    }

    #[test]
    fn a_server_restored_from_an_old_backup_is_noticed() {
        let (mut server, mut a) = (MemoryServer::default(), Replica::new(KEY));
        a.create("note", text("one"), 1).unwrap();
        sync(&mut a, &mut server);
        let backup = server.clone();
        a.create("note", text("two"), 2).unwrap();
        sync(&mut a, &mut server);

        let mut server = backup;
        let outcome = sync(&mut a, &mut server);
        assert!(outcome.server_rolled_back);
        assert_eq!(a.list().len(), 2, "nothing removed locally");
        let outcome = settle(&mut a, &mut server);
        assert!(outcome.conflicts.is_empty());
        assert_eq!(server.items.len(), 2, "the server has everything again");
        assert_eq!((a.list().len(), a.unsent()), (2, 0));
    }
}
