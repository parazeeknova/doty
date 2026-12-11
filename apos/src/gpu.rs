//! Cross-service GPU arbitration for processes running as the same user.
//!
//! Tutor requests announce themselves before waiting for the GPU. Stash checks
//! that gate before taking the GPU and between images. A waiting Stash worker
//! also signals that an idle Tutor model should give up its cached lease.

use std::fs::{DirBuilder, File, OpenOptions, TryLockError};
use std::io;
use std::os::fd::AsRawFd;
use std::os::unix::{
    fs::{DirBuilderExt, OpenOptionsExt},
    process::CommandExt,
};
use std::path::PathBuf;
use std::process::Command;

pub struct Coordinator {
    directory: PathBuf,
}

pub struct Lease {
    file: File,
}

impl Lease {
    pub fn try_clone(&self) -> io::Result<Self> {
        Ok(Self {
            file: self.file.try_clone()?,
        })
    }

    pub fn inherit_in(&self, command: &mut Command) -> io::Result<()> {
        let file = self.file.try_clone()?;
        // Keep the lease if the supervisor dies before its model subprocess.
        // Only the child changes its descriptor flags, immediately before exec.
        unsafe {
            command.pre_exec(move || {
                if libc::fcntl(file.as_raw_fd(), libc::F_SETFD, 0) == -1 {
                    return Err(io::Error::last_os_error());
                }
                Ok(())
            });
        }
        Ok(())
    }
}

impl Coordinator {
    pub fn for_current_user() -> Self {
        // The system watcher and user daemon may have different XDG settings.
        Self {
            directory: crate::home_dir().join(".local/state/apos/gpu"),
        }
    }

    fn open(&self, name: &str) -> io::Result<File> {
        DirBuilder::new()
            .recursive(true)
            .mode(0o700)
            .create(&self.directory)?;
        OpenOptions::new()
            .read(true)
            .write(true)
            .create(true)
            .truncate(false)
            .mode(0o600)
            .custom_flags(libc::O_NOFOLLOW)
            .open(self.directory.join(name))
    }

    fn announce(&self, name: &str) -> io::Result<Lease> {
        let lock = self.open(name)?;
        lock.lock_shared()?;
        Ok(Lease { file: lock })
    }

    fn try_exclusive(&self, name: &str) -> io::Result<Option<Lease>> {
        let lock = self.open(name)?;
        match lock.try_lock() {
            Ok(()) => Ok(Some(Lease { file: lock })),
            Err(TryLockError::WouldBlock) => Ok(None),
            Err(TryLockError::Error(error)) => Err(error),
        }
    }

    pub fn request_tutor(&self) -> io::Result<Lease> {
        self.announce("tutor-request.lock")
    }

    pub fn request_stash(&self) -> io::Result<Lease> {
        self.announce("stash-request.lock")
    }

    pub fn tutor_requested(&self) -> io::Result<bool> {
        Ok(self.try_exclusive("tutor-request.lock")?.is_none())
    }

    pub fn stash_requested(&self) -> io::Result<bool> {
        Ok(self.try_exclusive("stash-request.lock")?.is_none())
    }

    pub fn another_tutor_needs_device(&self) -> io::Result<bool> {
        Ok(self.try_exclusive("tutor-device-request.lock")?.is_none())
    }

    pub fn acquire_for_tutor(&self) -> io::Result<Lease> {
        if let Some(lease) = self.try_exclusive("device.lock")? {
            return Ok(lease);
        }
        let _waiting = self.announce("tutor-device-request.lock")?;
        let lock = self.open("device.lock")?;
        lock.lock()?;
        Ok(Lease { file: lock })
    }

    pub fn try_acquire_for_stash(&self) -> io::Result<Option<Lease>> {
        let Some(_gate) = self.try_exclusive("tutor-request.lock")? else {
            return Ok(None);
        };
        self.try_exclusive("device.lock")
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn tutor_requests_take_priority_and_leases_release_on_drop() -> io::Result<()> {
        let directory = tempfile::tempdir()?;
        let coordinator = Coordinator {
            directory: directory.path().into(),
        };
        let stash = coordinator.try_acquire_for_stash()?.unwrap();
        let tutor_request = coordinator.request_tutor()?;
        assert!(coordinator.tutor_requested()?);
        drop(stash);
        assert!(coordinator.try_acquire_for_stash()?.is_none());
        let tutor = coordinator.acquire_for_tutor()?;
        drop(tutor_request);

        let stash_request = coordinator.request_stash()?;
        assert!(coordinator.stash_requested()?);
        assert!(coordinator.try_acquire_for_stash()?.is_none());
        drop(tutor);
        assert!(coordinator.try_acquire_for_stash()?.is_some());
        drop(stash_request);
        assert!(!coordinator.stash_requested()?);
        Ok(())
    }

    #[test]
    fn model_child_retains_lease_until_it_exits() -> io::Result<()> {
        let directory = tempfile::tempdir()?;
        let coordinator = Coordinator {
            directory: directory.path().into(),
        };
        let lease = coordinator.acquire_for_tutor()?;
        let mut child = {
            let mut command = Command::new("sleep");
            command.arg("30");
            lease.inherit_in(&mut command)?;
            command.spawn()?
        };
        drop(lease);
        let blocked_while_child_lives = coordinator.try_acquire_for_stash()?.is_none();
        child.kill()?;
        child.wait()?;
        assert!(blocked_while_child_lives);
        assert!(coordinator.try_acquire_for_stash()?.is_some());
        Ok(())
    }

    #[test]
    fn a_second_tutor_signals_that_it_needs_the_cached_device() -> io::Result<()> {
        use std::thread;
        use std::time::{Duration, Instant};

        let directory = tempfile::tempdir()?;
        let coordinator = Coordinator {
            directory: directory.path().into(),
        };
        let first = coordinator.acquire_for_tutor()?;
        thread::scope(|scope| -> io::Result<()> {
            let second = scope.spawn(|| coordinator.acquire_for_tutor());
            let deadline = Instant::now() + Duration::from_secs(2);
            let noticed = loop {
                match coordinator.another_tutor_needs_device() {
                    Ok(false) if Instant::now() < deadline => {
                        thread::sleep(Duration::from_millis(5));
                    }
                    result => break result,
                }
            };
            drop(first);
            let _second = second.join().unwrap()?;
            assert!(noticed?);
            assert!(!coordinator.another_tutor_needs_device()?);
            Ok(())
        })
    }
}
