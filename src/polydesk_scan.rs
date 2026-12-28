//! PolyDesk (No. 10): the list of hosts and open ports the agent sees in its
//! own network.
//!
//! The operator asks for it as a tunnel to the pseudo target `polydesk-scan`,
//! so it needs the same operator key as any tunnel. Instead of connecting to
//! a real host, the agent serves the scan result as JSON on a one-shot local
//! socket and the tunnel relays it like any other connection.

use hbb_common::{
    log, serde_json,
    tokio::{
        self,
        io::AsyncWriteExt,
        net::{TcpListener, TcpStream},
        sync::Semaphore,
        task::JoinSet,
        time::{timeout, Duration},
    },
};
use std::{
    collections::BTreeMap,
    net::{Ipv4Addr, SocketAddr},
    sync::Arc,
};

pub const SCAN_HOST: &str = "polydesk-scan";
const PORTS: &[u16] = &[
    21, 22, 23, 80, 139, 443, 445, 3306, 3389, 5432, 5900, 8006, 8080, 8443, 9100,
];
const PROBE_TIMEOUT_MS: u64 = 400;
const MAX_PARALLEL: usize = 256;
const MAX_HOSTS: usize = 1024;

/// Connects to a port-forward target, or to the scan for `polydesk-scan`.
pub async fn connect_target(addr: &str) -> std::io::Result<TcpStream> {
    if addr.split(':').next() != Some(SCAN_HOST) {
        return TcpStream::connect(addr).await;
    }
    let listener = TcpListener::bind("127.0.0.1:0").await?;
    let local = listener.local_addr()?;
    tokio::spawn(async move {
        match timeout(Duration::from_secs(10), listener.accept()).await {
            Ok(Ok((mut sock, _))) => {
                let body = scan().await;
                if let Err(e) = sock.write_all(body.as_bytes()).await {
                    log::warn!("network scan: cannot send the result: {}", e);
                }
                sock.shutdown().await.ok();
            }
            _ => log::warn!("network scan: the tunnel did not take the result"),
        }
    });
    TcpStream::connect(local).await
}

async fn scan() -> String {
    let networks = local_networks();
    let mut targets: Vec<Ipv4Addr> = Vec::new();
    for (addr, prefix) in &networks {
        for ip in hosts_of(*addr, *prefix) {
            if targets.len() >= MAX_HOSTS {
                break;
            }
            if !targets.contains(&ip) {
                targets.push(ip);
            }
        }
    }
    log::info!(
        "network scan: {} networks, {} hosts",
        networks.len(),
        targets.len()
    );
    let limit = Arc::new(Semaphore::new(MAX_PARALLEL));
    let mut probes = JoinSet::new();
    for ip in &targets {
        for port in PORTS {
            let addr = SocketAddr::from((*ip, *port));
            let limit = limit.clone();
            probes.spawn(async move {
                let _permit = limit.acquire_owned().await.ok()?;
                match timeout(
                    Duration::from_millis(PROBE_TIMEOUT_MS),
                    TcpStream::connect(addr),
                )
                .await
                {
                    Ok(Ok(_)) => Some(addr),
                    _ => None,
                }
            });
        }
    }
    let mut open: BTreeMap<Ipv4Addr, Vec<u16>> = BTreeMap::new();
    while let Some(res) = probes.join_next().await {
        if let Ok(Some(SocketAddr::V4(a))) = res {
            open.entry(*a.ip()).or_default().push(a.port());
        }
    }
    let macs = tokio::task::spawn_blocking(arp_table)
        .await
        .unwrap_or_default();
    for ip in macs.keys() {
        if targets.contains(ip) {
            open.entry(*ip).or_default();
        }
    }
    let own: Vec<Ipv4Addr> = networks.iter().map(|(a, _)| *a).collect();
    let hosts: Vec<serde_json::Value> = open
        .into_iter()
        .map(|(ip, mut ports)| {
            ports.sort_unstable();
            serde_json::json!({
                "ip": ip.to_string(),
                "ports": ports,
                "mac": macs.get(&ip).cloned().unwrap_or_default(),
                "self": own.contains(&ip),
            })
        })
        .collect();
    serde_json::json!({
        "networks": networks
            .iter()
            .map(|(a, p)| format!("{}/{}", a, p))
            .collect::<Vec<_>>(),
        "hosts": hosts,
    })
    .to_string()
}

/// Private IPv4 networks of this machine, as (own address, prefix length).
fn local_networks() -> Vec<(Ipv4Addr, u8)> {
    #[cfg(not(target_os = "ios"))]
    {
        let mut res = Vec::new();
        for interface in default_net::get_interfaces() {
            for net in &interface.ipv4 {
                let addr = net.addr;
                if addr.is_private() && !addr.is_loopback() {
                    // Larger networks are cut to the /24 around this address.
                    res.push((addr, net.prefix_len.max(24)));
                }
            }
        }
        res
    }
    #[cfg(target_os = "ios")]
    {
        Vec::new()
    }
}

fn hosts_of(addr: Ipv4Addr, prefix: u8) -> Vec<Ipv4Addr> {
    let prefix = prefix.min(32) as u32;
    if prefix >= 31 {
        return Vec::new();
    }
    let mask = u32::MAX << (32 - prefix);
    let base = u32::from(addr) & mask;
    let size = 1u32 << (32 - prefix);
    (1..size - 1)
        .map(|i| Ipv4Addr::from(base + i))
        .collect()
}

/// IPv4 → MAC from the system ARP cache: hosts that answered nothing on the
/// probed ports still show up.
fn arp_table() -> BTreeMap<Ipv4Addr, String> {
    let mut res = BTreeMap::new();
    let output = std::process::Command::new("arp").arg("-a").output();
    let Ok(output) = output else {
        return res;
    };
    let text = String::from_utf8_lossy(&output.stdout);
    for line in text.lines() {
        let mut ip = None;
        let mut mac = None;
        for word in line.split(|c: char| c.is_whitespace() || c == '(' || c == ')') {
            if ip.is_none() {
                if let Ok(a) = word.parse::<Ipv4Addr>() {
                    ip = Some(a);
                    continue;
                }
            }
            let w = word.replace('-', ":");
            if w.len() == 17 && w.matches(':').count() == 5 && w != "ff:ff:ff:ff:ff:ff" {
                mac = Some(w.to_lowercase());
            }
        }
        if let (Some(ip), Some(mac)) = (ip, mac) {
            if !ip.is_multicast() && !ip.is_broadcast() {
                res.insert(ip, mac);
            }
        }
    }
    res
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn hosts_of_a_24_skips_network_and_broadcast() {
        let hosts = hosts_of(Ipv4Addr::new(192, 168, 1, 50), 24);
        assert_eq!(hosts.len(), 254);
        assert_eq!(hosts.first(), Some(&Ipv4Addr::new(192, 168, 1, 1)));
        assert_eq!(hosts.last(), Some(&Ipv4Addr::new(192, 168, 1, 254)));
    }
}
