//! On-device voice for Glide and dictation: voice activity detection,
//! speech-to-text and text-to-speech, all running locally through the
//! sherpa-onnx runtime (Apache-2.0) loaded at run time.
//!
//! Models: Silero VAD v5, Moonshine tiny (int8) and Piper LibriTTS-R
//! (904 voices; Kokoro int8 with 11 voices is the optional alternative).
//! About 220 MB to download and about 250 MB on disk. Nothing is sent
//! anywhere, and in silence only the VAD runs (one small model call per 32 ms
//! of audio).
//!
//! Linux and Windows use this by default once installed. macOS keeps
//! Apple's on-device speech: microphone capture for macOS is not built here.

// Parts of this API serve Windows only (bridge), Crew teammates or tests.
#![allow(dead_code)]

pub mod audio;
pub mod fetch;
pub mod ffi;
pub mod wav;

use std::collections::VecDeque;
use std::path::PathBuf;
use std::sync::atomic::{AtomicBool, AtomicI64, AtomicU64, Ordering};
use std::sync::mpsc;
use std::sync::{Mutex, OnceLock};
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

use ffi::{Api, Stt, Tts, Vad};

/// Kokoro v0.19 speakers, by id (Piper speakers have numbers only).
pub const KOKORO_VOICES: [&str; 11] = [
    "Aria", "Bella", "Nicole", "Sarah", "Sky", "Adam", "Michael", "Emma", "Isabella", "George",
    "Lewis",
];

/// Speakers in the selected voice model.
pub fn speaker_count() -> i32 {
    if crate::config::voice_local_tts() == "kokoro" {
        KOKORO_VOICES.len() as i32
    } else {
        904
    }
}

/// Display name of a speaker in the selected model.
pub fn speaker_name(sid: i32) -> String {
    if crate::config::voice_local_tts() == "kokoro" {
        KOKORO_VOICES
            .get(sid.clamp(0, 10) as usize)
            .copied()
            .unwrap_or("Aria")
            .to_string()
    } else {
        format!("Voice {}", sid + 1)
    }
}

/// Same fields as the other voice back ends report.
#[derive(Clone, Debug, Default)]
pub struct VoiceState {
    pub listening: bool,
    pub speaking: bool,
    pub level: f32,
    pub text: String,
    pub last_speech_ms: i64,
    pub has_error: bool,
}

/// Latest measured timings, for settings and tests.
#[derive(Clone, Copy, Debug, Default)]
pub struct Timings {
    /// From `speak` to the first samples handed to the speaker.
    pub first_audio_ms: f64,
    /// Speech-to-text time for the last utterance.
    pub stt_ms: f64,
    /// Length of that utterance.
    pub utterance_ms: f64,
}

pub fn root() -> PathBuf {
    crate::config::dir().join("voice")
}

/// This OS and CPU have a runtime build.
pub fn supported() -> bool {
    fetch::runtime_asset().is_some()
}

pub fn installed() -> bool {
    finish_pending_remove();
    fetch::all_installed(&root()) && !pending_remove_marker().exists()
}

/// Written on Windows when Remove could not delete the runtime library
/// because it is still loaded. Voice counts as removed while it exists.
fn pending_remove_marker() -> PathBuf {
    root().join("pending-remove")
}

/// Finishes a removal that had to wait for a restart: once the runtime is
/// not loaded in this process, the whole folder can go.
fn finish_pending_remove() {
    if API.get().is_none() && pending_remove_marker().exists() {
        let _ = std::fs::remove_dir_all(root());
    }
}

/// On-device voice is the engine to use right now.
pub fn active() -> bool {
    if !installed() {
        return false;
    }
    match crate::config::voice_engine().as_str() {
        // macOS has no on-device capture here yet, so it keeps Apple speech.
        "local" => cfg!(any(target_os = "linux", windows)),
        "system" => false,
        _ => cfg!(any(target_os = "linux", windows)),
    }
}

pub fn start_install() -> bool {
    // A reinstall in the same session keeps the still-loaded runtime.
    let _ = std::fs::remove_file(pending_remove_marker());
    fetch::start_install(root())
}

pub fn install_progress() -> fetch::Progress {
    fetch::progress()
}

/// Bytes on disk under ~/.vouy/voice.
pub fn disk_use() -> u64 {
    fetch::disk_usage(&root())
}

/// `disk_use`, recomputed at most every few seconds (settings call it on
/// every paint).
pub fn disk_use_cached() -> u64 {
    static CACHE: Mutex<Option<(Instant, u64)>> = Mutex::new(None);
    let Ok(mut c) = CACHE.lock() else {
        return disk_use();
    };
    match *c {
        Some((at, v)) if at.elapsed() < Duration::from_secs(5) => v,
        _ => {
            let v = disk_use();
            *c = Some((Instant::now(), v));
            v
        }
    }
}

/// Deletes the runtime and models. Never waits for a model that is in use.
pub fn remove() -> Result<(), String> {
    cancel_listening();
    stop_speaking();
    unload();
    // Windows cannot delete a DLL that is loaded, and the runtime stays
    // loaded once used. Delete everything else now and the runtime at the
    // next start.
    if cfg!(windows) && API.get().is_some_and(|a| a.is_ok()) {
        let runtime = ffi::runtime_dir(&root());
        let entries = std::fs::read_dir(root()).map_err(|e| e.to_string())?;
        for e in entries.flatten() {
            let path = e.path();
            if path == runtime {
                continue;
            }
            let res = if path.is_dir() {
                std::fs::remove_dir_all(&path)
            } else {
                std::fs::remove_file(&path)
            };
            res.map_err(|e| e.to_string())?;
        }
        std::fs::write(pending_remove_marker(), b"").map_err(|e| e.to_string())?;
        return Err("Restart Vouy to finish removing on-device voice.".into());
    }
    std::fs::remove_dir_all(root()).map_err(|e| e.to_string())
}

/// Speaker id for a Crew teammate out of `count` speakers: stable per
/// name, and never Glide's own voice when there is another to pick.
pub fn voice_for(name: &str, own: i32, count: i32) -> i32 {
    let count = count.max(1);
    let h = name
        .trim()
        .to_lowercase()
        .bytes()
        .fold(0xcbf2_9ce4_8422_2325u64, |h, b| {
            (h ^ b as u64).wrapping_mul(0x0100_0000_01b3)
        });
    let mut sid = (h % count as u64) as i32;
    if sid == own && count > 1 {
        sid = (sid + 1) % count;
    }
    sid
}

/// Speaks as Crew teammate `name`, in that teammate's own voice.
pub fn speak_teammate(name: &str, text: &str) {
    speak_as(
        text,
        voice_for(name, crate::config::voice_local_speaker(), speaker_count()),
    );
}

/// Switches the voice model; the next `speak` loads it. Does not wait for
/// speech that is playing (the UI thread calls this).
pub fn set_tts_model(model: &str) {
    crate::config::set_voice_local_tts(model);
    TTS_GEN.fetch_add(1, Ordering::SeqCst);
}

// ---- runtime and models -------------------------------------------------

static API: OnceLock<Result<&'static Api, String>> = OnceLock::new();
static STT: Mutex<Option<Stt>> = Mutex::new(None);
/// The loaded voice, with the `TTS_GEN` it was loaded for.
static TTS: Mutex<Option<(u64, Tts)>> = Mutex::new(None);
/// Bumped when the voice model changes; `with_tts` reloads on a mismatch.
static TTS_GEN: AtomicU64 = AtomicU64::new(0);
/// Set when `unload` found a model in use; the user drops it when done.
static UNLOAD_STT: AtomicBool = AtomicBool::new(false);
static UNLOAD_TTS: AtomicBool = AtomicBool::new(false);
static LAST_USE: AtomicI64 = AtomicI64::new(0);
static REAPER: AtomicBool = AtomicBool::new(false);
static TIMINGS: Mutex<Timings> = Mutex::new(Timings {
    first_audio_ms: 0.0,
    stt_ms: 0.0,
    utterance_ms: 0.0,
});

/// Models are dropped after this long unused, to give the RAM back.
const IDLE_UNLOAD: Duration = Duration::from_secs(300);

fn threads() -> i32 {
    std::thread::available_parallelism()
        .map(|n| n.get().clamp(1, 4) as i32)
        .unwrap_or(2)
}

pub fn api() -> Result<&'static Api, String> {
    API.get_or_init(|| Api::load(&ffi::runtime_dir(&root())).map(|a| &*Box::leak(Box::new(a))))
        .as_ref()
        .copied()
        .map_err(|e| format!("On-device voice runtime: {e}"))
}

pub fn timings() -> Timings {
    TIMINGS.lock().map(|t| *t).unwrap_or_default()
}

fn touch() {
    LAST_USE.store(now_ms(), Ordering::Relaxed);
    if !REAPER.swap(true, Ordering::SeqCst) {
        std::thread::spawn(|| {
            loop {
                std::thread::sleep(Duration::from_secs(30));
                let idle = now_ms() - LAST_USE.load(Ordering::Relaxed);
                if idle > IDLE_UNLOAD.as_millis() as i64
                    && !LISTENING.load(Ordering::SeqCst)
                    && !state().speaking
                {
                    unload();
                }
            }
        });
    }
}

/// Drops the loaded models (the runtime library stays mapped). Never
/// blocks: a model in use is dropped as soon as its current call ends.
pub fn unload() {
    clear_or_defer(&STT, &UNLOAD_STT);
    clear_or_defer(&TTS, &UNLOAD_TTS);
}

fn clear_or_defer<T>(slot: &Mutex<Option<T>>, pending: &AtomicBool) {
    match slot.try_lock() {
        Ok(mut s) => *s = None,
        Err(std::sync::TryLockError::WouldBlock) => pending.store(true, Ordering::SeqCst),
        Err(std::sync::TryLockError::Poisoned(p)) => *p.into_inner() = None,
    }
}

fn with_stt<R>(f: impl FnOnce(&Stt) -> R) -> Result<R, String> {
    let api = api()?;
    let mut slot = STT.lock().map_err(|_| "voice lock poisoned")?;
    if UNLOAD_STT.swap(false, Ordering::SeqCst) {
        *slot = None;
    }
    if slot.is_none() {
        *slot = Some(Stt::new(api, &root().join(fetch::STT.dest), threads())?);
    }
    touch();
    let r = f(slot.as_ref().unwrap());
    if UNLOAD_STT.swap(false, Ordering::SeqCst) {
        *slot = None;
    }
    Ok(r)
}

fn with_tts<R>(f: impl FnOnce(&Tts) -> R) -> Result<R, String> {
    let api = api()?;
    let mut slot = TTS.lock().map_err(|_| "voice lock poisoned")?;
    // Read the generation before the model loads: a switch during the load
    // then reloads on the next call.
    let generation = TTS_GEN.load(Ordering::SeqCst);
    if UNLOAD_TTS.swap(false, Ordering::SeqCst)
        || slot.as_ref().is_some_and(|(g, _)| *g != generation)
    {
        *slot = None;
    }
    if slot.is_none() {
        let tts = Tts::new(api, &root().join(fetch::tts_asset().dest), threads())?;
        *slot = Some((generation, tts));
    }
    touch();
    let r = f(&slot.as_ref().unwrap().1);
    if UNLOAD_TTS.swap(false, Ordering::SeqCst) {
        *slot = None;
    }
    Ok(r)
}

/// Loads both models ahead of first use.
pub fn warm_up() -> Result<(), String> {
    with_stt(|_| ())?;
    with_tts(|_| ())
}

/// Transcribes mono samples at `rate`.
pub fn transcribe(samples: &[f32], rate: u32) -> Result<String, String> {
    let s16 = wav::resample(samples, rate, audio::CAPTURE_RATE);
    let t = Instant::now();
    let text = with_stt(|stt| stt.transcribe(&s16))?;
    if let Ok(mut m) = TIMINGS.lock() {
        m.stt_ms = t.elapsed().as_secs_f64() * 1000.0;
        m.utterance_ms = s16.len() as f64 * 1000.0 / audio::CAPTURE_RATE as f64;
    }
    Ok(text)
}

/// Synthesizes `text` with speaker `sid`; `on_chunk` gets audio as each
/// sentence is ready and may return false to stop. Returns all samples and
/// the sample rate.
pub fn synthesize(
    text: &str,
    sid: i32,
    speed: f32,
    on_chunk: &mut dyn FnMut(&[f32]) -> bool,
) -> Result<(Vec<f32>, u32), String> {
    with_tts(|tts| (tts.generate(text, sid, speed, on_chunk), tts.sample_rate))
}

// ---- live state ---------------------------------------------------------

static STATE: Mutex<VoiceState> = Mutex::new(VoiceState {
    listening: false,
    speaking: false,
    level: 0.0,
    text: String::new(),
    last_speech_ms: 0,
    has_error: false,
});
static LISTENING: AtomicBool = AtomicBool::new(false);
/// Bumped to cancel the current speech.
static SPEAK_GEN: AtomicU64 = AtomicU64::new(0);

fn now_ms() -> i64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_millis() as i64)
        .unwrap_or(0)
}

fn update(f: impl FnOnce(&mut VoiceState)) {
    if let Ok(mut s) = STATE.lock() {
        f(&mut s);
    }
}

pub fn state() -> VoiceState {
    STATE.lock().map(|s| s.clone()).unwrap_or_default()
}

pub fn clear_transcript() {
    update(|s| {
        s.text.clear();
        s.last_speech_ms = 0;
        s.has_error = false;
    });
}

// ---- speaking -----------------------------------------------------------

pub fn stop_speaking() {
    SPEAK_GEN.fetch_add(1, Ordering::SeqCst);
    update(|s| s.speaking = false);
}

/// Speaks in Glide's own voice.
pub fn speak(text: &str) {
    speak_as(text, crate::config::voice_local_speaker());
}

/// Speaks with Kokoro speaker `sid`, streaming sentence by sentence. Stops
/// at once on `stop_speaking` or when the user talks over it (barge-in).
pub fn speak_as(text: &str, sid: i32) {
    let text = text.trim().to_string();
    if text.is_empty() {
        return;
    }
    let generation = SPEAK_GEN.fetch_add(1, Ordering::SeqCst) + 1;
    update(|s| s.speaking = true);
    let started = Instant::now();
    std::thread::spawn(move || {
        let live = move || SPEAK_GEN.load(Ordering::SeqCst) == generation;
        let rate = match with_tts(|t| t.sample_rate) {
            Ok(r) => r,
            Err(e) => {
                update(|s| s.speaking = false);
                eprintln!("vouy voice: {e}");
                return;
            }
        };
        let (tx, rx) = mpsc::channel::<Vec<f32>>();
        // The player runs beside synthesis so later sentences are generated
        // while the first one plays.
        let player = std::thread::spawn(move || {
            let mut out = match audio::open_playback(rate) {
                Ok(o) => o,
                Err(e) => {
                    eprintln!("vouy voice: {e}");
                    return;
                }
            };
            let mut first = true;
            while let Ok(chunk) = rx.recv() {
                for piece in chunk.chunks((rate / 20) as usize) {
                    if !live() {
                        out.stop_now();
                        return;
                    }
                    if first {
                        first = false;
                        if let Ok(mut m) = TIMINGS.lock() {
                            m.first_audio_ms = started.elapsed().as_secs_f64() * 1000.0;
                        }
                    }
                    if !out.write(piece) {
                        return;
                    }
                }
            }
            if live() {
                // Stop and barge-in still cut the tail short.
                out.drain(&live);
            } else {
                out.stop_now();
            }
        });
        let mut res = Ok(());
        for part in speech_chunks(&text) {
            if !live() {
                break;
            }
            let r = synthesize(&part, sid, 1.05, &mut |chunk| {
                if !live() {
                    return false;
                }
                tx.send(chunk.to_vec()).is_ok()
            });
            if let Err(e) = r {
                res = Err(e);
                break;
            }
        }
        drop(tx);
        let _ = player.join();
        if let Err(e) = res {
            eprintln!("vouy voice: {e}");
        }
        if live() {
            update(|s| s.speaking = false);
        }
    });
}

/// Splits text into sentences for streaming. A long first sentence is cut
/// at its first comma, so the first audio is ready sooner.
fn speech_chunks(text: &str) -> Vec<String> {
    let chars: Vec<char> = text.chars().collect();
    let mut out = Vec::new();
    let mut cur = String::new();
    for (i, &c) in chars.iter().enumerate() {
        cur.push(c);
        let end = matches!(c, '.' | '!' | '?' | ';' | ':')
            && chars.get(i + 1).is_none_or(|n| n.is_whitespace());
        if end {
            if !cur.trim().is_empty() {
                out.push(cur.trim().to_string());
            }
            cur.clear();
        }
    }
    if !cur.trim().is_empty() {
        out.push(cur.trim().to_string());
    }
    if let Some(first) = out.first().cloned()
        && first.split_whitespace().count() > 4
        && let Some(i) = first.find(", ")
    {
        let (a, b) = first.split_at(i + 1);
        out.splice(0..1, [a.trim().to_string(), b.trim().to_string()]);
    }
    out
}

// ---- listening ----------------------------------------------------------

/// Audio this soon after speech stops is still its echo.
const ECHO_TAIL_SAMPLES: u64 = audio::CAPTURE_RATE as u64 * 3 / 10;
/// Microphone level that counts as the user talking over playback.
const BARGE_RMS: f32 = 0.04;
/// Frames (32 ms each) of that before playback stops: about 160 ms.
const BARGE_FRAMES: u32 = 5;
/// Shortest utterance worth transcribing.
const MIN_UTTERANCE: usize = audio::CAPTURE_RATE as usize * 3 / 10;

/// Each `start_listening` begins a new session. A listen thread works only
/// for its own session, so a thread left over from a quick stop and start
/// can never write into the next session.
static SESSION: AtomicU64 = AtomicU64::new(0);
/// Highest session whose listen thread has ended, last words included.
static ENDED: AtomicU64 = AtomicU64::new(0);

/// Stops listening. The utterance still open is transcribed and added to
/// the transcript before the session ends; `listen_finished` says when.
pub fn stop_listening() {
    update(|s| {
        LISTENING.store(false, Ordering::SeqCst);
        s.listening = false;
        s.level = 0.0;
    });
}

/// Stops listening and drops speech that is not transcribed yet.
pub fn cancel_listening() {
    update(|s| {
        let generation = SESSION.fetch_add(1, Ordering::SeqCst) + 1;
        ENDED.fetch_max(generation, Ordering::SeqCst);
        LISTENING.store(false, Ordering::SeqCst);
        s.listening = false;
        s.level = 0.0;
    });
}

/// True once the last listening session has ended and its final words are
/// in the transcript.
pub fn listen_finished() -> bool {
    ENDED.load(Ordering::SeqCst) >= SESSION.load(Ordering::SeqCst)
}

/// Stops listening, waits up to `timeout` for the last words, and returns
/// the transcript. Blocks, so not for the UI thread.
pub fn stop_and_wait(timeout: Duration) -> String {
    stop_listening();
    let t = Instant::now();
    while !listen_finished() && t.elapsed() < timeout {
        std::thread::sleep(Duration::from_millis(10));
    }
    state().text
}

/// Starts the microphone loop: Silero VAD gates Moonshine, so the
/// recognizer only runs on finished utterances. Speech that starts while
/// Glide is speaking is treated as echo unless it is loud and long enough to
/// be the user talking over it, in which case playback stops (barge-in).
pub fn start_listening() {
    start_session(audio::open_capture);
}

fn start_session(
    open: impl FnOnce() -> Result<Box<dyn audio::Capture>, String> + Send + 'static,
) {
    let mut generation = None;
    update(|s| {
        if LISTENING.swap(true, Ordering::SeqCst) {
            return;
        }
        generation = Some(SESSION.fetch_add(1, Ordering::SeqCst) + 1);
        s.listening = true;
        s.has_error = false;
        s.text.clear();
        s.last_speech_ms = 0;
    });
    let Some(generation) = generation else {
        return;
    };
    std::thread::spawn(move || {
        let res = listen_loop(generation, open);
        // An old thread must not mark a newer session stopped or failed.
        update(|s| {
            if SESSION.load(Ordering::SeqCst) != generation {
                return;
            }
            LISTENING.store(false, Ordering::SeqCst);
            s.listening = false;
            s.level = 0.0;
            if let Err(e) = res {
                s.has_error = true;
                s.text = e;
                s.speaking = false;
            }
        });
        ENDED.fetch_max(generation, Ordering::SeqCst);
    });
}

/// Adds an utterance to session `generation`'s transcript. Text from a
/// session that is no longer current is dropped. Utterances add up until the
/// caller clears the transcript, as dictation expects; Glide clears after
/// each commit.
fn append_transcript(generation: u64, text: &str) -> bool {
    let text = text.trim();
    if text.is_empty() {
        return false;
    }
    let mut added = false;
    update(|s| {
        if SESSION.load(Ordering::SeqCst) != generation {
            return;
        }
        s.text = if s.text.trim().is_empty() {
            text.to_string()
        } else {
            format!("{} {text}", s.text.trim_end())
        };
        s.last_speech_ms = now_ms();
        added = true;
    });
    added
}

/// Decides what a finished VAD segment is.
#[derive(Debug, Default)]
struct EchoGuard {
    /// Recent stretches of capture (sample indexes, from and until) heard
    /// while Glide was speaking, oldest first.
    spans: VecDeque<(u64, u64)>,
    was_speaking: bool,
    /// Sample index where the user last barged in.
    barge_at: Option<u64>,
    barge_frames: u32,
}

/// Speaking stretches the echo guard remembers.
const ECHO_SPANS: usize = 4;
/// A segment may start this much before playback and still be its echo
/// (the VAD keeps a little audio from before the speech).
const ECHO_LEAD_SAMPLES: u64 = audio::CAPTURE_RATE as u64 / 10;

impl EchoGuard {
    /// Called once per frame. Returns true when playback should stop now.
    fn frame(&mut self, end: u64, speaking: bool, in_speech: bool, rms: f32) -> bool {
        if !speaking {
            self.was_speaking = false;
            self.barge_frames = 0;
            return false;
        }
        match self.spans.back_mut() {
            Some(last) if self.was_speaking => last.1 = end,
            _ => {
                self.spans.push_back((end.saturating_sub(512), end));
                if self.spans.len() > ECHO_SPANS {
                    self.spans.pop_front();
                }
            }
        }
        self.was_speaking = true;
        if in_speech && rms >= BARGE_RMS {
            self.barge_frames += 1;
        } else {
            self.barge_frames = 0;
        }
        if self.barge_frames >= BARGE_FRAMES {
            self.barge_frames = 0;
            self.barge_at = Some(end);
            return true;
        }
        false
    }

    /// True when a segment starting at sample `start` is Glide's own voice:
    /// it starts while Glide speaks (or just after), not before.
    fn is_echo(&self, start: u64) -> bool {
        let overlaps = self.spans.iter().any(|&(from, until)| {
            start + ECHO_LEAD_SAMPLES >= from && start <= until + ECHO_TAIL_SAMPLES
        });
        overlaps && !self.barge_at.is_some_and(|b| b >= start)
    }
}

fn listen_loop(
    generation: u64,
    open: impl FnOnce() -> Result<Box<dyn audio::Capture>, String>,
) -> Result<(), String> {
    let api = api()?;
    with_stt(|_| ())?;
    // Load the voice now too, so the first reply does not wait for it.
    std::thread::spawn(|| {
        let _ = with_tts(|_| ());
    });
    let vad = Vad::new(api, &root().join(fetch::VAD.dest), 0.45)?;
    let mut mic = open()?;
    let current = move || SESSION.load(Ordering::SeqCst) == generation;
    // Speech to text runs on its own thread, so capture keeps taking audio
    // from the device while an utterance is transcribed.
    let (tx, rx) = mpsc::channel::<Vec<f32>>();
    let worker = std::thread::spawn(move || -> Result<(), String> {
        for seg in rx {
            if !current() {
                continue;
            }
            touch();
            match transcribe(&seg, audio::CAPTURE_RATE) {
                Ok(text) => {
                    append_transcript(generation, &text);
                }
                Err(e) => {
                    // Stop capture too; the session ends with this error.
                    update(|_| {
                        if current() {
                            LISTENING.store(false, Ordering::SeqCst);
                        }
                    });
                    return Err(e);
                }
            }
        }
        Ok(())
    });
    let send = |guard: &EchoGuard, start: i32, seg: Vec<f32>| {
        if !guard.is_echo(start.max(0) as u64) && seg.len() >= MIN_UTTERANCE {
            let _ = tx.send(seg);
        }
    };
    let mut frame = vec![0f32; 512];
    let mut total: u64 = 0;
    let mut guard = EchoGuard::default();
    let mut res = Ok(());
    while LISTENING.load(Ordering::SeqCst) && current() {
        if !mic.read(&mut frame) {
            res = Err("The microphone stopped.".to_string());
            break;
        }
        total += frame.len() as u64;
        let rms = wav::rms(&frame);
        vad.accept(&frame);
        let speaking = state().speaking;
        update(|s| {
            if current() {
                s.level = (rms * 5.0).clamp(0.0, 1.0);
            }
        });
        if guard.frame(total, speaking, vad.detected(), rms) {
            stop_speaking();
        }
        while let Some((start, seg)) = vad.pop() {
            send(&guard, start, seg);
        }
    }
    drop(mic);
    // A plain stop keeps the user's last words: close the utterance still
    // open in the VAD and transcribe it too. A replaced or cancelled session
    // drops it.
    if res.is_ok() && current() {
        vad.flush();
        while let Some((start, seg)) = vad.pop() {
            send(&guard, start, seg);
        }
    }
    vad.reset();
    drop(tx);
    let stt = worker
        .join()
        .unwrap_or_else(|_| Err("Speech to text stopped.".to_string()));
    res.and(stt)
}

/// The platform voice API (`preview::voice_*`) served by on-device voice.
/// Windows uses it for Glide and dictation; when on-device voice is not
/// active each call does nothing, as before.
pub mod bridge {
    use super::*;

    pub fn voice_start() -> bool {
        voice_start_in("en")
    }

    pub fn voice_start_in(_code: &str) -> bool {
        if !active() {
            return false;
        }
        stop_speaking();
        start_listening();
        true
    }

    pub fn voice_stop() {
        stop_listening();
    }

    /// True once the last words after `voice_stop` are in the transcript.
    pub fn voice_finished() -> bool {
        listen_finished()
    }

    /// Stops and drops words that are not transcribed yet.
    pub fn voice_cancel() {
        cancel_listening();
    }

    pub fn voice_clear_transcript() {
        clear_transcript();
    }

    pub fn voice_speak(text: &str) {
        if active() {
            speak(text);
        }
    }

    pub fn voice_stop_speaking() {
        stop_speaking();
    }

    pub fn voice_state() -> crate::preview::VoiceState {
        let v = state();
        crate::preview::VoiceState {
            listening: v.listening,
            speaking: v.speaking,
            has_error: v.has_error,
            level: v.level,
            last_speech_ms: v.last_speech_ms,
            text: v.text,
        }
    }
}

/// Peak resident memory of this process in bytes (Linux), for tests.
#[cfg(target_os = "linux")]
pub fn peak_rss() -> Option<u64> {
    let s = std::fs::read_to_string("/proc/self/status").ok()?;
    let line = s.lines().find(|l| l.starts_with("VmHWM:"))?;
    let kb: u64 = line.split_whitespace().nth(1)?.parse().ok()?;
    Some(kb * 1024)
}

#[cfg(not(target_os = "linux"))]
pub fn peak_rss() -> Option<u64> {
    None
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn echo_guard_drops_own_voice_and_keeps_barge_in() {
        let mut g = EchoGuard::default();
        // Glide speaks for 1 s; the mic hears it quietly.
        let mut stop = false;
        for i in 1..=31u64 {
            stop |= g.frame(i * 512, true, true, 0.01);
        }
        assert!(!stop);
        assert!(g.is_echo(4000));
        // Just after it stops, still inside the 300 ms tail.
        assert!(g.is_echo(31 * 512 + 2000));
        assert!(!g.is_echo(31 * 512 + 6000));
        // The user talks over the next reply: loud for 5 frames.
        let base = 40 * 512;
        let mut barged = false;
        for i in 0..5u64 {
            barged = g.frame(base + i * 512, true, true, 0.2);
        }
        assert!(barged);
        assert!(!g.is_echo(base - 512));
        // A short loud blip is not a barge-in.
        let mut g = EchoGuard::default();
        assert!(!(0..3u64).any(|i| g.frame(i * 512, true, true, 0.3)));
        assert!(!g.frame(4 * 512, true, false, 0.3));
    }

    #[test]
    fn speech_that_starts_before_glide_speaks_is_not_echo() {
        let mut g = EchoGuard::default();
        // Silence from Glide for 1 s, then it speaks for 1 s (frames 32..=62).
        for i in 1..=31u64 {
            g.frame(i * 512, false, true, 0.03);
        }
        for i in 32..=62u64 {
            g.frame(i * 512, true, true, 0.03);
        }
        // The user began 1 s before Glide spoke, at normal volume.
        assert!(!g.is_echo(0));
        assert!(!g.is_echo(8000));
        // Starting with Glide's voice (VAD pre-roll included) is echo.
        assert!(g.is_echo(31 * 512));
        assert!(g.is_echo(40 * 512));
        // Between two replies is not echo; the first reply is remembered.
        for i in 63..=99u64 {
            g.frame(i * 512, false, true, 0.03);
        }
        for i in 100..=110u64 {
            g.frame(i * 512, true, true, 0.01);
        }
        assert!(!g.is_echo(80 * 512));
        assert!(g.is_echo(50 * 512));
        assert!(g.is_echo(105 * 512));
    }

    /// Held by the tests that use the live session state.
    static SESSION_TEST: Mutex<()> = Mutex::new(());

    #[test]
    fn stale_listen_thread_cannot_write_into_a_new_session() {
        let _one = SESSION_TEST.lock().unwrap_or_else(|p| p.into_inner());
        let old = SESSION.fetch_add(1, Ordering::SeqCst) + 1;
        update(|s| s.text.clear());
        assert!(append_transcript(old, "open mail"));
        assert!(!append_transcript(old, "   "));
        // Stop and a quick start: a new session begins.
        let new = SESSION.fetch_add(1, Ordering::SeqCst) + 1;
        update(|s| s.text.clear());
        assert!(!append_transcript(old, "open mail"));
        assert!(append_transcript(new, "hello"));
        assert_eq!(state().text, "hello");
        assert!(append_transcript(new, "there"));
        assert_eq!(state().text, "hello there");
        // A cancel ends the session with nothing pending.
        cancel_listening();
        assert!(!append_transcript(new, "late"));
        assert!(listen_finished());
        update(|s| s.text.clear());
    }

    #[cfg(target_os = "linux")]
    #[test]
    fn tool_player_stays_near_real_time_and_stops_on_drain() {
        use std::time::Duration;
        // 1 s of 22.05 kHz audio written at once must wait about 0.8 s.
        let d = audio::tools_pace_delay(22_050, 22_050, Duration::ZERO);
        assert!((790..=810).contains(&d.as_millis()), "{d:?}");
        assert_eq!(
            audio::tools_pace_delay(2_205, 22_050, Duration::ZERO),
            Duration::ZERO
        );
        assert_eq!(
            audio::tools_pace_delay(22_050, 22_050, Duration::from_secs(1)),
            Duration::ZERO
        );
        // A player still busy is killed once speech is cancelled.
        let child = std::process::Command::new("sleep")
            .arg("5")
            .stdin(std::process::Stdio::piped())
            .spawn()
            .expect("sleep");
        let t = Instant::now();
        audio::tools_wait_or_kill(child, &|| t.elapsed() < Duration::from_millis(50));
        assert!(t.elapsed() < Duration::from_secs(1), "{:?}", t.elapsed());
    }

    /// Fake microphone: plays `samples` paced at `speed` times real time,
    /// then silence. After `stop_after` samples it calls `stop_listening`,
    /// like the dictation hotkey.
    struct FakeMic {
        samples: Vec<f32>,
        pos: usize,
        stop_after: Option<usize>,
        speed: u32,
    }

    impl audio::Capture for FakeMic {
        fn read(&mut self, out: &mut [f32]) -> bool {
            std::thread::sleep(Duration::from_millis(32 / self.speed as u64));
            for o in out.iter_mut() {
                *o = self.samples.get(self.pos).copied().unwrap_or(0.0);
                self.pos += 1;
            }
            if self.stop_after.is_some_and(|n| self.pos >= n) {
                self.stop_after = None;
                stop_listening();
            }
            true
        }
    }

    fn spoken(phrase: &str) -> Vec<f32> {
        let (samples, rate) = synthesize(phrase, 3, 1.0, &mut |_| true).expect("tts");
        let mut s16 = vec![0f32; 4800];
        s16.extend(wav::resample(&samples, rate, audio::CAPTURE_RATE));
        s16
    }

    /// Stop pressed 0.1 s after the last word, before the VAD has closed the
    /// utterance: the words must still land in the transcript, and
    /// `listen_finished` must say when. Needs the installed models. Run with
    /// `cargo test --locked live_session -- --ignored --nocapture`.
    #[test]
    #[ignore]
    fn live_session_stop_keeps_last_words_and_restart_is_clean() {
        let _one = SESSION_TEST.lock().unwrap_or_else(|p| p.into_inner());
        fetch::install_all(&root()).expect("install");
        let speech = spoken(
            "Please open the quarterly invoice in my documents folder and send it to Bob.",
        );
        let stop_at = speech.len() + 1600;
        let t = Instant::now();
        start_session(move || {
            Ok(Box::new(FakeMic {
                samples: speech,
                pos: 0,
                stop_after: Some(stop_at),
                speed: 4,
            }) as Box<dyn audio::Capture>)
        });
        assert!(!listen_finished());
        // Stop clears `listening` at once; then the last words arrive.
        while state().listening && t.elapsed() < Duration::from_secs(30) {
            std::thread::sleep(Duration::from_millis(2));
        }
        let stopped = Instant::now();
        while !listen_finished() && t.elapsed() < Duration::from_secs(30) {
            std::thread::sleep(Duration::from_millis(2));
        }
        let v = state();
        eprintln!(
            "LIVE stop_to_final_text_ms={} text={:?}",
            stopped.elapsed().as_millis(),
            v.text
        );
        assert!(listen_finished() && !v.has_error && !v.listening, "{v:?}");
        // One utterance of 14 words, still open at stop: without the flush
        // the transcript is empty. (Exact words vary from take to take.)
        assert!(v.text.split_whitespace().count() >= 10, "{v:?}");

        // Quick stop and start while the first session is mid-utterance:
        // the old loop must end and add nothing to the new session.
        let mut one = spoken("Open mail.");
        one.extend(std::iter::repeat_n(0f32, 16_000));
        let looped = one.repeat(20);
        start_session(move || {
            Ok(Box::new(FakeMic {
                samples: looped,
                pos: 0,
                stop_after: None,
                speed: 1,
            }) as Box<dyn audio::Capture>)
        });
        let first = SESSION.load(Ordering::SeqCst);
        let t = Instant::now();
        while state().text.is_empty() && t.elapsed() < Duration::from_secs(20) {
            std::thread::sleep(Duration::from_millis(10));
        }
        assert!(!state().text.is_empty(), "first session heard nothing");
        stop_listening();
        start_session(|| {
            Ok(Box::new(FakeMic {
                samples: Vec::new(),
                pos: 0,
                stop_after: Some(16_000 * 3),
                speed: 1,
            }) as Box<dyn audio::Capture>)
        });
        assert_eq!(SESSION.load(Ordering::SeqCst), first + 1);
        let t = Instant::now();
        while !listen_finished() && t.elapsed() < Duration::from_secs(30) {
            std::thread::sleep(Duration::from_millis(10));
        }
        let v = state();
        eprintln!("LIVE restart text={:?}", v.text);
        assert!(listen_finished(), "{v:?}");
        assert!(v.text.is_empty() && !v.has_error, "{v:?}");
    }

    #[test]
    fn teammate_voices_are_stable_and_distinct_from_glide() {
        for (own, count) in [(3, 11), (0, 904)] {
            let mut seen = std::collections::HashSet::new();
            for name in ["Ada", "Linus", "Grace", "ken", "Margaret"] {
                let a = voice_for(name, own, count);
                assert_eq!(a, voice_for(&name.to_uppercase(), own, count));
                assert!((0..count).contains(&a));
                assert_ne!(a, own);
                seen.insert(a);
            }
            assert!(seen.len() >= 4, "{seen:?}");
        }
        assert_eq!(voice_for("x", 0, 1), 0);
    }

    #[test]
    fn first_chunk_is_short() {
        let c = speech_chunks(
            "Sure, I can do that for you right now. Then I will email Bob the invoice.",
        );
        assert_eq!(c[0], "Sure,");
        assert_eq!(c.len(), 3);
        assert_eq!(speech_chunks("Done."), vec!["Done."]);
        assert!(speech_chunks("  ").is_empty());
        let long = speech_chunks(
            "Opening the quarterly invoice folder in your documents, then sorting by date.",
        );
        assert_eq!(long.len(), 2);
    }

    /// Full round trip on this machine: downloads the runtime and models
    /// (about 240 MB) into ~/.vouy/voice if missing, speaks a sentence to a
    /// WAV file, reads it back and transcribes it. Run with
    /// `cargo test --locked voice_local -- --ignored --nocapture`.
    #[test]
    #[ignore]
    fn round_trip_tts_wav_stt() {
        let t0 = Instant::now();
        fetch::install_all(&root()).expect("install");
        let install_s = t0.elapsed().as_secs_f64();
        let api = api().expect("runtime");
        eprintln!("sherpa-onnx {}", api.version_string());
        let t = Instant::now();
        warm_up().expect("models");
        let load_ms = t.elapsed().as_secs_f64() * 1000.0;

        let phrase = "Please open the quarterly invoice in my documents folder and send it to Bob.";
        let t = Instant::now();
        let mut first_ms = None;
        let (samples, rate) = synthesize(phrase, 3, 1.0, &mut |c| {
            if first_ms.is_none() && !c.is_empty() {
                first_ms = Some(t.elapsed().as_secs_f64() * 1000.0);
            }
            true
        })
        .expect("tts");
        let tts_ms = t.elapsed().as_secs_f64() * 1000.0;
        assert!(
            rate > 0 && samples.len() > rate as usize / 2,
            "tts made {} samples",
            samples.len()
        );

        // First audio for a typical spoken reply, streamed the way `speak` does it.
        let reply = "Sure, I will open the invoice now. Then I will email it to Bob.";
        let t = Instant::now();
        let first_part = speech_chunks(reply).remove(0);
        let (first_samples, _) = synthesize(&first_part, 3, 1.05, &mut |_| true).expect("tts");
        let reply_first_ms = t.elapsed().as_secs_f64() * 1000.0;
        assert!(!first_samples.is_empty());

        let path = std::env::temp_dir().join("vouy-voice-roundtrip.wav");
        wav::write_pcm16(&path, &samples, rate).unwrap();
        let back = wav::read(&path).unwrap();
        assert_eq!(back.rate, rate);

        // Speech-to-text through the VAD, as the live loop does it.
        let s16 = wav::resample(&back.samples, back.rate, 16000);
        let vad = Vad::new(api, &root().join(fetch::VAD.dest), 0.45).expect("vad");
        let mut padded = vec![0f32; 8000];
        padded.extend_from_slice(&s16);
        padded.extend(std::iter::repeat_n(0f32, 16000));
        let t = Instant::now();
        let mut segs = Vec::new();
        for f in padded.chunks(512) {
            vad.accept(f);
            while let Some(s) = vad.pop() {
                segs.push(s);
            }
        }
        vad.flush();
        while let Some(s) = vad.pop() {
            segs.push(s);
        }
        let vad_ms = t.elapsed().as_secs_f64() * 1000.0;
        assert!(!segs.is_empty(), "VAD found no speech");
        let speech: Vec<f32> = segs.iter().flat_map(|(_, s)| s.iter().copied()).collect();
        let mut text = transcribe(&speech, 16000).expect("stt");
        let tm = timings();
        // Piper adds random noise to every take, and Moonshine tiny now and
        // then mishears one ("inverse" for "invoice", "Ba" for "Bob"). The
        // first take is measured; up to two more takes may be heard.
        let heard = |t: &str| {
            let w = t.to_lowercase();
            w.contains("invoice") && w.contains("bob")
        };
        let mut takes = 1;
        while takes < 3 && !heard(&text) {
            eprintln!("ROUNDTRIP take {takes} misheard: {text:?}");
            takes += 1;
            let (again, r) = synthesize(phrase, 3, 1.0, &mut |_| true).expect("tts");
            text = transcribe(&again, r).expect("stt");
        }
        eprintln!(
            "ROUNDTRIP install_s={install_s:.1} load_ms={load_ms:.0} reply_first_audio_ms={reply_first_ms:.0} tts_first_audio_ms={:.0} tts_total_ms={tts_ms:.0} audio_s={:.2} vad_ms={vad_ms:.1} segs={} stt_ms={:.0} utterance_ms={:.0} disk_bytes={} peak_rss_bytes={:?} takes={takes} transcript={text:?}",
            first_ms.unwrap_or(-1.0),
            samples.len() as f64 / rate as f64,
            segs.len(),
            tm.stt_ms,
            tm.utterance_ms,
            disk_use(),
            peak_rss(),
        );
        assert!(heard(&text), "transcript: {text}");
        assert!(disk_use() < 1_000_000_000);
        assert!(peak_rss().unwrap_or(0) < 1_000_000_000);
    }
}
