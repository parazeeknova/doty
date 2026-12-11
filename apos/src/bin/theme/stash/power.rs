use std::fmt;
use std::io;
use std::os::fd::{AsRawFd, FromRawFd, OwnedFd};
use std::os::unix::process::CommandExt;
use std::process::{Child, Command, ExitStatus};
use std::sync::atomic::{AtomicU8, Ordering};
use std::sync::mpsc::SyncSender;
use std::thread;
use std::time::{Duration, Instant};

use anyhow::{Context, Result, bail, ensure};

const UNINITIALIZED: u8 = 0;
const BATTERY: u8 = 1;
const AC: u8 = 2;
const FAILED: u8 = 3;
static POWER: AtomicU8 = AtomicU8::new(UNINITIALIZED);

#[derive(Debug)]
pub struct AcRequired;

impl fmt::Display for AcRequired {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(
            formatter,
            "Wallpaper Stash processing is paused until AC power is connected"
        )
    }
}

impl std::error::Error for AcRequired {}

fn read_ac() -> bool {
    match std::env::var("STASH_POWER").as_deref() {
        Ok("ac") => true,
        Ok("battery") => false,
        _ => apos::battery::ac_online() == Some(true),
    }
}

pub fn on_ac() -> bool {
    match POWER.load(Ordering::Relaxed) {
        UNINITIALIZED => read_ac(),
        state => state == AC,
    }
}

pub fn require_ac() -> Result<()> {
    check_monitor()?;
    if on_ac() {
        Ok(())
    } else {
        Err(AcRequired.into())
    }
}

pub fn check_monitor() -> Result<()> {
    ensure!(
        POWER.load(Ordering::Relaxed) != FAILED,
        "the power-supply event listener stopped"
    );
    Ok(())
}

pub fn watch(wake: Option<SyncSender<()>>) -> Result<()> {
    let socket = power_socket().context("subscribing to kernel power-supply events")?;
    // Read after subscribing so a power change during startup can't be missed.
    POWER.store(if read_ac() { AC } else { BATTERY }, Ordering::Relaxed);
    thread::Builder::new()
        .name("stash-power".into())
        .spawn(move || {
            let mut packet = [0_u8; 4096];
            loop {
                let size = unsafe {
                    libc::recv(
                        socket.as_raw_fd(),
                        packet.as_mut_ptr().cast(),
                        packet.len(),
                        0,
                    )
                };
                if size >= 0 {
                    if !is_power_event(&packet[..size as usize]) {
                        continue;
                    }
                } else {
                    let error = io::Error::last_os_error();
                    match error.raw_os_error() {
                        Some(libc::EINTR) => continue,
                        // Kernel events may have been dropped, so refresh from sysfs.
                        Some(libc::ENOBUFS) => (),
                        _ => {
                            eprintln!("Could not receive power-supply events: {error}");
                            POWER.store(FAILED, Ordering::Relaxed);
                            if let Some(wake) = &wake {
                                let _ = wake.try_send(());
                            }
                            return;
                        }
                    }
                }
                let state = if read_ac() { AC } else { BATTERY };
                if POWER.swap(state, Ordering::Relaxed) != state
                    && let Some(wake) = &wake
                {
                    let _ = wake.try_send(());
                }
            }
        })?;
    Ok(())
}

fn power_socket() -> io::Result<OwnedFd> {
    let fd = unsafe {
        libc::socket(
            libc::AF_NETLINK,
            libc::SOCK_DGRAM | libc::SOCK_CLOEXEC,
            libc::NETLINK_KOBJECT_UEVENT,
        )
    };
    if fd < 0 {
        return Err(io::Error::last_os_error());
    }
    let socket = unsafe { OwnedFd::from_raw_fd(fd) };
    let mut address: libc::sockaddr_nl = unsafe { std::mem::zeroed() };
    address.nl_family = libc::AF_NETLINK as libc::sa_family_t;
    address.nl_groups = 1; // Kernel uevents.
    let status = unsafe {
        libc::bind(
            socket.as_raw_fd(),
            (&raw const address).cast(),
            std::mem::size_of_val(&address) as libc::socklen_t,
        )
    };
    if status == 0 {
        Ok(socket)
    } else {
        Err(io::Error::last_os_error())
    }
}

fn is_power_event(packet: &[u8]) -> bool {
    packet
        .split(|byte| *byte == 0)
        .any(|field| field == b"SUBSYSTEM=power_supply")
}

pub fn run(command: &mut Command, timeout: Duration, stage: &str) -> Result<ExitStatus> {
    run_when_ready(command, timeout, stage, || true)
}

pub fn run_when_ready(
    command: &mut Command,
    timeout: Duration,
    stage: &str,
    ready: impl Fn() -> bool,
) -> Result<ExitStatus> {
    require_ac()?;
    let mut child = command.process_group(0).spawn()?;
    wait(&mut child, timeout, stage, on_ac, ready)
}

fn stop(child: &mut Child) {
    // Cancel the worker group so its decoder or downloader also exits.
    unsafe { libc::kill(-(child.id() as libc::pid_t), libc::SIGKILL) };
    let _ = child.wait();
}

fn wait(
    child: &mut Child,
    timeout: Duration,
    stage: &str,
    ac_online: impl Fn() -> bool,
    ready: impl Fn() -> bool,
) -> Result<ExitStatus> {
    let mut started = None;
    loop {
        // The listener refreshes this value on kernel events only.
        if !ac_online() {
            stop(child);
            return Err(AcRequired.into());
        }
        match child.try_wait() {
            Ok(Some(status)) => return Ok(status),
            Ok(None) => (),
            Err(error) => {
                stop(child);
                return Err(error.into());
            }
        }
        if started.is_none() && ready() {
            started = Some(Instant::now());
        }
        let elapsed = started.map_or(Duration::ZERO, |start| start.elapsed());
        if elapsed >= timeout {
            stop(child);
            bail!("{stage} timed out");
        }
        thread::sleep(Duration::from_millis(100).min(timeout - elapsed));
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::cell::Cell;

    #[test]
    fn only_power_supply_events_refresh_power_state() {
        assert!(is_power_event(
            b"change@/devices/ACAD\0ACTION=change\0SUBSYSTEM=power_supply\0"
        ));
        assert!(!is_power_event(
            b"add@/devices/usb1\0SUBSYSTEM=usb\0POWER=power_supply\0"
        ));
    }

    #[test]
    fn unplugging_terminates_and_reaps_the_worker() -> Result<()> {
        let mut child = Command::new("sleep").arg("30").process_group(0).spawn()?;
        let polls = Cell::new(0);
        let result = wait(
            &mut child,
            Duration::from_secs(5),
            "test worker",
            || {
                let poll = polls.get();
                polls.set(poll + 1);
                poll == 0
            },
            || false,
        );
        assert!(result.unwrap_err().is::<AcRequired>());
        assert!(child.try_wait()?.is_some());
        Ok(())
    }
}
