use gpui::{Bounds, Pixels, Window};

#[derive(Default, Clone)]
pub struct PreviewState {
    pub can_back: bool,
    pub can_forward: bool,
    pub loading: bool,
    pub url: String,
}

#[derive(Default, Clone)]
pub struct VoiceState {
    pub listening: bool,
    pub speaking: bool,
    pub has_error: bool,
    pub level: f32,
    pub last_speech_ms: i64,
    pub text: String,
}

pub fn supported() -> bool {
    #[cfg(vouy_preview)]
    {
        true
    }
    #[cfg(all(target_os = "linux", not(vouy_preview)))]
    {
        imp::supported()
    }
    #[cfg(all(not(target_os = "linux"), not(vouy_preview)))]
    {
        false
    }
}

pub fn normalize_url(raw: &str) -> Option<String> {
    let s = raw.trim();
    if s.is_empty() {
        return None;
    }
    if s.starts_with("http://") || s.starts_with("https://") || s.starts_with("file://") {
        return Some(s.to_string());
    }
    if s.starts_with('/') {
        return Some(format!("file://{s}"));
    }
    if let Some(port) = s.strip_prefix(':') {
        if port.chars().all(|c| c.is_ascii_digit()) && !port.is_empty() {
            return Some(format!("http://localhost:{port}"));
        }
    }
    if s.starts_with("localhost") || s.starts_with("127.0.0.1") || s.starts_with("0.0.0.0") || s.starts_with("[::1]") {
        let fixed = s.replacen("0.0.0.0", "localhost", 1);
        return Some(format!("http://{fixed}"));
    }
    Some(format!("https://{s}"))
}

pub fn detect_url(text: &str) -> Option<String> {
    for prefix in ["http://localhost:", "http://127.0.0.1:", "http://0.0.0.0:", "http://[::1]:", "https://localhost:"] {
        if let Some(pos) = text.rfind(prefix) {
            let tail = &text[pos..];
            let end = tail
                .find(|c: char| c.is_whitespace() || matches!(c, '"' | '\'' | '`' | ')' | ']' | '>' | '<' | ','))
                .unwrap_or(tail.len());
            let mut url = tail[..end].trim_end_matches('.').to_string();
            if url.contains("0.0.0.0") {
                url = url.replacen("0.0.0.0", "localhost", 1);
            }
            if url.len() > prefix.len() {
                return Some(url);
            }
        }
    }
    None
}

#[cfg(vouy_preview)]
mod imp {
    use std::ffi::{CString, c_char, c_void};
    use raw_window_handle::{HasWindowHandle, RawWindowHandle};
    use super::*;

    unsafe extern "C" {
        fn vouy_preview_create(ns_view: *mut c_void) -> i64;
        fn vouy_preview_set_frame(id: i64, ns_view: *mut c_void, x: f64, y: f64, w: f64, h: f64, visible: bool);
        fn vouy_preview_load(id: i64, url: *const c_char);
        fn vouy_preview_reload(id: i64);
        fn vouy_preview_back(id: i64);
        fn vouy_preview_forward(id: i64);
        fn vouy_preview_state(id: i64, flags: *mut i32, buf: *mut c_char, cap: usize) -> usize;
        fn vouy_preview_destroy(id: i64);
        fn vouy_preview_console(id: i64, buf: *mut c_char, cap: usize) -> usize;
        fn vouy_preview_console_clear(id: i64);
        fn vouy_preview_error_count(id: i64) -> i32;
        fn vouy_preview_set_inspect(id: i64, enabled: bool);
        fn vouy_preview_take_inspected(id: i64, buf: *mut c_char, cap: usize) -> usize;
        fn vouy_preview_snapshot(id: i64, path: *const c_char) -> i32;
        fn vouy_preview_dom_summary(id: i64, buf: *mut c_char, cap: usize) -> usize;
        fn vouy_screen_capture_allowed() -> i32;
        fn vouy_request_screen_capture() -> i32;
        fn vouy_voice_start(language: *const c_char) -> i32;
        fn vouy_voice_stop();
        fn vouy_voice_clear_transcript();
        fn vouy_voice_speak(text: *const c_char);
        fn vouy_voice_stop_speaking();
        fn vouy_voice_state(flags: *mut i32, level: *mut f32, last_ms: *mut i64, buf: *mut c_char, cap: usize) -> usize;
        fn vouy_glide_hud_show(models_json: *const c_char, selected: *const c_char);
        fn vouy_glide_hud_hide();
        fn vouy_glide_hud_is_open() -> i32;
        fn vouy_glide_hud_set_state(status: *const c_char, transcript: *const c_char, flags: i32, level: f32);
        fn vouy_glide_hud_poll_event(buf: *mut c_char, cap: usize) -> usize;
        fn vouy_glide_exec_action(json_ptr: *const c_char) -> i32;
        fn vouy_glide_clear_annotations();
        fn vouy_glide_screen_context(buf: *mut c_char, cap: usize) -> usize;
    }

    fn ns_view(window: &Window) -> *mut c_void {
        let Ok(handle) = HasWindowHandle::window_handle(window) else { return std::ptr::null_mut() };
        match handle.as_raw() {
            RawWindowHandle::AppKit(h) => h.ns_view.as_ptr(),
            _ => std::ptr::null_mut(),
        }
    }

    pub fn create(window: &Window) -> Option<i64> {
        let view = ns_view(window);
        if view.is_null() {
            return None;
        }
        let id = unsafe { vouy_preview_create(view) };
        (id > 0).then_some(id)
    }

    pub fn sync_frame(id: i64, window: Option<&Window>, bounds: Option<Bounds<Pixels>>, visible: bool) {
        let view = window.map(ns_view).unwrap_or(std::ptr::null_mut());
        let (x, y, w, h) = match bounds {
            Some(b) => (f32::from(b.origin.x) as f64, f32::from(b.origin.y) as f64, f32::from(b.size.width) as f64, f32::from(b.size.height) as f64),
            None => (0., 0., 0., 0.),
        };
        unsafe { vouy_preview_set_frame(id, view, x, y, w, h, visible) };
    }

    pub fn load(id: i64, url: &str) {
        if let Ok(c) = CString::new(url) {
            unsafe { vouy_preview_load(id, c.as_ptr()) };
        }
    }

    pub fn reload(id: i64) {
        unsafe { vouy_preview_reload(id) };
    }

    pub fn back(id: i64) {
        unsafe { vouy_preview_back(id) };
    }

    pub fn forward(id: i64) {
        unsafe { vouy_preview_forward(id) };
    }

    pub fn state(id: i64) -> PreviewState {
        let mut flags = 0i32;
        let mut buf = [0u8; 2048];
        let n = unsafe { vouy_preview_state(id, &mut flags, buf.as_mut_ptr().cast(), buf.len()) };
        let url = String::from_utf8_lossy(&buf[..n.min(buf.len())]).to_string();
        PreviewState {
            can_back: (flags & 1) != 0,
            can_forward: (flags & 2) != 0,
            loading: (flags & 4) != 0,
            url,
        }
    }

    pub fn destroy(id: i64) {
        unsafe { vouy_preview_destroy(id) };
    }

    pub fn console_logs(id: i64) -> Vec<String> {
        let mut buf = vec![0u8; 16384];
        let n = unsafe { vouy_preview_console(id, buf.as_mut_ptr().cast(), buf.len()) };
        if n == 0 {
            return vec![];
        }
        String::from_utf8_lossy(&buf[..n.min(buf.len())]).lines().map(str::to_string).collect()
    }

    pub fn console_clear(id: i64) {
        unsafe { vouy_preview_console_clear(id) };
    }

    pub fn error_count(id: i64) -> usize {
        unsafe { vouy_preview_error_count(id).max(0) as usize }
    }

    pub fn set_inspect(id: i64, enabled: bool) {
        unsafe { vouy_preview_set_inspect(id, enabled) };
    }

    pub fn take_inspected(id: i64) -> Option<String> {
        let mut buf = vec![0u8; 4096];
        let n = unsafe { vouy_preview_take_inspected(id, buf.as_mut_ptr().cast(), buf.len()) };
        if n == 0 {
            return None;
        }
        Some(String::from_utf8_lossy(&buf[..n.min(buf.len())]).to_string())
    }

    pub fn snapshot(id: i64, path: &std::path::Path) -> bool {
        if let Some(parent) = path.parent() {
            let _ = std::fs::create_dir_all(parent);
        }
        let Ok(c) = CString::new(path.to_string_lossy().as_ref()) else { return false };
        unsafe { vouy_preview_snapshot(id, c.as_ptr()) != 0 }
    }

    pub fn dom_summary(id: i64) -> String {
        let mut buf = vec![0u8; 8192];
        let n = unsafe { vouy_preview_dom_summary(id, buf.as_mut_ptr().cast(), buf.len()) };
        String::from_utf8_lossy(&buf[..n.min(buf.len())]).to_string()
    }

    pub fn live_frame(_id: i64) -> Option<std::path::PathBuf> { None }
    pub fn frame_version(_id: i64) -> u64 { 0 }
    pub fn send_click(_id: i64, _x: f32, _y: f32) {}
    pub fn send_scroll(_id: i64, _x: f32, _y: f32, _dx: f32, _dy: f32) {}
    pub fn send_key(_id: i64, _key: &str, _text: &str) {}

    pub fn screen_capture_allowed() -> bool {
        unsafe { vouy_screen_capture_allowed() != 0 }
    }

    pub fn request_screen_capture() -> bool {
        unsafe { vouy_request_screen_capture() != 0 }
    }

    pub fn voice_start() -> bool {
        voice_start_in(crate::i18n::code())
    }

    pub fn voice_start_in(code: &str) -> bool {
        let language = CString::new(code).unwrap_or_default();
        unsafe { vouy_voice_start(language.as_ptr()) != 0 }
    }

    pub fn voice_stop() {
        unsafe { vouy_voice_stop() }
    }

    pub fn voice_clear_transcript() {
        unsafe { vouy_voice_clear_transcript() }
    }

    pub fn voice_speak(text: &str) {
        if let Ok(c) = CString::new(text) {
            unsafe { vouy_voice_speak(c.as_ptr()) }
        }
    }

    pub fn voice_stop_speaking() {
        unsafe { vouy_voice_stop_speaking() }
    }

    pub fn voice_state() -> VoiceState {
        let mut flags = 0i32;
        let mut level = 0f32;
        let mut last_ms = 0i64;
        let mut buf = [0u8; 65536];
        let n = unsafe { vouy_voice_state(&mut flags, &mut level, &mut last_ms, buf.as_mut_ptr().cast(), buf.len()) };
        let text = String::from_utf8_lossy(&buf[..n.min(buf.len())]).to_string();
        VoiceState {
            listening: (flags & 1) != 0,
            speaking: (flags & 2) != 0,
            has_error: (flags & 4) != 0,
            level,
            last_speech_ms: last_ms,
            text,
        }
    }

    pub fn glide_hud_show(models_json: &str, selected: &str) {
        if let (Ok(m), Ok(s)) = (CString::new(models_json), CString::new(selected)) {
            unsafe { vouy_glide_hud_show(m.as_ptr(), s.as_ptr()) };
        }
    }

    pub fn glide_hud_hide() {
        unsafe { vouy_glide_hud_hide() };
    }

    pub fn glide_hud_is_open() -> bool {
        unsafe { vouy_glide_hud_is_open() != 0 }
    }

    pub fn glide_hud_set_state(status: &str, transcript: &str, flags: i32, level: f32) {
        let s = CString::new(status).unwrap_or_default();
        let t = CString::new(transcript).unwrap_or_default();
        unsafe { vouy_glide_hud_set_state(s.as_ptr(), t.as_ptr(), flags, level) };
    }

    pub fn glide_hud_poll_event() -> Option<String> {
        let mut buf = [0u8; 4096];
        let n = unsafe { vouy_glide_hud_poll_event(buf.as_mut_ptr().cast(), buf.len()) };
        if n == 0 {
            return None;
        }
        Some(String::from_utf8_lossy(&buf[..n.min(buf.len())]).to_string())
    }

    pub fn glide_exec_action(json: &str) -> bool {
        let Ok(c) = CString::new(json) else { return false };
        unsafe { vouy_glide_exec_action(c.as_ptr()) != 0 }
    }

    pub fn glide_clear_annotations() {
        unsafe { vouy_glide_clear_annotations() };
    }

    pub fn glide_screen_context() -> String {
        let mut buf = vec![0u8; 16384];
        let n = unsafe { vouy_glide_screen_context(buf.as_mut_ptr().cast(), buf.len()) };
        String::from_utf8_lossy(&buf[..n.min(buf.len())]).to_string()
    }
}

#[cfg(all(target_os = "linux", not(vouy_preview)))]
mod imp {
    use super::*;
    use serde_json::{Value, json};
    use std::collections::HashMap;
    use std::io::{BufRead, BufReader, Write};
    use std::path::PathBuf;
    use std::process::{Child, ChildStdin, Command, Stdio};
    use std::sync::atomic::{AtomicI64, Ordering};
    use std::sync::{Arc, Mutex, OnceLock};

    const LINUX_BROWSER_PY: &str = include_str!("linux_browser.py");

    #[derive(Default)]
    struct LiveData {
        state: PreviewState,
        frame: Option<PathBuf>,
        frame_ver: u64,
        console: Vec<String>,
        errors: usize,
        dom: String,
        inspected: Option<String>,
        last_w: i32,
        last_h: i32,
        last_vis: bool,
    }

    struct Instance {
        child: Child,
        stdin: ChildStdin,
        data: Arc<Mutex<LiveData>>,
    }

    static NEXT_ID: AtomicI64 = AtomicI64::new(1);
    static SUPPORTED: OnceLock<bool> = OnceLock::new();
    static INSTANCES: OnceLock<Mutex<HashMap<i64, Instance>>> = OnceLock::new();

    fn instances() -> &'static Mutex<HashMap<i64, Instance>> {
        INSTANCES.get_or_init(|| Mutex::new(HashMap::new()))
    }

    pub fn supported() -> bool {
        *SUPPORTED.get_or_init(|| {
            Command::new("python3")
                .args(["-c", "import PySide6.QtWebEngineWidgets"])
                .stdin(Stdio::null())
                .stdout(Stdio::null())
                .stderr(Stdio::null())
                .status()
                .is_ok_and(|s| s.success())
        })
    }

    fn ensure_script() -> Option<PathBuf> {
        let dir = crate::config::dir().join("cache");
        let _ = std::fs::create_dir_all(&dir);
        let path = dir.join("linux_browser.py");
        let needs_write = match std::fs::read_to_string(&path) {
            Ok(existing) => existing != LINUX_BROWSER_PY,
            Err(_) => true,
        };
        if needs_write && std::fs::write(&path, LINUX_BROWSER_PY).is_err() {
            return None;
        }
        Some(path)
    }

    fn send_cmd(id: i64, cmd: Value) {
        let Ok(mut map) = instances().lock() else { return };
        let Some(inst) = map.get_mut(&id) else { return };
        if let Ok(mut bytes) = serde_json::to_vec(&cmd) {
            bytes.push(b'\n');
            let _ = inst.stdin.write_all(&bytes);
            let _ = inst.stdin.flush();
        }
    }

    pub fn create(_window: &Window) -> Option<i64> {
        create_worker(false)
    }

    pub fn create_video() -> Option<i64> {
        create_worker(true)
    }

    fn create_worker(video: bool) -> Option<i64> {
        if !supported() {
            return None;
        }
        let script = ensure_script()?;
        let id = (i64::from(std::process::id()) << 32) | NEXT_ID.fetch_add(1, Ordering::Relaxed);
        let mut cmd = Command::new("python3");
        if video {
            let mut flags = std::env::var_os("QTWEBENGINE_CHROMIUM_FLAGS").unwrap_or_default();
            flags.push(" --disable-gpu --disable-gpu-compositing --autoplay-policy=no-user-gesture-required");
            cmd.env("QTWEBENGINE_CHROMIUM_FLAGS", flags);
        }
        let mut child = cmd.arg(&script)
            .arg(id.to_string())
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .stderr(Stdio::null())
            .spawn()
            .ok()?;
        let stdin = child.stdin.take()?;
        let stdout = child.stdout.take()?;
        let data = Arc::new(Mutex::new(LiveData::default()));
        let reader_data = data.clone();

        std::thread::spawn(move || {
            let reader = BufReader::new(stdout);
            for line in reader.lines() {
                let Ok(line) = line else { break };
                let Ok(ev) = serde_json::from_str::<Value>(line.trim()) else { continue };
                if ev["event"].as_str() == Some("state")
                    && let Ok(mut d) = reader_data.lock()
                {
                    if let Some(u) = ev["url"].as_str() {
                        d.state.url = u.to_string();
                    }
                    d.state.can_back = ev["can_back"].as_bool().unwrap_or(false);
                    d.state.can_forward = ev["can_forward"].as_bool().unwrap_or(false);
                    d.state.loading = ev["loading"].as_bool().unwrap_or(false);
                    if let Some(f) = ev["frame"].as_str().filter(|s| !s.is_empty()) {
                        let pb = PathBuf::from(f);
                        if d.frame.as_ref() != Some(&pb) {
                            d.frame = Some(pb);
                            d.frame_ver = d.frame_ver.wrapping_add(1);
                        }
                    }
                    d.errors = ev["errors"].as_u64().unwrap_or(0) as usize;
                    if let Some(arr) = ev["console"].as_array() {
                        d.console = arr.iter().filter_map(|v| v.as_str().map(str::to_string)).collect();
                    }
                    if let Some(dom) = ev["dom"].as_str().filter(|s| !s.is_empty()) {
                        d.dom = dom.to_string();
                    }
                    if let Some(insp) = ev["inspected"].as_str().filter(|s| !s.is_empty()) {
                        d.inspected = Some(insp.to_string());
                    }
                }
            }
            if let Ok(mut map) = instances().lock()
                && let Some(mut inst) = map.remove(&id)
            {
                let _ = inst.child.wait();
            }
        });

        if let Ok(mut map) = instances().lock() {
            map.insert(id, Instance { child, stdin, data });
        }
        Some(id)
    }

    pub fn sync_frame(id: i64, _window: Option<&Window>, bounds: Option<Bounds<Pixels>>, visible: bool) {
        let (w, h) = match bounds {
            Some(b) => ((f32::from(b.size.width).round() as i32).max(240), (f32::from(b.size.height).round() as i32).max(200)),
            None => (640, 520),
        };
        let changed = {
            let Ok(map) = instances().lock() else { return };
            let Some(inst) = map.get(&id) else { return };
            let Ok(mut d) = inst.data.lock() else { return };
            let c = (w - d.last_w).abs() >= 4 || (h - d.last_h).abs() >= 4 || visible != d.last_vis;
            if c {
                d.last_w = w;
                d.last_h = h;
                d.last_vis = visible;
            }
            c
        };
        if changed {
            send_cmd(id, json!({"op": "resize", "w": w, "h": h, "visible": visible}));
        }
    }

    pub fn load_video(id: i64, url: &str) {
        send_cmd(id, json!({"op": "video", "url": url}));
    }

    pub fn load(id: i64, url: &str) {
        send_cmd(id, json!({"op": "load", "url": url}));
    }

    pub fn reload(id: i64) {
        send_cmd(id, json!({"op": "reload"}));
    }

    pub fn back(id: i64) {
        send_cmd(id, json!({"op": "back"}));
    }

    pub fn forward(id: i64) {
        send_cmd(id, json!({"op": "forward"}));
    }

    pub fn state(id: i64) -> PreviewState {
        let Ok(map) = instances().lock() else { return PreviewState::default() };
        let Some(inst) = map.get(&id) else { return PreviewState::default() };
        inst.data.lock().map(|d| d.state.clone()).unwrap_or_default()
    }

    pub fn destroy(id: i64) {
        if let Ok(mut map) = instances().lock()
            && let Some(mut inst) = map.remove(&id)
        {
            let _ = inst.stdin.write_all(b"{\"op\":\"quit\"}\n");
            let _ = inst.stdin.flush();
            let _ = inst.child.kill();
            let _ = inst.child.wait();
        }
        let dir = crate::config::dir().join("cache/preview");
        let prefix = format!("live-{id}-");
        if let Ok(rd) = std::fs::read_dir(dir) {
            for entry in rd.flatten() {
                if entry.file_name().to_string_lossy().starts_with(&prefix) {
                    let _ = std::fs::remove_file(entry.path());
                }
            }
        }
    }

    pub fn console_logs(id: i64) -> Vec<String> {
        let Ok(map) = instances().lock() else { return vec![] };
        let Some(inst) = map.get(&id) else { return vec![] };
        inst.data.lock().map(|d| d.console.clone()).unwrap_or_default()
    }

    pub fn console_clear(id: i64) {
        send_cmd(id, json!({"op": "console_clear"}));
    }

    pub fn error_count(id: i64) -> usize {
        let Ok(map) = instances().lock() else { return 0 };
        let Some(inst) = map.get(&id) else { return 0 };
        inst.data.lock().map(|d| d.errors).unwrap_or(0)
    }

    pub fn set_inspect(id: i64, enabled: bool) {
        send_cmd(id, json!({"op": "set_inspect", "enabled": enabled}));
    }

    pub fn take_inspected(id: i64) -> Option<String> {
        let Ok(map) = instances().lock() else { return None };
        let Some(inst) = map.get(&id) else { return None };
        inst.data.lock().ok().and_then(|mut d| d.inspected.take())
    }

    pub fn snapshot(id: i64, path: &std::path::Path) -> bool {
        if let Some(parent) = path.parent() {
            let _ = std::fs::create_dir_all(parent);
        }
        send_cmd(id, json!({"op": "snapshot", "path": path.to_string_lossy()}));
        for _ in 0..30 {
            if path.is_file() && std::fs::metadata(path).map(|m| m.len() > 200).unwrap_or(false) {
                return true;
            }
            std::thread::sleep(std::time::Duration::from_millis(50));
        }
        if let Some(frame) = live_frame(id) {
            return std::fs::copy(frame, path).is_ok();
        }
        false
    }

    pub fn dom_summary(id: i64) -> String {
        send_cmd(id, json!({"op": "refresh_dom"}));
        let Ok(map) = instances().lock() else { return String::new() };
        let Some(inst) = map.get(&id) else { return String::new() };
        inst.data.lock().map(|d| d.dom.clone()).unwrap_or_default()
    }

    pub fn live_frame(id: i64) -> Option<PathBuf> {
        let Ok(map) = instances().lock() else { return None };
        let Some(inst) = map.get(&id) else { return None };
        inst.data.lock().ok().and_then(|d| d.frame.clone()).filter(|p| p.is_file())
    }

    pub fn frame_version(id: i64) -> u64 {
        let Ok(map) = instances().lock() else { return 0 };
        let Some(inst) = map.get(&id) else { return 0 };
        inst.data.lock().map(|d| d.frame_ver).unwrap_or(0)
    }

    pub fn send_click(id: i64, x: f32, y: f32) {
        send_cmd(id, json!({"op": "click", "x": x, "y": y}));
    }

    pub fn send_scroll(id: i64, x: f32, y: f32, dx: f32, dy: f32) {
        send_cmd(id, json!({"op": "scroll", "x": x, "y": y, "dx": dx, "dy": dy}));
    }

    pub fn send_key(id: i64, key: &str, text: &str) {
        send_cmd(id, json!({"op": "key", "key": key, "text": text}));
    }

    pub fn screen_capture_allowed() -> bool { true }
    pub fn request_screen_capture() -> bool { true }
    pub fn voice_start() -> bool { false }
    pub fn voice_start_in(_: &str) -> bool { false }
    pub fn voice_stop() {}
    pub fn voice_clear_transcript() {}
    pub fn voice_speak(_text: &str) {}
    pub fn voice_stop_speaking() {}
    pub fn voice_state() -> VoiceState { VoiceState::default() }
    pub fn glide_hud_show(_models_json: &str, _selected: &str) {}
    pub fn glide_hud_hide() {}
    pub fn glide_hud_is_open() -> bool { false }
    pub fn glide_hud_set_state(_status: &str, _transcript: &str, _flags: i32, _level: f32) {}
    pub fn glide_hud_poll_event() -> Option<String> { None }
    pub fn glide_exec_action(_json: &str) -> bool { false }
    pub fn glide_clear_annotations() {}
    pub fn glide_screen_context() -> String { String::new() }
}

#[cfg(all(not(target_os = "linux"), not(vouy_preview)))]
mod imp {
    use super::*;

    pub fn create(_window: &Window) -> Option<i64> { None }
    pub fn sync_frame(_id: i64, _window: Option<&Window>, _bounds: Option<Bounds<Pixels>>, _visible: bool) {}
    pub fn load(_id: i64, _url: &str) {}
    pub fn reload(_id: i64) {}
    pub fn back(_id: i64) {}
    pub fn forward(_id: i64) {}
    pub fn state(_id: i64) -> PreviewState { PreviewState::default() }
    pub fn destroy(_id: i64) {}
    pub fn console_logs(_id: i64) -> Vec<String> { vec![] }
    pub fn console_clear(_id: i64) {}
    pub fn error_count(_id: i64) -> usize { 0 }
    pub fn set_inspect(_id: i64, _enabled: bool) {}
    pub fn take_inspected(_id: i64) -> Option<String> { None }
    pub fn snapshot(_id: i64, _path: &std::path::Path) -> bool { false }
    pub fn dom_summary(_id: i64) -> String { String::new() }
    pub fn live_frame(_id: i64) -> Option<std::path::PathBuf> { None }
    pub fn frame_version(_id: i64) -> u64 { 0 }
    pub fn send_click(_id: i64, _x: f32, _y: f32) {}
    pub fn send_scroll(_id: i64, _x: f32, _y: f32, _dx: f32, _dy: f32) {}
    pub fn send_key(_id: i64, _key: &str, _text: &str) {}
    pub fn screen_capture_allowed() -> bool { false }
    pub fn request_screen_capture() -> bool { false }
    #[cfg(not(windows))]
    pub fn voice_start() -> bool { false }
    #[cfg(not(windows))]
    pub fn voice_start_in(_: &str) -> bool { false }
    #[cfg(not(windows))]
    pub fn voice_stop() {}
    #[cfg(not(windows))]
    pub fn voice_clear_transcript() {}
    #[cfg(not(windows))]
    pub fn voice_speak(_text: &str) {}
    #[cfg(not(windows))]
    pub fn voice_stop_speaking() {}
    #[cfg(not(windows))]
    pub fn voice_state() -> VoiceState { VoiceState::default() }
    // Windows: on-device Vouy voice (voice_local) serves the voice calls.
    #[cfg(windows)]
    pub use crate::voice_local::bridge::{voice_clear_transcript, voice_speak, voice_start, voice_start_in, voice_state, voice_stop, voice_stop_speaking};
    pub fn glide_hud_show(_models_json: &str, _selected: &str) {}
    pub fn glide_hud_hide() {}
    pub fn glide_hud_is_open() -> bool { false }
    pub fn glide_hud_set_state(_status: &str, _transcript: &str, _flags: i32, _level: f32) {}
    pub fn glide_hud_poll_event() -> Option<String> { None }
    /// Windows has no Swift HUD: Glide actions run through `computer::glide_step`
    /// (native engine input, then the PowerShell daemon). computer.rs never
    /// calls this function on Windows, so this cannot recurse.
    #[cfg(target_os = "windows")]
    pub fn glide_exec_action(json: &str) -> bool {
        let Ok(act) = serde_json::from_str::<serde_json::Value>(json) else { return false };
        // HUD-only visuals have no Windows equivalent yet.
        if matches!(act["op"].as_str(), Some("halo" | "activity")) {
            return false;
        }
        crate::computer::glide_step(&act).is_ok_and(|reply| crate::glide_native::ok(&reply))
    }
    #[cfg(not(target_os = "windows"))]
    pub fn glide_exec_action(_json: &str) -> bool { false }
    pub fn glide_clear_annotations() {}
    pub fn glide_screen_context() -> String { String::new() }
}

pub use imp::{
    back, console_clear, console_logs, create, destroy, dom_summary, error_count, forward,
    frame_version, glide_clear_annotations, glide_exec_action, glide_hud_hide, glide_hud_is_open,
    glide_hud_poll_event, glide_hud_set_state, glide_hud_show, glide_screen_context, live_frame,
    load, reload, request_screen_capture, screen_capture_allowed, send_click, send_key,
    send_scroll, set_inspect, snapshot, state, sync_frame, take_inspected, voice_clear_transcript,
    voice_speak, voice_start, voice_start_in, voice_state, voice_stop, voice_stop_speaking,
};

#[cfg(test)]
mod tests {
    use super::{detect_url, normalize_url};

    #[test]
    fn normalizes_and_detects_urls() {
        assert_eq!(normalize_url(":3000").as_deref(), Some("http://localhost:3000"));
        assert_eq!(normalize_url("localhost:5173").as_deref(), Some("http://localhost:5173"));
        assert_eq!(normalize_url("0.0.0.0:8080").as_deref(), Some("http://localhost:8080"));
        assert_eq!(normalize_url("/tmp/index.html").as_deref(), Some("file:///tmp/index.html"));
        assert_eq!(normalize_url("example.com").as_deref(), Some("https://example.com"));
        assert_eq!(
            detect_url("Ready in 420ms -> Local: http://localhost:3000/notes"),
            Some("http://localhost:3000/notes".to_string())
        );
    }
}

#[cfg(all(target_os = "linux", not(vouy_preview)))]
pub use imp::{create_video, load_video};
