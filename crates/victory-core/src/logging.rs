//! One tracing setup for every binary.
//!
//! Filter with `VICTORY_LOG` (falls back to `RUST_LOG`), e.g.
//! `VICTORY_LOG=victory_loader=trace,info`. Debug and trace output exist
//! only in builds with the `diagnostics` feature; a plain release build
//! logs info and above whatever the filter asks for.

use std::fs::{self, File, OpenOptions};
use std::io::{self, Write};
use std::path::PathBuf;
use std::sync::{Arc, Mutex};
use std::time::{SystemTime, UNIX_EPOCH};
use tracing_subscriber::EnvFilter;
use tracing_subscriber::filter::LevelFilter;
use tracing_subscriber::fmt::MakeWriter;
use tracing_subscriber::layer::SubscriberExt;
use tracing_subscriber::util::SubscriberInitExt;

/// Non-path renderer switches that help compare performance runs. Avoid
/// logging arbitrary VICTORY_* values because some options contain local paths
/// or memory addresses that users may not want to share.
const PERFORMANCE_SETTINGS: &[&str] = &[
    "VICTORY_RELAY",
    "VICTORY_LATE_WAIT",
    "VICTORY_WIDE_BACK",
    "VICTORY_WIDE_REFRESH",
    "VICTORY_INDIRECT_WINDOW",
    "VICTORY_CARD_BUFFERS_MIN_KB",
    "VICTORY_CARD_BUFFERS_MIN_MB",
    "VICTORY_CARD_BUFFERS_MB",
    "VICTORY_PORT_CONSTANTS",
    "VICTORY_PORT_DESCRIPTORS",
    "VICTORY_PORT_CBV",
    "VICTORY_PORT_GUARD",
    "VICTORY_PORT_JOURNAL",
    "VICTORY_TEXTURE_NO_WAIT",
    "VICTORY_CARD_REHASH_RUNS",
    "VICTORY_JOIN_COPIES",
    "VICTORY_RELAY_COPY",
    "VICTORY_CARD_STEPS",
    "VICTORY_INDIRECT_BATCH",
    "VICTORY_MAP_THREADS",
    "VICTORY_TITLE_PRIORITIES",
    "VICTORY_CARD_AWAKE",
    "VICTORY_SHOW_AFTER",
    "VICTORY_AMBIENT",
    "VICTORY_THIN",
    "VICTORY_JOIN_PARTS",
    "VICTORY_UPLOAD_AHEAD",
    "VICTORY_FSR_4K",
    "VICTORY_FSR_SERIES_S",
    "VICTORY_OUTPUT",
    "VICTORY_FFX_SCALE",
    "VICTORY_UPSCALER",
    "VICTORY_TEXTURE_STORE",
    "VICTORY_TEXTURE_BUDGET_MB",
    "VICTORY_WINDOWS_BAR_MB",
    "VICTORY_PANEL",
];

/// The most verbose level this build can log.
const CAP: LevelFilter = if cfg!(feature = "diagnostics") {
    LevelFilter::TRACE
} else {
    LevelFilter::INFO
};

pub fn init(default_level: &str) {
    let filter = std::env::var("VICTORY_LOG")
        .or_else(|_| std::env::var("RUST_LOG"))
        .ok()
        .and_then(|v| EnvFilter::try_new(v).ok())
        .unwrap_or_else(|| EnvFilter::new(default_level));
    let stderr = tracing_subscriber::fmt::layer()
        .with_target(true)
        .with_writer(std::io::stderr);
    match create_log_file() {
        Ok((path, file)) => {
            eprintln!("VIctory: local run log: {}", path.display());
            let disk = tracing_subscriber::fmt::layer()
                .with_target(true)
                .with_writer(SharedFile(Arc::new(Mutex::new(io::BufWriter::new(file)))));
            let _ = tracing_subscriber::registry()
                .with(CAP)
                .with(filter)
                .with(stderr)
                .with(disk)
                .try_init();
        }
        Err(error) => {
            eprintln!("VIctory: automatic log file unavailable: {error}");
            let _ = tracing_subscriber::registry()
                .with(CAP)
                .with(filter)
                .with(stderr)
                .try_init();
        }
    }
    let settings = performance_settings();
    tracing::info!(target: "victory_config", explicit_switches = %settings, "performance settings for this run");
}

fn performance_settings() -> String {
    PERFORMANCE_SETTINGS
        .iter()
        .filter_map(|name| {
            std::env::var(name)
                .ok()
                .map(|value| format!("{name}={value:?}"))
        })
        .collect::<Vec<_>>()
        .join(" ")
}

/// A shared append target so the stderr and file layers can format the same
/// event without moving the file between writer instances.
#[derive(Clone)]
struct SharedFile(Arc<Mutex<io::BufWriter<File>>>);

struct FileWriter(Arc<Mutex<io::BufWriter<File>>>);

impl<'a> MakeWriter<'a> for SharedFile {
    type Writer = FileWriter;

    fn make_writer(&'a self) -> Self::Writer {
        FileWriter(Arc::clone(&self.0))
    }
}

impl Write for FileWriter {
    fn write(&mut self, bytes: &[u8]) -> io::Result<usize> {
        let mut file = self.0.lock().unwrap_or_else(|error| error.into_inner());
        let written = file.write(bytes)?;
        // Keep the once-per-second measurements durable even if a later
        // device fault terminates the process before the buffer fills.
        if bytes
            .windows(b"victory_perf".len())
            .any(|window| window == b"victory_perf")
        {
            file.flush()?;
        }
        Ok(written)
    }

    fn flush(&mut self) -> io::Result<()> {
        self.0
            .lock()
            .unwrap_or_else(|error| error.into_inner())
            .flush()
    }
}

/// Create a unique per-process log outside every VIctory source tree.
/// `VICTORY_LOG_DIR` may select another safe local folder.
fn create_log_file() -> io::Result<(PathBuf, File)> {
    let directory = std::env::var_os("VICTORY_LOG_DIR")
        .filter(|value| !value.is_empty())
        .map(PathBuf::from)
        .or_else(|| {
            std::env::var_os("LOCALAPPDATA")
                .or_else(|| std::env::var_os("XDG_STATE_HOME"))
                .map(PathBuf::from)
                .map(|base| base.join("victory").join("logs"))
        })
        .or_else(|| {
            std::env::var_os("HOME").map(PathBuf::from).map(|home| {
                home.join(".local")
                    .join("state")
                    .join("victory")
                    .join("logs")
            })
        })
        .ok_or_else(|| io::Error::other("set LOCALAPPDATA or VICTORY_LOG_DIR"))?;
    crate::policy::ensure_outside_repo(&directory).map_err(io::Error::other)?;
    fs::create_dir_all(&directory)?;
    let timestamp = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap_or_default()
        .as_millis();
    let path = directory.join(format!("run-{timestamp}-{}.log", std::process::id()));
    let file = OpenOptions::new()
        .write(true)
        .create_new(true)
        .open(&path)?;
    Ok((path, file))
}
