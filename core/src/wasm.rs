//! The interface the browser app uses. Structured values cross the boundary
//! as JSON text, which keeps this layer thin and the same shape as the
//! bindings for native apps will have.

use crate::crypto::{self, KdfParams};
use crate::merge::Fields;
use crate::notes::{self, Note, Query};
use crate::protocol::{RegisterRequest, SyncResponse};
use serde::Serialize;
use serde_json::json;
use wasm_bindgen::prelude::*;

type JsResult<T> = Result<T, JsError>;

fn to_json(value: &impl Serialize) -> JsResult<String> {
    Ok(serde_json::to_string(value)?)
}

fn fields(text: &str) -> JsResult<Fields> {
    Ok(serde_json::from_str(text)?)
}

/// Everything needed to create an account: the request for the server, and
/// the new master key for this device to keep.
#[wasm_bindgen]
pub fn new_account(username: &str, password: &str) -> JsResult<String> {
    let kdf = KdfParams::generate()?;
    let keys = crypto::derive_password_keys(password, &kdf)?;
    let master_key = crypto::generate_key()?;
    let request = RegisterRequest {
        username: username.into(),
        kdf,
        auth_key: crypto::encode(&keys.auth_key),
        wrapped_master_key: crypto::wrap_master_key(&keys.wrap_key, &master_key)?,
    };
    to_json(&json!({ "request": request, "master_key": crypto::encode(&master_key) }))
}

/// Stretches the password: `auth_key` goes to the server, `wrap_key` stays.
#[wasm_bindgen]
pub fn sign_in_keys(password: &str, kdf_json: &str) -> JsResult<String> {
    let kdf: KdfParams = serde_json::from_str(kdf_json)?;
    let keys = crypto::derive_password_keys(password, &kdf)?;
    to_json(&json!({ "auth_key": crypto::encode(&keys.auth_key), "wrap_key": crypto::encode(&keys.wrap_key) }))
}

/// What the server needs for a new password; `auth_key`, proving the current
/// one, is added by the caller.
#[wasm_bindgen]
pub fn new_password(password: &str, master_key: &str) -> JsResult<String> {
    let kdf = KdfParams::generate()?;
    let keys = crypto::derive_password_keys(password, &kdf)?;
    let wrapped = crypto::wrap_master_key(&keys.wrap_key, &crypto::decode_key(master_key)?)?;
    to_json(&json!({ "kdf": kdf, "new_auth_key": crypto::encode(&keys.auth_key), "wrapped_master_key": wrapped }))
}

#[wasm_bindgen]
pub fn unwrap_master_key(wrap_key: &str, wrapped: &str) -> JsResult<String> {
    let master = crypto::unwrap_master_key(&crypto::decode_key(wrap_key)?, wrapped)?;
    Ok(crypto::encode(&master))
}

/// Tidies a tag as typed.
#[wasm_bindgen]
pub fn clean_tag(text: &str) -> String {
    notes::clean_tag(text)
}

fn query(json: &str) -> JsResult<Query> {
    Query::parse(json).ok_or_else(|| JsError::new("not a search"))
}

/// A search in words, and whether it says anything yet: `{ description, blank }`.
#[wasm_bindgen]
pub fn describe_query(json: &str) -> JsResult<String> {
    let query = query(json)?;
    to_json(&json!({ "description": query.describe(), "blank": query.is_blank() }))
}

#[wasm_bindgen]
pub struct Replica(crate::Replica);

#[wasm_bindgen]
impl Replica {
    /// `records_json` is what was stored from `drain_persist`: `[[key, value], ...]`.
    #[wasm_bindgen(constructor)]
    pub fn new(master_key: &str, records_json: &str) -> JsResult<Replica> {
        let records: Vec<(String, String)> = serde_json::from_str(records_json)?;
        let key = crypto::decode_key(master_key)?;
        Ok(Replica(crate::Replica::load(key, records.iter().map(|(k, v)| (k.as_str(), v.as_str())))?))
    }

    pub fn list(&self) -> JsResult<String> {
        to_json(&self.0.list())
    }

    pub fn get(&self, id: &str) -> JsResult<Option<String>> {
        self.0.get(id).map(|item| to_json(&item)).transpose()
    }

    pub fn notes(&self) -> JsResult<String> {
        to_json(&self.0.notes())
    }

    pub fn note(&self, id: &str) -> JsResult<Option<String>> {
        self.0.note(id).map(|note| to_json(&note)).transpose()
    }

    /// The ids of the notes a search finds.
    pub fn matching(&self, query_json: &str) -> JsResult<String> {
        to_json(&self.0.matching(&query(query_json)?))
    }

    pub fn tags(&self) -> JsResult<String> {
        to_json(&self.0.tags())
    }

    pub fn views(&self) -> JsResult<String> {
        to_json(&self.0.views())
    }

    pub fn linking_to(&self, id: &str) -> JsResult<String> {
        to_json(&self.0.linking_to(id))
    }

    /// Reads a blob as the server holds it, such as an old revision, as a note.
    pub fn decrypt_note(&self, id: &str, blob: &str) -> JsResult<String> {
        to_json(&Note::read(id, &self.0.decrypt(id, blob)?, false))
    }

    pub fn unsent(&self) -> u32 {
        self.0.unsent() as u32
    }

    pub fn create(&mut self, kind: &str, fields_json: &str, now: f64) -> JsResult<String> {
        Ok(self.0.create(kind, fields(fields_json)?, now as i64)?)
    }

    pub fn update(&mut self, id: &str, fields_json: &str, now: f64) -> JsResult<bool> {
        Ok(self.0.update(id, fields(fields_json)?, now as i64)?)
    }

    pub fn delete(&mut self, id: &str, now: f64) -> JsResult<()> {
        Ok(self.0.delete(id, now as i64)?)
    }

    pub fn begin_sync(&mut self) -> JsResult<String> {
        to_json(&self.0.begin_sync()?)
    }

    pub fn finish_sync(&mut self, response_json: &str) -> JsResult<String> {
        let response: SyncResponse = serde_json::from_str(response_json)?;
        to_json(&self.0.finish_sync(&response)?)
    }

    pub fn abort_sync(&mut self) {
        self.0.abort_sync()
    }

    pub fn drain_persist(&mut self) -> JsResult<String> {
        to_json(&self.0.drain_persist()?)
    }

    /// Reads a blob as the server holds it, such as an old revision.
    pub fn decrypt(&self, id: &str, blob: &str) -> JsResult<String> {
        to_json(&self.0.decrypt(id, blob)?)
    }
}
