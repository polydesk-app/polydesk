//! Allow-list for TCP tunnel targets on the controlled side.
//!
//! The option `tunnel-allowed-targets` holds rules separated by commas,
//! semicolons or new lines. Each rule is `HOST:PORT`:
//!
//! * `HOST` — an exact host name (`localhost`, `nas.lan`, compared without
//!   regard to case), an IP address (`192.168.1.10`, `[::1]`), a CIDR range
//!   (`192.168.1.0/24`, `[fd00::]/8`) or `*` for any host;
//! * `PORT` — a number (`22`), a range (`5900-5910`) or `*` for any port.
//!
//! An empty option keeps the old behaviour: every target is allowed (the
//! tunnel itself is still governed by `enable-tunnel`).
//!
//! A CIDR or IP rule matches only a target written as an IP address. A host
//! name is never resolved here, so a name cannot slip into an allowed range
//! through DNS; allow such a name by writing it out in a rule.

use hbb_common::log;
use std::net::IpAddr;

#[derive(Debug, Clone, PartialEq)]
enum HostRule {
    Any,
    Name(String),
    Net(IpAddr, u8),
}

#[derive(Debug, Clone, PartialEq)]
struct Rule {
    host: HostRule,
    ports: (u16, u16),
}

/// Returns `true` when a tunnel to `host:port` is allowed by `rules`.
pub fn target_allowed(rules: &str, host: &str, port: i32) -> bool {
    let parsed = parse_rules(rules);
    if parsed.is_empty() {
        return true;
    }
    let Ok(port) = u16::try_from(port) else {
        return false;
    };
    let host = strip_brackets(host.trim());
    let ip = host.parse::<IpAddr>().ok();
    parsed.iter().any(|r| {
        port >= r.ports.0
            && port <= r.ports.1
            && match &r.host {
                HostRule::Any => true,
                HostRule::Name(n) => ip.is_none() && n.eq_ignore_ascii_case(host),
                HostRule::Net(net, bits) => ip.map_or(false, |ip| in_net(ip, *net, *bits)),
            }
    })
}

/// Rules that fail to parse are skipped and reported once per call, so a typo
/// narrows access instead of widening it. If every rule is invalid the result
/// is a single rule that matches nothing, which denies all targets.
fn parse_rules(rules: &str) -> Vec<Rule> {
    let mut out = Vec::new();
    let mut had_any = false;
    for raw in rules.split(|c| c == ',' || c == ';' || c == '\n' || c == '\r') {
        let raw = raw.trim();
        if raw.is_empty() {
            continue;
        }
        had_any = true;
        match parse_rule(raw) {
            Some(r) => out.push(r),
            None => log::warn!("tunnel-allowed-targets: ignoring invalid rule {:?}", raw),
        }
    }
    if had_any && out.is_empty() {
        // Deny all: an impossible port range.
        out.push(Rule {
            host: HostRule::Any,
            ports: (1, 0),
        });
    }
    out
}

fn parse_rule(raw: &str) -> Option<Rule> {
    let (host, port) = raw.rsplit_once(':')?;
    let ports = parse_ports(port.trim())?;
    let host = host.trim();
    let host = if host == "*" {
        HostRule::Any
    } else if let Some((addr, bits)) = host.rsplit_once('/') {
        let ip = strip_brackets(addr.trim()).parse::<IpAddr>().ok()?;
        let bits: u8 = bits.trim().parse().ok()?;
        let max = if ip.is_ipv4() { 32 } else { 128 };
        if bits > max {
            return None;
        }
        HostRule::Net(ip, bits)
    } else {
        let h = strip_brackets(host);
        match h.parse::<IpAddr>() {
            Ok(ip) => HostRule::Net(ip, if ip.is_ipv4() { 32 } else { 128 }),
            Err(_) if valid_name(h) => HostRule::Name(h.to_ascii_lowercase()),
            Err(_) => return None,
        }
    };
    Some(Rule { host, ports })
}

fn parse_ports(s: &str) -> Option<(u16, u16)> {
    if s == "*" {
        return Some((1, u16::MAX));
    }
    let (a, b) = match s.split_once('-') {
        Some((a, b)) => (a.trim().parse().ok()?, b.trim().parse().ok()?),
        None => {
            let p = s.parse().ok()?;
            (p, p)
        }
    };
    (a >= 1 && a <= b).then_some((a, b))
}

fn valid_name(h: &str) -> bool {
    !h.is_empty()
        && h.len() <= 253
        && h.chars().all(|c| c.is_ascii_alphanumeric() || c == '-' || c == '.' || c == '_')
}

fn strip_brackets(s: &str) -> &str {
    s.strip_prefix('[')
        .and_then(|s| s.strip_suffix(']'))
        .unwrap_or(s)
}

fn in_net(ip: IpAddr, net: IpAddr, bits: u8) -> bool {
    match (ip, net) {
        (IpAddr::V4(a), IpAddr::V4(n)) => {
            let mask = if bits == 0 { 0 } else { u32::MAX << (32 - bits) };
            u32::from(a) & mask == u32::from(n) & mask
        }
        (IpAddr::V6(a), IpAddr::V6(n)) => {
            let mask = if bits == 0 { 0 } else { u128::MAX << (128 - bits) };
            u128::from(a) & mask == u128::from(n) & mask
        }
        // An IPv4-mapped IPv6 target is checked against IPv4 rules.
        (IpAddr::V6(a), IpAddr::V4(_)) => a
            .to_ipv4_mapped()
            .map_or(false, |v4| in_net(IpAddr::V4(v4), net, bits)),
        _ => false,
    }
}

#[cfg(test)]
mod tests {
    use super::target_allowed as ok;

    #[test]
    fn empty_allows_everything() {
        assert!(ok("", "10.0.0.5", 3389));
        assert!(ok("  \n ", "anything", 1));
    }

    #[test]
    fn exact_host_and_port() {
        let r = "localhost:22, localhost:3389";
        assert!(ok(r, "localhost", 22));
        assert!(ok(r, "LocalHost", 3389));
        assert!(!ok(r, "localhost", 5900));
        assert!(!ok(r, "127.0.0.1", 22)); // names and IPs are separate rules
    }

    #[test]
    fn cidr_and_ranges() {
        let r = "192.168.1.0/24:3389; 10.0.0.7:5900-5910";
        assert!(ok(r, "192.168.1.42", 3389));
        assert!(!ok(r, "192.168.2.42", 3389));
        assert!(ok(r, "10.0.0.7", 5905));
        assert!(!ok(r, "10.0.0.7", 5911));
    }

    #[test]
    fn names_are_not_matched_by_ip_rules() {
        assert!(!ok("192.168.1.0/24:*", "printer.lan", 80));
        assert!(ok("printer.lan:80", "PRINTER.lan", 80));
    }

    #[test]
    fn wildcards() {
        assert!(ok("*:22", "any.host", 22));
        assert!(!ok("*:22", "any.host", 23));
        assert!(ok("nas.lan:*", "nas.lan", 8443));
    }

    #[test]
    fn ipv6() {
        let r = "[::1]:22, [fd00::]/8:3389";
        assert!(ok(r, "::1", 22));
        assert!(ok(r, "[::1]", 22));
        assert!(ok(r, "fd12::5", 3389));
        assert!(!ok(r, "fe80::1", 3389));
        assert!(ok("127.0.0.0/8:22", "::ffff:127.0.0.1", 22));
    }

    #[test]
    fn invalid_rules_never_widen_access() {
        assert!(!ok("not a rule", "localhost", 22));
        assert!(!ok("localhost:0", "localhost", 22));
        assert!(!ok("10.0.0.0/40:22", "10.0.0.1", 22));
        assert!(ok("garbage, localhost:22", "localhost", 22));
        assert!(!ok("garbage, localhost:22", "localhost", 23));
        assert!(!ok("localhost:22", "localhost", -1));
        assert!(!ok("localhost:22", "localhost", 70000));
    }
}
