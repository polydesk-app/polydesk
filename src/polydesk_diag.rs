//! Debug mode (No. 50).
//! Always on: a panic or a failed allocation is written to polydesk_crash.log
//! before the process ends (release builds use panic = "abort", which used to
//! leave nothing in the log).
//! With the `polydesk-debug` local option: a line every minute with memory,
//! CPU time, handles, threads and counts of frequent events, and a warning when
//! memory keeps growing. `collect_report` puts logs and settings without
//! secrets in a folder (zip if possible) on the desktop.

use hbb_common::{
    config::{Config, LocalConfig},
    log,
};
use std::{
    alloc::{GlobalAlloc, Layout, System},
    collections::VecDeque,
    path::Path,
    sync::{
        atomic::{AtomicIsize, AtomicU64, Ordering::Relaxed},
        OnceLock,
    },
    time::Duration,
};
use winapi::{
    shared::minwindef::FILETIME,
    um::{
        fileapi::{CreateFileW, WriteFile, OPEN_ALWAYS},
        handleapi::{CloseHandle, INVALID_HANDLE_VALUE},
        processthreadsapi::{
            GetCurrentProcess, GetCurrentProcessId, GetProcessHandleCount, GetProcessTimes,
        },
        psapi::{K32GetProcessMemoryInfo, PROCESS_MEMORY_COUNTERS, PROCESS_MEMORY_COUNTERS_EX},
        tlhelp32::{
            CreateToolhelp32Snapshot, Thread32First, Thread32Next, TH32CS_SNAPTHREAD, THREADENTRY32,
        },
        winnt::{FILE_APPEND_DATA, FILE_ATTRIBUTE_NORMAL, FILE_SHARE_READ, FILE_SHARE_WRITE},
    },
};

pub const OPTION_DEBUG: &str = "polydesk-debug";
const GROWTH_WARN_MB: usize = 300;

static LIVE: AtomicIsize = AtomicIsize::new(0);
static PEAK: AtomicIsize = AtomicIsize::new(0);
// Wide, NUL-terminated path of polydesk_crash.log, set once at start so the
// allocation-failure path does not allocate.
static CRASH_PATH: OnceLock<Vec<u16>> = OnceLock::new();

#[derive(Clone, Copy)]
pub enum Event {
    LoadRecentPeers,
    LoadFavPeers,
    LoadLanPeers,
    QueryOnlines,
}
const EVENT_NAMES: [&str; 4] = [
    "load_recent_peers",
    "load_fav_peers",
    "load_lan_peers",
    "query_onlines",
];
static EVENTS: [AtomicU64; 4] = [
    AtomicU64::new(0),
    AtomicU64::new(0),
    AtomicU64::new(0),
    AtomicU64::new(0),
];

pub fn count(event: Event) {
    EVENTS[event as usize].fetch_add(1, Relaxed);
}

pub struct DiagAlloc;

#[cfg(not(test))]
#[global_allocator]
static ALLOCATOR: DiagAlloc = DiagAlloc;

fn add(delta: isize) {
    let now = LIVE.fetch_add(delta, Relaxed) + delta;
    PEAK.fetch_max(now, Relaxed);
}

fn track(ptr: *mut u8, size: usize) -> *mut u8 {
    if ptr.is_null() {
        allocation_failed(size);
    } else {
        add(size as isize);
    }
    ptr
}

unsafe impl GlobalAlloc for DiagAlloc {
    unsafe fn alloc(&self, layout: Layout) -> *mut u8 {
        track(unsafe { System.alloc(layout) }, layout.size())
    }

    unsafe fn alloc_zeroed(&self, layout: Layout) -> *mut u8 {
        track(unsafe { System.alloc_zeroed(layout) }, layout.size())
    }

    unsafe fn dealloc(&self, ptr: *mut u8, layout: Layout) {
        unsafe { System.dealloc(ptr, layout) };
        add(-(layout.size() as isize));
    }

    unsafe fn realloc(&self, ptr: *mut u8, layout: Layout, new_size: usize) -> *mut u8 {
        let out = unsafe { System.realloc(ptr, layout, new_size) };
        if out.is_null() {
            allocation_failed(new_size);
        } else {
            add(new_size as isize - layout.size() as isize);
        }
        out
    }
}

/// Appends raw bytes to polydesk_crash.log without allocating.
fn write_raw(bytes: &[u8]) {
    let Some(path) = CRASH_PATH.get() else {
        return;
    };
    unsafe {
        let file = CreateFileW(
            path.as_ptr(),
            FILE_APPEND_DATA,
            FILE_SHARE_READ | FILE_SHARE_WRITE,
            std::ptr::null_mut(),
            OPEN_ALWAYS,
            FILE_ATTRIBUTE_NORMAL,
            std::ptr::null_mut(),
        );
        if file == INVALID_HANDLE_VALUE {
            return;
        }
        let mut written = 0;
        WriteFile(
            file,
            bytes.as_ptr() as _,
            bytes.len() as u32,
            &mut written,
            std::ptr::null_mut(),
        );
        CloseHandle(file);
    }
}

struct StackBuf {
    buf: [u8; 192],
    len: usize,
}

impl StackBuf {
    fn push(&mut self, bytes: &[u8]) {
        for &b in bytes {
            if self.len < self.buf.len() {
                self.buf[self.len] = b;
                self.len += 1;
            }
        }
    }

    fn push_num(&mut self, mut n: usize) {
        let mut digits = [0u8; 20];
        let mut i = digits.len();
        loop {
            i -= 1;
            digits[i] = b'0' + (n % 10) as u8;
            n /= 10;
            if n == 0 {
                break;
            }
        }
        self.push(&digits[i..]);
    }
}

fn allocation_failed(size: usize) {
    let mut line = StackBuf {
        buf: [0; 192],
        len: 0,
    };
    line.push(b"\r\npolydesk-diag: ALLOCATION FAILED, size=");
    line.push_num(size);
    line.push(b" bytes, rust_live=");
    line.push_num(LIVE.load(Relaxed).max(0) as usize);
    line.push(b" bytes, rust_peak=");
    line.push_num(PEAK.load(Relaxed).max(0) as usize);
    line.push(b" bytes\r\n");
    write_raw(&line.buf[..line.len]);
}

const MB: usize = 1024 * 1024;

struct Stats {
    private_mb: usize,
    working_set_mb: usize,
    rust_live_kb: usize,
    rust_peak_kb: usize,
    handles: u32,
    threads: usize,
    cpu_seconds: f64,
}

fn thread_count() -> usize {
    unsafe {
        let snap = CreateToolhelp32Snapshot(TH32CS_SNAPTHREAD, 0);
        if snap == INVALID_HANDLE_VALUE {
            return 0;
        }
        let pid = GetCurrentProcessId();
        let mut entry: THREADENTRY32 = std::mem::zeroed();
        entry.dwSize = std::mem::size_of::<THREADENTRY32>() as u32;
        let mut count = 0;
        let mut ok = Thread32First(snap, &mut entry);
        while ok != 0 {
            if entry.th32OwnerProcessID == pid {
                count += 1;
            }
            ok = Thread32Next(snap, &mut entry);
        }
        CloseHandle(snap);
        count
    }
}

fn filetime_seconds(t: &FILETIME) -> f64 {
    (((t.dwHighDateTime as u64) << 32) | t.dwLowDateTime as u64) as f64 / 10_000_000.0
}

fn stats() -> Stats {
    unsafe {
        let process = GetCurrentProcess();
        let mut mem: PROCESS_MEMORY_COUNTERS_EX = std::mem::zeroed();
        mem.cb = std::mem::size_of::<PROCESS_MEMORY_COUNTERS_EX>() as u32;
        K32GetProcessMemoryInfo(
            process,
            &mut mem as *mut PROCESS_MEMORY_COUNTERS_EX as *mut PROCESS_MEMORY_COUNTERS,
            mem.cb,
        );
        let mut handles = 0;
        GetProcessHandleCount(process, &mut handles);
        let mut created: FILETIME = std::mem::zeroed();
        let mut exited: FILETIME = std::mem::zeroed();
        let mut kernel: FILETIME = std::mem::zeroed();
        let mut user: FILETIME = std::mem::zeroed();
        GetProcessTimes(process, &mut created, &mut exited, &mut kernel, &mut user);
        Stats {
            private_mb: mem.PrivateUsage / MB,
            working_set_mb: mem.WorkingSetSize / MB,
            rust_live_kb: LIVE.load(Relaxed).max(0) as usize / 1024,
            rust_peak_kb: PEAK.load(Relaxed).max(0) as usize / 1024,
            handles,
            threads: thread_count(),
            cpu_seconds: filetime_seconds(&kernel) + filetime_seconds(&user),
        }
    }
}

fn stats_line() -> String {
    let s = stats();
    format!(
        "polydesk-diag: private={}MB working_set={}MB rust_live={}KB rust_peak={}KB handles={} threads={} cpu={:.0}s",
        s.private_mb, s.working_set_mb, s.rust_live_kb, s.rust_peak_kb, s.handles, s.threads, s.cpu_seconds
    )
}

/// For the local API (`/api/v1/stats`).
pub fn stats_json() -> String {
    let s = stats();
    let events: serde_json::Map<String, serde_json::Value> = EVENT_NAMES
        .iter()
        .zip(EVENTS.iter())
        .map(|(n, c)| (n.to_string(), c.load(Relaxed).into()))
        .collect();
    serde_json::json!({
        "private_mb": s.private_mb,
        "working_set_mb": s.working_set_mb,
        "rust_live_kb": s.rust_live_kb,
        "rust_peak_kb": s.rust_peak_kb,
        "handles": s.handles,
        "threads": s.threads,
        "cpu_seconds": s.cpu_seconds.round(),
        "debug_mode": debug_on(),
        "events": events,
    })
    .to_string()
}

fn debug_on() -> bool {
    LocalConfig::get_option(OPTION_DEBUG) == "Y"
}

fn install_panic_hook() {
    let previous = std::panic::take_hook();
    std::panic::set_hook(Box::new(move |info| {
        let thread = std::thread::current();
        let text = format!(
            "\r\n[{}] polydesk-diag: PANIC in thread '{}': {}\r\n{}\r\n{}\r\n",
            chrono::Local::now().format("%Y-%m-%d %H:%M:%S%.3f"),
            thread.name().unwrap_or("<unnamed>"),
            info,
            stats_line(),
            std::backtrace::Backtrace::force_capture(),
        );
        write_raw(text.as_bytes());
        log::error!("{}", text);
        previous(info);
    }));
}

fn minute_tick(name: &str, last: &mut [u64; 4], history: &mut VecDeque<usize>) {
    if !debug_on() {
        history.clear();
        return;
    }
    let mut events = String::new();
    for (i, c) in EVENTS.iter().enumerate() {
        let now = c.load(Relaxed);
        events.push_str(&format!(" {}={}", EVENT_NAMES[i], now - last[i]));
        last[i] = now;
    }
    let private = stats().private_mb;
    log::info!("{}{} [{}]", stats_line(), events, name);
    history.push_back(private);
    if history.len() > 11 {
        history.pop_front();
    }
    if let (Some(first), true) = (history.front(), history.len() == 11) {
        if private > first + GROWTH_WARN_MB {
            log::warn!(
                "polydesk-diag: memory grew from {}MB to {}MB in 10 minutes [{}]",
                first,
                private,
                name
            );
        }
    }
}

/// Called once per process, right after the log is set up.
pub fn start(name: &str) {
    let path = Config::log_path().join("polydesk_crash.log");
    let wide: Vec<u16> = path
        .as_os_str()
        .to_string_lossy()
        .encode_utf16()
        .chain(std::iter::once(0))
        .collect();
    let _ = CRASH_PATH.set(wide);
    install_panic_hook();
    let name = if name.is_empty() { "main" } else { name }.to_owned();
    let _ = std::thread::Builder::new()
        .name("polydesk-diag".to_owned())
        .spawn(move || {
            let mut last = [0u64; 4];
            let mut history = VecDeque::new();
            loop {
                std::thread::sleep(Duration::from_secs(60));
                minute_tick(&name, &mut last, &mut history);
            }
        });
}

const SECRET_WORDS: [&str; 7] = ["password", "key", "token", "salt", "secret", "pin", "otp"];

/// Settings file text with every value whose name looks secret replaced.
fn sanitize(text: &str) -> String {
    text.lines()
        .map(|line| {
            let Some((name, value)) = line.split_once('=') else {
                return line.to_owned();
            };
            let lower = name.to_ascii_lowercase();
            let flag = matches!(value.trim(), "true" | "false");
            if !flag && SECRET_WORDS.iter().any(|w| lower.contains(w)) {
                format!("{}= '<hidden>'", name)
            } else {
                line.to_owned()
            }
        })
        .collect::<Vec<_>>()
        .join("\n")
}

fn copy_dir(from: &Path, to: &Path) -> std::io::Result<()> {
    std::fs::create_dir_all(to)?;
    for entry in std::fs::read_dir(from)? {
        let entry = entry?;
        let target = to.join(entry.file_name());
        let meta = entry.metadata()?;
        if meta.is_dir() {
            copy_dir(&entry.path(), &target)?;
        } else if meta.len() <= 64 * MB as u64 {
            std::fs::copy(entry.path(), target)?;
        }
    }
    Ok(())
}

/// Logs, version and settings without secrets in a folder on the desktop, then
/// zipped with PowerShell when it can. Returns the path or an error.
pub fn collect_report() -> Result<String, String> {
    use std::os::windows::process::CommandExt;
    const CREATE_NO_WINDOW: u32 = 0x0800_0000;
    let desktop =
        crate::platform::windows::polydesk_active_user_desktop().ok_or("desktop not found")?;
    let stamp = chrono::Local::now().format("%Y%m%d-%H%M%S");
    let dir = Path::new(&desktop).join(format!("PolyDesk-report-{stamp}"));
    std::fs::create_dir_all(&dir).map_err(|e| e.to_string())?;
    let mut notes = vec![
        format!("version: {}", crate::ui_interface::get_version()),
        format!("time: {}", chrono::Local::now()),
        format!("debug mode: {}", debug_on()),
        stats_line(),
    ];
    if let Err(e) = copy_dir(&Config::log_path(), &dir.join("log")) {
        notes.push(format!("log: {e}"));
    }
    let service_log = Path::new(r"C:\Windows\ServiceProfiles\LocalService\AppData\Roaming")
        .join(crate::common::get_app_name())
        .join("log");
    if let Err(e) = copy_dir(&service_log, &dir.join("service-log")) {
        notes.push(format!("service log: {e}"));
    }
    let out = dir.join("config");
    let _ = std::fs::create_dir_all(&out);
    if let Ok(entries) = std::fs::read_dir(Config::path("")) {
        for entry in entries.flatten() {
            let path = entry.path();
            if path.extension().map_or(false, |e| e == "toml") {
                if let Ok(text) = std::fs::read_to_string(&path) {
                    let _ = std::fs::write(out.join(entry.file_name()), sanitize(&text));
                }
            }
        }
    }
    let _ = std::fs::write(dir.join("info.txt"), notes.join("\r\n"));
    let zip = dir.with_extension("zip");
    // Compress-Archive in Windows PowerShell writes `\` into entry names, which
    // other unzip tools take as part of the file name.
    let script = "$ErrorActionPreference='Stop'; Add-Type -AssemblyName System.IO.Compression.FileSystem; \
        $src=$env:PD_REPORT_DIR; $z=[IO.Compression.ZipFile]::Open($env:PD_REPORT_ZIP,'Create'); \
        try { Get-ChildItem -LiteralPath $src -Recurse -File | ForEach-Object { \
        [IO.Compression.ZipFileExtensions]::CreateEntryFromFile($z, $_.FullName, \
        $_.FullName.Substring($src.Length + 1).Replace('\\', '/')) | Out-Null } } finally { $z.Dispose() }";
    let zipped = std::process::Command::new("powershell")
        .args(["-NoProfile", "-NonInteractive", "-Command", script])
        .env("PD_REPORT_DIR", &dir)
        .env("PD_REPORT_ZIP", &zip)
        .creation_flags(CREATE_NO_WINDOW)
        .status()
        .map_or(false, |s| s.success())
        && zip.exists();
    if zipped {
        let _ = std::fs::remove_dir_all(&dir);
        Ok(zip.to_string_lossy().into_owned())
    } else {
        Ok(dir.to_string_lossy().into_owned())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn sanitize_hides_secret_values_only() {
        let text = "[options]\npassword = 'abc'\ncustom-rendezvous-server = '1.2.3.4'\nkey = 'XYZ'\npolydesk-api-token = 't'\nid = '123'\nkey_confirmed = true";
        let out = sanitize(text);
        assert!(!out.contains("abc") && !out.contains("XYZ") && !out.contains("'t'"));
        assert!(out.contains("custom-rendezvous-server = '1.2.3.4'"));
        assert!(out.contains("id = '123'"));
        assert!(out.contains("key_confirmed = true"));
        assert!(out.contains("[options]"));
    }
}
