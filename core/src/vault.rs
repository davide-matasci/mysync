//! The password vault: logins kept beside the notes.
//!
//! A login is an encrypted item like a note, of its own kind, so the notes
//! apps never see one and the vault never sees a note. What a login is, how a
//! password is made up, what an authenticator would show and how another
//! password manager's file is read are decided here, once.

use crate::crypto;
use crate::import::Summary;
use crate::merge::Fields;
use crate::notes::TRASHED;
use crate::replica::{Content, ItemView};
use crate::{Error, Replica, Result};
use hmac::{Hmac, Mac};
use serde::{Deserialize, Serialize};
use serde_json::Value;

const KIND: &str = "login";

#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Login {
    pub id: String,
    /// What the user called it; may be empty.
    pub name: String,
    /// What to show as its name.
    pub title: String,
    pub username: String,
    pub password: String,
    /// The address as typed.
    pub url: String,
    /// The site's name, taken from the address: `example.org`.
    pub host: String,
    /// The address to open in a browser, when there is one that can be.
    pub link: Option<String>,
    /// The key for one-time codes, or the `otpauth://` address that carries it.
    pub totp: String,
    pub notes: String,
    pub created_at: i64,
    pub updated_at: i64,
    /// Set on a conflict copy: the id of the login it collided with.
    pub conflict_of: Option<String>,
    /// Not yet on the server.
    pub unsent: bool,
    /// Set while the login is in the bin: when it was put there.
    pub trashed_at: Option<i64>,
}

/// The site's name in an address: no scheme, no path, no `www.`.
fn host_of(url: &str) -> String {
    let rest = url.split_once("://").map_or(url, |(_, rest)| rest);
    let host = rest.split(['/', '?', '#']).next().unwrap_or_default();
    let host = host.rsplit_once('@').map_or(host, |(_, host)| host);
    host.strip_prefix("www.").unwrap_or(host).to_lowercase()
}

/// Only web addresses are opened; one typed without a scheme is taken as https.
fn link_of(url: &str) -> Option<String> {
    let lower = url.to_lowercase();
    if url.is_empty() || url.chars().any(char::is_whitespace) {
        None
    } else if lower.starts_with("https://") || lower.starts_with("http://") {
        Some(url.into())
    } else if url.contains(':')
        && !url.split(':').nth(1).is_some_and(|port| port.starts_with(|c: char| c.is_ascii_digit()))
    {
        None
    } else {
        Some(format!("https://{url}"))
    }
}

impl Login {
    pub fn read(id: &str, content: &Content, unsent: bool) -> Login {
        let string = |name: &str| content.fields.get(name).and_then(Value::as_str).unwrap_or_default().to_string();
        let name = string("name");
        let url = string("url");
        let username = string("username");
        let host = host_of(&url);
        let title = [name.trim(), host.as_str(), username.as_str()]
            .into_iter()
            .find(|text| !text.is_empty())
            .unwrap_or("Untitled")
            .to_string();
        Login {
            id: id.into(),
            title,
            link: link_of(&url),
            host,
            name,
            username,
            password: string("password"),
            url,
            totp: string("totp"),
            notes: string("notes"),
            created_at: content.created_at,
            updated_at: content.updated_at,
            conflict_of: content.conflict_of.clone(),
            unsent,
            trashed_at: content.fields.get(TRASHED).and_then(Value::as_i64),
        }
    }

    fn of(item: &ItemView) -> Login {
        Login::read(&item.id, &item.content, item.dirty)
    }

    fn is_blank(&self) -> bool {
        [&self.name, &self.username, &self.password, &self.url, &self.totp, &self.notes]
            .iter()
            .all(|text| text.trim().is_empty())
    }

    /// Whether every word of a search is somewhere in the login. The password
    /// is not searched: typing part of one must not show which login has it.
    fn has(&self, words: &[String]) -> bool {
        let all = format!("{}\n{}\n{}\n{}", self.name, self.username, self.url, self.notes).to_lowercase();
        words.iter().all(|word| all.contains(word))
    }
}

/// What a person fills in for a login.
#[derive(Debug, Clone, Default, PartialEq, Eq, Deserialize)]
#[serde(default)]
pub struct Typed {
    pub name: String,
    pub username: String,
    pub password: String,
    pub url: String,
    pub totp: String,
    pub notes: String,
}

impl Typed {
    /// Tidied, as it is stored. The password stays exactly as typed.
    fn fields(&self) -> Result<[(&'static str, String); 6]> {
        let totp = self.totp.trim();
        if !totp.is_empty() && Totp::parse(totp).is_none() {
            return Err(Error::Refused(
                "the key for one-time codes cannot be read: it is letters and the digits 2 to 7, or an address that starts with otpauth://".into(),
            ));
        }
        Ok([
            ("name", self.name.trim().into()),
            ("username", self.username.trim().into()),
            ("password", self.password.clone()),
            ("url", self.url.trim().into()),
            ("totp", totp.into()),
            ("notes", self.notes.trim_end().into()),
        ])
    }

    /// What tells one login from another when a file is imported twice.
    fn same_as(&self, login: &Login) -> bool {
        self.name.trim() == login.name
            && self.username.trim() == login.username
            && self.password == login.password
            && self.url.trim() == login.url
    }
}

impl Replica {
    fn every_login(&self) -> impl Iterator<Item = Login> {
        self.list().into_iter().filter(|item| item.content.kind == KIND).map(|item| Login::of(&item))
    }

    /// Every login that is not in the bin, by name.
    pub fn logins(&self) -> Vec<Login> {
        let mut logins: Vec<Login> = self.every_login().filter(|login| login.trashed_at.is_none()).collect();
        logins.sort_by(|a, b| {
            (a.title.to_lowercase(), &a.username, &a.id).cmp(&(b.title.to_lowercase(), &b.username, &b.id))
        });
        logins
    }

    /// The logins in the bin, the most recently binned first.
    pub fn login_bin(&self) -> Vec<Login> {
        let mut logins: Vec<Login> = self.every_login().filter(|login| login.trashed_at.is_some()).collect();
        logins.sort_by_key(|login| std::cmp::Reverse(login.trashed_at));
        logins
    }

    pub fn login(&self, id: &str) -> Option<Login> {
        self.get(id).filter(|item| item.content.kind == KIND).map(|item| Login::of(&item))
    }

    /// The logins a search finds: those with every word of it in their name,
    /// username, address or notes. An empty search finds them all.
    pub fn find_logins(&self, text: &str) -> Vec<Login> {
        let words: Vec<String> = text.split_whitespace().map(str::to_lowercase).collect();
        self.logins().into_iter().filter(|login| login.has(&words)).collect()
    }

    /// Writes a login: a new one without `id`, else that one changed. Fields
    /// a later version of an app may have added are kept. Says which login it is.
    pub fn save_login(&mut self, id: Option<&str>, typed: &Typed, now: i64) -> Result<String> {
        let mut fields = match id {
            Some(id) => {
                self.get(id).filter(|item| item.content.kind == KIND).ok_or(Error::NotFound(id.into()))?.content.fields
            }
            None => Fields::new(),
        };
        for (name, value) in typed.fields()? {
            fields.insert(name.into(), value.into());
        }
        match id {
            Some(id) => self.update(id, fields, now).map(|_| id.to_string()),
            None => self.create(KIND, fields, now),
        }
    }

    /// Deleting a login puts it in the bin, on every device; it stays there
    /// until it is restored or the bin is emptied. One with nothing in it goes at once.
    /// Makes a login what it was in an earlier version, given as what was
    /// filled in then. That is one more change: the versions in between
    /// stay in the history.
    pub fn revert_login(&mut self, id: &str, version: &Typed, now: i64) -> Result<()> {
        self.login(id).ok_or_else(|| Error::NotFound(id.into()))?;
        self.save_login(Some(id), version, now).map(|_| ())
    }

    /// What to tell the user of the vault about a sync; empty when nothing.
    /// Only what touched a login is the vault's to say.
    pub fn login_sync_notice(&self, outcome: &crate::SyncOutcome) -> String {
        let login = |id: &String| self.login(id).is_some();
        if outcome.conflicts.iter().any(|c| login(&c.id) || login(&c.copy_id)) {
            "A login was changed on two devices at once. Both versions were kept; look for “Conflict copy”.".into()
        } else if outcome.refused.iter().any(login) {
            "The server offered a deletion or an older version of a login that did not come from your devices. Your version was kept.".into()
        } else {
            crate::notes::rolled_back_notice(outcome)
        }
    }

    pub fn trash_login(&mut self, id: &str, now: i64) -> Result<()> {
        let item = self.get(id).filter(|item| item.content.kind == KIND).ok_or(Error::NotFound(id.into()))?;
        if Login::of(&item).is_blank() {
            return self.delete(id, now);
        }
        let mut fields = item.content.fields;
        fields.insert(TRASHED.into(), now.into());
        self.update(id, fields, now).map(|_| ())
    }

    /// Takes a login back out of the bin.
    pub fn restore_login(&mut self, id: &str, now: i64) -> Result<()> {
        let mut fields =
            self.get(id).filter(|item| item.content.kind == KIND).ok_or(Error::NotFound(id.into()))?.content.fields;
        fields.remove(TRASHED);
        self.update(id, fields, now).map(|_| ())
    }

    /// Deletes the logins in the bin for good; the only way a login with
    /// something in it is ever deleted. Notes in the bin are not touched.
    pub fn empty_login_bin(&mut self, now: i64) -> Result<usize> {
        let bin = self.login_bin();
        for login in &bin {
            self.delete(&login.id, now)?;
        }
        Ok(bin.len())
    }

    fn fresh<'a>(&self, file: &'a LoginFile) -> Vec<&'a Typed> {
        let here: Vec<Login> = self.every_login().collect();
        let mut fresh: Vec<&Typed> = Vec::new();
        for login in &file.logins {
            if !here.iter().any(|known| login.same_as(known)) && !fresh.contains(&login) {
                fresh.push(login);
            }
        }
        fresh
    }

    /// What importing the file would do, in words.
    pub fn login_import_summary(&self, file: &LoginFile) -> Summary {
        let fresh = self.fresh(file).len();
        let logins = |n| count(n, "login", "logins");
        let known = file.logins.len() - fresh;
        let facts = [
            (known, format!("{} already here and will be left alone.", count(known, "is", "are"))),
            (
                file.skipped,
                format!(
                    "{} not a login (a card, an identity, a note) and will be skipped.",
                    count(file.skipped, "entry is", "entries are")
                ),
            ),
            (
                file.bad_keys,
                format!(
                    "{} a key for one-time codes that cannot be read; the key is kept in the login's notes.",
                    count(file.bad_keys, "login has", "logins have")
                ),
            ),
        ];
        Summary {
            headline: format!("{} in this file.", logins(file.logins.len())),
            facts: facts.into_iter().filter(|(n, _)| *n > 0).map(|(_, fact)| fact).collect(),
            fresh,
            action: if fresh > 0 { format!("Import {}", logins(fresh)) } else { "Nothing new to import".into() },
        }
    }

    /// Brings in the logins of the file that are not here yet; says how many.
    /// A login that is here already, in the bin or not, is left alone, so the
    /// same file can be imported twice.
    pub fn import_logins(&mut self, file: &LoginFile, now: i64) -> Result<usize> {
        let fresh: Vec<Typed> = self.fresh(file).into_iter().cloned().collect();
        for login in &fresh {
            self.save_login(None, login, now)?;
        }
        Ok(fresh.len())
    }

    /// Every login that is not in the bin as a CSV file, in the columns
    /// Bitwarden uses, which most password managers read. Nothing in it is encrypted.
    pub fn export_logins_csv(&self) -> String {
        let mut file = String::from(
            "folder,favorite,type,name,notes,fields,reprompt,login_uri,login_username,login_password,login_totp\n",
        );
        for login in self.logins() {
            let row = [
                "",
                "",
                "login",
                &login.name,
                &login.notes,
                "",
                "",
                &login.url,
                &login.username,
                &login.password,
                &login.totp,
            ];
            file.push_str(&row.map(csv_cell).join(","));
            file.push('\n');
        }
        file
    }
}

/// "1 login", "3 logins".
fn count(n: usize, one: &str, many: &str) -> String {
    format!("{n} {}", if n == 1 { one } else { many })
}

fn csv_cell(text: &str) -> String {
    if text.contains([',', '"', '\n', '\r']) || text.trim() != text {
        format!("\"{}\"", text.replace('"', "\"\""))
    } else {
        text.into()
    }
}

/// What changed between two versions of a login, in words.
pub fn what_changed(deleted: bool, login: Option<&Login>, older: Option<Option<&Login>>) -> String {
    let Some(login) = login else {
        return if deleted { "Deleted" } else { "Cannot be read" }.into();
    };
    let older = match older {
        None => return "Created".into(),
        Some(None) => return "Restored".into(),
        Some(Some(older)) => older,
    };
    let pairs = [
        ("name", &login.name, &older.name),
        ("username", &login.username, &older.username),
        ("password", &login.password, &older.password),
        ("website", &login.url, &older.url),
        ("one-time code key", &login.totp, &older.totp),
        ("notes", &login.notes, &older.notes),
    ];
    let mut parts: Vec<&str> = pairs.iter().filter(|(_, new, old)| new != old).map(|(name, ..)| *name).collect();
    if login.trashed_at.is_some() != older.trashed_at.is_some() {
        parts.push(if login.trashed_at.is_some() { "put in the bin" } else { "taken out of the bin" });
    }
    if parts.is_empty() {
        "No visible change".into()
    } else {
        format!("Changed: {}", parts.join(", "))
    }
}

// ---- Making up passwords ----

const LOWER: &str = "abcdefghijklmnopqrstuvwxyz";
const UPPER: &str = "ABCDEFGHIJKLMNOPQRSTUVWXYZ";
const DIGITS: &str = "0123456789";
const SYMBOLS: &str = "!@#$%^&*-_=+?";

/// How a password is made up. Small letters are always in it.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Deserialize)]
#[serde(default)]
pub struct PasswordOptions {
    pub length: usize,
    pub upper: bool,
    pub digits: bool,
    pub symbols: bool,
}

impl Default for PasswordOptions {
    fn default() -> Self {
        PasswordOptions { length: 20, upper: true, digits: true, symbols: true }
    }
}

/// A number below `below`, every one as likely as any other.
fn random_below(below: usize) -> Result<usize> {
    let below = below as u32;
    // Numbers from the uneven top of the range are thrown away.
    let limit = u32::MAX - u32::MAX % below;
    loop {
        let n = u32::from_be_bytes(crypto::random_bytes::<4>()?);
        if n < limit {
            return Ok((n % below) as usize);
        }
    }
}

/// A random password of 8 to 128 characters, with at least one character of
/// every kind that was asked for.
pub fn generate_password(options: &PasswordOptions) -> Result<String> {
    let mut kinds = vec![LOWER];
    for (wanted, kind) in [(options.upper, UPPER), (options.digits, DIGITS), (options.symbols, SYMBOLS)] {
        if wanted {
            kinds.push(kind);
        }
    }
    let all: Vec<char> = kinds.concat().chars().collect();
    let length = options.length.clamp(8, 128);
    loop {
        let mut password = String::with_capacity(length);
        for _ in 0..length {
            password.push(all[random_below(all.len())?]);
        }
        // Trying again until every kind is there keeps every such password as likely as any other.
        if kinds.iter().all(|kind| password.chars().any(|c| kind.contains(c))) {
            return Ok(password);
        }
    }
}

// ---- One-time codes ----

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Hash {
    Sha1,
    Sha256,
    Sha512,
}

/// What an authenticator app keeps for one account (RFC 6238).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Totp {
    secret: Vec<u8>,
    digits: u32,
    period: u64,
    hash: Hash,
}

/// The code to type now, and for how long it is good.
#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Code {
    pub code: String,
    pub seconds_left: u64,
    pub period: u64,
}

/// Base32 as authenticator keys are written: any case, with or without
/// spaces, dashes and padding.
fn base32(text: &str) -> Option<Vec<u8>> {
    let mut out = Vec::new();
    let (mut bits, mut held) = (0u32, 0u32);
    for c in text.chars().filter(|c| !c.is_whitespace() && *c != '-' && *c != '=') {
        let value = match c.to_ascii_uppercase() {
            c @ 'A'..='Z' => c as u32 - 'A' as u32,
            c @ '2'..='7' => c as u32 - '2' as u32 + 26,
            _ => return None,
        };
        held = (held << 5) | value;
        bits += 5;
        if bits >= 8 {
            bits -= 8;
            out.push((held >> bits) as u8);
            held &= (1 << bits) - 1;
        }
    }
    (!out.is_empty()).then_some(out)
}

fn percent_decode(text: &str) -> String {
    let bytes = text.as_bytes();
    let mut out = Vec::with_capacity(bytes.len());
    let mut at = 0;
    while at < bytes.len() {
        let hex = (bytes[at] == b'%').then(|| text.get(at + 1..at + 3)).flatten();
        match hex.and_then(|hex| u8::from_str_radix(hex, 16).ok()) {
            Some(byte) => {
                out.push(byte);
                at += 3;
            }
            None => {
                out.push(bytes[at]);
                at += 1;
            }
        }
    }
    String::from_utf8_lossy(&out).into_owned()
}

impl Totp {
    /// Reads a key as typed, or the `otpauth://totp/…` address a QR code holds.
    pub fn parse(text: &str) -> Option<Totp> {
        let text = text.trim();
        let mut totp = Totp { secret: Vec::new(), digits: 6, period: 30, hash: Hash::Sha1 };
        let Some(rest) = text.strip_prefix("otpauth://") else {
            totp.secret = base32(text)?;
            return Some(totp);
        };
        let (path, query) = rest.split_once('?')?;
        if !path.to_lowercase().starts_with("totp") {
            return None;
        }
        for pair in query.split('&') {
            let (name, value) = pair.split_once('=').unwrap_or((pair, ""));
            let value = percent_decode(value);
            match name.to_lowercase().as_str() {
                "secret" => totp.secret = base32(&value)?,
                "digits" => totp.digits = value.parse().ok().filter(|digits| (6..=8).contains(digits))?,
                "period" => totp.period = value.parse().ok().filter(|period| (1..=3600).contains(period))?,
                "algorithm" => {
                    totp.hash = match value.to_uppercase().as_str() {
                        "SHA1" => Hash::Sha1,
                        "SHA256" => Hash::Sha256,
                        "SHA512" => Hash::Sha512,
                        _ => return None,
                    }
                }
                _ => {}
            }
        }
        (!totp.secret.is_empty()).then_some(totp)
    }

    /// `now` is milliseconds since 1970.
    pub fn code(&self, now: i64) -> Code {
        let seconds = (now.max(0) / 1000) as u64;
        let counter = (seconds / self.period).to_be_bytes();
        fn mac<M: Mac + hmac::digest::KeyInit>(secret: &[u8], counter: &[u8]) -> Vec<u8> {
            let mut mac = <M as Mac>::new_from_slice(secret).expect("any length of key");
            mac.update(counter);
            mac.finalize().into_bytes().to_vec()
        }
        let hash = match self.hash {
            Hash::Sha1 => mac::<Hmac<sha1::Sha1>>(&self.secret, &counter),
            Hash::Sha256 => mac::<Hmac<sha2::Sha256>>(&self.secret, &counter),
            Hash::Sha512 => mac::<Hmac<sha2::Sha512>>(&self.secret, &counter),
        };
        let at = (hash[hash.len() - 1] & 0x0f) as usize;
        let number = u32::from_be_bytes([hash[at] & 0x7f, hash[at + 1], hash[at + 2], hash[at + 3]]);
        Code {
            code: format!("{:0width$}", number % 10u32.pow(self.digits), width = self.digits as usize),
            seconds_left: self.period - seconds % self.period,
            period: self.period,
        }
    }
}

/// The one-time code for a login's key right now; nothing when it has no key
/// or the key cannot be read.
pub fn totp_code(key: &str, now: i64) -> Option<Code> {
    Totp::parse(key).map(|totp| totp.code(now))
}

// ---- Reading another password manager's file ----

/// The logins of a file, read but not yet imported.
#[derive(Debug, Default)]
pub struct LoginFile {
    logins: Vec<Typed>,
    /// Entries that are not logins.
    skipped: usize,
    /// Logins whose key for one-time codes could not be read.
    bad_keys: usize,
}

fn not_logins() -> Error {
    Error::Import(
        "this is not a file of logins: choose the unencrypted .json or .csv export of Bitwarden, or the .csv export of 1Password, Chrome, Firefox or Safari".into(),
    )
}

/// Reads the file the user chose: Bitwarden's JSON, or a CSV with a line of
/// column names as Bitwarden, 1Password and the browsers write it.
pub fn read_logins(file: &[u8]) -> Result<LoginFile> {
    let text = std::str::from_utf8(file).map_err(|_| not_logins())?;
    let text = text.trim_start_matches('\u{feff}');
    let mut read = if text.trim_start().starts_with('{') { read_bitwarden(text)? } else { read_csv(text)? };
    for login in &mut read.logins {
        // A key that cannot be read must not be lost, and must not stop the import.
        if !login.totp.trim().is_empty() && Totp::parse(&login.totp).is_none() {
            let key = std::mem::take(&mut login.totp);
            login.notes = format!("{}\n\nKey for one-time codes, as it was in the file: {}", login.notes, key.trim());
            login.notes = login.notes.trim().into();
            read.bad_keys += 1;
        }
    }
    Ok(read)
}

fn read_bitwarden(text: &str) -> Result<LoginFile> {
    let root: Value = serde_json::from_str(text).map_err(|_| not_logins())?;
    if root.get("encrypted").and_then(Value::as_bool) == Some(true) {
        return Err(Error::Import(
            "this export is encrypted; in Bitwarden, export again with the file format “.json” and not “.json (Encrypted)”".into(),
        ));
    }
    let items = root.get("items").and_then(Value::as_array).ok_or_else(not_logins)?;
    let mut file = LoginFile::default();
    for item in items {
        let string = |value: Option<&Value>| value.and_then(Value::as_str).unwrap_or_default().to_string();
        let Some(login) = item.get("login").filter(|login| login.is_object()) else {
            file.skipped += 1;
            continue;
        };
        let mut addresses =
            login.get("uris").and_then(Value::as_array).into_iter().flatten().map(|uri| string(uri.get("uri")));
        let mut notes = string(item.get("notes"));
        let url = addresses.next().unwrap_or_default();
        // A login has one address here; the others are kept in its notes.
        for other in addresses.filter(|other| !other.is_empty()) {
            notes = format!("{notes}\n{other}");
        }
        // So are the fields a person added by hand.
        for field in item.get("fields").and_then(Value::as_array).into_iter().flatten() {
            notes = format!("{notes}\n{}: {}", string(field.get("name")), string(field.get("value")));
        }
        file.logins.push(Typed {
            name: string(item.get("name")),
            username: string(login.get("username")),
            password: string(login.get("password")),
            url,
            totp: string(login.get("totp")),
            notes: notes.trim().into(),
        });
    }
    Ok(file)
}

/// The rows of a CSV file; a cell in quotes may hold commas, quotes and line ends.
fn csv_rows(text: &str) -> Vec<Vec<String>> {
    let mut rows = Vec::new();
    let mut row = Vec::new();
    let mut cell = String::new();
    let mut quoted = false;
    let mut letters = text.chars().peekable();
    while let Some(c) = letters.next() {
        match c {
            '"' if quoted && letters.peek() == Some(&'"') => {
                letters.next();
                cell.push('"');
            }
            '"' if quoted => quoted = false,
            '"' if cell.is_empty() => quoted = true,
            ',' if !quoted => row.push(std::mem::take(&mut cell)),
            '\r' if !quoted => {}
            '\n' if !quoted => {
                row.push(std::mem::take(&mut cell));
                rows.push(std::mem::take(&mut row));
            }
            c => cell.push(c),
        }
    }
    if !cell.is_empty() || !row.is_empty() {
        row.push(cell);
        rows.push(row);
    }
    rows.retain(|row| row.iter().any(|cell| !cell.trim().is_empty()));
    rows
}

fn read_csv(text: &str) -> Result<LoginFile> {
    let mut rows = csv_rows(text).into_iter();
    let names: Vec<String> =
        rows.next().ok_or_else(not_logins)?.iter().map(|name| name.trim().to_lowercase()).collect();
    let column = |wanted: &[&str]| names.iter().position(|name| wanted.contains(&name.as_str()));
    let password = column(&["password", "login_password"]).ok_or_else(not_logins)?;
    let name = column(&["name", "title"]);
    let username = column(&["username", "login_username", "login name"]);
    let url = column(&["url", "login_uri", "website", "urls"]);
    let totp = column(&["totp", "login_totp", "otpauth", "otp"]);
    let notes = column(&["notes", "note", "extra"]);
    let kind = column(&["type"]);
    let mut file = LoginFile::default();
    for row in rows {
        let cell = |at: Option<usize>| at.and_then(|at| row.get(at)).cloned().unwrap_or_default();
        // Bitwarden's file also lists secure notes; other files have no such column.
        if kind.is_some() && !matches!(cell(kind).trim().to_lowercase().as_str(), "login" | "") {
            file.skipped += 1;
            continue;
        }
        file.logins.push(Typed {
            name: cell(name),
            username: cell(username),
            password: cell(Some(password)),
            url: cell(url),
            totp: cell(totp),
            notes: cell(notes),
        });
    }
    Ok(file)
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    fn replica() -> Replica {
        Replica::load(crypto::generate_key().unwrap(), std::iter::empty()).unwrap()
    }

    fn typed(name: &str, username: &str, password: &str, url: &str) -> Typed {
        Typed {
            name: name.into(),
            username: username.into(),
            password: password.into(),
            url: url.into(),
            ..Typed::default()
        }
    }

    #[test]
    fn each_app_says_only_what_is_its_own_about_a_sync() {
        use crate::replica::Conflict;
        use crate::SyncOutcome;
        let mut replica = replica();
        let note = replica.create_note("A note", "x", &[], 1).unwrap();
        let login = replica.save_login(None, &typed("Bank", "me", "pw", ""), 1).unwrap();
        let said = |outcome: SyncOutcome| (replica.note_sync_notice(&outcome), replica.login_sync_notice(&outcome));
        let conflict = |id: &String| SyncOutcome {
            conflicts: vec![Conflict { id: id.clone(), copy_id: id.clone() }],
            ..SyncOutcome::default()
        };

        assert_eq!(said(SyncOutcome::default()), (String::new(), String::new()));
        let (notes, logins) = said(conflict(&note));
        assert!(notes.starts_with("A note was changed on two devices") && logins.is_empty());
        let (notes, logins) = said(conflict(&login));
        assert!(notes.is_empty() && logins.starts_with("A login was changed on two devices"));
        let (notes, logins) = said(SyncOutcome { refused: vec![note.clone(), login.clone()], ..Default::default() });
        assert!(notes.contains("of a note that") && logins.contains("of a login that"));
        let (notes, logins) = said(SyncOutcome { server_rolled_back: true, ..Default::default() });
        assert!(notes == logins && notes.starts_with("The server had lost recent changes"));

        // A login goes back to an earlier version; nothing else can be "reverted".
        replica.revert_login(&login, &typed("Bank", "me", "older", ""), 2).unwrap();
        assert_eq!(replica.login(&login).unwrap().password, "older");
        assert!(replica.revert_login(&note, &typed("Bank", "me", "older", ""), 3).is_err());
    }

    #[test]
    fn logins_and_notes_do_not_see_each_other() {
        let mut replica = replica();
        let note =
            replica.create("note", json!({ "title": "A note", "text": "x" }).as_object().unwrap().clone(), 1).unwrap();
        let login =
            replica.save_login(None, &typed("Bank", "me", " s3cret ", "https://www.bank.example/login"), 2).unwrap();
        assert_eq!(replica.notes().iter().map(|note| note.id.as_str()).collect::<Vec<_>>(), [note.as_str()]);
        assert_eq!(replica.logins().iter().map(|login| login.id.as_str()).collect::<Vec<_>>(), [login.as_str()]);
        assert!(replica.login(&note).is_none());
        assert!(replica.trash_login(&note, 3).is_err());
        let read = replica.login(&login).unwrap();
        assert_eq!(
            (read.password.as_str(), read.host.as_str()),
            (" s3cret ", "bank.example"),
            "the password is kept as typed"
        );
        // Each bin is emptied on its own.
        replica.trash(&note, 4).unwrap();
        replica.trash_login(&login, 4).unwrap();
        assert!(replica.logins().is_empty());
        assert_eq!(replica.empty_bin(5).unwrap(), 1);
        assert_eq!(replica.login_bin().len(), 1);
        replica.restore_login(&login, 6).unwrap();
        assert_eq!(replica.logins().len(), 1);
        replica.trash_login(&login, 7).unwrap();
        assert_eq!(replica.empty_login_bin(8).unwrap(), 1);
        assert!(replica.login(&login).is_none());
    }

    #[test]
    fn a_login_is_named_and_found() {
        let mut replica = replica();
        replica.save_login(None, &typed("", "ann@example.org", "a", "shop.example/account"), 1).unwrap();
        replica.save_login(None, &typed("Bank", "ann", "b", "https://bank.example"), 1).unwrap();
        replica.save_login(None, &typed("", "", "wifi-password", ""), 1).unwrap();
        let logins = replica.logins();
        assert_eq!(
            logins.iter().map(|login| login.title.as_str()).collect::<Vec<_>>(),
            ["Bank", "shop.example", "Untitled"]
        );
        assert_eq!(logins[1].link.as_deref(), Some("https://shop.example/account"));
        assert_eq!(logins[2].link, None);
        assert_eq!(link_of("javascript:alert(1)"), None);
        assert_eq!(link_of("localhost:8080/x").as_deref(), Some("https://localhost:8080/x"));
        assert_eq!(replica.find_logins("ANN shop").len(), 1);
        assert_eq!(replica.find_logins("ann").len(), 2);
        assert_eq!(replica.find_logins("wifi").len(), 0, "passwords are not searched");
        assert_eq!(replica.find_logins("  ").len(), 3);
    }

    #[test]
    fn saving_keeps_what_it_does_not_know_and_refuses_a_bad_key() {
        let mut replica = replica();
        let id =
            replica.create(KIND, json!({ "name": "Old", "later": "kept" }).as_object().unwrap().clone(), 1).unwrap();
        replica.save_login(Some(&id), &typed("New", "u", "p", ""), 2).unwrap();
        assert_eq!(replica.get(&id).unwrap().content.fields["later"], json!("kept"));
        assert_eq!(replica.login(&id).unwrap().name, "New");
        let bad = Typed { totp: "not a key!".into(), ..typed("New", "u", "p", "") };
        assert!(replica.save_login(Some(&id), &bad, 3).is_err());
        // A login with nothing in it is not kept in the bin.
        let blank = replica.save_login(None, &Typed::default(), 4).unwrap();
        replica.trash_login(&blank, 5).unwrap();
        assert!(replica.login_bin().is_empty());
    }

    #[test]
    fn passwords_are_made_as_asked() {
        let all = generate_password(&PasswordOptions::default()).unwrap();
        assert_eq!(all.chars().count(), 20);
        for kind in [LOWER, UPPER, DIGITS, SYMBOLS] {
            assert!(all.chars().any(|c| kind.contains(c)), "{all} has one of {kind}");
        }
        let plain =
            generate_password(&PasswordOptions { length: 3, upper: false, digits: false, symbols: false }).unwrap();
        assert_eq!(plain.chars().count(), 8, "never shorter than 8");
        assert!(plain.chars().all(|c| LOWER.contains(c)));
        assert_ne!(all, generate_password(&PasswordOptions::default()).unwrap());
    }

    #[test]
    fn one_time_codes_are_the_standard_ones() {
        // The test values of RFC 6238; the key is "12345678901234567890".
        let key = "GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ";
        assert_eq!(totp_code(key, 59_000).unwrap(), Code { code: "287082".into(), seconds_left: 1, period: 30 });
        assert_eq!(totp_code("gezd gnbv gy3t qojq gezd gnbv gy3t qojq", 1_111_111_109_000).unwrap().code, "081804");
        let address =
            format!("otpauth://totp/Example:ann%40example.org?secret={key}&issuer=Example&digits=8&period=30");
        assert_eq!(totp_code(&address, 1_234_567_890_000).unwrap().code, "89005924");
        let sha256 =
            "otpauth://totp/x?secret=GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQGEZA&algorithm=SHA256&digits=8";
        assert_eq!(totp_code(sha256, 59_000).unwrap().code, "46119246");
        assert_eq!(totp_code("", 0), None);
        assert_eq!(totp_code("otpauth://hotp/x?secret=GEZDGNBV", 0), None);
        assert_eq!(totp_code("18 not base32", 0), None);
    }

    #[test]
    fn bitwarden_json_is_read() {
        let file = json!({ "encrypted": false, "items": [
            { "type": 1, "name": "Bank", "notes": "ask for Ann", "fields": [{ "name": "PIN", "value": "1234" }],
              "login": { "username": "ann", "password": "p,\"w", "totp": "GEZDGNBV", "uris": [{ "uri": "https://bank.example" }, { "uri": "https://old.bank.example" }] } },
            { "type": 2, "name": "A secure note", "notes": "x" },
            { "type": 1, "name": "Odd key", "login": { "username": "u", "password": "p", "totp": "steam://x" } },
        ] });
        let file = read_logins(file.to_string().as_bytes()).unwrap();
        assert_eq!((file.logins.len(), file.skipped, file.bad_keys), (2, 1, 1));
        assert_eq!(file.logins[0].notes, "ask for Ann\nhttps://old.bank.example\nPIN: 1234");
        assert!(file.logins[1].totp.is_empty() && file.logins[1].notes.ends_with("steam://x"));
        let encrypted = json!({ "encrypted": true, "items": [] }).to_string();
        assert!(read_logins(encrypted.as_bytes()).unwrap_err().to_string().contains("encrypted"));
    }

    #[test]
    fn csv_files_are_read_and_an_export_comes_back_the_same() {
        let chrome = "\u{feff}name,url,username,password,note\r\nShop,https://shop.example,ann,\"a \"\"quoted\"\", one\",\"two\nlines\"\r\n";
        let file = read_logins(chrome.as_bytes()).unwrap();
        assert_eq!(
            file.logins,
            [Typed { notes: "two\nlines".into(), ..typed("Shop", "ann", "a \"quoted\", one", "https://shop.example") }]
        );
        let one_password = "Title,Url,Username,Password,OTPAuth,Favorite,Archived,Tags,Notes\nMail,mail.example,ann,pw,otpauth://totp/x?secret=GEZDGNBV,false,false,,hello\n";
        let file = read_logins(one_password.as_bytes()).unwrap();
        assert_eq!((file.logins[0].name.as_str(), file.logins[0].notes.as_str()), ("Mail", "hello"));
        assert!(read_logins(b"title,text\nA note,hello\n").is_err(), "no password column");
        assert!(read_logins(&[0xff, 0xfe, 0x00]).is_err());

        let mut replica = replica();
        assert_eq!(replica.login_import_summary(&file).action, "Import 1 login");
        assert_eq!(replica.import_logins(&file, 5).unwrap(), 1);
        assert_eq!(replica.import_logins(&file, 6).unwrap(), 0, "the same file twice adds nothing");
        replica
            .save_login(
                None,
                &Typed { notes: " kept, \"as is\"\nline two".into(), ..typed("Bank", "me", " p ", "") },
                7,
            )
            .unwrap();
        let exported = replica.export_logins_csv();
        let mut other = self::replica();
        let back = read_logins(exported.as_bytes()).unwrap();
        assert_eq!(other.import_logins(&back, 8).unwrap(), 2);
        let plain = |replica: &Replica| -> Vec<_> {
            replica.logins().into_iter().map(|l| (l.name, l.username, l.password, l.url, l.totp, l.notes)).collect()
        };
        assert_eq!(plain(&other), plain(&replica));
        assert_eq!(replica.login_import_summary(&back).facts, ["2 are already here and will be left alone."]);
    }

    #[test]
    fn versions_say_what_changed() {
        let mut replica = replica();
        let id = replica.save_login(None, &typed("Bank", "ann", "one", ""), 1).unwrap();
        let first = replica.login(&id).unwrap();
        replica.save_login(Some(&id), &typed("Bank", "ann", "two", "bank.example"), 2).unwrap();
        let second = replica.login(&id).unwrap();
        assert_eq!(what_changed(false, Some(&second), Some(Some(&first))), "Changed: password, website");
        assert_eq!(what_changed(false, Some(&first), None), "Created");
        assert_eq!(what_changed(true, None, Some(Some(&first))), "Deleted");
    }
}
