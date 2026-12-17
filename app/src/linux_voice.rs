use std::io::{BufRead, BufReader, Read, Write};
use std::path::PathBuf;
use std::process::{Child, ChildStdin, Command, Stdio};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Mutex, OnceLock};
use std::time::{SystemTime, UNIX_EPOCH};

use serde_json::{Value, json};

#[derive(Clone, Debug, Default)]
pub struct LinuxVoiceState {
    pub listening: bool,
    pub speaking: bool,
    pub level: f32,
    pub text: String,
    pub last_speech_ms: i64,
    pub has_error: bool,
}

#[derive(Clone, Debug, Default)]
pub struct InstallStatus {
    pub installing: bool,
    pub step: String,
    pub error: Option<String>,
}

static STATE: OnceLock<Mutex<LinuxVoiceState>> = OnceLock::new();
static INSTALL: OnceLock<Mutex<InstallStatus>> = OnceLock::new();
static LISTEN_ACTIVE: AtomicBool = AtomicBool::new(false);
static SPEAK_CHILD: OnceLock<Mutex<Option<Child>>> = OnceLock::new();
static DAEMON: OnceLock<Mutex<Option<VoiceDaemon>>> = OnceLock::new();

struct VoiceDaemon {
    child: Child,
    stdin: ChildStdin,
    stdout: BufReader<std::process::ChildStdout>,
}

fn state_lock() -> &'static Mutex<LinuxVoiceState> {
    STATE.get_or_init(|| Mutex::new(LinuxVoiceState::default()))
}

fn install_lock() -> &'static Mutex<InstallStatus> {
    INSTALL.get_or_init(|| Mutex::new(InstallStatus::default()))
}

fn speak_child_lock() -> &'static Mutex<Option<Child>> {
    SPEAK_CHILD.get_or_init(|| Mutex::new(None))
}

fn daemon_lock() -> &'static Mutex<Option<VoiceDaemon>> {
    DAEMON.get_or_init(|| Mutex::new(None))
}

fn now_ms() -> i64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_millis() as i64)
        .unwrap_or(0)
}

pub fn env_dir() -> PathBuf {
    crate::config::dir().join("voice-env")
}

fn python_bin() -> PathBuf {
    env_dir().join("bin/python")
}

fn model_onnx() -> PathBuf {
    env_dir().join("kokoro-v1.0.onnx")
}

fn voices_bin() -> PathBuf {
    env_dir().join("voices-v1.0.bin")
}

fn daemon_script() -> PathBuf {
    env_dir().join("daemon.py")
}

pub fn models_installed() -> bool {
    crate::voice_local::active() || (python_bin().is_file() && model_onnx().is_file() && voices_bin().is_file())
}

/// True when the Python Kokoro + Whisper stack is the one in use (on-device
/// Vouy voice is not active).
fn legacy() -> bool {
    !crate::voice_local::active()
}

pub fn install_status() -> InstallStatus {
    // Installs now fetch the on-device Vouy voice (no Python needed).
    if crate::voice_local::supported() {
        let p = crate::voice_local::install_progress();
        let pct = if p.total > 0 { p.done * 100 / p.total } else { 0 };
        return InstallStatus {
            installing: p.active,
            step: if p.active { format!("{} {pct}%", p.step) } else { p.step },
            error: p.error,
        };
    }
    install_lock().lock().unwrap().clone()
}

const DAEMON_PY: &str = r#"import json, os, sys, tempfile, wave
import numpy as np

env_dir = os.path.dirname(os.path.abspath(__file__))
onnx_path = os.path.join(env_dir, "kokoro-v1.0.onnx")
voices_path = os.path.join(env_dir, "voices-v1.0.bin")

kokoro = None
whisper = None

def get_kokoro():
    global kokoro
    if kokoro is None:
        from kokoro_onnx import Kokoro
        kokoro = Kokoro(onnx_path, voices_path)
    return kokoro

def get_whisper():
    global whisper
    if whisper is None:
        from faster_whisper import WhisperModel
        whisper = WhisperModel("tiny.en", device="cpu", compute_type="int8")
    return whisper

def write_wav(path, samples, sr):
    pcm = np.clip(samples, -1.0, 1.0)
    pcm16 = (pcm * 32767.0).astype(np.int16)
    with wave.open(path, "wb") as wf:
        wf.setnchannels(1)
        wf.setsampwidth(2)
        wf.setframerate(sr)
        wf.writeframes(pcm16.tobytes())

print(json.dumps({"ready": True}), flush=True)

for line in sys.stdin:
    line = line.strip()
    if not line:
        continue
    try:
        req = json.loads(line)
        cmd = req.get("cmd")
        if cmd == "warmup":
            get_kokoro()
            get_whisper()
            print(json.dumps({"ok": True}), flush=True)
        elif cmd == "stt":
            path = req.get("path", "")
            model = get_whisper()
            segs, _ = model.transcribe(path, beam_size=1, vad_filter=True)
            text = " ".join(s.text.strip() for s in segs).strip()
            print(json.dumps({"ok": True, "text": text}), flush=True)
        elif cmd == "tts":
            text = req.get("text", "").strip()
            voice = req.get("voice", "af_heart")
            speed = float(req.get("speed", 1.08))
            out = req.get("out") or tempfile.mktemp(suffix=".wav")
            k = get_kokoro()
            samples, sr = k.create(text, voice=voice, speed=speed, lang="en-us")
            write_wav(out, samples, sr)
            print(json.dumps({"ok": True, "path": out}), flush=True)
        else:
            print(json.dumps({"ok": False, "error": "unknown cmd"}), flush=True)
    except Exception as e:
        print(json.dumps({"ok": False, "error": str(e)}), flush=True)
"#;

pub fn start_install_models() {
    if crate::voice_local::supported() {
        crate::voice_local::start_install();
        return;
    }
    {
        let mut st = install_lock().lock().unwrap();
        if st.installing {
            return;
        }
        st.installing = true;
        st.step = "Creating voice environment...".into();
        st.error = None;
    }
    std::thread::spawn(|| {
        let res = run_install_models();
        let mut st = install_lock().lock().unwrap();
        st.installing = false;
        match res {
            Ok(()) => {
                st.step = "Voice models ready".into();
                st.error = None;
            }
            Err(e) => {
                st.step.clear();
                st.error = Some(e);
            }
        }
    });
}

fn set_step(msg: &str) {
    install_lock().lock().unwrap().step = msg.into();
}

fn run_install_models() -> Result<(), String> {
    let dir = env_dir();
    std::fs::create_dir_all(&dir).map_err(|e| e.to_string())?;

    if !python_bin().is_file() {
        set_step("Setting up Python environment...");
        let uv_ok = Command::new("uv")
            .args(["venv", "--python", "3.12"])
            .arg(&dir)
            .stdin(Stdio::null())
            .stdout(Stdio::null())
            .stderr(Stdio::null())
            .status()
            .is_ok_and(|s| s.success());
        if !uv_ok {
            let py_ok = Command::new("python3")
                .args(["-m", "venv"])
                .arg(&dir)
                .stdin(Stdio::null())
                .stdout(Stdio::null())
                .stderr(Stdio::null())
                .status()
                .is_ok_and(|s| s.success());
            if !py_ok {
                return Err("Could not create Python venv. Install uv or python3-venv.".into());
            }
        }
    }

    set_step("Installing Kokoro TTS & Whisper STT...");
    let py = python_bin();
    let installed = Command::new("uv")
        .args(["pip", "install", "--python"])
        .arg(&py)
        .args(["kokoro-onnx", "faster-whisper", "numpy"])
        .stdin(Stdio::null())
        .stdout(Stdio::null())
        .stderr(Stdio::piped())
        .output();
    let ok = match installed {
        Ok(o) if o.status.success() => true,
        _ => Command::new(&py)
            .args(["-m", "pip", "install", "-q", "kokoro-onnx", "faster-whisper", "numpy"])
            .stdin(Stdio::null())
            .stdout(Stdio::null())
            .stderr(Stdio::null())
            .status()
            .is_ok_and(|s| s.success()),
    };
    if !ok {
        return Err("Failed to install kokoro-onnx and faster-whisper.".into());
    }

    if !model_onnx().is_file() {
        set_step("Downloading Kokoro neural voice model (~310 MB)...");
        let tmp = dir.join("kokoro-v1.0.onnx.part");
        let st = Command::new("curl")
            .args([
                "-fsSL",
                "--max-time",
                "600",
                "-o",
            ])
            .arg(&tmp)
            .arg("https://github.com/thewh1teagle/kokoro-onnx/releases/download/model-files-v1.0/kokoro-v1.0.onnx")
            .stdin(Stdio::null())
            .status()
            .map_err(|e| format!("curl failed: {e}"))?;
        if !st.success() {
            let _ = std::fs::remove_file(&tmp);
            return Err("Could not download Kokoro voice model.".into());
        }
        std::fs::rename(&tmp, model_onnx()).map_err(|e| e.to_string())?;
    }

    if !voices_bin().is_file() {
        set_step("Downloading Kokoro voice pack (~27 MB)...");
        let tmp = dir.join("voices-v1.0.bin.part");
        let st = Command::new("curl")
            .args([
                "-fsSL",
                "--max-time",
                "300",
                "-o",
            ])
            .arg(&tmp)
            .arg("https://github.com/thewh1teagle/kokoro-onnx/releases/download/model-files-v1.0/voices-v1.0.bin")
            .stdin(Stdio::null())
            .status()
            .map_err(|e| format!("curl failed: {e}"))?;
        if !st.success() {
            let _ = std::fs::remove_file(&tmp);
            return Err("Could not download Kokoro voices.".into());
        }
        std::fs::rename(&tmp, voices_bin()).map_err(|e| e.to_string())?;
    }

    std::fs::write(daemon_script(), DAEMON_PY).map_err(|e| e.to_string())?;
    set_step("Warming up voice models...");
    let _ = daemon_call(json!({"cmd": "warmup"}));
    Ok(())
}

fn ensure_daemon(slot: &mut Option<VoiceDaemon>) -> Result<&mut VoiceDaemon, String> {
    let alive = slot.as_mut().is_some_and(|d| d.child.try_wait().ok().flatten().is_none());
    if !alive {
        *slot = None;
        if !models_installed() {
            return Err("Voice models not installed yet.".into());
        }
        let _ = std::fs::write(daemon_script(), DAEMON_PY);
        let mut child = Command::new(python_bin())
            .arg(daemon_script())
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .stderr(Stdio::null())
            .spawn()
            .map_err(|e| format!("Could not start voice daemon: {e}"))?;
        let stdin = child.stdin.take().ok_or("no stdin")?;
        let stdout = BufReader::new(child.stdout.take().ok_or("no stdout")?);
        let mut d = VoiceDaemon { child, stdin, stdout };
        let mut line = String::new();
        d.stdout.read_line(&mut line).map_err(|e| format!("Voice daemon startup failed: {e}"))?;
        *slot = Some(d);
    }
    Ok(slot.as_mut().unwrap())
}

fn daemon_call(req: Value) -> Result<Value, String> {
    let mut guard = daemon_lock().lock().unwrap();
    let d = ensure_daemon(&mut guard)?;
    let mut payload = serde_json::to_vec(&req).map_err(|e| e.to_string())?;
    payload.push(b'\n');
    d.stdin.write_all(&payload).map_err(|e| e.to_string())?;
    d.stdin.flush().map_err(|e| e.to_string())?;
    let mut line = String::new();
    d.stdout.read_line(&mut line).map_err(|e| e.to_string())?;
    let v: Value = serde_json::from_str(line.trim()).map_err(|e| format!("Invalid voice daemon reply: {e}"))?;
    if v["ok"].as_bool() == Some(true) {
        Ok(v)
    } else {
        Err(v["error"].as_str().unwrap_or("Voice daemon error").into())
    }
}

pub fn voice_state() -> LinuxVoiceState {
    if !legacy() {
        let v = crate::voice_local::state();
        return LinuxVoiceState { listening: v.listening, speaking: v.speaking, level: v.level, text: v.text, last_speech_ms: v.last_speech_ms, has_error: v.has_error };
    }
    state_lock().lock().unwrap().clone()
}

pub fn clear_transcript() {
    crate::voice_local::clear_transcript();
    let mut st = state_lock().lock().unwrap();
    st.text.clear();
    st.last_speech_ms = 0;
    st.has_error = false;
}

pub fn stop_speaking() {
    crate::voice_local::stop_speaking();
    if let Some(mut c) = speak_child_lock().lock().unwrap().take() {
        let _ = c.kill();
        let _ = c.wait();
    }
    state_lock().lock().unwrap().speaking = false;
}

pub fn speak(text: &str) {
    if !legacy() {
        crate::voice_local::speak(text);
        return;
    }
    let text = text.trim().to_string();
    if text.is_empty() {
        return;
    }
    stop_speaking();
    state_lock().lock().unwrap().speaking = true;
    std::thread::spawn(move || {
        let out_wav = crate::config::dir().join("cache/glide-tts.wav");
        if let Some(p) = out_wav.parent() {
            let _ = std::fs::create_dir_all(p);
        }
        let res = daemon_call(json!({
            "cmd": "tts",
            "text": text,
            "voice": "af_heart",
            "speed": 1.08,
            "out": out_wav.to_string_lossy()
        }));
        if let Ok(v) = res
            && let Some(path) = v["path"].as_str()
        {
            let child = Command::new("pw-play")
                .arg(path)
                .stdin(Stdio::null())
                .stdout(Stdio::null())
                .stderr(Stdio::null())
                .spawn()
                .or_else(|_| {
                    Command::new("paplay")
                        .arg(path)
                        .stdin(Stdio::null())
                        .stdout(Stdio::null())
                        .stderr(Stdio::null())
                        .spawn()
                })
                .or_else(|_| {
                    Command::new("aplay")
                        .args(["-q", path])
                        .stdin(Stdio::null())
                        .stdout(Stdio::null())
                        .stderr(Stdio::null())
                        .spawn()
                });
            if let Ok(c) = child {
                *speak_child_lock().lock().unwrap() = Some(c);
                loop {
                    let done = {
                        let mut guard = speak_child_lock().lock().unwrap();
                        match guard.as_mut() {
                            Some(ch) => ch.try_wait().ok().flatten().is_some(),
                            None => true,
                        }
                    };
                    if done {
                        let _ = speak_child_lock().lock().unwrap().take();
                        break;
                    }
                    std::thread::sleep(std::time::Duration::from_millis(30));
                }
            }
        }
        state_lock().lock().unwrap().speaking = false;
    });
}

pub fn stop_listening() {
    crate::voice_local::stop_listening();
    LISTEN_ACTIVE.store(false, Ordering::SeqCst);
    let mut st = state_lock().lock().unwrap();
    st.listening = false;
    st.level = 0.0;
}

fn write_pcm16_wav(path: &std::path::Path, pcm: &[u8]) -> std::io::Result<()> {
    let mut f = std::fs::File::create(path)?;
    let data_len = pcm.len() as u32;
    let riff_len = 36 + data_len;
    f.write_all(b"RIFF")?;
    f.write_all(&riff_len.to_le_bytes())?;
    f.write_all(b"WAVEfmt ")?;
    f.write_all(&16u32.to_le_bytes())?;
    f.write_all(&1u16.to_le_bytes())?;
    f.write_all(&1u16.to_le_bytes())?;
    f.write_all(&16000u32.to_le_bytes())?;
    f.write_all(&32000u32.to_le_bytes())?;
    f.write_all(&2u16.to_le_bytes())?;
    f.write_all(&16u16.to_le_bytes())?;
    f.write_all(b"data")?;
    f.write_all(&data_len.to_le_bytes())?;
    f.write_all(pcm)?;
    Ok(())
}

pub fn start_listening() {
    if !legacy() {
        crate::voice_local::start_listening();
        return;
    }
    if !models_installed() {
        let mut st = state_lock().lock().unwrap();
        st.has_error = true;
        st.text = "Install the local neural voice models first.".into();
        return;
    }
    if LISTEN_ACTIVE.swap(true, Ordering::SeqCst) {
        return;
    }
    {
        let mut st = state_lock().lock().unwrap();
        st.listening = true;
        st.has_error = false;
        st.text.clear();
        st.last_speech_ms = 0;
    }
    std::thread::spawn(|| {
        let _ = daemon_call(json!({"cmd": "warmup"}));
        let rec = Command::new("parecord")
            .args(["--format=s16le", "--rate=16000", "--channels=1", "--raw"])
            .stdin(Stdio::null())
            .stdout(Stdio::piped())
            .stderr(Stdio::null())
            .spawn()
            .or_else(|_| {
                Command::new("arecord")
                    .args(["-q", "-f", "S16_LE", "-r", "16000", "-c", "1", "-t", "raw"])
                    .stdin(Stdio::null())
                    .stdout(Stdio::piped())
                    .stderr(Stdio::null())
                    .spawn()
            });
        let Ok(mut child) = rec else {
            LISTEN_ACTIVE.store(false, Ordering::SeqCst);
            let mut st = state_lock().lock().unwrap();
            st.listening = false;
            st.has_error = true;
            st.text = "Could not open Linux microphone (parecord/arecord missing).".into();
            return;
        };
        let Some(mut stdout) = child.stdout.take() else {
            let _ = child.kill();
            LISTEN_ACTIVE.store(false, Ordering::SeqCst);
            return;
        };

        let mut buf = [0u8; 1280];
        let mut utterance: Vec<u8> = Vec::with_capacity(16000 * 2 * 10);
        let mut in_speech = false;
        let mut silence_chunks: u32 = 0;
        let mut speech_chunks: u32 = 0;

        while LISTEN_ACTIVE.load(Ordering::SeqCst) {
            let Ok(n) = stdout.read(&mut buf) else { break };
            if n == 0 {
                break;
            }
            let samples = n / 2;
            let mut sum_sq = 0.0f64;
            for i in 0..samples {
                let s = i16::from_le_bytes([buf[i * 2], buf[i * 2 + 1]]) as f64 / 32768.0;
                sum_sq += s * s;
            }
            let rms = (sum_sq / (samples.max(1) as f64)).sqrt() as f32;
            let level = (rms * 5.0).clamp(0.0, 1.0);
            let is_speaking_now = state_lock().lock().unwrap().speaking;
            state_lock().lock().unwrap().level = level;

            if is_speaking_now {
                utterance.clear();
                in_speech = false;
                silence_chunks = 0;
                speech_chunks = 0;
                continue;
            }

            if rms > 0.018 {
                in_speech = true;
                silence_chunks = 0;
                speech_chunks += 1;
                utterance.extend_from_slice(&buf[..n]);
            } else if in_speech {
                utterance.extend_from_slice(&buf[..n]);
                silence_chunks += 1;
                if silence_chunks >= 14 || utterance.len() > 16000 * 2 * 18 {
                    if speech_chunks >= 4 {
                        let wav_path = crate::config::dir().join("cache/glide-stt.wav");
                        if let Some(p) = wav_path.parent() {
                            let _ = std::fs::create_dir_all(p);
                        }
                        if write_pcm16_wav(&wav_path, &utterance).is_ok()
                            && let Ok(v) = daemon_call(json!({"cmd": "stt", "path": wav_path.to_string_lossy()}))
                            && let Some(text) = v["text"].as_str().map(str::trim).filter(|t| !t.is_empty())
                        {
                            let mut st = state_lock().lock().unwrap();
                            st.text = text.to_string();
                            st.last_speech_ms = now_ms();
                        }
                    }
                    utterance.clear();
                    in_speech = false;
                    silence_chunks = 0;
                    speech_chunks = 0;
                }
            }
        }
        let _ = child.kill();
        let _ = child.wait();
        let mut st = state_lock().lock().unwrap();
        st.listening = false;
        st.level = 0.0;
    });
}
