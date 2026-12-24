//! Processes that end with the test, and a private session bus.

use std::fs;
use std::io::{BufRead, BufReader};
use std::process::{Child, Command, Stdio};
use std::sync::mpsc::{Receiver, channel};
use std::time::Duration;

use tokio::time::timeout;
use zbus::Connection;

use super::{DEADLINE, STEP, TempDir};

/// Kills and reaps the process when dropped.
pub struct Process(pub Child);

impl Drop for Process {
    fn drop(&mut self) {
        let _ = self.0.kill();
        let _ = self.0.wait();
    }
}

/// A command whose process also dies if the test process is killed.
pub fn command(program: &str) -> Command {
    let mut command = Command::new("/usr/bin/setpriv");
    command.args(["--pdeathsig", "KILL", program]);
    command
}

/// The lines of a child's output, to read them with a deadline.
pub fn lines(output: impl std::io::Read + Send + 'static) -> Receiver<String> {
    let (tx, rx) = channel();
    std::thread::spawn(move || {
        for line in BufReader::new(output).lines().map_while(Result::ok) {
            if tx.send(line).is_err() {
                break;
            }
        }
    });
    rx
}

pub struct Bus {
    pub address: String,
    _daemon: Process,
}

impl Bus {
    /// A private session bus without any service that could be activated.
    pub fn start(dir: &TempDir) -> Self {
        let config = dir.join("bus.conf");
        fs::write(
            &config,
            format!(
                r#"<!DOCTYPE busconfig PUBLIC "-//freedesktop//DTD D-Bus Bus Configuration 1.0//EN" "http://www.freedesktop.org/standards/dbus/1.0/busconfig.dtd">
<busconfig>
  <type>session</type>
  <listen>unix:path={}</listen>
  <auth>EXTERNAL</auth>
  <policy context="default">
    <allow send_destination="*" eavesdrop="true"/>
    <allow eavesdrop="true"/>
    <allow own="*"/>
  </policy>
</busconfig>"#,
                dir.join("bus").display()
            ),
        )
        .expect("bus configuration");
        let mut daemon = Process(
            command("/usr/bin/dbus-daemon")
                .arg(format!("--config-file={}", config.display()))
                .args(["--nofork", "--print-address=1"])
                .stdout(Stdio::piped())
                .spawn()
                .expect("dbus-daemon"),
        );
        let address = lines(daemon.0.stdout.take().expect("stdout"))
            .recv_timeout(DEADLINE)
            .expect("the bus address");
        Self {
            address,
            _daemon: daemon,
        }
    }

    pub async fn connect(&self) -> Connection {
        let build = zbus::connection::Builder::address(self.address.as_str())
            .expect("address")
            .build();
        timeout(DEADLINE, build)
            .await
            .expect("connect in time")
            .expect("connect")
    }
}

/// Waits without blocking the runtime.
pub async fn until(what: &str, mut check: impl FnMut() -> bool) {
    within(DEADLINE, what, &mut check).await;
}

pub async fn within(limit: Duration, what: &str, check: &mut impl FnMut() -> bool) {
    let waited = timeout(limit, async {
        while !check() {
            tokio::time::sleep(STEP).await;
        }
    });
    assert!(waited.await.is_ok(), "timed out waiting for {what}");
}
