use std::{
    fs::File,
    io::{self, Read},
    os::fd::{AsFd, AsRawFd, FromRawFd, RawFd},
    sync::Mutex,
    time::{Duration, Instant},
};

use wayland_protocols::ext::data_control::v1::client::ext_data_control_offer_v1::ExtDataControlOfferV1;

use crate::extras::ClipboardContext;

const MAX_BYTES: usize = 4096;
const TIMEOUT: Duration = Duration::from_millis(500);

#[derive(Default)]
pub struct OfferTypes(Mutex<(Option<String>, bool)>);

impl OfferTypes {
    pub fn add(&self, mime: String) {
        let mut state = self.0.lock().unwrap();
        let lower = mime.to_ascii_lowercase();
        if lower.contains("password") || lower.contains("sensitive") || lower.contains("concealed")
        {
            state.1 = true;
        }
        if matches!(
            lower.as_str(),
            "text/plain;charset=utf-8" | "text/plain" | "utf8_string"
        ) && (state.0.is_none() || lower == "text/plain;charset=utf-8")
        {
            state.0 = Some(mime);
        }
    }

    fn preferred(&self) -> Option<String> {
        let state = self.0.lock().unwrap();
        if state.1 { None } else { state.0.clone() }
    }
}

struct Transfer {
    reader: File,
    bytes: Vec<u8>,
    started: Instant,
}

impl Transfer {
    fn read(&mut self) -> io::Result<Option<ClipboardContext>> {
        let mut chunk = [0; 1024];
        loop {
            match self.reader.read(&mut chunk) {
                Ok(0) => {
                    let context = std::str::from_utf8(&self.bytes)
                        .map(ClipboardContext::from_text)
                        .unwrap_or_default();
                    return Ok(Some(context));
                }
                Ok(n) if self.bytes.len() + n <= MAX_BYTES => {
                    self.bytes.extend_from_slice(&chunk[..n])
                }
                Ok(_) => return Ok(Some(ClipboardContext::default())),
                Err(error) if error.kind() == io::ErrorKind::WouldBlock => return Ok(None),
                Err(error) => return Err(error),
            }
        }
    }
}

#[derive(Default)]
pub struct Clipboard {
    offer: Option<ExtDataControlOfferV1>,
    pending: Option<Transfer>,
    read: bool,
    pub context: ClipboardContext,
}

impl Clipboard {
    pub fn selection(&mut self, offer: Option<ExtDataControlOfferV1>) {
        if let Some(old) = std::mem::replace(&mut self.offer, offer) {
            old.destroy();
        }
        self.clear();
    }

    pub fn clear(&mut self) {
        self.context = ClipboardContext::default();
        self.pending = None;
        self.read = false;
    }

    pub fn start(&mut self) {
        if self.read {
            return;
        }
        self.read = true;
        use wayland_client::Proxy;
        let Some((offer, mime)) = self.offer.as_ref().and_then(|offer| {
            offer
                .data::<OfferTypes>()?
                .preferred()
                .map(|mime| (offer, mime))
        }) else {
            return;
        };
        let mut descriptors = [0; 2];
        if unsafe { libc::pipe2(descriptors.as_mut_ptr(), libc::O_CLOEXEC) } == -1 {
            return;
        }
        let reader = unsafe { File::from_raw_fd(descriptors[0]) };
        let writer = unsafe { File::from_raw_fd(descriptors[1]) };
        if unsafe { libc::fcntl(reader.as_raw_fd(), libc::F_SETFL, libc::O_NONBLOCK) } == -1 {
            return;
        }
        offer.receive(mime, writer.as_fd());
        self.pending = Some(Transfer {
            reader,
            bytes: Vec::new(),
            started: Instant::now(),
        });
    }

    pub fn poll_fd(&self) -> RawFd {
        self.pending
            .as_ref()
            .map_or(-1, |transfer| transfer.reader.as_raw_fd())
    }

    pub fn step(&mut self) -> bool {
        let Some(transfer) = &mut self.pending else {
            return false;
        };
        let context = if transfer.started.elapsed() < TIMEOUT {
            match transfer.read() {
                Ok(Some(context)) => context,
                Ok(None) => return false,
                Err(_) => ClipboardContext::default(),
            }
        } else {
            ClipboardContext::default()
        };
        self.pending = None;
        self.context = context;
        true
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn password_manager_offers_are_not_read_as_plain_text() {
        let types = OfferTypes::default();
        types.add("text/plain".into());
        assert_eq!(types.preferred().as_deref(), Some("text/plain"));
        types.add("application/x-kde-passwordManagerHint".into());
        assert_eq!(types.preferred(), None);
    }
}
