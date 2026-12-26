//! Diagnostic build only (branch diag/memory, never merged): finds the memory
//! leak and the silent crash of the main window.
//! - Counts the bytes Rust holds, so the log tells a Rust leak from a
//!   Flutter/C++ one.
//! - Writes a line every minute: private bytes, working set, Rust bytes,
//!   handles, threads.
//! - Release builds use panic = "abort": a panic or a failed allocation ends the
//!   process with 0xc0000409 and leaves nothing in the log. Both are written to
//!   polydesk_crash.log in the log folder first.

use hbb_common::{config::Config, log};
use std::{
    alloc::{GlobalAlloc, Layout, System},
    sync::{
        atomic::{AtomicIsize, Ordering::Relaxed},
        OnceLock,
    },
    time::Duration,
};
use winapi::um::{
    fileapi::{CreateFileW, WriteFile, OPEN_ALWAYS},
    handleapi::{CloseHandle, INVALID_HANDLE_VALUE},
    processthreadsapi::{GetCurrentProcess, GetCurrentProcessId, GetProcessHandleCount},
    psapi::{K32GetProcessMemoryInfo, PROCESS_MEMORY_COUNTERS, PROCESS_MEMORY_COUNTERS_EX},
    tlhelp32::{CreateToolhelp32Snapshot, Thread32First, Thread32Next, TH32CS_SNAPTHREAD, THREADENTRY32},
    winnt::{FILE_APPEND_DATA, FILE_ATTRIBUTE_NORMAL, FILE_SHARE_READ, FILE_SHARE_WRITE},
};

static LIVE: AtomicIsize = AtomicIsize::new(0);
static PEAK: AtomicIsize = AtomicIsize::new(0);
// Wide, NUL-terminated path of polydesk_crash.log, set once at start so the
// allocation-failure path does not allocate.
static CRASH_PATH: OnceLock<Vec<u16>> = OnceLock::new();

pub struct DiagAlloc;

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

fn mb(bytes: usize) -> usize {
    bytes / (1024 * 1024)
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

fn stats_line() -> String {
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
        format!(
            "polydesk-diag: private={}MB working_set={}MB rust_live={}MB rust_peak={}MB handles={} threads={}",
            mb(mem.PrivateUsage),
            mb(mem.WorkingSetSize),
            mb(LIVE.load(Relaxed).max(0) as usize),
            mb(PEAK.load(Relaxed).max(0) as usize),
            handles,
            thread_count(),
        )
    }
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
    log::info!("polydesk-diag: diagnostic build, process '{}'", name);
    let _ = std::thread::Builder::new()
        .name("polydesk-diag".to_owned())
        .spawn(move || loop {
            log::info!("{} [{}]", stats_line(), name);
            std::thread::sleep(Duration::from_secs(60));
        });
}
