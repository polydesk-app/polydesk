//! PolyDesk (No. 33): read-only HTTP API of the operator side for scripts and
//! tools on this computer. It listens on 127.0.0.1 only, needs the token in
//! `Authorization: Bearer <token>` and is off unless enabled in Settings.

use hbb_common::{
    config::{LocalConfig, PeerConfig},
    log,
    rand::{rngs::OsRng, Rng},
};
use std::{
    io::{BufRead, BufReader, Read, Write},
    net::{TcpListener, TcpStream},
    sync::Mutex,
    time::Duration,
};

pub const OPTION_ENABLED: &str = "polydesk-api";
pub const OPTION_PORT: &str = "polydesk-api-port";
pub const OPTION_TOKEN: &str = "polydesk-api-token";
// Path of polydesk-mcp.exe next to the running PolyDesk; the launcher copy that
// Claude Desktop starts runs the one named here (No. 51).
pub const OPTION_MCP_PATH: &str = "polydesk-mcp-path";
const DEFAULT_PORT: u16 = 21190;
const TUNNELS_OPTION: &str = "polydesk-tunnels";

lazy_static::lazy_static! {
    // Port the running listener serves; None when stopped.
    static ref RUNNING: Mutex<Option<u16>> = Mutex::new(None);
}

fn port() -> u16 {
    LocalConfig::get_option(OPTION_PORT)
        .parse()
        .ok()
        .filter(|p| *p > 0)
        .unwrap_or(DEFAULT_PORT)
}

/// The API token, created on first use.
pub fn token() -> String {
    let t = LocalConfig::get_option(OPTION_TOKEN);
    if !t.is_empty() {
        return t;
    }
    new_token()
}

/// Replaces the token; old clients stop working.
pub fn new_token() -> String {
    let t: String = (0..32)
        .map(|_| char::from(b"abcdefghijkmnopqrstuvwxyz23456789"[OsRng.gen_range(0..33)]))
        .collect();
    LocalConfig::set_option(OPTION_TOKEN.to_owned(), t.clone());
    t
}

/// Starts, restarts or stops the listener to match the settings. Called by the
/// main window at start and after the settings change.
pub fn apply() {
    #[cfg(windows)]
    record_mcp_path();
    let want = (LocalConfig::get_option(OPTION_ENABLED) == "Y").then(port);
    let Ok(mut running) = RUNNING.lock() else {
        return;
    };
    if *running == want {
        return;
    }
    // A running listener notices the change and exits.
    *running = None;
    let Some(port) = want else {
        return;
    };
    // A listener just told to stop may hold the port for one more poll.
    let mut bound = TcpListener::bind(("127.0.0.1", port));
    for _ in 0..5 {
        if bound.is_ok() {
            break;
        }
        std::thread::sleep(Duration::from_millis(250));
        bound = TcpListener::bind(("127.0.0.1", port));
    }
    let listener = match bound {
        Ok(l) => l,
        Err(e) => {
            log::error!("PolyDesk API: cannot listen on 127.0.0.1:{port}: {e}");
            return;
        }
    };
    if let Err(e) = listener.set_nonblocking(true) {
        log::error!("PolyDesk API: {e}");
        return;
    }
    *running = Some(port);
    log::info!("PolyDesk API on 127.0.0.1:{port}");
    std::thread::spawn(move || serve(listener, port));
}

fn still_wanted(port: u16) -> bool {
    RUNNING.lock().map(|r| *r == Some(port)).unwrap_or(false)
}

fn serve(listener: TcpListener, port: u16) {
    while still_wanted(port) {
        match listener.accept() {
            Ok((stream, _)) => {
                std::thread::spawn(move || {
                    if let Err(e) = handle(stream) {
                        log::trace!("PolyDesk API request: {e}");
                    }
                });
            }
            Err(e) if e.kind() == std::io::ErrorKind::WouldBlock => {
                std::thread::sleep(Duration::from_millis(200));
            }
            Err(e) => {
                log::warn!("PolyDesk API accept: {e}");
                std::thread::sleep(Duration::from_millis(500));
            }
        }
    }
    log::info!("PolyDesk API on 127.0.0.1:{port} stopped");
}

fn handle(stream: TcpStream) -> std::io::Result<()> {
    stream.set_nonblocking(false)?;
    stream.set_read_timeout(Some(Duration::from_secs(5)))?;
    let mut reader = BufReader::new(stream.try_clone()?);
    let mut first = String::new();
    reader.read_line(&mut first)?;
    let mut auth = String::new();
    let mut length = 0usize;
    loop {
        let mut line = String::new();
        if reader.read_line(&mut line)? == 0 || line.trim().is_empty() {
            break;
        }
        if let Some((k, v)) = line.split_once(':') {
            if k.trim().eq_ignore_ascii_case("authorization") {
                auth = v.trim().to_owned();
            } else if k.trim().eq_ignore_ascii_case("content-length") {
                length = v.trim().parse().unwrap_or(0);
            }
        }
    }
    let mut parts = first.split_whitespace();
    let method = parts.next().unwrap_or_default();
    let path = parts.next().unwrap_or_default();
    // PolyDesk (No. 51): the AI terminal is the only request with a body.
    let (status, body) = match path.strip_prefix("/api/v1/terminal/") {
        Some(op) if method == "POST" && token_matches(&auth) && length <= 64 * 1024 => {
            let mut buf = vec![0u8; length];
            reader.read_exact(&mut buf)?;
            crate::polydesk_ai::request(op, &String::from_utf8_lossy(&buf))
        }
        _ => route(method, path, &auth),
    };
    let mut out = stream;
    write!(
        out,
        "HTTP/1.1 {status}\r\nContent-Type: application/json; charset=utf-8\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{body}",
        body.len()
    )?;
    out.flush()
}

fn route(method: &str, path: &str, auth: &str) -> (&'static str, String) {
    if !token_matches(auth) {
        return ("401 Unauthorized", r#"{"error":"unauthorized"}"#.to_owned());
    }
    if method != "GET" {
        return ("405 Method Not Allowed", r#"{"error":"read only"}"#.to_owned());
    }
    let body = match path.split('?').next().unwrap_or_default() {
        "/api/v1/id" => serde_json::json!({ "id": crate::ui_interface::get_id() }).to_string(),
        "/api/v1/devices" => devices(),
        "/api/v1/tunnels" => {
            let v = LocalConfig::get_option(TUNNELS_OPTION);
            if v.trim().is_empty() {
                "[]".to_owned()
            } else {
                v
            }
        }
        "/api/v1/sessions" => crate::incoming_journal::sessions_json(),
        "/api/v1/journal" => crate::incoming_journal::journal_json(200),
        #[cfg(windows)]
        "/api/v1/stats" => crate::polydesk_diag::stats_json(),
        _ => return ("404 Not Found", r#"{"error":"not found"}"#.to_owned()),
    };
    ("200 OK", body)
}

fn token_matches(auth: &str) -> bool {
    let expected = LocalConfig::get_option(OPTION_TOKEN);
    let given = auth.strip_prefix("Bearer ").unwrap_or_default().trim();
    // Same work for every byte, so the answer time says nothing of the token.
    !expected.is_empty()
        && given.len() == expected.len()
        && given
            .bytes()
            .zip(expected.bytes())
            .fold(0u8, |acc, (a, b)| acc | (a ^ b))
            == 0
}

fn devices() -> String {
    let list: Vec<serde_json::Value> = PeerConfig::peers(None)
        .into_iter()
        .map(|(id, _, p)| {
            serde_json::json!({
                "id": id,
                "alias": p.options.get("alias").cloned().unwrap_or_default(),
                "hostname": p.info.hostname,
                "username": p.info.username,
                "platform": p.info.platform,
            })
        })
        .collect();
    serde_json::Value::Array(list).to_string()
}

/// Remembers where polydesk-mcp.exe of this PolyDesk is.
#[cfg(windows)]
fn record_mcp_path() {
    let Some(path) = std::env::current_exe()
        .ok()
        .and_then(|exe| exe.parent().map(|dir| dir.join("polydesk-mcp.exe")))
        .filter(|p| p.is_file())
    else {
        return;
    };
    let path = path.to_string_lossy().into_owned();
    if LocalConfig::get_option(OPTION_MCP_PATH) != path {
        LocalConfig::set_option(OPTION_MCP_PATH.to_owned(), path);
    }
}

/// Puts the launcher in %LOCALAPPDATA%\PolyDesk and adds it to Claude Desktop's
/// settings, keeping everything else there. Returns the settings file.
#[cfg(windows)]
pub fn connect_claude_desktop() -> Result<String, String> {
    use std::path::PathBuf;
    record_mcp_path();
    let src = LocalConfig::get_option(OPTION_MCP_PATH);
    if src.is_empty() {
        return Err("polydesk-mcp.exe is not next to polydesk.exe".to_owned());
    }
    let env_dir = |name: &str| {
        std::env::var_os(name)
            .map(PathBuf::from)
            .ok_or_else(|| format!("{name} is not set"))
    };
    let dir = env_dir("LOCALAPPDATA")?.join(crate::common::get_app_name());
    std::fs::create_dir_all(&dir).map_err(|e| e.to_string())?;
    let launcher = dir.join("polydesk-mcp.exe");
    // Claude Desktop may be running the launcher now; the one already there
    // starts the current polydesk-mcp.exe anyway.
    if let Err(e) = std::fs::copy(&src, &launcher) {
        if !launcher.is_file() {
            return Err(e.to_string());
        }
    }
    let config = env_dir("APPDATA")?
        .join("Claude")
        .join("claude_desktop_config.json");
    let mut root = match std::fs::read_to_string(&config) {
        Ok(text) if !text.trim().is_empty() => serde_json::from_str::<serde_json::Value>(&text)
            .map_err(|e| format!("{}: {e}", config.display()))?,
        _ => serde_json::json!({}),
    };
    let Some(obj) = root.as_object_mut() else {
        return Err(format!("{}: not a JSON object", config.display()));
    };
    let servers = obj
        .entry("mcpServers")
        .or_insert_with(|| serde_json::json!({}));
    let Some(servers) = servers.as_object_mut() else {
        return Err(format!("{}: mcpServers is not an object", config.display()));
    };
    servers.insert(
        "polydesk".to_owned(),
        serde_json::json!({ "command": launcher.to_string_lossy() }),
    );
    if let Some(parent) = config.parent() {
        std::fs::create_dir_all(parent).map_err(|e| e.to_string())?;
    }
    let text = serde_json::to_string_pretty(&root).map_err(|e| e.to_string())?;
    std::fs::write(&config, text).map_err(|e| e.to_string())?;
    Ok(config.to_string_lossy().into_owned())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn requests_without_the_token_are_refused() {
        LocalConfig::set_option(OPTION_TOKEN.to_owned(), "secret-token".to_owned());
        assert_eq!(route("GET", "/api/v1/tunnels", "").0, "401 Unauthorized");
        assert_eq!(route("GET", "/api/v1/tunnels", "Bearer wrong-token!").0, "401 Unauthorized");
        assert_eq!(route("POST", "/api/v1/tunnels", "Bearer secret-token").0, "405 Method Not Allowed");
        assert_eq!(route("GET", "/nope", "Bearer secret-token").0, "404 Not Found");
    }
}
