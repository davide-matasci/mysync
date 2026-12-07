//! Reports on the password vault: what looking through every login finds.
//!
//! A report is worked out here, on the device, from logins that are already
//! decrypted; nothing of it is stored or sent. The apps show whatever
//! [`Replica::login_reports`] gives them, so a new report is one more function
//! in this file and one more line in that list.

use crate::vault::Login;
use crate::Replica;
use serde::Serialize;
use std::collections::BTreeMap;

/// One report, ready to show.
#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Report {
    /// Stays the same from one version of the apps to the next: `duplicates`.
    pub id: String,
    pub title: String,
    /// What the report looks for, in a sentence.
    pub about: String,
    /// What it found, in a few words.
    pub summary: String,
    /// Each thing it found; empty when all is well.
    pub groups: Vec<Group>,
}

/// One thing a report found, and the logins it is about.
#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Group {
    pub title: String,
    pub detail: String,
    pub logins: Vec<Login>,
}

impl Replica {
    /// Every report on the logins that are not in the bin.
    pub fn login_reports(&self) -> Vec<Report> {
        // A card or a note has no account and no password to share.
        let logins: Vec<Login> = self.logins().into_iter().filter(|login| login.kind == crate::vault::LOGIN).collect();
        vec![duplicates(&logins)]
    }
}

/// The logins that share a key, when more than one does; in the order of the
/// first login of each.
fn sharing<K: Ord + Clone>(logins: &[Login], key: impl Fn(&Login) -> Option<K>) -> Vec<(K, Vec<&Login>)> {
    let mut places: BTreeMap<K, usize> = BTreeMap::new();
    let mut groups: Vec<(K, Vec<&Login>)> = Vec::new();
    for login in logins {
        let Some(key) = key(login) else { continue };
        let place = *places.entry(key.clone()).or_insert(groups.len());
        if place == groups.len() {
            groups.push((key, Vec::new()));
        }
        groups[place].1.push(login);
    }
    groups.retain(|(_, logins)| logins.len() > 1);
    groups
}

/// Where a login is for and whose it is: the site (or, without one, the
/// name) and what it signs in with (the username, or without one the email
/// or the phone), whatever the capitals. Nothing for a login that
/// has neither site nor name.
fn account(login: &Login) -> Option<(String, String)> {
    let place = if login.host.is_empty() { login.name.trim().to_lowercase() } else { login.host.clone() };
    (!place.is_empty()).then(|| (place, login.account.to_lowercase()))
}

fn count(n: usize, one: &str, many: &str) -> String {
    format!("{n} {}", if n == 1 { one } else { many })
}

/// Logins saved more than once, and passwords more than one login uses.
/// No password is in what it says, only in the logins themselves.
fn duplicates(logins: &[Login]) -> Report {
    let twice = sharing(logins, account);
    let reused: Vec<_> = sharing(logins, |login| (!login.password.is_empty()).then(|| login.password.clone()))
        .into_iter()
        // One login saved twice with one password is said once, above.
        .filter(|(_, logins)| account(logins[0]).is_none() || logins.iter().any(|l| account(l) != account(logins[0])))
        .collect();

    let mut found = Vec::new();
    if !twice.is_empty() {
        found.push(format!("{} saved more than once", count(twice.len(), "login", "logins")));
    }
    if !reused.is_empty() {
        found.push(format!("{} used by more than one login", count(reused.len(), "password", "passwords")));
    }
    let mut groups = Vec::new();
    for ((place, username), logins) in twice {
        let same = logins.iter().all(|login| login.password == logins[0].password);
        groups.push(Group {
            title: if username.is_empty() { place } else { format!("{place} · {username}") },
            detail: format!(
                "Saved {} times, with {}. Keep one and delete the rest.",
                logins.len(),
                if same { "the same password" } else { "different passwords" }
            ),
            logins: logins.into_iter().cloned().collect(),
        });
    }
    for (_, logins) in reused {
        groups.push(Group {
            title: format!("One password, {} logins", logins.len()),
            detail: "These logins share a password: whoever learns it at one of them can try it at the others. Give each its own.".into(),
            logins: logins.into_iter().cloned().collect(),
        });
    }
    Report {
        id: "duplicates".into(),
        title: "Duplicates".into(),
        about: "Logins that are saved more than once, and passwords that more than one login uses.".into(),
        summary: if found.is_empty() { "No duplicates found.".into() } else { format!("{}.", found.join(", ")) },
        groups,
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::crypto;
    use crate::vault::Typed;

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
    fn duplicates_are_found() {
        let mut replica = Replica::load(crypto::generate_key().unwrap(), std::iter::empty()).unwrap();
        let report = |replica: &Replica| replica.login_reports().into_iter().find(|r| r.id == "duplicates").unwrap();
        assert_eq!(report(&replica).summary, "No duplicates found.");

        // The same login twice, once as another password manager wrote it.
        replica.save_login(None, &typed("Bank", "Ann", "one", "https://www.bank.example/login"), 1).unwrap();
        replica.save_login(None, &typed("", "ann", "one", "bank.example"), 1).unwrap();
        // A password three logins share; two of them are one login saved twice.
        replica.save_login(None, &typed("Shop", "ann", "shared", "shop.example"), 1).unwrap();
        replica.save_login(None, &typed("Shop (old)", "ann", "shared", "shop.example"), 1).unwrap();
        replica.save_login(None, &typed("Mail", "ann", "shared", "mail.example"), 1).unwrap();
        // One account by its email alone, saved twice; another by its phone is not the same.
        let by = |email: &str, phone: &str| Typed {
            email: email.into(),
            phone: phone.into(),
            ..typed("", "", "", "news.example")
        };
        replica.save_login(None, &by("Ann@example.org", ""), 1).unwrap();
        replica.save_login(None, &by("ann@example.org", "+41 79 000"), 1).unwrap();
        replica.save_login(None, &by("", "+41 79 000"), 1).unwrap();
        // Nothing to say about these: logins without a password, one of its own, one in the bin.
        replica.save_login(None, &typed("", "", "", "a.example"), 1).unwrap();
        replica.save_login(None, &typed("", "x", "", "b.example"), 1).unwrap();
        replica.save_login(None, &typed("Wifi", "", "own", ""), 1).unwrap();
        let binned = replica.save_login(None, &typed("Gone", "x", "own", "gone.example"), 1).unwrap();
        replica.trash_login(&binned, 2).unwrap();

        let found = report(&replica);
        assert_eq!(found.summary, "3 logins saved more than once, 1 password used by more than one login.");
        let said: Vec<_> = found.groups.iter().map(|g| (g.title.as_str(), g.logins.len())).collect();
        assert_eq!(
            said,
            [
                ("bank.example · ann", 2),
                ("news.example · ann@example.org", 2),
                ("shop.example · ann", 2),
                ("One password, 3 logins", 3)
            ]
        );
        assert!(found.groups[0].detail.contains("the same password"));
        let all =
            serde_json::to_string(&found.groups.iter().map(|g| (&g.title, &g.detail)).collect::<Vec<_>>()).unwrap();
        assert!(!all.contains("shared") && !found.summary.contains("one."), "no password is in the words");

        // A changed password is no longer shared; the login saved twice still is.
        let mail = replica.find_logins("mail")[0].id.clone();
        replica.save_login(Some(&mail), &typed("Mail", "ann", "its own", "mail.example"), 3).unwrap();
        let shop = replica.find_logins("old")[0].id.clone();
        replica.save_login(Some(&shop), &typed("Shop (old)", "ann", "older", "shop.example"), 3).unwrap();
        let found = report(&replica);
        assert_eq!(found.summary, "3 logins saved more than once.");
        assert!(found.groups[2].detail.contains("different passwords"));
    }
}
