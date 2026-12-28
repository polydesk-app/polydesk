//! PolyDesk (No. 51, stage 3): a terminal on a device for an AI assistant on
//! this computer, by the operator's permission.
//!
//! polydesk-mcp asks the local API (`POST /api/v1/terminal/<op>`). The request
//! goes to the main window, which asks the operator for each new terminal,
//! runs it like a terminal tab of its own and answers. Off unless enabled in
//! Settings; every request and answer goes to polydesk_ai.log.

use hbb_common::{
    config::{Config, LocalConfig},
    log,
};
use std::{
    collections::HashMap,
    io::Write,
    sync::{
        atomic::{AtomicU64, Ordering},
        mpsc, Mutex,
    },
    time::Duration,
};

pub const OPTION_ENABLED: &str = "polydesk-ai-terminal";
const OPS: [&str; 5] = ["open", "run", "read", "close", "list"];
// Long enough for the operator to read the request and decide.
const OPEN_WAIT: Duration = Duration::from_secs(180);
const OTHER_WAIT: Duration = Duration::from_secs(90);
const LOG_ENTRY_MAX: usize = 64 * 1024;

lazy_static::lazy_static! {
    static ref PENDING: Mutex<HashMap<u64, mpsc::Sender<String>>> = Default::default();
}
static NEXT: AtomicU64 = AtomicU64::new(1);

/// Answers `POST /api/v1/terminal/<op>` with the JSON `body`.
pub fn request(op: &str, body: &str) -> (&'static str, String) {
    if !OPS.contains(&op) {
        return ("404 Not Found", r#"{"error":"not found"}"#.to_owned());
    }
    if LocalConfig::get_option(OPTION_ENABLED) != "Y" {
        return (
            "403 Forbidden",
            r#"{"error":"The AI terminal is off: PolyDesk → Settings → Tunnels → Local API → Allow the AI assistant to ask for a terminal"}"#
                .to_owned(),
        );
    }
    let args: serde_json::Value = if body.trim().is_empty() {
        serde_json::json!({})
    } else {
        match serde_json::from_str(body) {
            Ok(v) => v,
            Err(e) => {
                return (
                    "400 Bad Request",
                    serde_json::json!({ "error": e.to_string() }).to_string(),
                )
            }
        }
    };
    journal(&format!("> {op} {args}"));
    let req = NEXT.fetch_add(1, Ordering::Relaxed);
    let (tx, rx) = mpsc::channel();
    if let Ok(mut p) = PENDING.lock() {
        p.insert(req, tx);
    }
    let event = serde_json::json!({ "name": "polydesk_ai", "req": req, "op": op, "args": args });
    if crate::flutter::push_global_event(crate::flutter::APP_TYPE_MAIN, event.to_string()).is_none()
    {
        forget(req);
        journal("< the main window is not running");
        return (
            "503 Service Unavailable",
            r#"{"error":"The PolyDesk main window is not running"}"#.to_owned(),
        );
    }
    let wait = if op == "open" { OPEN_WAIT } else { OTHER_WAIT };
    let answer = rx.recv_timeout(wait);
    forget(req);
    match answer {
        Ok(json) => {
            journal(&format!("< {json}"));
            let failed = serde_json::from_str::<serde_json::Value>(&json)
                .map(|v| v.get("error").is_some())
                .unwrap_or(true);
            (if failed { "409 Conflict" } else { "200 OK" }, json)
        }
        Err(_) => {
            journal("< no answer");
            (
                "504 Gateway Timeout",
                r#"{"error":"No answer from PolyDesk in time"}"#.to_owned(),
            )
        }
    }
}

/// The main window's answer to request `req`.
pub fn reply(req: u64, json: String) {
    if let Some(tx) = PENDING.lock().ok().and_then(|mut p| p.remove(&req)) {
        tx.send(json).ok();
    }
}

fn forget(req: u64) {
    if let Ok(mut p) = PENDING.lock() {
        p.remove(&req);
    }
}

fn journal(line: &str) {
    let mut line = line.to_owned();
    if line.len() > LOG_ENTRY_MAX {
        let mut cut = LOG_ENTRY_MAX;
        while !line.is_char_boundary(cut) {
            cut -= 1;
        }
        line.truncate(cut);
        line.push_str(" …");
    }
    let path = Config::log_path().join("polydesk_ai.log");
    let res = std::fs::OpenOptions::new()
        .create(true)
        .append(true)
        .open(&path)
        .and_then(|mut f| {
            writeln!(
                f,
                "{} {line}",
                hbb_common::chrono::Local::now().format("%Y-%m-%d %H:%M:%S")
            )
        });
    if let Err(e) = res {
        log::warn!("AI terminal journal {}: {e}", path.display());
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn refused_unless_enabled_and_for_unknown_ops() {
        LocalConfig::set_option(OPTION_ENABLED.to_owned(), "".to_owned());
        assert_eq!(request("run", "{}").0, "403 Forbidden");
        assert_eq!(request("format-disk", "{}").0, "404 Not Found");
    }
}
