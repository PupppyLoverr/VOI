//! Downloads the on-device voice runtime and models into ~/.vouy/voice/.
//!
//! Every file comes from the official sherpa-onnx GitHub releases with a
//! pinned size and sha256. Downloads resume (`curl -C -`, the same curl the
//! app already uses for its other downloads), are checked, then moved into
//! place with a rename so a half-written folder is never used.

use std::io::Read;
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::sync::{Mutex, OnceLock};
use std::time::Duration;

use sha2::{Digest, Sha256};

const BASE: &str = "https://github.com/k2-fsa/sherpa-onnx/releases/download";

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Kind {
    /// A single file saved as `dest` (relative to the voice folder).
    File,
    /// A .tar.bz2 whose `inner` folder (relative to the archive's top
    /// folder; empty = the top folder itself) becomes `dest`.
    TarBz2 { inner: &'static str },
}

#[derive(Clone, Copy, Debug)]
pub struct Asset {
    pub label: &'static str,
    pub url_path: &'static str,
    pub size: u64,
    pub sha256: &'static str,
    pub kind: Kind,
    pub dest: &'static str,
    /// A file inside `dest` that proves the install finished.
    pub marker: &'static str,
}

impl Asset {
    pub fn url(&self) -> String {
        format!("{BASE}/{}", self.url_path)
    }
}

/// sherpa-onnx runtime (C API + onnxruntime) for this OS and CPU.
pub fn runtime_asset() -> Option<Asset> {
    let lib = Kind::TarBz2 { inner: "lib" };
    let (url_path, size, sha256, marker) = if cfg!(all(target_os = "linux", target_arch = "x86_64"))
    {
        (
            "v1.13.0/sherpa-onnx-v1.13.0-linux-x64-shared.tar.bz2",
            26_751_966,
            "4f6d6d406819cc6637a3c940454de6f0592c46a2423224407da23883b25e73ac",
            "libsherpa-onnx-c-api.so",
        )
    } else if cfg!(all(target_os = "linux", target_arch = "aarch64")) {
        (
            "v1.13.0/sherpa-onnx-v1.13.0-linux-aarch64-shared-cpu.tar.bz2",
            26_578_779,
            "201c3774aff0f5add9eb3097092f94b0d330eb4b0f90676ca9f02dddfb79b800",
            "libsherpa-onnx-c-api.so",
        )
    } else if cfg!(all(target_os = "windows", target_arch = "x86_64")) {
        (
            "v1.13.0/sherpa-onnx-v1.13.0-win-x64-shared-MD-Release.tar.bz2",
            19_059_518,
            "2d7342d3ed1a19ccb08631f3d82d4d494d699e2730053999b7aa9eb7dd76b740",
            "sherpa-onnx-c-api.dll",
        )
    } else if cfg!(all(target_os = "windows", target_arch = "aarch64")) {
        (
            "v1.13.0/sherpa-onnx-v1.13.0-win-arm64-shared-MD-Release.tar.bz2",
            18_297_244,
            "0a669b4ca814621036232c7c6598f0c6097e9932179a79fd81dabb7912e47e22",
            "sherpa-onnx-c-api.dll",
        )
    } else if cfg!(target_os = "macos") {
        (
            "v1.13.0/sherpa-onnx-v1.13.0-osx-universal2-shared.tar.bz2",
            55_064_230,
            "c906fb89e82ae19380a3d67b711f8eb73d1c5a0777c63966bc7d739f5761e0e1",
            "libsherpa-onnx-c-api.dylib",
        )
    } else {
        return None;
    };
    Some(Asset {
        label: "Voice runtime",
        url_path,
        size,
        sha256,
        kind: lib,
        dest: "runtime",
        marker,
    })
}

pub const VAD: Asset = Asset {
    label: "Voice detection (Silero VAD v5)",
    url_path: "asr-models/silero_vad_v5.onnx",
    size: 2_313_101,
    sha256: "6b99cbfd39246b6706f98ec13c7c50c6b299181f2474fa05cbc8046acc274396",
    kind: Kind::File,
    dest: "silero_vad_v5.onnx",
    marker: "",
};

pub const STT: Asset = Asset {
    label: "Speech to text (Moonshine tiny, int8)",
    url_path: "asr-models/sherpa-onnx-moonshine-tiny-en-int8.tar.bz2",
    size: 107_600_538,
    sha256: "d5fe6ec4334fef36255b2a4010412cad4c007e33103fec62fb5d17cad88086f2",
    kind: Kind::TarBz2 { inner: "" },
    dest: "stt",
    marker: "cached_decode.int8.onnx",
};

/// Default voice: Piper (VITS), LibriTTS-R medium. Fast on any CPU and
/// 904 speakers, so every Crew teammate can sound different.
pub const TTS_PIPER: Asset = Asset {
    label: "Text to speech (Piper, 904 voices)",
    url_path: "tts-models/vits-piper-en_US-libritts_r-medium.tar.bz2",
    size: 82_038_311,
    sha256: "10dc268f3e371696d721486123e2705a9fc1faa113491979fde4d88dba1f1b1c",
    kind: Kind::TarBz2 { inner: "" },
    dest: "tts-piper",
    marker: "en_US-libritts_r-medium.onnx",
};

/// Optional voice: Kokoro (int8, 11 voices). More natural, but several
/// times slower than Piper on CPUs without fast int8 support.
pub const TTS_KOKORO: Asset = Asset {
    label: "Text to speech (Kokoro, int8, 11 voices)",
    url_path: "tts-models/kokoro-int8-en-v0_19.tar.bz2",
    size: 103_248_205,
    sha256: "c9f0dd393615805b0bab050c340834d5e684e732aec91c0e860cd30e982c08bd",
    kind: Kind::TarBz2 { inner: "" },
    dest: "tts-kokoro",
    marker: "model.int8.onnx",
};

/// The voice model picked in settings.
pub fn tts_asset() -> Asset {
    if crate::config::voice_local_tts() == "kokoro" {
        TTS_KOKORO
    } else {
        TTS_PIPER
    }
}

/// Everything this OS needs, runtime first.
pub fn assets() -> Vec<Asset> {
    let mut v: Vec<Asset> = runtime_asset().into_iter().collect();
    v.extend([VAD, STT, tts_asset()]);
    v
}

/// Total bytes downloaded for a full install on this OS.
pub fn download_size() -> u64 {
    assets().iter().map(|a| a.size).sum()
}

pub fn installed(root: &Path, a: &Asset) -> bool {
    let dest = root.join(a.dest);
    match a.kind {
        Kind::File => dest.metadata().is_ok_and(|m| m.len() == a.size),
        Kind::TarBz2 { .. } => dest.join(a.marker).is_file(),
    }
}

pub fn all_installed(root: &Path) -> bool {
    runtime_asset().is_some() && assets().iter().all(|a| installed(root, a))
}

#[derive(Clone, Debug, Default)]
pub struct Progress {
    pub active: bool,
    pub step: String,
    pub done: u64,
    pub total: u64,
    pub error: Option<String>,
}

static PROGRESS: OnceLock<Mutex<Progress>> = OnceLock::new();

fn progress_lock() -> &'static Mutex<Progress> {
    PROGRESS.get_or_init(|| Mutex::new(Progress::default()))
}

pub fn progress() -> Progress {
    progress_lock()
        .lock()
        .map(|p| p.clone())
        .unwrap_or_default()
}

fn set_progress(f: impl FnOnce(&mut Progress)) {
    if let Ok(mut p) = progress_lock().lock() {
        f(&mut p);
    }
}

/// Starts the install on a background thread. Returns false when one is
/// already running.
pub fn start_install(root: PathBuf) -> bool {
    {
        let Ok(mut p) = progress_lock().lock() else {
            return false;
        };
        if p.active {
            return false;
        }
        *p = Progress {
            active: true,
            step: "Preparing...".into(),
            total: download_size(),
            ..Default::default()
        };
    }
    std::thread::spawn(move || {
        let res = install_all(&root);
        set_progress(|p| {
            p.active = false;
            match res {
                Ok(()) => {
                    p.step = "On-device voice ready".into();
                    p.error = None;
                    p.done = p.total;
                }
                Err(e) => {
                    p.step.clear();
                    p.error = Some(e);
                }
            }
        });
    });
    true
}

/// Installs every missing asset, blocking. Safe to call again after a
/// failure: finished parts are kept and partial downloads resume.
pub fn install_all(root: &Path) -> Result<(), String> {
    if runtime_asset().is_none() {
        return Err("On-device voice is not available for this CPU yet.".into());
    }
    std::fs::create_dir_all(root.join("downloads")).map_err(|e| e.to_string())?;
    let all = assets();
    let mut base = 0u64;
    for a in &all {
        if !installed(root, a) {
            set_progress(|p| p.step = format!("Downloading {}...", a.label));
            install_one(root, a, base)?;
        }
        base += a.size;
        set_progress(|p| p.done = base);
    }
    Ok(())
}

fn curl_bin() -> &'static str {
    if cfg!(windows) { "curl.exe" } else { "curl" }
}

fn tar_bin() -> &'static str {
    if cfg!(windows) { "tar.exe" } else { "tar" }
}

pub fn sha256_file(path: &Path) -> Result<String, String> {
    let mut f = std::fs::File::open(path).map_err(|e| e.to_string())?;
    let mut h = Sha256::new();
    let mut buf = vec![0u8; 1 << 20];
    loop {
        let n = f.read(&mut buf).map_err(|e| e.to_string())?;
        if n == 0 {
            break;
        }
        h.update(&buf[..n]);
    }
    Ok(h.finalize().iter().map(|b| format!("{b:02x}")).collect())
}

fn file_name(a: &Asset) -> &str {
    a.url_path.rsplit('/').next().unwrap_or(a.dest)
}

/// Downloads `a` into downloads/<name>.part (resuming), checks it, then
/// moves it into place.
fn install_one(root: &Path, a: &Asset, base: u64) -> Result<(), String> {
    let part = root
        .join("downloads")
        .join(format!("{}.part", file_name(a)));
    let have = part.metadata().map(|m| m.len()).unwrap_or(0);
    if have > a.size {
        let _ = std::fs::remove_file(&part);
    }
    if part.metadata().map(|m| m.len()).unwrap_or(0) < a.size {
        let mut child = Command::new(curl_bin())
            .args([
                "-fsSL",
                "--retry",
                "3",
                "--connect-timeout",
                "20",
                "-C",
                "-",
                "-o",
            ])
            .arg(&part)
            .arg(a.url())
            .stdin(Stdio::null())
            .stdout(Stdio::null())
            .stderr(Stdio::piped())
            .spawn()
            .map_err(|e| format!("Could not start curl: {e}"))?;
        let status = loop {
            if let Some(st) = child.try_wait().map_err(|e| e.to_string())? {
                break st;
            }
            let now = part.metadata().map(|m| m.len()).unwrap_or(0);
            set_progress(|p| p.done = base + now.min(a.size));
            std::thread::sleep(Duration::from_millis(200));
        };
        if !status.success() {
            let mut err = String::new();
            if let Some(mut s) = child.stderr.take() {
                let _ = s.read_to_string(&mut err);
            }
            // 416: the server has no bytes past what we hold; the check below decides.
            if part.metadata().map(|m| m.len()).unwrap_or(0) != a.size {
                return Err(format!("Download of {} failed. {}", a.label, err.trim()));
            }
        }
    }
    set_progress(|p| p.step = format!("Checking {}...", a.label));
    let len = part.metadata().map(|m| m.len()).unwrap_or(0);
    let sum = sha256_file(&part)?;
    if len != a.size || sum != a.sha256 {
        let _ = std::fs::remove_file(&part);
        return Err(format!(
            "{} did not match its checksum. Try again.",
            a.label
        ));
    }
    place(root, a, &part)
}

/// Moves a checked download into place.
pub fn place(root: &Path, a: &Asset, part: &Path) -> Result<(), String> {
    let dest = root.join(a.dest);
    match a.kind {
        Kind::File => {
            std::fs::rename(part, &dest).map_err(|e| e.to_string())?;
        }
        Kind::TarBz2 { inner } => {
            set_progress(|p| p.step = format!("Unpacking {}...", a.label));
            let staging = root.join("downloads").join(format!("{}.x", a.dest));
            let _ = std::fs::remove_dir_all(&staging);
            std::fs::create_dir_all(&staging).map_err(|e| e.to_string())?;
            let out = Command::new(tar_bin())
                .arg("-xjf")
                .arg(part)
                .arg("-C")
                .arg(&staging)
                .stdin(Stdio::null())
                .stdout(Stdio::null())
                .stderr(Stdio::piped())
                .output()
                .map_err(|e| format!("Could not start tar: {e}"))?;
            if !out.status.success() {
                let _ = std::fs::remove_dir_all(&staging);
                return Err(format!(
                    "Could not unpack {}: {}",
                    a.label,
                    String::from_utf8_lossy(&out.stderr).trim()
                ));
            }
            let top = std::fs::read_dir(&staging)
                .map_err(|e| e.to_string())?
                .filter_map(|e| e.ok())
                .map(|e| e.path())
                .find(|p| p.is_dir())
                .ok_or_else(|| format!("{} archive is empty", a.label))?;
            let src = if inner.is_empty() {
                top
            } else {
                top.join(inner)
            };
            if !src.join(a.marker).is_file() {
                let _ = std::fs::remove_dir_all(&staging);
                return Err(format!("{} archive is missing {}", a.label, a.marker));
            }
            // Drop sample audio and docs that ship with the models.
            let _ = std::fs::remove_dir_all(src.join("test_wavs"));
            let _ = std::fs::remove_dir_all(&dest);
            std::fs::rename(&src, &dest).map_err(|e| e.to_string())?;
            let _ = std::fs::remove_dir_all(&staging);
            let _ = std::fs::remove_file(part);
        }
    }
    Ok(())
}

/// Bytes used under `dir`, recursively.
pub fn disk_usage(dir: &Path) -> u64 {
    let Ok(rd) = std::fs::read_dir(dir) else {
        return 0;
    };
    rd.filter_map(|e| e.ok())
        .map(|e| match e.file_type() {
            Ok(t) if t.is_dir() => disk_usage(&e.path()),
            Ok(t) if t.is_file() => e.metadata().map(|m| m.len()).unwrap_or(0),
            _ => 0,
        })
        .sum()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn pinned_assets_fit_the_budget() {
        let total = download_size();
        assert!(total < 300_000_000, "download {total}");
        for a in assets() {
            assert_eq!(a.sha256.len(), 64);
            assert!(
                a.url()
                    .starts_with("https://github.com/k2-fsa/sherpa-onnx/releases/download/")
            );
        }
    }

    #[test]
    fn sha256_and_usage() {
        let dir = std::env::temp_dir().join(format!("vouy-voice-fetch-{}", std::process::id()));
        std::fs::create_dir_all(dir.join("a")).unwrap();
        std::fs::write(dir.join("a/x"), b"abc").unwrap();
        std::fs::write(dir.join("y"), b"hello").unwrap();
        assert_eq!(
            sha256_file(&dir.join("a/x")).unwrap(),
            "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
        );
        assert_eq!(disk_usage(&dir), 8);
        let _ = std::fs::remove_dir_all(&dir);
    }
}
