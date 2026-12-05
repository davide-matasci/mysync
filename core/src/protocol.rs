//! What clients and the server say to each other (JSON over HTTPS).

use crate::crypto::KdfParams;
use serde::{Deserialize, Serialize};

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct RegisterRequest {
    pub username: String,
    pub kdf: KdfParams,
    pub auth_key: String,
    pub wrapped_master_key: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct LoginRequest {
    pub username: String,
    pub auth_key: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct LoginResponse {
    pub token: String,
    pub wrapped_master_key: String,
}

/// One item as the server holds it: an id, a revision number and a blob it
/// cannot read. `rev` is the account-wide sequence number of the change that
/// produced this version.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct ServerItem {
    pub id: String,
    pub rev: u64,
    pub deleted: bool,
    pub blob: String,
}

/// A change a client wants to make. The server applies it only if the item is
/// still at `base_rev` (0 for an item it has never seen); otherwise somebody
/// else changed it first and the change comes back as a conflict.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Change {
    pub id: String,
    pub base_rev: u64,
    pub deleted: bool,
    pub blob: String,
}

#[derive(Debug, Clone, Default, Serialize, Deserialize)]
pub struct SyncRequest {
    /// The cursor from the previous response; 0 the first time.
    pub since: u64,
    pub changes: Vec<Change>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Accepted {
    pub id: String,
    pub rev: u64,
}

#[derive(Debug, Clone, Default, Serialize, Deserialize)]
pub struct SyncResponse {
    /// Changes that were applied, with their new revision.
    pub accepted: Vec<Accepted>,
    /// Changes that were refused, with the server's current version.
    pub conflicts: Vec<ServerItem>,
    /// Everything that changed since `since`, other than `accepted`.
    pub items: Vec<ServerItem>,
    /// Pass this as `since` next time.
    pub cursor: u64,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct Revision {
    pub rev: u64,
    pub deleted: bool,
    pub blob: String,
    /// Milliseconds since 1970, by the server's clock.
    pub created_at: i64,
}
