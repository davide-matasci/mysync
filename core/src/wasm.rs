//! The interface the browser app uses. Structured values cross the boundary
//! as JSON text, which keeps this layer thin and the same shape as the
//! bindings for native apps will have.

use crate::client;
use crate::crypto;
use crate::merge::Fields;
use crate::notes::{self, Query};
use crate::tables;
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

fn fail(failure: client::Failure) -> JsError {
    // The app reads the failure back out of the message (see api.js).
    JsError::new(&json!({ "failure": failure }).to_string())
}

fn answer(json: &str) -> JsResult<client::Response> {
    Ok(serde_json::from_str(json)?)
}

fn sent<T: Serialize>(result: client::Result<T>) -> JsResult<String> {
    to_json(&result.map_err(fail)?)
}

/// Tidies what was typed as the server's address.
#[wasm_bindgen]
pub fn server_url(text: &str) -> String {
    client::server_url(text)
}

#[wasm_bindgen]
pub fn registration_request(server: &str) -> JsResult<String> {
    to_json(&client::registration_request(server))
}

#[wasm_bindgen]
pub fn registration_open(response: &str) -> JsResult<bool> {
    Ok(client::registration_open(&answer(response)?))
}

#[wasm_bindgen]
pub fn register_request(server: &str, username: &str, password: &str) -> JsResult<String> {
    sent(client::register_request(server, username, password))
}

/// What is wrong with a password about to be set; nothing when it will do.
#[wasm_bindgen]
pub fn new_password_problem(password: &str, repeat: &str) -> Option<String> {
    client::new_password_problem(password, repeat)
}

/// What a Standard Notes backup holds, read but not yet imported.
#[wasm_bindgen]
pub struct Backup(crate::import::Backup);

/// Reads the backup file the user chose: the text file or the zip around it.
#[wasm_bindgen]
pub fn read_backup(file: &[u8], now: f64) -> JsResult<Backup> {
    crate::import::read_backup(file, now as i64).map(Backup).map_err(|error| fail(error.into()))
}

/// Fails, with the reason, unless the answer is a good one.
#[wasm_bindgen]
pub fn check(response: &str) -> JsResult<()> {
    answer(response)?.ok().map(|_| ()).map_err(fail)
}

#[wasm_bindgen]
pub struct SignIn(client::SignIn);

#[wasm_bindgen]
impl SignIn {
    #[wasm_bindgen(constructor)]
    pub fn new(server: &str, username: &str) -> SignIn {
        SignIn(client::SignIn::new(server, username))
    }

    pub fn params_request(&self) -> JsResult<String> {
        to_json(&self.0.params_request())
    }

    pub fn login_request(&mut self, password: &str, code: &str, params: &str) -> JsResult<String> {
        sent(self.0.login_request(password, code, &answer(params)?))
    }

    /// The session, for the app to keep.
    pub fn session(&self, login: &str) -> JsResult<String> {
        sent(self.0.session(&answer(login)?))
    }
}

#[wasm_bindgen]
pub struct Session(client::Session);

#[wasm_bindgen]
impl Session {
    #[wasm_bindgen(constructor)]
    pub fn new(session_json: &str) -> JsResult<Session> {
        Ok(Session(serde_json::from_str(session_json)?))
    }

    pub fn sync_request(&self, replica: &mut Replica) -> JsResult<String> {
        sent(self.0.sync_request(&mut replica.0))
    }

    pub fn finish_sync(&self, replica: &mut Replica, response: &str) -> JsResult<String> {
        sent(self.0.finish_sync(&mut replica.0, &answer(response)?))
    }

    pub fn logout_request(&self) -> JsResult<String> {
        to_json(&self.0.logout_request())
    }

    pub fn history_request(&self, id: &str) -> JsResult<String> {
        to_json(&self.0.history_request(id))
    }

    pub fn history(&self, replica: &Replica, id: &str, response: &str) -> JsResult<String> {
        sent(self.0.history(&replica.0, id, &answer(response)?))
    }

    pub fn password_params_request(&self) -> JsResult<String> {
        to_json(&self.0.password_params_request())
    }

    pub fn password_request(&self, current: &str, new: &str, params: &str) -> JsResult<String> {
        sent(self.0.password_request(current, new, &answer(params)?))
    }

    pub fn account_request(&self) -> JsResult<String> {
        to_json(&self.0.account_request())
    }

    pub fn two_step_on(&self, response: &str) -> JsResult<bool> {
        self.0.two_step_on(&answer(response)?).map_err(fail)
    }

    pub fn two_step_setup_request(&self) -> JsResult<String> {
        sent(self.0.two_step_setup_request())
    }

    pub fn two_step_setup(&self, response: &str) -> JsResult<String> {
        sent(self.0.two_step_setup(&answer(response)?))
    }

    pub fn two_step_enable_request(&self, code: &str) -> JsResult<String> {
        sent(self.0.two_step_enable_request(code))
    }

    pub fn two_step_disable_request(&self, code: &str) -> JsResult<String> {
        sent(self.0.two_step_disable_request(code))
    }
}

/// The tables in a note's text, for the editor to line up (see tables.rs).
#[wasm_bindgen]
pub fn table_layout(text: &str) -> JsResult<String> {
    to_json(&tables::layout(text))
}

/// The text of a new table, and of a new row.
#[wasm_bindgen]
pub fn table_skeleton(columns: u32) -> String {
    tables::skeleton(columns as usize)
}

#[wasm_bindgen]
pub fn table_row(columns: u32) -> String {
    tables::empty_row(columns as usize)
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

    pub fn bin(&self) -> JsResult<String> {
        to_json(&self.0.bin())
    }

    pub fn trash(&mut self, id: &str, now: f64) -> JsResult<()> {
        Ok(self.0.trash(id, now as i64)?)
    }

    pub fn restore(&mut self, id: &str, now: f64) -> JsResult<()> {
        Ok(self.0.restore(id, now as i64)?)
    }

    /// `ids_json` is a list of ids; the answer is how many notes it reached.
    pub fn trash_all(&mut self, ids_json: &str, now: f64) -> JsResult<u32> {
        let ids: Vec<String> = serde_json::from_str(ids_json)?;
        Ok(self.0.trash_all(&ids, now as i64)? as u32)
    }

    pub fn restore_all(&mut self, ids_json: &str, now: f64) -> JsResult<u32> {
        let ids: Vec<String> = serde_json::from_str(ids_json)?;
        Ok(self.0.restore_all(&ids, now as i64)? as u32)
    }

    /// Adds a tag to the notes, or takes it off them; how many changed.
    pub fn tag_all(&mut self, ids_json: &str, tag: &str, add: bool, now: f64) -> JsResult<u32> {
        let ids: Vec<String> = serde_json::from_str(ids_json)?;
        Ok(self.0.tag_all(&ids, tag, add, now as i64)? as u32)
    }

    pub fn empty_bin(&mut self, now: f64) -> JsResult<u32> {
        Ok(self.0.empty_bin(now as i64)? as u32)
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

    pub fn settings(&self) -> JsResult<String> {
        to_json(&self.0.settings())
    }

    pub fn set_setting(&mut self, name: &str, value_json: &str, now: f64) -> JsResult<()> {
        Ok(self.0.set_setting(name, serde_json::from_str(value_json)?, now as i64)?)
    }

    /// What importing the backup would do, in words: `{ headline, facts, fresh, action }`.
    pub fn import_summary(&self, backup: &Backup) -> JsResult<String> {
        to_json(&self.0.import_summary(&backup.0))
    }

    /// Brings in the notes of the backup that are not here yet; says how many.
    pub fn import_notes(&mut self, backup: &Backup) -> JsResult<u32> {
        Ok(self.0.import_notes(&backup.0)? as u32)
    }

    /// A zip with one Markdown file per note; nothing in it is encrypted.
    pub fn export_zip(&self) -> Vec<u8> {
        self.0.export_zip()
    }

    pub fn linking_to(&self, id: &str) -> JsResult<String> {
        to_json(&self.0.linking_to(id))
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

    pub fn drain_persist(&mut self) -> JsResult<String> {
        to_json(&self.0.drain_persist()?)
    }
}
