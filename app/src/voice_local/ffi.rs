//! Hand-declared binding to the sherpa-onnx C API (v1.13.0, Apache-2.0).
//!
//! The shared library is loaded at run time (`dlopen` on Linux and macOS,
//! `LoadLibraryExW` on Windows), so the app links nothing new. Only the
//! fields Vouy sets are named; the rest of each config is zeroed padding of
//! the exact size, which the C API reads as "use the default". The sizes are
//! checked against the C header in the tests below.

use std::ffi::{CStr, CString, c_char, c_void};
use std::path::{Path, PathBuf};

type P = *const c_char;

#[repr(C)]
#[derive(Clone, Copy)]
pub struct FeatureConfig {
    pub sample_rate: i32,
    pub feature_dim: i32,
}

#[repr(C)]
#[derive(Clone, Copy)]
pub struct MoonshineConfig {
    pub preprocessor: P,
    pub encoder: P,
    pub uncached_decoder: P,
    pub cached_decoder: P,
    pub merged_decoder: P,
}

/// `SherpaOnnxOfflineModelConfig` (504 bytes on 64-bit targets).
#[repr(C)]
#[derive(Clone, Copy)]
pub struct OfflineModelConfig {
    /// transducer, paraformer, nemo_ctc, whisper, tdnn.
    _head: [u64; 12],
    pub tokens: P,
    pub num_threads: i32,
    pub debug: i32,
    pub provider: P,
    pub model_type: P,
    pub modeling_unit: P,
    pub bpe_vocab: P,
    pub telespeech_ctc: P,
    /// sense_voice.
    _sense_voice: [u64; 3],
    pub moonshine: MoonshineConfig,
    /// fire_red_asr through cohere_transcribe.
    _tail: [u64; 36],
}

/// `SherpaOnnxOfflineRecognizerConfig` (608 bytes on 64-bit targets).
#[repr(C)]
#[derive(Clone, Copy)]
pub struct OfflineRecognizerConfig {
    pub feat_config: FeatureConfig,
    pub model_config: OfflineModelConfig,
    pub lm_model: P,
    pub lm_scale: f32,
    pub decoding_method: P,
    pub max_active_paths: i32,
    pub hotwords_file: P,
    pub hotwords_score: f32,
    pub rule_fsts: P,
    pub rule_fars: P,
    pub blank_penalty: f32,
    /// Homophone replacer: dict_dir, lexicon, rule_fsts.
    _hr: [u64; 3],
}

#[repr(C)]
#[derive(Clone, Copy)]
pub struct SileroVadConfig {
    pub model: P,
    pub threshold: f32,
    pub min_silence_duration: f32,
    pub min_speech_duration: f32,
    pub window_size: i32,
    pub max_speech_duration: f32,
}

/// `SherpaOnnxVadModelConfig` (88 bytes on 64-bit targets).
#[repr(C)]
#[derive(Clone, Copy)]
pub struct VadModelConfig {
    pub silero_vad: SileroVadConfig,
    pub sample_rate: i32,
    pub num_threads: i32,
    pub provider: P,
    pub debug: i32,
    /// ten_vad.
    _ten_vad: [u64; 4],
}

#[repr(C)]
#[derive(Clone, Copy)]
pub struct KokoroConfig {
    pub model: P,
    pub voices: P,
    pub tokens: P,
    pub data_dir: P,
    pub length_scale: f32,
    pub dict_dir: P,
    pub lexicon: P,
    pub lang: P,
}

/// VITS (Piper) voices.
#[repr(C)]
#[derive(Clone, Copy)]
pub struct VitsConfig {
    pub model: P,
    pub lexicon: P,
    pub tokens: P,
    pub data_dir: P,
    pub noise_scale: f32,
    pub noise_scale_w: f32,
    pub length_scale: f32,
    pub dict_dir: P,
}

#[repr(C)]
#[derive(Clone, Copy)]
pub struct KittenConfig {
    pub model: P,
    pub voices: P,
    pub tokens: P,
    pub data_dir: P,
    pub length_scale: f32,
}

/// `SherpaOnnxOfflineTtsModelConfig` (416 bytes on 64-bit targets).
#[repr(C)]
#[derive(Clone, Copy)]
pub struct TtsModelConfig {
    pub vits: VitsConfig,
    pub num_threads: i32,
    pub debug: i32,
    pub provider: P,
    /// matcha.
    _matcha: [u64; 7],
    pub kokoro: KokoroConfig,
    pub kitten: KittenConfig,
    /// zipvoice, pocket, supertonic.
    _tail: [u64; 23],
}

/// `SherpaOnnxOfflineTtsConfig` (448 bytes on 64-bit targets).
#[repr(C)]
#[derive(Clone, Copy)]
pub struct TtsConfig {
    pub model: TtsModelConfig,
    pub rule_fsts: P,
    pub max_num_sentences: i32,
    pub rule_fars: P,
    pub silence_scale: f32,
}

#[repr(C)]
pub struct SpeechSegment {
    pub start: i32,
    pub samples: *const f32,
    pub n: i32,
}

#[repr(C)]
pub struct GeneratedAudio {
    pub samples: *const f32,
    pub n: i32,
    pub sample_rate: i32,
}

#[cfg(target_pointer_width = "64")]
const _: () = {
    assert!(std::mem::size_of::<OfflineModelConfig>() == 504);
    assert!(std::mem::size_of::<OfflineRecognizerConfig>() == 608);
    assert!(std::mem::size_of::<VadModelConfig>() == 88);
    assert!(std::mem::size_of::<VitsConfig>() == 56);
    assert!(std::mem::size_of::<KittenConfig>() == 40);
    assert!(std::mem::offset_of!(TtsModelConfig, kokoro) == 128);
    assert!(std::mem::offset_of!(TtsModelConfig, num_threads) == 56);
    assert!(std::mem::offset_of!(OfflineModelConfig, moonshine) == 176);
    assert!(std::mem::offset_of!(OfflineRecognizerConfig, decoding_method) == 528);
    assert!(std::mem::offset_of!(VadModelConfig, sample_rate) == 32);
    assert!(std::mem::offset_of!(TtsConfig, max_num_sentences) == 424);
    assert!(std::mem::size_of::<TtsModelConfig>() == 416);
    assert!(std::mem::size_of::<TtsConfig>() == 448);
    assert!(std::mem::size_of::<SpeechSegment>() == 24);
    assert!(std::mem::size_of::<GeneratedAudio>() == 16);
};

/// Zeroed config: null strings and zero numbers mean "default" to the C API.
pub fn zeroed<T: Copy>() -> T {
    // SAFETY: every config above is plain old data (pointers, ints, floats),
    // for which all-zero bits are a valid value.
    unsafe { std::mem::zeroed() }
}

pub type AudioCallback = unsafe extern "C" fn(samples: *const f32, n: i32, arg: *mut c_void) -> i32;

/// Function table resolved from the shared library.
#[allow(clippy::type_complexity)]
pub struct Api {
    _lib: *mut c_void,
    pub version: unsafe extern "C" fn() -> P,
    pub create_recognizer: unsafe extern "C" fn(*const OfflineRecognizerConfig) -> *const c_void,
    pub destroy_recognizer: unsafe extern "C" fn(*const c_void),
    pub create_stream: unsafe extern "C" fn(*const c_void) -> *const c_void,
    pub destroy_stream: unsafe extern "C" fn(*const c_void),
    pub accept_waveform: unsafe extern "C" fn(*const c_void, i32, *const f32, i32),
    pub decode: unsafe extern "C" fn(*const c_void, *const c_void),
    pub get_result: unsafe extern "C" fn(*const c_void) -> *const P,
    pub destroy_result: unsafe extern "C" fn(*const P),
    pub create_vad: unsafe extern "C" fn(*const VadModelConfig, f32) -> *const c_void,
    pub destroy_vad: unsafe extern "C" fn(*const c_void),
    pub vad_accept: unsafe extern "C" fn(*const c_void, *const f32, i32),
    pub vad_empty: unsafe extern "C" fn(*const c_void) -> i32,
    pub vad_detected: unsafe extern "C" fn(*const c_void) -> i32,
    pub vad_pop: unsafe extern "C" fn(*const c_void),
    pub vad_front: unsafe extern "C" fn(*const c_void) -> *const SpeechSegment,
    pub vad_flush: unsafe extern "C" fn(*const c_void),
    pub vad_reset: unsafe extern "C" fn(*const c_void),
    pub destroy_segment: unsafe extern "C" fn(*const SpeechSegment),
    pub create_tts: unsafe extern "C" fn(*const TtsConfig) -> *const c_void,
    pub destroy_tts: unsafe extern "C" fn(*const c_void),
    pub tts_sample_rate: unsafe extern "C" fn(*const c_void) -> i32,
    pub tts_num_speakers: unsafe extern "C" fn(*const c_void) -> i32,
    pub tts_generate_cb: unsafe extern "C" fn(
        *const c_void,
        P,
        i32,
        f32,
        AudioCallback,
        *mut c_void,
    ) -> *const GeneratedAudio,
    pub destroy_audio: unsafe extern "C" fn(*const GeneratedAudio),
}

// SAFETY: the table only holds function pointers and the library handle,
// which is never closed. The C API objects it creates are guarded by the
// callers.
unsafe impl Send for Api {}
unsafe impl Sync for Api {}

/// File name of the C API library inside the runtime folder.
pub fn lib_file_name() -> &'static str {
    if cfg!(target_os = "windows") {
        "sherpa-onnx-c-api.dll"
    } else if cfg!(target_os = "macos") {
        "libsherpa-onnx-c-api.dylib"
    } else {
        "libsherpa-onnx-c-api.so"
    }
}

#[cfg(unix)]
mod sys {
    use std::ffi::{c_char, c_int, c_void};
    unsafe extern "C" {
        pub fn dlopen(filename: *const c_char, flag: c_int) -> *mut c_void;
        pub fn dlsym(handle: *mut c_void, symbol: *const c_char) -> *mut c_void;
        pub fn dlerror() -> *const c_char;
    }
    pub const RTLD_NOW: c_int = 2;
    #[cfg(target_os = "macos")]
    pub const RTLD_GLOBAL: c_int = 8;
    #[cfg(not(target_os = "macos"))]
    pub const RTLD_GLOBAL: c_int = 0x100;
}

#[cfg(windows)]
mod sys {
    use std::ffi::{c_char, c_void};
    #[link(name = "kernel32")]
    unsafe extern "system" {
        pub fn LoadLibraryExW(name: *const u16, file: *mut c_void, flags: u32) -> *mut c_void;
        pub fn GetProcAddress(module: *mut c_void, name: *const c_char) -> *mut c_void;
        pub fn GetLastError() -> u32;
    }
    /// Resolve the DLL's own imports (onnxruntime.dll) from its folder.
    pub const LOAD_WITH_ALTERED_SEARCH_PATH: u32 = 0x8;
}

/// Opens a shared library by absolute path. `global` exports its symbols to
/// libraries opened later (macOS needs onnxruntime loaded that way).
pub fn open_library(path: &Path, global: bool) -> Result<*mut c_void, String> {
    #[cfg(unix)]
    {
        use std::os::unix::ffi::OsStrExt;
        let c = CString::new(path.as_os_str().as_bytes()).map_err(|e| e.to_string())?;
        let flags = sys::RTLD_NOW | if global { sys::RTLD_GLOBAL } else { 0 };
        // SAFETY: `c` is a valid C string; dlopen has no other preconditions.
        let h = unsafe { sys::dlopen(c.as_ptr(), flags) };
        if h.is_null() {
            // SAFETY: dlerror returns null or a valid C string.
            let err = unsafe { sys::dlerror() };
            let msg = if err.is_null() {
                "dlopen failed".into()
            } else {
                unsafe { CStr::from_ptr(err) }
                    .to_string_lossy()
                    .into_owned()
            };
            return Err(msg);
        }
        Ok(h)
    }
    #[cfg(windows)]
    {
        let _ = global;
        use std::os::windows::ffi::OsStrExt;
        let wide: Vec<u16> = path
            .as_os_str()
            .encode_wide()
            .chain(std::iter::once(0))
            .collect();
        // SAFETY: `wide` is a NUL-terminated UTF-16 path.
        let h = unsafe {
            sys::LoadLibraryExW(
                wide.as_ptr(),
                std::ptr::null_mut(),
                sys::LOAD_WITH_ALTERED_SEARCH_PATH,
            )
        };
        if h.is_null() {
            // SAFETY: plain Win32 call.
            return Err(format!("LoadLibraryExW failed ({})", unsafe {
                sys::GetLastError()
            }));
        }
        Ok(h)
    }
}

/// Looks up `name` in an open library.
pub fn symbol(lib: *mut c_void, name: &str) -> Result<*mut c_void, String> {
    let c = CString::new(name).map_err(|e| e.to_string())?;
    #[cfg(unix)]
    // SAFETY: `lib` came from dlopen and `c` is a valid C string.
    let p = unsafe { sys::dlsym(lib, c.as_ptr()) };
    #[cfg(windows)]
    // SAFETY: `lib` came from LoadLibraryExW and `c` is a valid C string.
    let p = unsafe { sys::GetProcAddress(lib, c.as_ptr()) };
    if p.is_null() {
        Err(format!("missing symbol {name}"))
    } else {
        Ok(p)
    }
}

impl Api {
    /// Loads the runtime from `dir` (the folder that holds the C API library
    /// and onnxruntime next to it).
    pub fn load(dir: &Path) -> Result<Api, String> {
        #[cfg(target_os = "macos")]
        {
            let ort = dir.join("libonnxruntime.dylib");
            if ort.is_file() {
                open_library(&ort, true)?;
            }
        }
        let lib = open_library(&dir.join(lib_file_name()), false)?;
        macro_rules! sym {
            ($name:literal) => {{
                let p = symbol(lib, $name)?;
                // SAFETY: the symbol has the C signature declared for the
                // field it is stored in (copied from c-api.h of v1.13.0).
                unsafe { std::mem::transmute::<*mut c_void, _>(p) }
            }};
        }
        Ok(Api {
            _lib: lib,
            version: sym!("SherpaOnnxGetVersionStr"),
            create_recognizer: sym!("SherpaOnnxCreateOfflineRecognizer"),
            destroy_recognizer: sym!("SherpaOnnxDestroyOfflineRecognizer"),
            create_stream: sym!("SherpaOnnxCreateOfflineStream"),
            destroy_stream: sym!("SherpaOnnxDestroyOfflineStream"),
            accept_waveform: sym!("SherpaOnnxAcceptWaveformOffline"),
            decode: sym!("SherpaOnnxDecodeOfflineStream"),
            get_result: sym!("SherpaOnnxGetOfflineStreamResult"),
            destroy_result: sym!("SherpaOnnxDestroyOfflineRecognizerResult"),
            create_vad: sym!("SherpaOnnxCreateVoiceActivityDetector"),
            destroy_vad: sym!("SherpaOnnxDestroyVoiceActivityDetector"),
            vad_accept: sym!("SherpaOnnxVoiceActivityDetectorAcceptWaveform"),
            vad_empty: sym!("SherpaOnnxVoiceActivityDetectorEmpty"),
            vad_detected: sym!("SherpaOnnxVoiceActivityDetectorDetected"),
            vad_pop: sym!("SherpaOnnxVoiceActivityDetectorPop"),
            vad_front: sym!("SherpaOnnxVoiceActivityDetectorFront"),
            vad_flush: sym!("SherpaOnnxVoiceActivityDetectorFlush"),
            vad_reset: sym!("SherpaOnnxVoiceActivityDetectorReset"),
            destroy_segment: sym!("SherpaOnnxDestroySpeechSegment"),
            create_tts: sym!("SherpaOnnxCreateOfflineTts"),
            destroy_tts: sym!("SherpaOnnxDestroyOfflineTts"),
            tts_sample_rate: sym!("SherpaOnnxOfflineTtsSampleRate"),
            tts_num_speakers: sym!("SherpaOnnxOfflineTtsNumSpeakers"),
            tts_generate_cb: sym!("SherpaOnnxOfflineTtsGenerateWithCallbackWithArg"),
            destroy_audio: sym!("SherpaOnnxDestroyOfflineTtsGeneratedAudio"),
        })
    }

    pub fn version_string(&self) -> String {
        // SAFETY: returns a static C string.
        let p = unsafe { (self.version)() };
        if p.is_null() {
            String::new()
        } else {
            unsafe { CStr::from_ptr(p) }.to_string_lossy().into_owned()
        }
    }
}

/// Keeps the C strings a config points at alive as long as the config.
#[derive(Default)]
pub struct Strings(Vec<CString>);

impl Strings {
    pub fn path(&mut self, p: &Path) -> P {
        self.text(&p.to_string_lossy())
    }
    pub fn text(&mut self, s: &str) -> P {
        let c = CString::new(s.replace('\0', "")).unwrap_or_default();
        let ptr = c.as_ptr();
        self.0.push(c);
        ptr
    }
}

/// Offline speech recognizer (Moonshine).
pub struct Stt {
    api: &'static Api,
    ptr: *const c_void,
}
unsafe impl Send for Stt {}

impl Stt {
    pub fn new(api: &'static Api, dir: &Path, threads: i32) -> Result<Stt, String> {
        let mut s = Strings::default();
        let mut cfg: OfflineRecognizerConfig = zeroed();
        cfg.feat_config = FeatureConfig {
            sample_rate: 16000,
            feature_dim: 80,
        };
        cfg.model_config.moonshine = MoonshineConfig {
            preprocessor: s.path(&dir.join("preprocess.onnx")),
            encoder: s.path(&dir.join("encode.int8.onnx")),
            uncached_decoder: s.path(&dir.join("uncached_decode.int8.onnx")),
            cached_decoder: s.path(&dir.join("cached_decode.int8.onnx")),
            merged_decoder: std::ptr::null(),
        };
        cfg.model_config.tokens = s.path(&dir.join("tokens.txt"));
        cfg.model_config.num_threads = threads;
        cfg.model_config.provider = s.text("cpu");
        cfg.decoding_method = s.text("greedy_search");
        // SAFETY: cfg and the strings it points at live through the call.
        let ptr = unsafe { (api.create_recognizer)(&cfg) };
        if ptr.is_null() {
            return Err("Could not load the speech-to-text model.".into());
        }
        Ok(Stt { api, ptr })
    }

    /// Transcribes 16 kHz mono samples in -1..1.
    pub fn transcribe(&self, samples: &[f32]) -> String {
        if samples.is_empty() {
            return String::new();
        }
        // SAFETY: recognizer and stream are live; samples outlive the call.
        unsafe {
            let stream = (self.api.create_stream)(self.ptr);
            if stream.is_null() {
                return String::new();
            }
            (self.api.accept_waveform)(stream, 16000, samples.as_ptr(), samples.len() as i32);
            (self.api.decode)(self.ptr, stream);
            let r = (self.api.get_result)(stream);
            let text = if r.is_null() || (*r).is_null() {
                String::new()
            } else {
                CStr::from_ptr(*r).to_string_lossy().trim().to_string()
            };
            if !r.is_null() {
                (self.api.destroy_result)(r);
            }
            (self.api.destroy_stream)(stream);
            text
        }
    }
}

impl Drop for Stt {
    fn drop(&mut self) {
        // SAFETY: created by create_recognizer and dropped once.
        unsafe { (self.api.destroy_recognizer)(self.ptr) }
    }
}

/// Silero voice activity detector (16 kHz, 512-sample windows).
pub struct Vad {
    api: &'static Api,
    ptr: *const c_void,
}
unsafe impl Send for Vad {}

impl Vad {
    pub fn new(api: &'static Api, model: &Path, min_silence_s: f32) -> Result<Vad, String> {
        let mut s = Strings::default();
        let mut cfg: VadModelConfig = zeroed();
        cfg.silero_vad = SileroVadConfig {
            model: s.path(model),
            threshold: 0.5,
            min_silence_duration: min_silence_s,
            min_speech_duration: 0.2,
            window_size: 512,
            max_speech_duration: 20.0,
        };
        cfg.sample_rate = 16000;
        cfg.num_threads = 1;
        cfg.provider = s.text("cpu");
        // SAFETY: cfg and its strings live through the call.
        let ptr = unsafe { (api.create_vad)(&cfg, 30.0) };
        if ptr.is_null() {
            return Err("Could not load the voice activity model.".into());
        }
        Ok(Vad { api, ptr })
    }

    pub fn accept(&self, samples: &[f32]) {
        // SAFETY: detector is live; samples outlive the call.
        unsafe { (self.api.vad_accept)(self.ptr, samples.as_ptr(), samples.len() as i32) }
    }

    /// True while the detector is inside speech.
    pub fn detected(&self) -> bool {
        // SAFETY: detector is live.
        unsafe { (self.api.vad_detected)(self.ptr) != 0 }
    }

    /// Ends any open segment so it can be popped.
    pub fn flush(&self) {
        // SAFETY: detector is live.
        unsafe { (self.api.vad_flush)(self.ptr) }
    }

    pub fn reset(&self) {
        // SAFETY: detector is live.
        unsafe { (self.api.vad_reset)(self.ptr) }
    }

    /// Pops the next finished speech segment: (start sample, samples).
    pub fn pop(&self) -> Option<(i32, Vec<f32>)> {
        // SAFETY: detector is live; the segment is copied then destroyed.
        unsafe {
            if (self.api.vad_empty)(self.ptr) != 0 {
                return None;
            }
            let seg = (self.api.vad_front)(self.ptr);
            let out = if seg.is_null() || (*seg).samples.is_null() || (*seg).n <= 0 {
                (0, Vec::new())
            } else {
                (
                    (*seg).start,
                    std::slice::from_raw_parts((*seg).samples, (*seg).n as usize).to_vec(),
                )
            };
            if !seg.is_null() {
                (self.api.destroy_segment)(seg);
            }
            (self.api.vad_pop)(self.ptr);
            Some(out)
        }
    }
}

impl Drop for Vad {
    fn drop(&mut self) {
        // SAFETY: created by create_vad and dropped once.
        unsafe { (self.api.destroy_vad)(self.ptr) }
    }
}

/// Kokoro text-to-speech with several speaker voices.
pub struct Tts {
    api: &'static Api,
    ptr: *const c_void,
    pub sample_rate: u32,
    pub speakers: i32,
}
unsafe impl Send for Tts {}

struct CallbackArg<'a> {
    on_chunk: &'a mut dyn FnMut(&[f32]) -> bool,
}

unsafe extern "C" fn on_audio(samples: *const f32, n: i32, arg: *mut c_void) -> i32 {
    if arg.is_null() {
        return 0;
    }
    // SAFETY: `arg` is the CallbackArg passed to generate below, alive for
    // the whole call; samples point at n floats owned by the library.
    let arg = unsafe { &mut *(arg as *mut CallbackArg) };
    let chunk = if samples.is_null() || n <= 0 {
        &[][..]
    } else {
        unsafe { std::slice::from_raw_parts(samples, n as usize) }
    };
    i32::from((arg.on_chunk)(chunk))
}

/// First file in `dir` whose name ends with `suffix` and passes `keep`.
fn find(dir: &Path, suffix: &str, keep: impl Fn(&str) -> bool) -> Option<PathBuf> {
    let mut v: Vec<PathBuf> = std::fs::read_dir(dir)
        .ok()?
        .filter_map(|e| e.ok().map(|e| e.path()))
        .filter(|p| {
            p.file_name()
                .and_then(|n| n.to_str())
                .is_some_and(|n| n.ends_with(suffix) && keep(n))
        })
        .collect();
    v.sort();
    v.into_iter().next()
}

impl Tts {
    /// Loads the voice model in `dir`: Kokoro (voices.bin + model*.onnx),
    /// Kitten (voices.bin + model.fp16.onnx) or Piper/VITS (one .onnx).
    pub fn new(api: &'static Api, dir: &Path, threads: i32) -> Result<Tts, String> {
        let mut s = Strings::default();
        let mut cfg: TtsConfig = zeroed();
        let model = find(dir, ".onnx", |_| true).ok_or("No voice model found.")?;
        let tokens = s.path(&dir.join("tokens.txt"));
        let data_dir = s.path(&dir.join("espeak-ng-data"));
        let is_kitten = dir
            .file_name()
            .and_then(|n| n.to_str())
            .is_some_and(|n| n.contains("kitten"))
            || model.to_string_lossy().contains("kitten");
        if dir.join("voices.bin").is_file() && !is_kitten {
            let model = find(dir, ".onnx", |n| n.contains("int8")).unwrap_or(model);
            cfg.model.kokoro = KokoroConfig {
                model: s.path(&model),
                voices: s.path(&dir.join("voices.bin")),
                tokens,
                data_dir,
                length_scale: 1.0,
                dict_dir: std::ptr::null(),
                lexicon: std::ptr::null(),
                lang: std::ptr::null(),
            };
        } else if dir.join("voices.bin").is_file() {
            cfg.model.kitten = KittenConfig {
                model: s.path(&model),
                voices: s.path(&dir.join("voices.bin")),
                tokens,
                data_dir,
                length_scale: 1.0,
            };
        } else {
            cfg.model.vits = VitsConfig {
                model: s.path(&model),
                lexicon: std::ptr::null(),
                tokens,
                data_dir,
                noise_scale: 0.667,
                noise_scale_w: 0.8,
                length_scale: 1.0,
                dict_dir: std::ptr::null(),
            };
        }
        cfg.model.num_threads = threads;
        cfg.model.provider = s.text("cpu");
        cfg.max_num_sentences = 1;
        // SAFETY: cfg and its strings live through the call.
        let ptr = unsafe { (api.create_tts)(&cfg) };
        if ptr.is_null() {
            return Err("Could not load the text-to-speech model.".into());
        }
        // SAFETY: tts is live.
        let (rate, speakers) = unsafe { ((api.tts_sample_rate)(ptr), (api.tts_num_speakers)(ptr)) };
        Ok(Tts {
            api,
            ptr,
            sample_rate: rate.max(1) as u32,
            speakers,
        })
    }

    /// Speaks `text` with speaker `sid`. Audio arrives sentence by sentence
    /// in `on_chunk`; return false from it to stop early. Returns every
    /// sample generated.
    pub fn generate(
        &self,
        text: &str,
        sid: i32,
        speed: f32,
        on_chunk: &mut dyn FnMut(&[f32]) -> bool,
    ) -> Vec<f32> {
        let Ok(c) = CString::new(text.replace('\0', " ")) else {
            return Vec::new();
        };
        let sid = if self.speakers > 0 {
            sid.clamp(0, self.speakers - 1)
        } else {
            0
        };
        let mut arg = CallbackArg { on_chunk };
        // SAFETY: tts is live; `c` and `arg` outlive the call; the result is
        // copied then destroyed.
        unsafe {
            let audio = (self.api.tts_generate_cb)(
                self.ptr,
                c.as_ptr(),
                sid,
                speed,
                on_audio,
                (&mut arg as *mut CallbackArg).cast(),
            );
            if audio.is_null() {
                return Vec::new();
            }
            let out = if (*audio).samples.is_null() || (*audio).n <= 0 {
                Vec::new()
            } else {
                std::slice::from_raw_parts((*audio).samples, (*audio).n as usize).to_vec()
            };
            (self.api.destroy_audio)(audio);
            out
        }
    }
}

impl Drop for Tts {
    fn drop(&mut self) {
        // SAFETY: created by create_tts and dropped once.
        unsafe { (self.api.destroy_tts)(self.ptr) }
    }
}

/// Folder of the runtime library for this OS and CPU, under `root`.
pub fn runtime_dir(root: &Path) -> PathBuf {
    root.join("runtime")
}
