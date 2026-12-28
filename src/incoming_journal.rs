//! Incoming sessions for the main window. The connection manager (CM) process
//! knows the connected peers; it keeps a snapshot file of the current sessions,
//! appends to a journal and runs disconnect requests the main window leaves in
//! a command file. Both processes run as the same user, so they share the
//! config folder.

use crate::ui_cm_interface::Client;
use hbb_common::{config::Config, log};
use serde_derive::{Deserialize, Serialize};
use std::{
    collections::HashMap,
    io::Write,
    sync::{Mutex, Once},
};

const SESSIONS_FILE: &str = "incoming_sessions.json";
const JOURNAL_FILE: &str = "incoming_journal.jsonl";
const COMMANDS_FILE: &str = "incoming_commands";
const MAX_JOURNAL_LINES: usize = 1000;
// The CM refreshes the snapshot every 2 s; an older one means it has exited.
const STALE_SECS: i64 = 10;

#[derive(Clone, Default)]
struct Session {
    peer_id: String,
    name: String,
    kind: String,
    login: String,
    since: i64,
    authorized: bool,
}

#[derive(Serialize, Deserialize)]
struct Snapshot {
    updated: i64,
    sessions: Vec<serde_json::Value>,
}

#[derive(Serialize)]
struct JournalEntry<'a> {
    time: i64,
    peer_id: &'a str,
    name: &'a str,
    kind: &'a str,
    login: &'a str,
    event: &'a str,
    duration: i64,
}

lazy_static::lazy_static! {
    static ref LOGINS: Mutex<HashMap<i32, String>> = Default::default();
    static ref SESSIONS: Mutex<HashMap<i32, Session>> = Default::default();
}

fn now() -> i64 {
    chrono::Local::now().timestamp()
}

fn kind_of(c: &Client) -> String {
    if c.is_file_transfer {
        "file".to_owned()
    } else if c.is_view_camera {
        "camera".to_owned()
    } else if c.is_terminal {
        "terminal".to_owned()
    } else if !c.port_forward.is_empty() {
        format!("tunnel:{}", c.port_forward)
    } else {
        "screen".to_owned()
    }
}

/// How the peer signed in, sent by the connection with its login.
pub fn set_login(id: i32, login: String) {
    if let Ok(mut m) = LOGINS.lock() {
        m.insert(id, login);
    }
}

pub fn on_add(c: &Client) {
    let login = LOGINS
        .lock()
        .ok()
        .and_then(|mut m| m.remove(&c.id))
        .unwrap_or_default();
    let s = Session {
        peer_id: c.peer_id.clone(),
        name: c.name.clone(),
        kind: kind_of(c),
        login,
        since: now(),
        authorized: c.authorized,
    };
    if s.authorized {
        append(&s, "connected", 0);
    }
    if let Ok(mut m) = SESSIONS.lock() {
        m.insert(c.id, s);
    }
    start_worker();
}

pub fn on_authorize(id: i32) {
    if let Ok(mut m) = SESSIONS.lock() {
        if let Some(s) = m.get_mut(&id) {
            if !s.authorized {
                s.authorized = true;
                s.since = now();
                if s.login.is_empty() || s.login == "approval" {
                    s.login = "approval".to_owned();
                }
                append(s, "connected", 0);
            }
        }
    }
}

pub fn on_remove(id: i32) {
    let removed = SESSIONS.lock().ok().and_then(|mut m| m.remove(&id));
    if let Some(s) = removed {
        if s.authorized {
            append(&s, "disconnected", now() - s.since);
        } else {
            append(&s, "not accepted", 0);
        }
    }
}

/// PolyDesk (No. 45): an event of an open session, such as a key request.
pub fn note(id: i32, event: &str) {
    let s = SESSIONS.lock().ok().and_then(|m| m.get(&id).cloned());
    if let Some(s) = s {
        append(&s, event, 0);
    }
}

fn append(s: &Session, event: &str, duration: i64) {
    let entry = JournalEntry {
        time: now(),
        peer_id: &s.peer_id,
        name: &s.name,
        kind: &s.kind,
        login: &s.login,
        event,
        duration,
    };
    let Ok(line) = serde_json::to_string(&entry) else {
        return;
    };
    let path = Config::path(JOURNAL_FILE);
    let res = std::fs::OpenOptions::new()
        .create(true)
        .append(true)
        .open(&path)
        .and_then(|mut f| writeln!(f, "{}", line));
    if let Err(e) = res {
        log::warn!("Failed to write the incoming journal: {}", e);
        return;
    }
    trim_journal();
}

fn trim_journal() {
    let path = Config::path(JOURNAL_FILE);
    let Ok(text) = std::fs::read_to_string(&path) else {
        return;
    };
    let lines: Vec<&str> = text.lines().collect();
    if lines.len() > MAX_JOURNAL_LINES + 200 {
        let keep = lines[lines.len() - MAX_JOURNAL_LINES..].join("\n") + "\n";
        if let Err(e) = std::fs::write(&path, keep) {
            log::warn!("Failed to trim the incoming journal: {}", e);
        }
    }
}

fn start_worker() {
    static START: Once = Once::new();
    START.call_once(|| {
        std::thread::spawn(|| loop {
            write_snapshot();
            run_commands();
            std::thread::sleep(std::time::Duration::from_secs(2));
        });
    });
}

fn write_snapshot() {
    let clients: Vec<serde_json::Value> =
        serde_json::from_str(&crate::ui_cm_interface::get_clients_state()).unwrap_or_default();
    let sessions = SESSIONS.lock().map(|m| m.clone()).unwrap_or_default();
    let list = clients
        .into_iter()
        .filter_map(|mut c| {
            let id = c.get("id")?.as_i64()? as i32;
            if c.get("disconnected").and_then(|v| v.as_bool()) == Some(true) {
                return None;
            }
            let s = sessions.get(&id).cloned().unwrap_or_default();
            let obj = c.as_object_mut()?;
            obj.insert("login".to_owned(), s.login.into());
            obj.insert("kind".to_owned(), s.kind.into());
            obj.insert("since".to_owned(), s.since.into());
            Some(c)
        })
        .collect();
    let snapshot = Snapshot {
        updated: now(),
        sessions: list,
    };
    if let Ok(text) = serde_json::to_string(&snapshot) {
        if let Err(e) = std::fs::write(Config::path(SESSIONS_FILE), text) {
            log::warn!("Failed to write incoming sessions: {}", e);
        }
    }
}

fn run_commands() {
    let path = Config::path(COMMANDS_FILE);
    let Ok(text) = std::fs::read_to_string(&path) else {
        return;
    };
    let _ = std::fs::remove_file(&path);
    for id in text.lines().filter_map(|l| l.trim().parse::<i32>().ok()) {
        crate::ui_cm_interface::close(id);
    }
}

// ---------- main window ----------

/// Current incoming sessions as a JSON array; empty when no CM is running.
pub fn sessions_json() -> String {
    let snapshot = std::fs::read_to_string(Config::path(SESSIONS_FILE))
        .ok()
        .and_then(|t| serde_json::from_str::<Snapshot>(&t).ok());
    match snapshot {
        Some(s) if now() - s.updated <= STALE_SECS => {
            serde_json::to_string(&s.sessions).unwrap_or_else(|_| "[]".to_owned())
        }
        _ => "[]".to_owned(),
    }
}

/// The newest journal entries first, as a JSON array.
pub fn journal_json(limit: usize) -> String {
    let text = std::fs::read_to_string(Config::path(JOURNAL_FILE)).unwrap_or_default();
    let lines: Vec<&str> = text
        .lines()
        .rev()
        .filter(|l| !l.trim().is_empty())
        .take(limit)
        .collect();
    format!("[{}]", lines.join(","))
}

pub fn request_close(id: i32) {
    let res = std::fs::OpenOptions::new()
        .create(true)
        .append(true)
        .open(Config::path(COMMANDS_FILE))
        .and_then(|mut f| writeln!(f, "{}", id));
    if let Err(e) = res {
        log::warn!("Failed to request closing incoming session {}: {}", id, e);
    }
}
