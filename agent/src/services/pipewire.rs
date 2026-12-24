//! `pw-dump --monitor`: stream splitter, object store and child process.

use std::collections::BTreeMap;
use std::path::{Path, PathBuf};
use std::process::Stdio;

use serde_json::{Map, Value};
use tokio::io::{AsyncBufReadExt, AsyncRead, BufReader};
use tokio::process::Command;
use tokio::sync::watch;

use super::model::{MAX_STRING, MEDIA_CLASSES, bounded};
use crate::audio::trigger::Trigger;
use crate::supervisor::SourceResult;

/// Largest accepted `pw-dump` document.
pub const MAX_DOCUMENT: usize = 16 * 1024 * 1024;
/// Most objects the store keeps.
pub const MAX_OBJECTS: usize = 4096;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum PwKind {
    Client,
    Node,
}

/// A running node the model lists, or a client, with only the properties it
/// needs.
/// A property that is absent or falsy in Python's sense is empty.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct PwObject {
    pub id: u32,
    pub kind: PwKind,
    pub client_id: Option<u32>,
    pub media_class: String,
    pub node_name: String,
    pub media_name: String,
    pub node_description: String,
    pub application_name: String,
    pub process_binary: String,
    /// `stream.capture.sink`
    pub capture_sink: bool,
}

/// A document grew beyond [`MAX_DOCUMENT`].
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct TooLarge;

/// Cuts the byte stream of `pw-dump` into its top-level JSON arrays.
#[derive(Debug, Default)]
pub struct Splitter {
    document: Vec<u8>,
    depth: usize,
    in_string: bool,
    escaped: bool,
}

impl Splitter {
    /// Takes the next bytes and returns the documents that are now complete.
    /// Bytes that are no JSON come out as a document the parser rejects.
    pub fn push(&mut self, chunk: &[u8]) -> Result<Vec<Vec<u8>>, TooLarge> {
        let mut documents = Vec::new();
        for &byte in chunk {
            if self.document.is_empty() && byte.is_ascii_whitespace() {
                continue;
            }
            if self.document.len() >= MAX_DOCUMENT {
                return Err(TooLarge);
            }
            self.document.push(byte);
            if self.in_string {
                if self.escaped {
                    self.escaped = false;
                } else if byte == b'\\' {
                    self.escaped = true;
                } else if byte == b'"' {
                    self.in_string = false;
                }
                continue;
            }
            match byte {
                b'"' => self.in_string = true,
                b'[' | b'{' => self.depth += 1,
                b']' | b'}' => self.depth = self.depth.saturating_sub(1),
                _ => {}
            }
            if self.depth == 0 && !self.in_string {
                documents.push(std::mem::take(&mut self.document));
            }
        }
        Ok(documents)
    }
}

/// A property as the probe reads it: `str(value or "")`.
fn text(props: Option<&Map<String, Value>>, key: &str) -> String {
    match props.and_then(|props| props.get(key)) {
        Some(Value::String(text)) => bounded(text, MAX_STRING),
        Some(Value::Bool(true)) => "True".to_string(),
        Some(Value::Number(n)) if n.as_f64() != Some(0.0) => n.to_string(),
        _ => String::new(),
    }
}

fn flag(props: Option<&Map<String, Value>>, key: &str) -> bool {
    match props.and_then(|props| props.get(key)) {
        Some(Value::Bool(value)) => *value,
        Some(Value::String(text)) => {
            ["1", "true", "yes"].contains(&text.trim().to_lowercase().as_str())
        }
        Some(Value::Number(n)) => n.as_u64() == Some(1),
        _ => false,
    }
}

/// What the store keeps of one entry of a document; `None`: nothing, so an
/// earlier object with this id is gone.
fn kept(id: u32, entry: &Value) -> Option<PwObject> {
    let kind = match entry.get("type")?.as_str()? {
        "PipeWire:Interface:Client" => PwKind::Client,
        "PipeWire:Interface:Node" => PwKind::Node,
        _ => return None,
    };
    let info = match entry.get("info") {
        Some(Value::Null) => return None,
        info => info,
    };
    let props = info
        .and_then(|info| info.get("props"))
        .and_then(Value::as_object);
    let mut object = PwObject {
        id,
        kind,
        client_id: None,
        media_class: String::new(),
        node_name: String::new(),
        media_name: String::new(),
        node_description: String::new(),
        application_name: text(props, "application.name"),
        process_binary: String::new(),
        capture_sink: false,
    };
    if kind == PwKind::Node {
        if info.and_then(|info| info.get("state"))?.as_str()? != "running" {
            return None;
        }
        object.client_id = props
            .and_then(|props| props.get("client.id"))
            .and_then(Value::as_u64)
            .and_then(|id| u32::try_from(id).ok());
        object.media_class = text(props, "media.class");
        if !MEDIA_CLASSES.contains(&object.media_class.as_str()) {
            return None;
        }
        object.node_name = text(props, "node.name");
        object.media_name = text(props, "media.name");
        object.node_description = text(props, "node.description");
        object.process_binary = text(props, "application.process.binary");
        object.capture_sink = flag(props, "stream.capture.sink");
    }
    Some(object)
}

/// The objects `pw-dump` has described so far.
#[derive(Debug, Default)]
pub struct ObjectStore {
    objects: BTreeMap<u32, PwObject>,
}

impl ObjectStore {
    /// Applies one document (an array of objects, `"info": null` removes).
    /// Returns whether anything the model reads has changed: a node, or a
    /// client that a node names.
    pub fn apply(&mut self, document: &Value) -> bool {
        let mut changed = false;
        for entry in document.as_array().into_iter().flatten() {
            let Some(id) = entry
                .get("id")
                .and_then(Value::as_u64)
                .and_then(|id| u32::try_from(id).ok())
            else {
                continue;
            };
            let Some(object) = kept(id, entry) else {
                if let Some(old) = self.objects.remove(&id) {
                    changed |= old.kind == PwKind::Node || self.named(id);
                }
                continue;
            };
            let room = self.objects.len() < MAX_OBJECTS || self.objects.contains_key(&id);
            if room && self.objects.get(&id) != Some(&object) {
                let node = object.kind == PwKind::Node;
                let old = self.objects.insert(id, object);
                changed |=
                    node || old.is_some_and(|old| old.kind == PwKind::Node) || self.named(id);
            }
        }
        changed
    }

    /// Whether a node names the client `id`.
    fn named(&self, id: u32) -> bool {
        self.objects
            .values()
            .any(|object| object.client_id == Some(id))
    }

    /// Everything kept, in ascending id.
    pub fn objects(&self) -> Vec<PwObject> {
        self.objects.values().cloned().collect()
    }
}

#[derive(Clone, Debug)]
pub struct PipeWireConfig {
    /// The `pw-dump` program; started with `--monitor --no-colors`.
    pub program: PathBuf,
    /// The PipeWire socket. While it does not exist nothing is started.
    /// `None` (`PIPEWIRE_REMOTE` is set): do not check.
    pub socket: Option<PathBuf>,
}

/// One run of the source: one `pw-dump`, until it ends. Sends an empty list
/// before it returns. Dropping the future kills the child. `audio` counts what
/// may have changed the audio state, the end of `pw-dump` included.
pub async fn run(
    config: PipeWireConfig,
    objects: watch::Sender<Vec<PwObject>>,
    audio: watch::Sender<u64>,
) -> SourceResult {
    if let Some(socket) = &config.socket
        && !tokio::fs::try_exists(socket).await.unwrap_or(false)
    {
        return Err(format!("no PipeWire socket at {}", socket.display()));
    }
    let result = follow(&config.program, &objects, &audio).await;
    audio.send_modify(|count| *count += 1);
    objects.send_if_modified(|list| {
        let had_any = !list.is_empty();
        list.clear();
        had_any
    });
    result
}

async fn follow(
    program: &Path,
    objects: &watch::Sender<Vec<PwObject>>,
    audio: &watch::Sender<u64>,
) -> SourceResult {
    let mut child = Command::new(program)
        .args(["--monitor", "--no-colors"])
        .stdin(Stdio::null())
        .stdout(Stdio::piped())
        // An unread pipe would block the child.
        .stderr(Stdio::null())
        .kill_on_drop(true)
        .spawn()
        .map_err(|e| format!("{}: {e}", program.display()))?;
    let result = match child.stdout.take() {
        Some(output) => read(output, objects, audio).await,
        None => Err("pw-dump has no output".to_string()),
    };
    // Kills it if it still runs, and reaps it.
    let _ = child.kill().await;
    result
}

/// Publishes the objects of the first document and of every one that changes
/// them. Ends only with a fault: after one, the store cannot be trusted.
async fn read(
    output: impl AsyncRead + Unpin,
    objects: &watch::Sender<Vec<PwObject>>,
    audio: &watch::Sender<u64>,
) -> SourceResult {
    let mut reader = BufReader::with_capacity(64 * 1024, output);
    let mut splitter = Splitter::default();
    let mut store = ObjectStore::default();
    let mut trigger = Trigger::default();
    let mut first = true;
    loop {
        let chunk = reader
            .fill_buf()
            .await
            .map_err(|e| format!("reading pw-dump: {e}"))?;
        if chunk.is_empty() {
            return Err("pw-dump ended".to_string());
        }
        let length = chunk.len();
        let documents = splitter
            .push(chunk)
            .map_err(|TooLarge| "a pw-dump document is too large".to_string())?;
        reader.consume(length);
        for document in documents {
            let document: Value = serde_json::from_slice(&document)
                .map_err(|e| format!("broken pw-dump document: {e}"))?;
            if trigger.apply(&document) {
                audio.send_modify(|count| *count += 1);
            }
            if store.apply(&document) || first {
                first = false;
                objects.send_replace(store.objects());
            }
        }
    }
}
