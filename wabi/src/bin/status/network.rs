use serde::Serialize;
use std::collections::HashMap;
use std::io::{self, BufRead, Write};
use std::net::IpAddr;
use std::path::Path;
use std::process::{Command, Stdio};
use wabi::{active_wifi_device, cidr_to_netmask, print_json, run_cmd, split_nmcli_t_line};

#[path = "network/vpn.rs"]
mod vpn;

#[derive(Serialize)]
struct WifiNetwork {
    ssid: String,
    bssid: String,
    signal: i32,
    rate: String,
    security: String,
    active: bool,
    saved: bool,
    autoconnect: bool,
    uuid: String,
    frequency: u32,
    available: bool,
}

#[derive(Serialize)]
struct VpnConnection {
    name: String,
    vpn_type: String,
    uuid: String,
    device: String,
    active: bool,
}

#[derive(Serialize)]
struct ConnectionDetails {
    ip_address: String,
    gateway: String,
    dns: String,
    subnet: String,
    security: String,
    bssid: String,
}

#[derive(Serialize)]
struct NetworkStatus {
    wifi_enabled: bool,
    airplane_mode: bool,
    connected: bool,
    active_ssid: String,
    active_signal: i32,
    active_speed: String,
    wifi_device: String,
    dns_profile: Option<DnsProfile>,
    #[serde(flatten)]
    vpn: vpn::Status,
    details: ConnectionDetails,
    networks: Vec<WifiNetwork>,
    vpns: Vec<VpnConnection>,
}

const CLOUDFLARE_DNS: &str = "1.1.1.1 1.0.0.1 2606:4700:4700::1111 2606:4700:4700::1001";
const GOOGLE_DNS: &str = "8.8.8.8 8.8.4.4 2001:4860:4860::8888 2001:4860:4860::8844";

#[derive(Serialize)]
struct DnsProfile {
    uuid: String,
    provider: &'static str,
    servers: String,
}

struct DnsSettings {
    ignore_v4: bool,
    ipv4: String,
    ignore_v6: bool,
    ipv6: String,
}

fn active_connection(device: &str) -> Option<String> {
    run_cmd(
        "nmcli",
        &["-g", "GENERAL.CON-UUID", "device", "show", device],
    )
    .filter(|uuid| !uuid.is_empty() && uuid != "--")
}

fn split_servers(input: &str) -> impl Iterator<Item = &str> {
    input
        .split(|ch: char| ch == ',' || ch.is_whitespace())
        .filter(|server| !server.is_empty())
}

impl DnsSettings {
    fn read(uuid: &str) -> Option<Self> {
        let output = Command::new("nmcli")
            .args([
                "-e",
                "no",
                "-g",
                "ipv4.ignore-auto-dns,ipv4.dns,ipv6.ignore-auto-dns,ipv6.dns",
                "connection",
                "show",
                "uuid",
                uuid,
            ])
            .output()
            .ok()?;
        if !output.status.success() {
            return None;
        }
        let text = String::from_utf8_lossy(&output.stdout);
        let mut lines = text.split_terminator('\n');
        Some(Self {
            ignore_v4: lines.next()? == "yes",
            ipv4: lines.next()?.to_string(),
            ignore_v6: lines.next()? == "yes",
            ipv6: lines.next()?.to_string(),
        })
    }

    fn for_provider(provider: &str, custom: &str) -> io::Result<Self> {
        let input = match provider {
            "DHCP" => "",
            "Cloudflare" => CLOUDFLARE_DNS,
            "Google" => GOOGLE_DNS,
            "Custom" => custom,
            _ => return Err(io::Error::other("Unknown DNS provider.")),
        };
        let mut ipv4 = Vec::new();
        let mut ipv6 = Vec::new();
        for server in split_servers(input) {
            let parsed: IpAddr = server.parse().map_err(|_| {
                io::Error::other("Enter IPv4 or IPv6 addresses separated by spaces or commas.")
            })?;
            match parsed {
                IpAddr::V4(ip) => ipv4.push(ip.to_string()),
                IpAddr::V6(ip) => ipv6.push(ip.to_string()),
            }
        }
        if provider == "Custom" && ipv4.is_empty() && ipv6.is_empty() {
            return Err(io::Error::other("Enter at least one DNS server."));
        }
        Ok(Self {
            ignore_v4: provider != "DHCP",
            ipv4: ipv4.join(","),
            ignore_v6: provider != "DHCP",
            ipv6: ipv6.join(","),
        })
    }

    fn profile(&self, uuid: String) -> DnsProfile {
        let servers = split_servers(&self.ipv4)
            .chain(split_servers(&self.ipv6))
            .collect::<Vec<_>>()
            .join(" ");
        let provider = match (self.ignore_v4, self.ignore_v6, servers.as_str()) {
            (false, false, "") => "DHCP",
            (true, true, CLOUDFLARE_DNS) => "Cloudflare",
            (true, true, GOOGLE_DNS) => "Google",
            _ => "Custom",
        };
        DnsProfile {
            uuid,
            provider,
            servers,
        }
    }

    fn save(&self, uuid: &str) -> io::Result<()> {
        nmcli(&[
            "--wait",
            "10",
            "connection",
            "modify",
            "uuid",
            uuid,
            "ipv4.ignore-auto-dns",
            if self.ignore_v4 { "yes" } else { "no" },
            "ipv4.dns",
            &self.ipv4,
            "ipv6.ignore-auto-dns",
            if self.ignore_v6 { "yes" } else { "no" },
            "ipv6.dns",
            &self.ipv6,
        ])
    }
}

fn apply_dns(device: &str, uuid: &str, provider: &str, servers: &str) -> io::Result<()> {
    let updated = DnsSettings::for_provider(provider, servers)?;
    if active_wifi_device().as_deref() != Some(device)
        || active_connection(device).as_deref() != Some(uuid)
    {
        return Err(io::Error::other("The active Wi-Fi connection changed."));
    }
    let previous = DnsSettings::read(uuid)
        .ok_or_else(|| io::Error::other("Could not read the Wi-Fi profile's DNS settings."))?;
    updated.save(uuid)?;
    if active_connection(device).as_deref() == Some(uuid)
        && let Err(error) = nmcli(&["--wait", "10", "device", "reapply", device])
    {
        previous.save(uuid).map_err(|restore| {
            io::Error::other(format!(
                "DNS reapply failed: {error}. Could not restore the saved DNS settings: {restore}"
            ))
        })?;
        return Err(error);
    }
    Ok(())
}

fn is_wifi_enabled() -> bool {
    let out = run_cmd("nmcli", &["radio", "wifi"]).unwrap_or_default();
    out.to_lowercase().contains("enabled")
}

fn is_airplane_mode() -> bool {
    // Check if wifi and bluetooth are both blocked in rfkill
    let out = run_cmd("rfkill", &["-no", "TYPE,SOFT"]).unwrap_or_default();
    let lines = out.lines();
    let mut wlan_blocked = false;
    let mut bt_blocked = false;
    let mut has_wlan = false;
    let mut has_bt = false;

    for line in lines {
        let parts: Vec<&str> = line.split_whitespace().collect();
        if parts.len() >= 2 {
            let t = parts[0].to_lowercase();
            let blocked = parts[1].to_lowercase() == "blocked";
            if t.contains("wlan") || t.contains("wifi") {
                has_wlan = true;
                if blocked {
                    wlan_blocked = true;
                }
            } else if t.contains("bluetooth") {
                has_bt = true;
                if blocked {
                    bt_blocked = true;
                }
            }
        }
    }

    if has_wlan && has_bt {
        wlan_blocked && bt_blocked
    } else if has_wlan {
        wlan_blocked
    } else {
        false
    }
}

#[derive(Default)]
struct WifiProfile {
    uuid: String,
    autoconnect: bool,
    active: bool,
}

fn wifi_saved_connections(device: Option<&str>) -> HashMap<String, WifiProfile> {
    let out = run_cmd(
        "nmcli",
        &[
            "-t",
            "-f",
            "UUID,TYPE,AUTOCONNECT,DEVICE",
            "connection",
            "show",
        ],
    )
    .unwrap_or_default();
    let mut profiles: HashMap<String, WifiProfile> = HashMap::new();
    for line in out.lines() {
        let parts = split_nmcli_t_line(line);
        if parts.len() < 4 || parts[1] != "802-11-wireless" {
            continue;
        }
        let uuid = &parts[0];
        let Some(ssid) = Command::new("nmcli")
            .args([
                "-e",
                "no",
                "-g",
                "802-11-wireless.ssid",
                "connection",
                "show",
                "uuid",
                uuid,
            ])
            .output()
            .ok()
            .filter(|output| output.status.success())
            .map(|output| {
                String::from_utf8_lossy(&output.stdout)
                    .trim_end_matches('\n')
                    .to_string()
            })
            .filter(|ssid| !ssid.is_empty())
        else {
            continue;
        };
        let active = device == Some(parts[3].as_str());
        if active || !profiles.contains_key(&ssid) {
            profiles.insert(
                ssid,
                WifiProfile {
                    uuid: uuid.clone(),
                    autoconnect: parts[2] == "yes",
                    active,
                },
            );
        }
    }
    profiles
}

fn nmcli(args: &[&str]) -> io::Result<()> {
    let output = Command::new("nmcli").args(args).output()?;
    if output.status.success() {
        Ok(())
    } else {
        Err(io::Error::other(
            String::from_utf8_lossy(&output.stderr).trim(),
        ))
    }
}

fn save_psk(uuid: &str, passphrase: &str) -> io::Result<()> {
    let mut editor = Command::new("nmcli")
        .args(["connection", "edit", "uuid", uuid])
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .spawn()?;
    let input = editor
        .stdin
        .take()
        .ok_or_else(|| io::Error::other("Could not open NetworkManager input"))?;
    writeln!(&input, "set wifi-sec.psk {passphrase}\nsave\nquit")?;
    drop(input);
    let result = editor.wait_with_output()?;
    // The editor may echo its input. Report a fixed error without that output.
    if !result.status.success()
        || [&result.stdout, &result.stderr].into_iter().any(|data| {
            String::from_utf8_lossy(data)
                .lines()
                .any(|line| line.trim_start().starts_with("Error:"))
        })
    {
        return Err(io::Error::other(
            "NetworkManager could not save the Wi-Fi passphrase.",
        ));
    }
    Ok(())
}

fn join_psk(ssid: &str, device: &str, bssid: &str, key_mgmt: &str) -> io::Result<()> {
    let mut passphrase = String::new();
    std::io::stdin().lock().read_line(&mut passphrase)?;
    let passphrase = passphrase.strip_suffix('\n').unwrap_or(&passphrase);
    let raw_hex = passphrase.len() == 64 && passphrase.bytes().all(|ch| ch.is_ascii_hexdigit());
    if (!raw_hex && !(8..=63).contains(&passphrase.len()))
        || passphrase.contains(['\r', '\n', '\0'])
        || passphrase.trim() != passphrase
    {
        return Err(io::Error::other(
            "Use 8–63 characters or a 64-digit hex key, without leading or trailing spaces.",
        ));
    }
    if !matches!(key_mgmt, "sae" | "wpa-psk") || ssid.is_empty() || device.is_empty() {
        return Err(io::Error::other(
            "No compatible Wi-Fi access point selected.",
        ));
    }
    let uuid = wabi::read_trimmed(Path::new("/proc/sys/kernel/random/uuid"))
        .ok_or_else(|| io::Error::other("Could not generate a Wi-Fi profile ID"))?;
    nmcli(&[
        "connection",
        "add",
        "type",
        "wifi",
        "con-name",
        ssid,
        "ssid",
        ssid,
        "connection.uuid",
        &uuid,
        "connection.autoconnect",
        "no",
        "wifi-sec.key-mgmt",
        key_mgmt,
    ])?;
    let mut activate = vec![
        "--wait",
        "28",
        "connection",
        "up",
        "uuid",
        &uuid,
        "ifname",
        device,
    ];
    if !bssid.is_empty() {
        activate.extend(["ap", bssid]);
    }
    if let Err(error) = save_psk(&uuid, passphrase).and_then(|_| nmcli(&activate)) {
        let _ = nmcli(&["connection", "delete", "uuid", &uuid]);
        return Err(error);
    }
    nmcli(&[
        "connection",
        "modify",
        "uuid",
        &uuid,
        "connection.autoconnect",
        "yes",
    ])
}

fn main() {
    let args: Vec<String> = std::env::args().collect();
    if args.get(1).is_some_and(|action| action == "--vpn-status") {
        print_json(&vpn::Status::read());
        return;
    }
    if let [_, action, target] = args.as_slice()
        && action == "--vpn"
    {
        match vpn::switch(target) {
            Ok(Some(url)) => print_json(&serde_json::json!({ "auth_url": url })),
            Ok(None) => {}
            Err(error) => {
                eprintln!("{error}");
                std::process::exit(1);
            }
        }
        return;
    }
    if let [_, action, ssid, device, bssid, key_mgmt] = args.as_slice()
        && action == "--join-psk"
    {
        if let Err(error) = join_psk(ssid, device, bssid, key_mgmt) {
            eprintln!("{error}");
            std::process::exit(1);
        }
        return;
    }
    if let [_, action, device, uuid, provider, servers] = args.as_slice()
        && action == "--dns"
    {
        if let Err(error) = apply_dns(device, uuid, provider, servers) {
            eprintln!("{error}");
            std::process::exit(1);
        }
        return;
    }
    let force_rescan = args.iter().any(|arg| arg == "--rescan");

    let wifi_enabled = is_wifi_enabled();
    let airplane_mode = is_airplane_mode();
    let wifi_device = active_wifi_device();

    let mut connected = false;
    let mut active_ssid = String::new();
    let mut active_signal = 0;
    let mut active_speed = String::new();

    let mut details = ConnectionDetails {
        ip_address: String::new(),
        gateway: String::new(),
        dns: String::new(),
        subnet: String::new(),
        security: String::new(),
        bssid: String::new(),
    };

    let mut networks: Vec<WifiNetwork> = Vec::new();
    let mut vpns: Vec<VpnConnection> = Vec::new();
    let saved_connections = wifi_saved_connections(wifi_device.as_deref());

    // 1. Get scanned wifi networks
    if wifi_enabled {
        let rescan_val = if force_rescan { "yes" } else { "no" };
        let mut arguments = vec![
            "-t",
            "-f",
            "active,ssid,bssid,signal,rate,security,freq",
            "dev",
            "wifi",
            "list",
            "--rescan",
            rescan_val,
        ];
        if let Some(device) = wifi_device.as_deref() {
            arguments.extend(["ifname", device]);
        }
        let wifi_list_out = run_cmd("nmcli", &arguments);
        if force_rescan && wifi_list_out.is_none() {
            eprintln!("NetworkManager could not scan for Wi-Fi networks.");
            std::process::exit(1);
        }
        let wifi_list_out = wifi_list_out.unwrap_or_default();

        for line in wifi_list_out.lines() {
            let parts = split_nmcli_t_line(line);

            if parts.len() >= 7 {
                let active = parts[0].to_lowercase().contains("yes");
                let ssid = parts[1].clone();
                let bssid = parts[2].trim().to_string();
                let signal = parts[3].trim().parse::<i32>().unwrap_or(0);
                let rate = parts[4].trim().to_string();
                let security = parts[5].trim().to_string();
                let frequency = parts[6]
                    .split_whitespace()
                    .next()
                    .and_then(|value| value.parse().ok())
                    .unwrap_or(0);

                if ssid.is_empty() {
                    continue;
                }

                if active {
                    connected = true;
                    active_ssid = ssid.clone();
                    active_signal = signal;
                    details.security = security.clone();
                    details.bssid = bssid.clone();

                    let mut tx_rate = String::new();
                    let mut rx_rate = String::new();
                    let link_dev = wifi_device.as_deref().unwrap_or("wlo1");
                    let link_info = run_cmd("iw", &["dev", link_dev, "link"]).unwrap_or_default();
                    for l in link_info.lines() {
                        let trimmed = l.trim();
                        if trimmed.starts_with("rx bitrate:") {
                            rx_rate = trimmed
                                .trim_start_matches("rx bitrate:")
                                .split_whitespace()
                                .take(2)
                                .collect::<Vec<&str>>()
                                .join(" ");
                        } else if trimmed.starts_with("tx bitrate:") {
                            tx_rate = trimmed
                                .trim_start_matches("tx bitrate:")
                                .split_whitespace()
                                .take(2)
                                .collect::<Vec<&str>>()
                                .join(" ");
                        }
                    }
                    if !tx_rate.is_empty() {
                        // Normalize "MBit/s" to "Mbps"
                        let tx_clean = tx_rate.replace("MBit/s", "Mbps");
                        let rx_clean = rx_rate.replace("MBit/s", "Mbps");
                        active_speed = format!("↓{} ↑{}", rx_clean, tx_clean);
                    } else {
                        active_speed = rate.clone();
                    }
                }

                if let Some(existing) = networks.iter_mut().find(|n| n.ssid == ssid) {
                    if active || (!existing.active && signal > existing.signal) {
                        existing.active = active;
                        existing.bssid = bssid;
                        existing.rate = rate;
                        existing.signal = signal;
                        existing.security = security;
                        existing.frequency = frequency;
                    }
                } else {
                    let profile = saved_connections.get(&ssid);
                    networks.push(WifiNetwork {
                        ssid,
                        bssid,
                        signal,
                        rate,
                        security,
                        active,
                        saved: profile.is_some(),
                        autoconnect: profile.is_some_and(|p| p.autoconnect),
                        uuid: profile.map(|p| p.uuid.clone()).unwrap_or_default(),
                        frequency,
                        available: true,
                    });
                }
            }
        }

        // Fallback: if not connected according to wifi scan, check device status
        if !connected {
            let dev_out = run_cmd(
                "nmcli",
                &["-t", "-f", "DEVICE,TYPE,STATE,CONNECTION", "dev"],
            )
            .unwrap_or_default();
            for line in dev_out.lines() {
                let parts = split_nmcli_t_line(line);
                if parts.len() >= 4
                    && parts[1] == "wifi"
                    && parts[2].starts_with("connected")
                    && !parts[3].is_empty()
                {
                    connected = true;
                    if active_ssid.is_empty() {
                        active_ssid = saved_connections
                            .iter()
                            .find(|(_, profile)| profile.active)
                            .map(|(ssid, _)| ssid.clone())
                            .unwrap_or_else(|| parts[3].clone());
                    }
                }
            }
        }
    }

    for (ssid, profile) in &saved_connections {
        let active = connected && &active_ssid == ssid;
        if let Some(net) = networks.iter_mut().find(|net| net.ssid == *ssid) {
            net.active |= active;
        } else {
            networks.push(WifiNetwork {
                ssid: ssid.clone(),
                bssid: String::new(),
                signal: 0,
                rate: String::new(),
                security: String::new(),
                active,
                saved: true,
                autoconnect: profile.autoconnect,
                uuid: profile.uuid.clone(),
                frequency: 0,
                available: false,
            });
        }
    }

    networks.sort_by(|a, b| {
        b.active
            .cmp(&a.active)
            .then_with(|| b.signal.cmp(&a.signal))
            .then_with(|| a.ssid.cmp(&b.ssid))
    });

    // 2. Fetch IP details for the active Wi-Fi device if connected
    if connected && let Some(dev) = wifi_device.as_deref() {
        let dev_info = run_cmd("nmcli", &["dev", "show", dev]).unwrap_or_default();
        for line in dev_info.lines() {
            let parts: Vec<&str> = line.splitn(2, ':').collect();
            if parts.len() == 2 {
                let key = parts[0].trim();
                let val = parts[1].trim().to_string();

                match key {
                    "IP4.ADDRESS[1]" => {
                        let ip_parts: Vec<&str> = val.split('/').collect();
                        if !ip_parts.is_empty() {
                            details.ip_address = ip_parts[0].to_string();
                            if ip_parts.len() > 1
                                && let Ok(cidr) = ip_parts[1].parse::<u32>()
                                && let Some(mask) = cidr_to_netmask(cidr)
                            {
                                details.subnet = mask;
                            }
                        }
                    }
                    "IP4.GATEWAY" => details.gateway = val,
                    "IP4.DNS[1]" => {
                        if details.dns.is_empty() {
                            details.dns = val;
                        } else {
                            details.dns = format!("{}, {}", details.dns, val);
                        }
                    }
                    "IP4.DNS[2]" if !details.dns.is_empty() => {
                        details.dns = format!("{}, {}", details.dns, val);
                    }
                    _ => {}
                }
            }
        }
    }

    // 3. Get active VPN connections
    let conns_out = run_cmd(
        "nmcli",
        &[
            "-t",
            "-f",
            "NAME,TYPE,DEVICE,STATE,UUID",
            "connection",
            "show",
        ],
    )
    .unwrap_or_default();

    for line in conns_out.lines() {
        let parts = split_nmcli_t_line(line);
        if parts.len() >= 5 {
            let name = parts[0].clone();
            let conn_type = parts[1].to_lowercase();
            let device = parts[2].clone();
            let state = parts[3].to_lowercase();
            let active = state.contains("activated");

            // Filter for VPN / Wireguard / tun connections (excluding bridge, loopback, wifi, ethernet)
            let is_vpn = conn_type.contains("vpn")
                || conn_type.contains("wireguard")
                || conn_type.contains("tun");
            if is_vpn && device != "lo" && !device.starts_with("virbr") {
                vpns.push(VpnConnection {
                    name,
                    vpn_type: conn_type,
                    uuid: parts[4].clone(),
                    device,
                    active,
                });
            }
        }
    }

    let status = NetworkStatus {
        wifi_enabled,
        airplane_mode,
        connected,
        active_ssid,
        active_signal,
        active_speed,
        dns_profile: wifi_device
            .as_deref()
            .filter(|_| connected)
            .and_then(active_connection)
            .and_then(|uuid| DnsSettings::read(&uuid).map(|settings| settings.profile(uuid))),
        wifi_device: wifi_device.unwrap_or_default(),
        vpn: vpn::Status::read(),
        details,
        networks,
        vpns,
    };

    let cache_path = wabi::cache_dir().join("network_status.json");
    let _ = wabi::atomic_write_json(&cache_path, &status);

    print_json(&status);
}
