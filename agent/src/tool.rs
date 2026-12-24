//! Runs a program to its end, with a limit on its time and output.

use std::path::Path;
use std::process::Stdio;
use std::time::Duration;

use tokio::io::AsyncReadExt;
use tokio::process::Command;
use tokio::time::timeout;

const MAX_OUTPUT: u64 = 1024 * 1024;

/// What the program printed. `Ok(None)`: it failed. An error: it could not be
/// started, or it was stopped at its limit. Waits for all that hold its output.
pub async fn run(
    program: &Path,
    arguments: &[&str],
    limit: Duration,
) -> Result<Option<String>, String> {
    end(program, arguments, limit, Stdio::piped()).await
}

/// Whether the program ended well. Only its own end counts: a child that it
/// leaves behind holds nothing up.
pub async fn succeeds(program: &Path, arguments: &[&str], limit: Duration) -> Result<bool, String> {
    let output = end(program, arguments, limit, Stdio::null()).await?;
    Ok(output.is_some())
}

async fn end(
    program: &Path,
    arguments: &[&str],
    limit: Duration,
    stdout: Stdio,
) -> Result<Option<String>, String> {
    let name = program.file_name().unwrap_or_default().to_string_lossy();
    let mut child = Command::new(program)
        .args(arguments)
        .stdin(Stdio::null())
        .stdout(stdout)
        .stderr(Stdio::null())
        .kill_on_drop(true)
        .spawn()
        .map_err(|e| format!("{name}: {e}"))?;
    let mut output = Vec::new();
    let run = async {
        if let Some(stdout) = child.stdout.take() {
            stdout.take(MAX_OUTPUT).read_to_end(&mut output).await?;
        }
        child.wait().await
    };
    let ended = timeout(limit, run).await;
    match ended {
        Ok(Ok(status)) if status.success() => {
            Ok(Some(String::from_utf8_lossy(&output).into_owned()))
        }
        Ok(Ok(_)) => Ok(None),
        Ok(Err(e)) => Err(format!("{name}: {e}")),
        Err(_) => {
            // Killed and reaped, so that nothing is left of it.
            let _ = child.kill().await;
            Err(format!("{name}: no answer within {} s", limit.as_secs()))
        }
    }
}
