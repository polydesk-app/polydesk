//! polydesk-mcp: an MCP server (stdio, JSON-RPC 2.0, one message per line)
//! that lets an AI assistant read this computer's PolyDesk state through the
//! local API (No. 33). Stage 2 of No. 51: read only.
//!
//! The port and token come from PolyDesk's own settings of the user who runs
//! it (`%APPDATA%\PolyDesk\config\PolyDesk_local.toml`), so the token never has
//! to be copied anywhere. POLYDESK_API_PORT, POLYDESK_API_TOKEN and
//! POLYDESK_CONFIG_DIR override them.

use serde_json::{json, Value};
use std::{
    io::{BufRead, Read, Write},
    net::{SocketAddr, TcpStream},
    path::PathBuf,
    time::Duration,
};

const PROTOCOL_VERSION: &str = "2025-06-18";
const DEFAULT_PORT: u16 = 21190;

struct ApiConfig {
    enabled: bool,
    port: u16,
    token: String,
}

fn config_dir() -> Option<PathBuf> {
    if let Ok(dir) = std::env::var("POLYDESK_CONFIG_DIR") {
        return Some(PathBuf::from(dir));
    }
    std::env::var("APPDATA")
        .ok()
        .map(|a| PathBuf::from(a).join("PolyDesk").join("config"))
}

/// Value of `name = 'value'` in a TOML file of plain string options.
fn option(text: &str, name: &str) -> Option<String> {
    text.lines().find_map(|line| {
        let (k, v) = line.split_once('=')?;
        if k.trim() != name {
            return None;
        }
        let v = v.trim();
        if let Some(literal) = v.strip_prefix('\'').and_then(|s| s.strip_suffix('\'')) {
            return Some(literal.to_owned());
        }
        if let Some(basic) = v.strip_prefix('"').and_then(|s| s.strip_suffix('"')) {
            return Some(basic.replace("\\\"", "\"").replace("\\\\", "\\"));
        }
        Some(v.to_owned())
    })
}

/// With PolyDesk's path to its own polydesk-mcp.exe recorded, a copy elsewhere
/// (the launcher Claude Desktop starts) runs that one, so updates to PolyDesk
/// reach the AI assistant without touching its settings. Returns its exit code.
fn run_current() -> Option<i32> {
    if std::env::var_os("POLYDESK_MCP_CHILD").is_some() {
        return None;
    }
    let text = config_dir()
        .and_then(|d| std::fs::read_to_string(d.join("PolyDesk_local.toml")).ok())?;
    let target = PathBuf::from(option(&text, "polydesk-mcp-path")?);
    let me = std::env::current_exe().ok()?;
    let same = match (std::fs::canonicalize(&target), std::fs::canonicalize(&me)) {
        (Ok(a), Ok(b)) => a == b,
        _ => true,
    };
    if same {
        return None;
    }
    let status = std::process::Command::new(&target)
        .env("POLYDESK_MCP_CHILD", "1")
        .stdin(std::process::Stdio::inherit())
        .stdout(std::process::Stdio::inherit())
        .stderr(std::process::Stdio::inherit())
        .status()
        .ok()?;
    Some(status.code().unwrap_or(1))
}

fn parse_config(text: &str) -> ApiConfig {
    ApiConfig {
        enabled: option(text, "polydesk-api").as_deref() == Some("Y"),
        port: option(text, "polydesk-api-port")
            .and_then(|p| p.parse().ok())
            .unwrap_or(DEFAULT_PORT),
        token: option(text, "polydesk-api-token").unwrap_or_default(),
    }
}

fn load_config() -> ApiConfig {
    let text = config_dir()
        .and_then(|d| std::fs::read_to_string(d.join("PolyDesk_local.toml")).ok())
        .unwrap_or_default();
    let mut c = parse_config(&text);
    if let Some(p) = std::env::var("POLYDESK_API_PORT").ok().and_then(|p| p.parse().ok()) {
        c.port = p;
    }
    if let Ok(t) = std::env::var("POLYDESK_API_TOKEN") {
        c.token = t;
        c.enabled = true;
    }
    c
}

/// Requests the local API: GET, or POST with `body`. Returns the status code
/// and body.
fn api_call(port: u16, token: &str, path: &str, body: Option<&Value>) -> Result<(u16, String), String> {
    let addr = SocketAddr::from(([127, 0, 0, 1], port));
    let mut s = TcpStream::connect_timeout(&addr, Duration::from_secs(3))
        .map_err(|e| format!("PolyDesk local API is not reachable on 127.0.0.1:{port} ({e}). Is PolyDesk running with Settings → Tunnels → Local API on?"))?;
    // A new terminal waits for the operator's answer, up to three minutes.
    let wait = if body.is_some() { 200 } else { 10 };
    s.set_read_timeout(Some(Duration::from_secs(wait))).ok();
    // One write: `write!` on a socket sends each piece separately, and a server
    // that reads once would see only "GET ".
    let request = match body {
        None => format!(
            "GET {path} HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {token}\r\nConnection: close\r\n\r\n"
        ),
        Some(b) => {
            let b = b.to_string();
            format!(
                "POST {path} HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {token}\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{b}",
                b.len()
            )
        }
    };
    s.write_all(request.as_bytes()).map_err(|e| e.to_string())?;
    let mut raw = String::new();
    s.read_to_string(&mut raw).map_err(|e| e.to_string())?;
    let (head, body) = raw.split_once("\r\n\r\n").unwrap_or((raw.as_str(), ""));
    let status = head
        .split_whitespace()
        .nth(1)
        .and_then(|c| c.parse().ok())
        .ok_or("bad answer from the local API")?;
    Ok((status, body.to_owned()))
}

type Api<'a> = dyn Fn(&str, Option<&Value>) -> Result<(u16, String), String> + 'a;

struct Tool {
    name: &'static str,
    path: &'static str,
    description: &'static str,
}

// No. 51, stage 3: each terminal needs the operator's permission in PolyDesk.
const TERMINAL_TOOLS: [Tool; 5] = [
    Tool { name: "polydesk_terminal_open", path: "/api/v1/terminal/open", description: "Asks the operator to open a terminal (PowerShell on Windows) on a saved device. The operator sees the request in PolyDesk and allows or declines it; on approval returns a handle and the first output. Arguments: device (ID or address from polydesk_devices), admin (true for an administrator terminal), minutes (how long it may stay open, default 30, at most 240). Waits up to three minutes for the operator." },
    Tool { name: "polydesk_terminal_run", path: "/api/v1/terminal/run", description: "Types a command into an open terminal and presses Enter; returns the output once it goes quiet. Arguments: handle, command, wait_ms (how long to wait for output, default 3000, at most 60000). For long jobs call polydesk_terminal_read afterwards." },
    Tool { name: "polydesk_terminal_read", path: "/api/v1/terminal/read", description: "Returns the terminal output that came since the last call. Arguments: handle, wait_ms (wait for output, default 0, at most 60000)." },
    Tool { name: "polydesk_terminal_close", path: "/api/v1/terminal/close", description: "Closes a terminal opened with polydesk_terminal_open. Argument: handle." },
    Tool { name: "polydesk_terminal_list", path: "/api/v1/terminal/list", description: "Terminals open for the AI assistant now: handle, device, admin, when it expires." },
];

const TOOLS: [Tool; 6] = [
    Tool { name: "polydesk_id", path: "/api/v1/id", description: "This computer's PolyDesk ID." },
    Tool { name: "polydesk_devices", path: "/api/v1/devices", description: "Devices saved in PolyDesk on this computer: ID or address, alias, host name, user, platform." },
    Tool { name: "polydesk_tunnels", path: "/api/v1/tunnels", description: "Saved TCP tunnels (device, target host and port, local port)." },
    Tool { name: "polydesk_sessions", path: "/api/v1/sessions", description: "Incoming sessions connected to this computer right now: who, how they signed in, permissions." },
    Tool { name: "polydesk_journal", path: "/api/v1/journal", description: "Journal of incoming connections to this computer, newest first. Optional argument: limit (default 50, at most 200)." },
    Tool { name: "polydesk_stats", path: "/api/v1/stats", description: "PolyDesk process health: memory, CPU time, handles, threads, counts of frequent events, debug mode (No. 50)." },
];

fn tools_list() -> Value {
    let mut tools: Vec<Value> = TOOLS
        .iter()
        .map(|t| {
            let schema = if t.name == "polydesk_journal" {
                json!({"type": "object", "properties": {"limit": {"type": "integer", "minimum": 1, "maximum": 200}}, "additionalProperties": false})
            } else {
                json!({"type": "object", "properties": {}, "additionalProperties": false})
            };
            json!({
                "name": t.name,
                "description": t.description,
                "inputSchema": schema,
                "annotations": {"readOnlyHint": true, "openWorldHint": false},
            })
        })
        .collect();
    let handle = json!({"type": "integer", "minimum": 1});
    let wait = json!({"type": "integer", "minimum": 0, "maximum": 60000});
    for t in &TERMINAL_TOOLS {
        let (schema, read_only) = match t.name {
            "polydesk_terminal_open" => (
                json!({"type": "object", "properties": {"device": {"type": "string"}, "admin": {"type": "boolean"}, "minutes": {"type": "integer", "minimum": 1, "maximum": 240}}, "required": ["device"], "additionalProperties": false}),
                false,
            ),
            "polydesk_terminal_run" => (
                json!({"type": "object", "properties": {"handle": handle, "command": {"type": "string"}, "wait_ms": wait}, "required": ["handle", "command"], "additionalProperties": false}),
                false,
            ),
            "polydesk_terminal_read" => (
                json!({"type": "object", "properties": {"handle": handle, "wait_ms": wait}, "required": ["handle"], "additionalProperties": false}),
                true,
            ),
            "polydesk_terminal_close" => (
                json!({"type": "object", "properties": {"handle": handle}, "required": ["handle"], "additionalProperties": false}),
                false,
            ),
            _ => (json!({"type": "object", "properties": {}, "additionalProperties": false}), true),
        };
        tools.push(json!({
            "name": t.name,
            "description": t.description,
            "inputSchema": schema,
            "annotations": {"readOnlyHint": read_only, "destructiveHint": !read_only, "openWorldHint": true},
        }));
    }
    json!({ "tools": tools })
}

fn text_result(text: String, is_error: bool) -> Value {
    json!({ "content": [{"type": "text", "text": text}], "isError": is_error })
}

fn call_tool(name: &str, args: &Value, api: &Api) -> Value {
    if let Some(tool) = TERMINAL_TOOLS.iter().find(|t| t.name == name) {
        return match api(tool.path, Some(args)) {
            Ok((200, body)) => text_result(body, false),
            Ok((401, _)) => text_result(
                "The local API refused the token. Turn the local API on in PolyDesk (Settings → Tunnels → Local API); if the token was renewed, restart this MCP server.".to_owned(),
                true,
            ),
            Ok((404, _)) => text_result(
                "This PolyDesk does not have the AI terminal yet: update PolyDesk.".to_owned(),
                true,
            ),
            Ok((_, body)) => text_result(body, true),
            Err(e) => text_result(e, true),
        };
    }
    let Some(tool) = TOOLS.iter().find(|t| t.name == name) else {
        return text_result(format!("unknown tool: {name}"), true);
    };
    match api(tool.path, None) {
        Ok((200, body)) => {
            if tool.name == "polydesk_journal" {
                let limit = args.get("limit").and_then(Value::as_u64).unwrap_or(50).clamp(1, 200) as usize;
                if let Ok(Value::Array(mut list)) = serde_json::from_str::<Value>(&body) {
                    list.truncate(limit);
                    return text_result(Value::Array(list).to_string(), false);
                }
            }
            text_result(body, false)
        }
        Ok((401, _)) => text_result(
            "The local API refused the token. Turn the local API on in PolyDesk (Settings → Tunnels → Local API); if the token was renewed, restart this MCP server.".to_owned(),
            true,
        ),
        Ok((code, body)) => text_result(format!("local API answered {code}: {body}"), true),
        Err(e) => text_result(e, true),
    }
}

fn handle(msg: &Value, api: &Api) -> Option<Value> {
    let id = msg.get("id")?.clone();
    let method = msg.get("method").and_then(Value::as_str).unwrap_or_default();
    let params = msg.get("params").cloned().unwrap_or(Value::Null);
    let result = match method {
        "initialize" => json!({
            "protocolVersion": params.get("protocolVersion").and_then(Value::as_str).unwrap_or(PROTOCOL_VERSION),
            "capabilities": {"tools": {}},
            "serverInfo": {"name": "polydesk", "version": env!("CARGO_PKG_VERSION")},
            "instructions": "PolyDesk on this computer: its ID, saved devices and tunnels, incoming sessions, the connection journal and process health (read only). With the operator's permission for each one, a terminal on a saved device: polydesk_terminal_open, then polydesk_terminal_run and polydesk_terminal_read, and polydesk_terminal_close when done.",
        }),
        "ping" => json!({}),
        "tools/list" => tools_list(),
        "tools/call" => {
            let name = params.get("name").and_then(Value::as_str).unwrap_or_default();
            let args = params.get("arguments").cloned().unwrap_or(json!({}));
            call_tool(name, &args, api)
        }
        _ => {
            return Some(json!({"jsonrpc": "2.0", "id": id, "error": {"code": -32601, "message": format!("method not found: {method}")}}));
        }
    };
    Some(json!({"jsonrpc": "2.0", "id": id, "result": result}))
}

fn main() {
    if let Some(code) = run_current() {
        std::process::exit(code);
    }
    let stdin = std::io::stdin();
    let mut out = std::io::stdout();
    for line in stdin.lock().lines() {
        let Ok(line) = line else { break };
        if line.trim().is_empty() {
            continue;
        }
        let reply = match serde_json::from_str::<Value>(&line) {
            Ok(msg) => {
                let api = |path: &str, body: Option<&Value>| {
                    let c = load_config();
                    if !c.enabled || c.token.is_empty() {
                        return Err("The PolyDesk local API is off. Turn it on in Settings → Tunnels → Local API.".to_owned());
                    }
                    api_call(c.port, &c.token, path, body)
                };
                handle(&msg, &api)
            }
            Err(e) => Some(json!({"jsonrpc": "2.0", "id": null, "error": {"code": -32700, "message": e.to_string()}})),
        };
        if let Some(reply) = reply {
            if writeln!(out, "{reply}").and_then(|_| out.flush()).is_err() {
                break;
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::net::TcpListener;

    #[test]
    fn reads_options_from_polydesk_local_toml() {
        let c = parse_config("[options]\npolydesk-api = 'Y'\npolydesk-api-port = '21191'\npolydesk-api-token = 'abc'\n");
        assert_eq!(option("a = 'C:\\PD\\x.exe'", "a").as_deref(), Some("C:\\PD\\x.exe"));
        assert_eq!(option("a = \"C:\\\\PD\\\\x.exe\"", "a").as_deref(), Some("C:\\PD\\x.exe"));
        assert!(c.enabled);
        assert_eq!(c.port, 21191);
        assert_eq!(c.token, "abc");
        let off = parse_config("");
        assert!(!off.enabled);
        assert_eq!(off.port, DEFAULT_PORT);
    }

    #[test]
    fn lists_read_only_tools_and_answers_initialize() {
        let none = |_: &str, _: Option<&Value>| -> Result<(u16, String), String> { Err("unused".into()) };
        let init = handle(&json!({"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-03-26"}}), &none).unwrap();
        assert_eq!(init["result"]["protocolVersion"], "2025-03-26");
        let list = handle(&json!({"jsonrpc":"2.0","id":2,"method":"tools/list"}), &none).unwrap();
        let tools = list["result"]["tools"].as_array().unwrap();
        assert_eq!(tools.len(), 11);
        assert!(tools[..6].iter().all(|t| t["annotations"]["readOnlyHint"] == true));
        let run = tools.iter().find(|t| t["name"] == "polydesk_terminal_run").unwrap();
        assert_eq!(run["annotations"]["readOnlyHint"], false);
        assert!(handle(&json!({"jsonrpc":"2.0","method":"notifications/initialized"}), &none).is_none());
    }

    #[test]
    fn calls_the_local_api_with_the_token_and_trims_the_journal() {
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let port = listener.local_addr().unwrap().port();
        let server = std::thread::spawn(move || {
            let (mut s, _) = listener.accept().unwrap();
            let mut buf = [0u8; 1024];
            let n = s.read(&mut buf).unwrap();
            let req = String::from_utf8_lossy(&buf[..n]).to_string();
            let body = "[1,2,3,4,5]";
            write!(s, "HTTP/1.1 200 OK\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{body}", body.len()).unwrap();
            req
        });
        let get = |path: &str, body: Option<&Value>| api_call(port, "secret", path, body);
        let r = handle(&json!({"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"polydesk_journal","arguments":{"limit":2}}}), &get).unwrap();
        let req = server.join().unwrap();
        assert!(req.starts_with("GET /api/v1/journal HTTP/1.1"));
        assert!(req.contains("Authorization: Bearer secret"));
        assert_eq!(r["result"]["content"][0]["text"], "[1,2]");
        assert_eq!(r["result"]["isError"], false);
    }

    #[test]
    fn terminal_tools_post_their_arguments() {
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let port = listener.local_addr().unwrap().port();
        let server = std::thread::spawn(move || {
            let (mut s, _) = listener.accept().unwrap();
            let mut buf = [0u8; 2048];
            let n = s.read(&mut buf).unwrap();
            let req = String::from_utf8_lossy(&buf[..n]).to_string();
            let body = r#"{"error":"The operator declined"}"#;
            write!(s, "HTTP/1.1 409 Conflict\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{body}", body.len()).unwrap();
            req
        });
        let api = |path: &str, body: Option<&Value>| api_call(port, "secret", path, body);
        let r = handle(&json!({"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"polydesk_terminal_open","arguments":{"device":"123"}}}), &api).unwrap();
        let req = server.join().unwrap();
        assert!(req.starts_with("POST /api/v1/terminal/open HTTP/1.1"));
        assert!(req.ends_with(r#"{"device":"123"}"#));
        assert_eq!(r["result"]["isError"], true);
        assert!(r["result"]["content"][0]["text"].as_str().unwrap().contains("declined"));
    }
}
