#![allow(dead_code)]

use std::collections::HashMap;
use std::io::{BufRead, BufReader, Read, Write};
use std::net::{TcpListener, TcpStream};
use std::path::{Path, PathBuf};
use std::process::{Child, Command, Stdio};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Condvar, Mutex, OnceLock};
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

use aes_gcm::aead::{Aead, KeyInit};
use aes_gcm::{Aes256Gcm, Nonce};
use base64::Engine;
use base64::engine::general_purpose::URL_SAFE_NO_PAD;
use serde_json::{Value, json};
use sha2::{Digest, Sha256};
use x25519_dalek::{PublicKey, StaticSecret};

const PASSWORD_ROUNDS: usize = 100_000;
const SESSION_TTL_SECS: u64 = 86_400;
const RATE_LIMIT_MAX_FAILURES: usize = 8;
const RATE_LIMIT_WINDOW_SECS: u64 = 300;
const DEFAULT_PORT: u16 = 7331;
const MAX_HEADER_BYTES: usize = 16 * 1024;
const MAX_BODY_BYTES: usize = 1024 * 1024;

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct RemoteInstance {
    pub id: String,
    pub name: String,
    pub url: String,
    pub token: String,
    pub active: bool,
}

struct TunnelState {
    child: Option<Child>,
    url: Option<String>,
}

struct ServerState {
    stop: Option<Arc<AtomicBool>>,
    running: bool,
    addr: Option<std::net::SocketAddr>,
}

pub struct RateLimiter {
    failures: Mutex<HashMap<String, Vec<Instant>>>,
}

impl RateLimiter {
    pub fn new() -> Self {
        Self { failures: Mutex::new(HashMap::new()) }
    }

    pub fn is_locked(&self, ip: &str) -> bool {
        let mut map = self.failures.lock().unwrap_or_else(|e| e.into_inner());
        let now = Instant::now();
        let window = Duration::from_secs(RATE_LIMIT_WINDOW_SECS);
        let Some(times) = map.get_mut(ip) else { return false };
        times.retain(|t| now.saturating_duration_since(*t) < window);
        times.len() >= RATE_LIMIT_MAX_FAILURES
    }

    pub fn record_failure(&self, ip: &str) {
        let mut map = self.failures.lock().unwrap_or_else(|e| e.into_inner());
        let now = Instant::now();
        let window = Duration::from_secs(RATE_LIMIT_WINDOW_SECS);
        if map.len()>=512 && !map.contains_key(ip) {
            map.retain(|_,v|v.last().is_some_and(|t|now.saturating_duration_since(*t)<window));
        }
        let times = map.entry(ip.to_string()).or_default();
        times.retain(|t| now.saturating_duration_since(*t) < window);
        if times.len()<RATE_LIMIT_MAX_FAILURES {times.push(now);}
    }

    pub fn clear(&self, ip: &str) {
        let mut map = self.failures.lock().unwrap_or_else(|e| e.into_inner());
        map.remove(ip);
    }
}

static FILE_LOCK: OnceLock<Mutex<()>> = OnceLock::new();
static RATE_LIMITER: OnceLock<Arc<RateLimiter>> = OnceLock::new();
static SERVER_STATE: OnceLock<Mutex<ServerState>> = OnceLock::new();
static TUNNEL_STATE: OnceLock<(Mutex<TunnelState>, Condvar)> = OnceLock::new();

#[cfg(test)]
static TEST_CONFIG_PATH: OnceLock<Mutex<Option<PathBuf>>> = OnceLock::new();
#[cfg(test)]
static TEST_REMOTE_CONTROL: OnceLock<Mutex<Option<bool>>> = OnceLock::new();
#[cfg(test)]
static TEST_TIDES_DIR: OnceLock<Mutex<Option<PathBuf>>> = OnceLock::new();
#[cfg(test)]
static TEST_ENGINE_REPLY: OnceLock<Mutex<Option<String>>> = OnceLock::new();

fn file_lock() -> &'static Mutex<()> {
    FILE_LOCK.get_or_init(|| Mutex::new(()))
}

fn global_rate_limiter() -> Arc<RateLimiter> {
    RATE_LIMITER.get_or_init(|| Arc::new(RateLimiter::new())).clone()
}

fn server_state() -> &'static Mutex<ServerState> {
    SERVER_STATE.get_or_init(|| Mutex::new(ServerState { stop: None, running: false, addr: None }))
}

fn tunnel_state() -> &'static (Mutex<TunnelState>, Condvar) {
    TUNNEL_STATE.get_or_init(|| (Mutex::new(TunnelState { child: None, url: None }), Condvar::new()))
}

fn now_secs() -> u64 {
    SystemTime::now().duration_since(UNIX_EPOCH).map(|d| d.as_secs()).unwrap_or(0)
}

pub fn sandbox_dir() -> PathBuf {
    crate::config::dir().join("sandbox")
}

fn tides_dir() -> PathBuf {
    #[cfg(test)]
    {
        if let Some(p) = TEST_TIDES_DIR.get_or_init(|| Mutex::new(None)).lock().unwrap_or_else(|e| e.into_inner()).clone() {
            return p;
        }
    }
    crate::config::dir().join("tides")
}

fn parse_markdown_tide(raw: &str) -> (Option<String>, Option<PathBuf>, String) {
    let trimmed = raw.trim_start();
    if let Some(rest) = trimmed.strip_prefix("---")
        && let Some(end) = rest.find("\n---")
    {
        let front = &rest[..end];
        let body = rest[end + 4..].trim().to_string();
        let mut name = None;
        let mut workspace = None;
        for line in front.lines() {
            if let Some((k, v)) = line.split_once(':') {
                let key = k.trim().to_ascii_lowercase();
                let val = v.trim().trim_matches('"').trim_matches('\'').trim();
                if val.is_empty() {
                    continue;
                }
                if key == "name" {
                    name = Some(val.to_string());
                } else if (key == "workspace" || key == "folder") && Path::new(val).is_dir() {
                    workspace = Some(PathBuf::from(val));
                }
            }
        }
        return (name, workspace, body);
    }
    (None, None, raw.trim().to_string())
}

fn find_tide_in_dir(dir: &Path, name: &str) -> Option<(String, Option<PathBuf>)> {
    let needle = name.trim().to_ascii_lowercase();
    if needle.is_empty() || !dir.is_dir() {
        return None;
    }
    let entries = std::fs::read_dir(dir).ok()?;
    for entry in entries.flatten() {
        let path = entry.path();
        if !path.is_file() {
            continue;
        }
        let stem = path.file_stem().and_then(|s| s.to_str()).unwrap_or_default().to_ascii_lowercase();
        let ext = path.extension().and_then(|s| s.to_str()).unwrap_or_default().to_ascii_lowercase();
        let Ok(raw) = std::fs::read_to_string(&path) else { continue };
        if ext == "json" {
            let Ok(v) = serde_json::from_str::<Value>(&raw) else { continue };
            let jname = v["name"].as_str().unwrap_or_default().trim().to_ascii_lowercase();
            let jid = v["id"].as_str().unwrap_or_default().trim().to_ascii_lowercase();
            if stem == needle || jname == needle || jid == needle {
                let prompt = v["prompt"].as_str().unwrap_or_default().trim().to_string();
                let ws = v["workspace"]
                    .as_str()
                    .or_else(|| v["folder"].as_str())
                    .map(str::trim)
                    .filter(|s| !s.is_empty() && Path::new(s).is_dir())
                    .map(PathBuf::from);
                if !prompt.is_empty() {
                    return Some((prompt, ws));
                }
            }
        } else {
            let (fm_name, ws, body) = parse_markdown_tide(&raw);
            let matched = stem == needle || fm_name.as_deref().is_some_and(|n| n.to_ascii_lowercase() == needle);
            if matched && !body.is_empty() {
                return Some((body, ws));
            }
        }
    }
    None
}

fn run_engine_print(prompt: &str, cwd: &Path) -> Result<String, String> {
    #[cfg(test)]
    {
        if let Some(reply) = TEST_ENGINE_REPLY.get_or_init(|| Mutex::new(None)).lock().unwrap_or_else(|e| e.into_inner()).clone() {
            return Ok(reply);
        }
    }
    let out = crate::engine::command()
        .args(["ask", "--", prompt])
        .current_dir(cwd)
        .stdin(Stdio::null())
        .output()
        .map_err(|e| format!("Failed to run task: {e}"))?;
    if out.status.success() {
        Ok(String::from_utf8_lossy(&out.stdout).trim().to_string())
    } else {
        let err = String::from_utf8_lossy(&out.stderr).trim().to_string();
        Err(if err.is_empty() { format!("Engine exited with status {}", out.status) } else { err })
    }
}

fn remote_json_path() -> PathBuf {
    #[cfg(test)]
    {
        if let Some(p) = TEST_CONFIG_PATH.get_or_init(|| Mutex::new(None)).lock().unwrap_or_else(|e| e.into_inner()).clone() {
            return p;
        }
    }
    crate::config::dir().join("remote.json")
}

fn read_remote_json_unlocked(path: &Path) -> Value {
    std::fs::read_to_string(path).ok().and_then(|t| serde_json::from_str::<Value>(&t).ok()).filter(|v| v.is_object()).unwrap_or_else(|| json!({}))
}

fn write_remote_json_unlocked(path: &Path, value: &Value) -> Result<(), String> {
    let parent = path.parent().ok_or("Invalid remote config path")?;
    std::fs::create_dir_all(parent).map_err(|e| e.to_string())?;
    let mut nonce = [0u8; 6];
    let _ = getrandom::fill(&mut nonce);
    let tmp = path.with_extension(format!("{}.{}.tmp", std::process::id(), URL_SAFE_NO_PAD.encode(nonce)));
    let payload = serde_json::to_string_pretty(value).unwrap_or_default() + "\n";
    let mut opts = std::fs::OpenOptions::new();
    opts.write(true).create_new(true);
    #[cfg(unix)]
    {
        use std::os::unix::fs::OpenOptionsExt;
        opts.mode(0o600);
    }
    let mut f = opts.open(&tmp).map_err(|e| e.to_string())?;
    if let Err(e) = f.write_all(payload.as_bytes()).and_then(|_| f.sync_all()) {
        let _ = std::fs::remove_file(&tmp);
        return Err(e.to_string());
    }
    drop(f);
    if let Err(e) = std::fs::rename(&tmp, path) {
        let _ = std::fs::remove_file(&tmp);
        return Err(e.to_string());
    }
    Ok(())
}

fn update_remote_json<T, F: FnOnce(&mut Value) -> Result<T, String>>(f: F) -> Result<T, String> {
    let _guard = file_lock().lock().unwrap_or_else(|e| e.into_inner());
    let path = remote_json_path();
    let mut doc = read_remote_json_unlocked(&path);
    let out = f(&mut doc)?;
    write_remote_json_unlocked(&path, &doc)?;
    Ok(out)
}

fn read_remote_json() -> Value {
    let _guard = file_lock().lock().unwrap_or_else(|e| e.into_inner());
    read_remote_json_unlocked(&remote_json_path())
}

fn random_bytes<const N: usize>() -> Result<[u8; N], String> {
    let mut buf = [0u8; N];
    getrandom::fill(&mut buf).map_err(|e| format!("Random generation failed: {e}"))?;
    Ok(buf)
}

fn sha256_bytes(data: &[u8]) -> [u8; 32] {
    let mut hasher = Sha256::new();
    hasher.update(data);
    let mut out = [0u8; 32];
    out.copy_from_slice(&hasher.finalize());
    out
}

fn hmac_sha256(key: &[u8], msg: &[u8]) -> [u8; 32] {
    let mut block = [0u8; 64];
    if key.len() > 64 {
        let digest = sha256_bytes(key);
        block[..32].copy_from_slice(&digest);
    } else {
        block[..key.len()].copy_from_slice(key);
    }
    let mut ipad = [0x36u8; 64];
    let mut opad = [0x5cu8; 64];
    for i in 0..64 {
        ipad[i] ^= block[i];
        opad[i] ^= block[i];
    }
    let mut inner = Sha256::new();
    inner.update(ipad);
    inner.update(msg);
    let mut inner_hash = [0u8; 32];
    inner_hash.copy_from_slice(&inner.finalize());

    let mut outer = Sha256::new();
    outer.update(opad);
    outer.update(inner_hash);
    let mut out = [0u8; 32];
    out.copy_from_slice(&outer.finalize());
    out
}

fn ct_eq(a: &[u8], b: &[u8]) -> bool {
    if a.len() != b.len() {
        return false;
    }
    let mut diff = 0u8;
    for (x, y) in a.iter().zip(b.iter()) {
        diff |= x ^ y;
    }
    diff == 0
}

fn hash_password(salt: &[u8], password: &[u8]) -> [u8; 32] {
    let mut hasher = Sha256::new();
    hasher.update(salt);
    hasher.update(password);
    let mut out = [0u8; 32];
    out.copy_from_slice(&hasher.finalize());
    for _ in 1..PASSWORD_ROUNDS {
        let mut h = Sha256::new();
        h.update(out);
        h.update(salt);
        out.copy_from_slice(&h.finalize());
    }
    out
}

fn ensure_session_secret(doc: &mut Value) -> Result<[u8; 32], String> {
    if let Some(s) = doc["session_secret"].as_str()
        && let Ok(bytes) = URL_SAFE_NO_PAD.decode(s)
        && bytes.len() == 32
    {
        let mut key = [0u8; 32];
        key.copy_from_slice(&bytes);
        return Ok(key);
    }
    let key: [u8; 32] = random_bytes()?;
    doc["session_secret"] = json!(URL_SAFE_NO_PAD.encode(key));
    Ok(key)
}

fn session_secret() -> Result<[u8; 32], String> {
    let doc = read_remote_json();
    if let Some(s) = doc["session_secret"].as_str()
        && let Ok(bytes) = URL_SAFE_NO_PAD.decode(s)
        && bytes.len() == 32
    {
        let mut key = [0u8; 32];
        key.copy_from_slice(&bytes);
        return Ok(key);
    }
    update_remote_json(ensure_session_secret)
}

fn issue_session_token() -> Result<String, String> {
    let key = session_secret()?;
    let exp = now_secs().saturating_add(SESSION_TTL_SECS);
    let nonce: [u8; 16] = random_bytes()?;
    let payload = format!("{exp}.{}", URL_SAFE_NO_PAD.encode(nonce));
    let mac = hmac_sha256(&key, payload.as_bytes());
    Ok(format!("{payload}.{}", URL_SAFE_NO_PAD.encode(mac)))
}

fn verify_session_token(token: &str) -> bool {
    let mut parts = token.split('.');
    let (Some(exp_s), Some(nonce_s), Some(mac_s), None) = (parts.next(), parts.next(), parts.next(), parts.next()) else {
        return false;
    };
    let Ok(exp) = exp_s.parse::<u64>() else { return false };
    if exp <= now_secs() {
        return false;
    }
    let Ok(provided_mac) = URL_SAFE_NO_PAD.decode(mac_s) else { return false };
    let doc = read_remote_json();
    let Some(secret_s) = doc["session_secret"].as_str() else { return false };
    let Ok(secret) = URL_SAFE_NO_PAD.decode(secret_s) else { return false };
    if secret.len() != 32 {
        return false;
    }
    let payload = format!("{exp_s}.{nonce_s}");
    let expected_mac = hmac_sha256(&secret, payload.as_bytes());
    ct_eq(&provided_mac, &expected_mac)
}

fn verify_passkey(token: &str) -> bool {
    if token.is_empty() {
        return false;
    }
    let digest = sha256_bytes(token.as_bytes());
    let doc = read_remote_json();
    let Some(list) = doc["passkey_hashes"].as_array() else { return false };
    let mut matched = false;
    for entry in list {
        if let Some(s) = entry.as_str()
            && let Ok(stored) = URL_SAFE_NO_PAD.decode(s)
            && ct_eq(&digest, &stored)
        {
            matched = true;
        }
    }
    matched
}

pub fn set_password(password: &str) -> Result<(), String> {
    if password.is_empty() {
        return Err("Password cannot be empty".into());
    }
    let salt: [u8; 16] = random_bytes()?;
    let hash = hash_password(&salt, password.as_bytes());
    update_remote_json(|doc| {
        doc["password_salt"] = json!(URL_SAFE_NO_PAD.encode(salt));
        doc["password_hash"] = json!(URL_SAFE_NO_PAD.encode(hash));
        let _ = ensure_session_secret(doc)?;
        Ok(())
    })
}

pub fn verify_password(password: &str) -> bool {
    let doc = read_remote_json();
    let (Some(salt_s), Some(hash_s)) = (doc["password_salt"].as_str(), doc["password_hash"].as_str()) else {
        return false;
    };
    let (Ok(salt), Ok(expected)) = (URL_SAFE_NO_PAD.decode(salt_s), URL_SAFE_NO_PAD.decode(hash_s)) else {
        return false;
    };
    if salt.len() != 16 || expected.len() != 32 {
        return false;
    }
    let actual = hash_password(&salt, password.as_bytes());
    ct_eq(&actual, &expected)
}

pub fn has_password() -> bool {
    let doc = read_remote_json();
    doc["password_salt"].as_str().is_some_and(|s| !s.is_empty()) && doc["password_hash"].as_str().is_some_and(|s| !s.is_empty())
}

/// Makes and stores a new pairing token. Fails when the system has no
/// randomness or the token cannot be saved; it never falls back to a fixed
/// value.
pub fn try_generate_passkey_token() -> Result<String, String> {
    let raw: [u8; 32] = random_bytes()?;
    let token = URL_SAFE_NO_PAD.encode(raw);
    let digest = URL_SAFE_NO_PAD.encode(sha256_bytes(token.as_bytes()));
    update_remote_json(|doc| {
        if !doc["passkey_hashes"].is_array() {
            doc["passkey_hashes"] = json!([]);
        }
        if let Some(arr) = doc["passkey_hashes"].as_array_mut() {
            arr.push(json!(digest));
        }
        let _ = ensure_session_secret(doc)?;
        Ok(())
    })?;
    Ok(token)
}

/// `try_generate_passkey_token` for callers that cannot show an error yet.
/// On failure it returns an empty string, which pairs nothing: an empty
/// bearer token is always refused. Prefer `try_generate_passkey_token`.
pub fn generate_passkey_token() -> String {
    try_generate_passkey_token().unwrap_or_default()
}

pub fn verify_bearer(token: &str) -> bool {
    if token.is_empty() {
        return false;
    }
    verify_session_token(token) || verify_passkey(token)
}

pub fn derive_shared_key(secret_bytes: &[u8; 32], peer_public_bytes: &[u8; 32]) -> [u8; 32] {
    let secret = StaticSecret::from(*secret_bytes);
    let peer = PublicKey::from(*peer_public_bytes);
    let shared = secret.diffie_hellman(&peer);
    sha256_bytes(shared.as_bytes())
}

pub fn encrypt_envelope(key: &[u8; 32], plaintext: &[u8]) -> Result<String, String> {
    let nonce_bytes: [u8; 12] = random_bytes()?;
    let cipher = Aes256Gcm::new_from_slice(key).map_err(|_| "Invalid encryption key")?;
    let ciphertext = cipher.encrypt(Nonce::from_slice(&nonce_bytes), plaintext).map_err(|_| "Encryption failed")?;
    let mut out = Vec::with_capacity(12 + ciphertext.len());
    out.extend_from_slice(&nonce_bytes);
    out.extend_from_slice(&ciphertext);
    Ok(URL_SAFE_NO_PAD.encode(out))
}

pub fn decrypt_envelope(key: &[u8; 32], b64: &str) -> Result<Vec<u8>, String> {
    let bytes = URL_SAFE_NO_PAD.decode(b64).map_err(|_| "Invalid envelope encoding")?;
    if bytes.len() < 28 {
        return Err("Envelope payload too short".into());
    }
    let cipher = Aes256Gcm::new_from_slice(key).map_err(|_| "Invalid decryption key")?;
    cipher.decrypt(Nonce::from_slice(&bytes[..12]), &bytes[12..]).map_err(|_| "Envelope authentication failed".into())
}

fn parse_instances(doc: &Value) -> Vec<RemoteInstance> {
    let Some(arr) = doc["instances"].as_array() else { return vec![] };
    arr.iter()
        .filter_map(|v| {
            let id = v["id"].as_str()?.to_string();
            if id.is_empty() {
                return None;
            }
            Some(RemoteInstance {
                id,
                name: v["name"].as_str().unwrap_or_default().to_string(),
                url: v["url"].as_str().unwrap_or_default().to_string(),
                token: v["token"].as_str().unwrap_or_default().to_string(),
                active: v["active"].as_bool().unwrap_or(false),
            })
        })
        .collect()
}

fn write_instances(doc: &mut Value, list: &[RemoteInstance]) {
    doc["instances"] = Value::Array(
        list.iter()
            .map(|i| {
                json!({
                    "id": i.id,
                    "name": i.name,
                    "url": i.url,
                    "token": i.token,
                    "active": i.active,
                })
            })
            .collect(),
    );
}

pub fn instances() -> Vec<RemoteInstance> {
    parse_instances(&read_remote_json())
}

pub fn save_instance(mut inst: RemoteInstance) -> Result<(), String> {
    if inst.id.trim().is_empty() {
        let id_bytes: [u8; 12] = random_bytes()?;
        inst.id = URL_SAFE_NO_PAD.encode(id_bytes);
    }
    update_remote_json(|doc| {
        let mut list = parse_instances(doc);
        if inst.active {
            for item in &mut list {
                item.active = false;
            }
        }
        if let Some(existing) = list.iter_mut().find(|item| item.id == inst.id) {
            *existing = inst;
        } else {
            list.push(inst);
        }
        write_instances(doc, &list);
        Ok(())
    })
}

pub fn remove_instance(id: &str) -> Result<(), String> {
    update_remote_json(|doc| {
        let mut list = parse_instances(doc);
        list.retain(|item| item.id != id);
        write_instances(doc, &list);
        Ok(())
    })
}

pub fn set_active_instance(id: Option<&str>) -> Result<(), String> {
    update_remote_json(|doc| {
        let mut list = parse_instances(doc);
        for item in &mut list {
            item.active = id.is_some_and(|target| item.id == target);
        }
        write_instances(doc, &list);
        Ok(())
    })
}

pub fn active_instance() -> Option<RemoteInstance> {
    instances().into_iter().find(|i| i.active)
}

pub fn remote_control_enabled() -> bool {
    #[cfg(test)]
    {
        if let Some(v) = *TEST_REMOTE_CONTROL.get_or_init(|| Mutex::new(None)).lock().unwrap_or_else(|e| e.into_inner()) {
            return v;
        }
    }
    crate::db::pref("remote_control").and_then(|v| v.as_bool()).unwrap_or(false)
}

pub fn set_remote_control_enabled(on: bool) {
    #[cfg(test)]
    {
        *TEST_REMOTE_CONTROL.get_or_init(|| Mutex::new(None)).lock().unwrap_or_else(|e| e.into_inner()) = Some(on);
        return;
    }
    #[cfg(not(test))]
    {
        let _ = crate::db::set_pref("remote_control", json!(on));
    }
}

pub fn server_port() -> u16 {
    crate::db::pref("remote_server_port").and_then(|v| v.as_u64()).and_then(|p| u16::try_from(p).ok()).filter(|p| *p > 0).unwrap_or(DEFAULT_PORT)
}

pub fn set_server_port(p: u16) {
    let port = if p == 0 { DEFAULT_PORT } else { p };
    let _ = crate::db::set_pref("remote_server_port", json!(port));
}

fn tool_in_path(name: &str) -> Option<PathBuf> {
    let mut dirs_to_check: Vec<PathBuf> = vec![PathBuf::from("/opt/homebrew/bin"), PathBuf::from("/usr/local/bin")];
    if let Some(home) = dirs::home_dir() {
        dirs_to_check.push(home.join(".local/bin"));
    }
    if let Ok(path_var) = std::env::var("PATH") {
        dirs_to_check.extend(std::env::split_paths(&path_var));
    }
    let bin_name = if cfg!(windows) { format!("{name}.exe") } else { name.to_string() };
    for dir in dirs_to_check {
        let candidate = dir.join(&bin_name);
        if candidate.is_file() {
            return Some(candidate);
        }
    }
    None
}

pub fn detect_tunnel_tools() -> Vec<String> {
    ["cloudflared", "tailscale", "ngrok"].into_iter().filter(|t| tool_in_path(t).is_some()).map(str::to_string).collect()
}

fn extract_tunnel_url(line: &str) -> Option<String> {
    for token in line.split_whitespace() {
        let cleaned = token.trim_matches(|c: char| matches!(c, '"' | '\'' | ',' | ';' | '(' | ')' | '[' | ']' | '<' | '>'));
        let candidate = cleaned.strip_prefix("url=").unwrap_or(cleaned);
        if let Some(rest) = candidate.strip_prefix("https://") {
            let host = rest.split('/').next().unwrap_or_default().to_ascii_lowercase();
            if host.ends_with(".trycloudflare.com")
                || host.ends_with(".ts.net")
                || host.contains(".ngrok")
                || host.ends_with(".ngrok.io")
                || host.ends_with(".ngrok-free.app")
            {
                return Some(candidate.trim_end_matches('/').to_string());
            }
        }
    }
    None
}

fn spawn_tunnel_reader<R: Read + Send + 'static>(reader: R) {
    std::thread::spawn(move || {
        let buf = BufReader::new(reader);
        for line in buf.lines().map_while(Result::ok) {
            if let Some(url) = extract_tunnel_url(&line) {
                let (lock, cv) = tunnel_state();
                let mut state = lock.lock().unwrap_or_else(|e| e.into_inner());
                if state.url.is_none() {
                    state.url = Some(url);
                    cv.notify_all();
                }
            }
        }
    });
}

pub fn start_tunnel(tool: &str, port: u16) -> Result<String, String> {
    stop_tunnel();
    let bin = tool_in_path(tool).ok_or_else(|| format!("Tunnel tool '{tool}' was not found on PATH"))?;
    let mut cmd = crate::engine::silent_cmd(bin);
    match tool {
        "cloudflared" => {
            cmd.args(["tunnel", "--url", &format!("http://127.0.0.1:{port}")]);
        }
        "tailscale" => {
            cmd.args(["funnel", &port.to_string()]);
        }
        "ngrok" => {
            cmd.args(["http", &port.to_string(), "--log=stdout", "--log-format=logfmt"]);
        }
        _ => return Err(format!("Unsupported tunnel tool: {tool}")),
    }
    cmd.stdin(Stdio::null()).stdout(Stdio::piped()).stderr(Stdio::piped());
    #[cfg(windows)]
    {
        use std::os::windows::process::CommandExt;
        cmd.creation_flags(0x0800_0000);
    }
    let mut child = cmd.spawn().map_err(|e| format!("Failed to start {tool}: {e}"))?;
    if let Some(stdout) = child.stdout.take() {
        spawn_tunnel_reader(stdout);
    }
    if let Some(stderr) = child.stderr.take() {
        spawn_tunnel_reader(stderr);
    }
    let (lock, cv) = tunnel_state();
    {
        let mut state = lock.lock().unwrap_or_else(|e| e.into_inner());
        state.child = Some(child);
        state.url = None;
    }
    let deadline = Instant::now() + Duration::from_secs(8);
    let mut state = lock.lock().unwrap_or_else(|e| e.into_inner());
    loop {
        if let Some(url) = state.url.clone() {
            return Ok(url);
        }
        if let Some(child) = state.child.as_mut()
            && let Ok(Some(status)) = child.try_wait()
        {
            state.child = None;
            return Err(format!("Tunnel process exited early with status {status}"));
        }
        let now = Instant::now();
        if now >= deadline {
            return Err("Timed out waiting for tunnel URL".into());
        }
        let wait = (deadline - now).min(Duration::from_millis(200));
        let (next_state, _) = cv.wait_timeout(state, wait).unwrap_or_else(|e| e.into_inner());
        state = next_state;
    }
}

pub fn stop_tunnel() {
    let (lock, cv) = tunnel_state();
    let mut state = lock.lock().unwrap_or_else(|e| e.into_inner());
    if let Some(mut child) = state.child.take() {
        let _ = child.kill();
        let _ = child.wait();
    }
    state.url = None;
    cv.notify_all();
}

pub fn tunnel_url() -> Option<String> {
    let (lock, _) = tunnel_state();
    lock.lock().unwrap_or_else(|e| e.into_inner()).url.clone()
}

struct HttpRequest {
    method: String,
    path: String,
    headers: HashMap<String, String>,
    body: Vec<u8>,
}

fn read_http_request(stream: &mut TcpStream) -> Result<HttpRequest, (u16, &'static str)> {
    let _ = stream.set_read_timeout(Some(Duration::from_secs(10)));
    let deadline=Instant::now()+Duration::from_secs(15);
    let mut raw = Vec::with_capacity(1024);
    let mut buf = [0u8; 2048];
    let header_end;
    loop {
        if Instant::now()>=deadline {return Err((408,"Request Timeout"));}
        let n = stream.read(&mut buf).map_err(|_| (400, "Bad Request"))?;
        if n == 0 {
            return Err((400, "Bad Request"));
        }
        raw.extend_from_slice(&buf[..n]);
        if let Some(pos) = raw.windows(4).position(|w| w == b"\r\n\r\n") {
            if pos+4>MAX_HEADER_BYTES{return Err((431,"Request Header Fields Too Large"));}
            header_end = pos + 4;
            break;
        }
        if raw.len() > MAX_HEADER_BYTES {
            return Err((431, "Request Header Fields Too Large"));
        }
    }
    let header_text = String::from_utf8_lossy(&raw[..header_end - 4]);
    let mut lines = header_text.split("\r\n");
    let request_line = lines.next().ok_or((400, "Bad Request"))?;
    let mut parts = request_line.split_whitespace();
    let method = parts.next().ok_or((400, "Bad Request"))?.to_ascii_uppercase();
    let raw_target = parts.next().ok_or((400, "Bad Request"))?;
    let path = raw_target.split('?').next().unwrap_or(raw_target).to_string();
    let mut headers = HashMap::new();
    for line in lines {
        if let Some((k, v)) = line.split_once(':') {
            headers.insert(k.trim().to_ascii_lowercase(), v.trim().to_string());
        }
    }
    let content_len = headers.get("content-length").and_then(|v| v.parse::<usize>().ok()).unwrap_or(0);
    if content_len > MAX_BODY_BYTES {
        return Err((413, "Payload Too Large"));
    }
    let mut body = raw[header_end..].to_vec();
    while body.len() < content_len {
        let remaining = content_len - body.len();
        let to_read = remaining.min(buf.len());
        if Instant::now()>=deadline {return Err((408,"Request Timeout"));}
        let n = stream.read(&mut buf[..to_read]).map_err(|_| (400, "Bad Request"))?;
        if n == 0 {
            break;
        }
        body.extend_from_slice(&buf[..n]);
    }
    if body.len()<content_len {return Err((400,"Incomplete request"));}
    body.truncate(content_len);
    Ok(HttpRequest { method, path, headers, body })
}

fn allowed_cors_origin(origin: Option<&str>) -> Option<&str> {
    let o = origin?;
    if o.contains('\r') || o.contains('\n') {
        return None;
    }
    let allowed = o.starts_with("http://localhost:")
        || o == "http://localhost"
        || o.starts_with("http://127.0.0.1:")
        || o == "http://127.0.0.1"
        || o.starts_with("http://[::1]:")
        || o.starts_with("https://localhost:")
        || o == "https://agents.vo.uy"
        || o == "https://vo.uy"
        || o.starts_with("capacitor://")
        || o.starts_with("app://");
    allowed.then_some(o)
}

fn status_reason(code: u16) -> &'static str {
    match code {
        200 => "OK",
        204 => "No Content",
        400 => "Bad Request",
        401 => "Unauthorized",
        403 => "Forbidden",
        404 => "Not Found",
        405 => "Method Not Allowed",
        409 => "Conflict",
        408 => "Request Timeout",
        413 => "Payload Too Large",
        429 => "Too Many Requests",
        431 => "Request Header Fields Too Large",
        503 => "Service Unavailable",
        500 => "Internal Server Error",
        _ => "Error",
    }
}

fn write_http_response(stream: &mut TcpStream, status: u16, origin: Option<&str>, body: Option<&Value>) {
    let payload = body.map(|v| serde_json::to_string(v).unwrap_or_else(|_| "{}".into())).unwrap_or_default();
    let mut header = format!(
        "HTTP/1.1 {status} {}\r\nContent-Type: application/json; charset=utf-8\r\nContent-Length: {}\r\nConnection: close\r\nX-Content-Type-Options: nosniff\r\nCache-Control: no-store\r\nX-Frame-Options: DENY\r\nReferrer-Policy: no-referrer\r\nAccess-Control-Allow-Methods: GET, POST, OPTIONS\r\nAccess-Control-Allow-Headers: Authorization, Content-Type\r\nAccess-Control-Max-Age: 600\r\nVary: Origin\r\n",
        status_reason(status),
        payload.len()
    );
    if let Some(o) = allowed_cors_origin(origin) {
        header.push_str(&format!("Access-Control-Allow-Origin: {o}\r\n"));
    }
    header.push_str("\r\n");
    let _ = stream.write_all(header.as_bytes());
    if !payload.is_empty() {
        let _ = stream.write_all(payload.as_bytes());
    }
    let _ = stream.flush();
}

fn projects_json() -> Value {
    let projects = crate::threads::load();
    Value::Array(
        projects
            .into_iter()
            .map(|p| {
                json!({
                    "path": p.path,
                    "name": p.name,
                    "threads": p.threads.into_iter().map(|t| json!({
                        "id": t.id,
                        "title": t.title,
                        "workspace": t.workspace,
                        "updated": t.updated,
                    })).collect::<Vec<_>>(),
                })
            })
            .collect(),
    )
}

fn bearer_token(headers: &HashMap<String, String>) -> Option<&str> {
    let auth = headers.get("authorization")?;
    let mut parts = auth.splitn(2, ' ');
    let scheme = parts.next()?;
    let token = parts.next()?.trim();
    if scheme.eq_ignore_ascii_case("bearer") && !token.is_empty() { Some(token) } else { None }
}

fn handle_client(mut stream: TcpStream, peer_ip: String, rate_limiter: Arc<RateLimiter>) {
    let req = match read_http_request(&mut stream) {
        Ok(r) => r,
        Err((code, msg)) => {
            write_http_response(&mut stream, code, None, Some(&json!({"ok": false, "error": msg})));
            return;
        }
    };
    let origin = req.headers.get("origin").map(String::as_str);
    if req.method == "OPTIONS" {
        write_http_response(&mut stream, 204, origin, None);
        return;
    }

    if req.method == "GET" && req.path == "/health" {
        let body = json!({
            "ok": true,
            "version": env!("CARGO_PKG_VERSION"),
            "remote_control": remote_control_enabled(),
            "sandbox": sandbox_dir().display().to_string(),
        });
        write_http_response(&mut stream, 200, origin, Some(&body));
        return;
    }

    if req.method == "POST" && req.path == "/auth/login" {
        if rate_limiter.is_locked(&peer_ip) {
            write_http_response(&mut stream, 429, origin, Some(&json!({"ok": false, "error": "Too many failed login attempts"})));
            return;
        }
        let Ok(v) = serde_json::from_slice::<Value>(&req.body) else {
            rate_limiter.record_failure(&peer_ip);
            write_http_response(&mut stream, 400, origin, Some(&json!({"ok": false, "error": "Invalid JSON body"})));
            return;
        };
        let authed = if let Some(pw) = v["password"].as_str() {
            verify_password(pw)
        } else if let Some(pk) = v["passkey"].as_str() {
            verify_passkey(pk)
        } else {
            false
        };
        if !authed {
            rate_limiter.record_failure(&peer_ip);
            write_http_response(&mut stream, 401, origin, Some(&json!({"ok": false, "error": "Invalid credentials"})));
            return;
        }
        rate_limiter.clear(&peer_ip);
        match issue_session_token() {
            Ok(token) => write_http_response(&mut stream, 200, origin, Some(&json!({"token": token, "expires_in": SESSION_TTL_SECS}))),
            Err(e) => write_http_response(&mut stream, 500, origin, Some(&json!({"ok": false, "error": e}))),
        }
        return;
    }

    if req.method == "POST" && (req.path == "/api/glide" || req.path == "/api/glide/halt") {
        let (status, body) = handle_glide(&req, &peer_ip);
        write_http_response(&mut stream, status, origin, Some(&body));
        return;
    }

    if req.path.starts_with("/api/") {
        let Some(token) = bearer_token(&req.headers) else {
            write_http_response(&mut stream, 401, origin, Some(&json!({"ok": false, "error": "Unauthorized"})));
            return;
        };
        if !verify_bearer(token) {
            write_http_response(&mut stream, 401, origin, Some(&json!({"ok": false, "error": "Unauthorized"})));
            return;
        }
        match (req.method.as_str(), req.path.as_str()) {
            ("GET", "/api/projects") => {
                write_http_response(&mut stream, 200, origin, Some(&json!({"ok": true, "projects": projects_json()})));
            }
            ("GET", "/api/status") => {
                let body = json!({
                    "ok": true,
                    "os": std::env::consts::OS,
                    "arch": std::env::consts::ARCH,
                    "sandbox": sandbox_dir().display().to_string(),
                    "remote_control": remote_control_enabled(),
                    "tunnel_tools": detect_tunnel_tools(),
                    "tunnel_url": tunnel_url(),
                });
                write_http_response(&mut stream, 200, origin, Some(&body));
            }
            ("POST", "/api/task") => {
                if !remote_control_enabled() {
                    write_http_response(&mut stream, 403, origin, Some(&json!({"ok": false, "error": "Remote control is disabled"})));
                    return;
                }
                let Ok(v) = serde_json::from_slice::<Value>(&req.body) else {
                    write_http_response(&mut stream, 400, origin, Some(&json!({"ok": false, "error": "Invalid JSON body"})));
                    return;
                };
                let prompt = v["prompt"].as_str().unwrap_or_default().trim();
                if prompt.is_empty() {
                    write_http_response(&mut stream, 400, origin, Some(&json!({"ok": false, "error": "Prompt is required"})));
                    return;
                }
                let sb = sandbox_dir();
                let _ = std::fs::create_dir_all(&sb);
                let canon_sb = std::fs::canonicalize(&sb).unwrap_or_else(|_| sb.clone());
                let cwd = match v["cwd"].as_str().map(str::trim).filter(|s| !s.is_empty()) {
                    Some(custom) => {
                        let Ok(canon) = std::fs::canonicalize(custom) else {
                            write_http_response(&mut stream, 400, origin, Some(&json!({"ok": false, "error": "Working directory does not exist"})));
                            return;
                        };
                        let in_projects = crate::threads::load().iter().any(|p| {
                            std::fs::canonicalize(&p.path).is_ok_and(|cp| canon.starts_with(&cp))
                        });
                        if !canon.starts_with(&canon_sb) && !in_projects {
                            write_http_response(&mut stream, 403, origin, Some(&json!({"ok": false, "error": "Working directory must be inside sandbox or a registered project"})));
                            return;
                        }
                        canon
                    }
                    None => canon_sb,
                };
                match run_engine_print(prompt, &cwd) {
                    Ok(reply) => write_http_response(&mut stream, 200, origin, Some(&json!({"ok": true, "reply": reply}))),
                    Err(e) => write_http_response(&mut stream, 500, origin, Some(&json!({"ok": false, "error": e}))),
                }
            }
            ("POST", "/api/tides/trigger") => {
                if !remote_control_enabled() {
                    write_http_response(&mut stream, 403, origin, Some(&json!({"ok": false, "error": "Remote control is disabled"})));
                    return;
                }
                let Ok(v) = serde_json::from_slice::<Value>(&req.body) else {
                    write_http_response(&mut stream, 400, origin, Some(&json!({"ok": false, "error": "Invalid JSON body"})));
                    return;
                };
                let name = v["name"].as_str().unwrap_or_default().trim();
                let extra = v["prompt"].as_str().unwrap_or_default().trim();
                if name.is_empty() && extra.is_empty() {
                    write_http_response(&mut stream, 400, origin, Some(&json!({"ok": false, "error": "Tide name or prompt is required"})));
                    return;
                }
                let matched = find_tide_in_dir(&tides_dir(), name);
                let (effective_prompt, cwd) = match matched {
                    Some((tide_prompt, tide_ws)) => {
                        let combined = if extra.is_empty() {
                            tide_prompt
                        } else {
                            format!("{tide_prompt}\n\n{extra}")
                        };
                        let dir = match tide_ws {
                            Some(ws) => ws,
                            None => {
                                let sb = sandbox_dir();
                                let _ = std::fs::create_dir_all(&sb);
                                sb
                            }
                        };
                        (combined, dir)
                    }
                    None => {
                        if extra.is_empty() {
                            write_http_response(&mut stream, 404, origin, Some(&json!({"ok": false, "error": "Tide not found"})));
                            return;
                        }
                        let sb = sandbox_dir();
                        let _ = std::fs::create_dir_all(&sb);
                        (extra.to_string(), sb)
                    }
                };
                let triggered = if name.is_empty() { "webhook" } else { name };
                match run_engine_print(&effective_prompt, &cwd) {
                    Ok(reply) => write_http_response(&mut stream, 200, origin, Some(&json!({"ok": true, "triggered": triggered, "reply": reply}))),
                    Err(e) => write_http_response(&mut stream, 500, origin, Some(&json!({"ok": false, "error": e}))),
                }
            }
            ("POST", "/api/remote-control") => {
                if !remote_control_enabled() {
                    write_http_response(&mut stream, 403, origin, Some(&json!({"ok": false, "error": "Remote control is disabled"})));
                    return;
                }
                let Ok(v) = serde_json::from_slice::<Value>(&req.body) else {
                    write_http_response(&mut stream, 400, origin, Some(&json!({"ok": false, "error": "Invalid JSON body"})));
                    return;
                };
                match v["action"].as_str().unwrap_or_default() {
                    "ping" => write_http_response(&mut stream, 200, origin, Some(&json!({"ok": true, "action": "ping", "pong": true}))),
                    "list_projects" => write_http_response(&mut stream, 200, origin, Some(&json!({"ok": true, "action": "list_projects", "projects": projects_json()}))),
                    _ => write_http_response(&mut stream, 400, origin, Some(&json!({"ok": false, "error": "Unsupported remote action"}))),
                }
            }
            _ => write_http_response(&mut stream, 404, origin, Some(&json!({"ok": false, "error": "Not found"}))),
        }
        return;
    }

    write_http_response(&mut stream, 404, origin, Some(&json!({"ok": false, "error": "Not found"})));
}

// ---------------------------------------------------------------- Glide on a paired host
//
// POST /api/glide runs one Glide engine request (docs/glide-engine.md) on this
// computer for a paired device and returns the engine's reply unchanged.
// POST /api/glide/halt is the emergency stop. Both need the same bearer token
// as the other /api routes.

/// Engine ops a paired device may send. `config` and `overlay` change this
/// computer's own Glide settings, and the older ops (`click`, `type`,
/// `open_app`, ...) bypass the engine's stop, so none of them travel.
pub const REMOTE_GLIDE_OPS: [&str; 12] =
    ["probe", "snapshot", "find", "act", "do", "input", "batch", "classify", "settle", "takeover", "halt", "resume"];
/// Largest Glide request body. A 32-step batch with text fits easily.
pub const GLIDE_MAX_BODY: usize = 256 * 1024;
/// Engine calls one peer may make per window, halt not counted.
const GLIDE_RATE_MAX: usize = 300;
const GLIDE_RATE_WINDOW: Duration = Duration::from_secs(10);
/// One device at a time drives Glide here: element ids belong to the last
/// snapshot, so two devices taking turns would see each other's ids go stale.
/// The lease lapses after this long without a call.
const GLIDE_LEASE: Duration = Duration::from_secs(60);

/// Set by `vouy-app remote-serve --glide` for this process only.
static GLIDE_FLAG: AtomicBool = AtomicBool::new(false);
/// Unix ms of the last remote Glide call, for the host's "in use" notice.
static GLIDE_REMOTE_AT: std::sync::atomic::AtomicU64 = std::sync::atomic::AtomicU64::new(0);
/// The stop a paired device made: `glide_native::stops()` right after its
/// halt, and the sha256 of that device's token. A remote resume lifts only
/// this stop, and only for the same device. A stop made here, or by another
/// device, is never relabelled as this one, so it still blocks a remote resume.
static LAST_REMOTE_STOP: Mutex<Option<(u64, [u8; 32])>> = Mutex::new(None);
/// Serializes remote halts and resumes, so the before and after reads of a
/// halt are not mixed with another device's.
static REMOTE_FLIP: Mutex<()> = Mutex::new(());
/// How long a remote resume waits for the engine call in flight here.
const REMOTE_RESUME_WAIT: Duration = Duration::from_secs(4);
static GLIDE_LEASE_STATE: Mutex<Option<([u8; 32], Instant)>> = Mutex::new(None);
static GLIDE_CALLS: OnceLock<Mutex<HashMap<String, std::collections::VecDeque<Instant>>>> = OnceLock::new();
#[cfg(test)]
static TEST_REMOTE_GLIDE: Mutex<Option<bool>> = Mutex::new(None);

/// Turns on Glide from paired devices for this process (the `--glide` flag).
pub fn set_glide_flag(on: bool) {
    GLIDE_FLAG.store(on, Ordering::SeqCst);
}

/// True when paired devices may use Glide here: the `--glide` flag or the
/// `remote_glide` setting. Computer use must also be on.
pub fn glide_remote_enabled() -> bool {
    #[cfg(test)]
    {
        if let Some(v) = *TEST_REMOTE_GLIDE.lock().unwrap_or_else(|e| e.into_inner()) {
            return v;
        }
    }
    GLIDE_FLAG.load(Ordering::SeqCst) || crate::db::pref("remote_glide").and_then(|v| v.as_bool()).unwrap_or(false)
}

/// Saves the `remote_glide` setting.
pub fn set_glide_remote_enabled(on: bool) {
    #[cfg(test)]
    {
        *TEST_REMOTE_GLIDE.lock().unwrap_or_else(|e| e.into_inner()) = Some(on);
        return;
    }
    #[cfg(not(test))]
    {
        let _ = crate::db::set_pref("remote_glide", json!(on));
    }
}

/// True for 5 s after a paired device used Glide here, so the host app can
/// show that someone else is acting and offer Stop.
pub fn glide_remote_active() -> bool {
    let at = GLIDE_REMOTE_AT.load(Ordering::SeqCst);
    at != 0 && now_ms().saturating_sub(at) < 5_000
}

fn now_ms() -> u64 {
    SystemTime::now().duration_since(UNIX_EPOCH).map(|d| d.as_millis() as u64).unwrap_or(0)
}

/// This computer's name for the probe reply.
fn host_name() -> String {
    let from_env = std::env::var("HOSTNAME").or_else(|_| std::env::var("COMPUTERNAME")).unwrap_or_default();
    let name = if from_env.trim().is_empty() { std::fs::read_to_string("/etc/hostname").unwrap_or_default() } else { from_env };
    let name: String = name.trim().chars().filter(|c| !c.is_control()).take(64).collect();
    if name.is_empty() { "host".into() } else { name }
}

fn glide_refusal(code: &str, error: &str) -> Value {
    json!({"ok": false, "code": code, "error": error})
}

/// Counts one call for `peer`; false once the peer is over the limit.
fn glide_rate_ok(peer: &str) -> bool {
    let calls = GLIDE_CALLS.get_or_init(|| Mutex::new(HashMap::new()));
    let mut map = calls.lock().unwrap_or_else(|e| e.into_inner());
    let now = Instant::now();
    if map.len() >= 512 && !map.contains_key(peer) {
        map.retain(|_, v| v.back().is_some_and(|t| now.saturating_duration_since(*t) < GLIDE_RATE_WINDOW));
    }
    let times = map.entry(peer.to_string()).or_default();
    while times.front().is_some_and(|t| now.saturating_duration_since(*t) >= GLIDE_RATE_WINDOW) {
        times.pop_front();
    }
    if times.len() >= GLIDE_RATE_MAX {
        return false;
    }
    times.push_back(now);
    true
}

/// Takes or renews the lease for the device holding `token`; false while
/// another device holds it.
fn glide_lease(token: &str) -> bool {
    let key = sha256_bytes(token.as_bytes());
    let mut lease = GLIDE_LEASE_STATE.lock().unwrap_or_else(|e| e.into_inner());
    let now = Instant::now();
    if let Some((holder, at)) = lease.as_ref()
        && !ct_eq(holder, &key)
        && now.saturating_duration_since(*at) < GLIDE_LEASE
    {
        return false;
    }
    *lease = Some((key, now));
    true
}

/// Emergency stop from a paired device. Lock-free in the engine, so it works
/// while another connection is inside a long `do` or `batch`.
///
/// The stop is recorded as this device's only when no other stop was in
/// effect: Glide was running, or the stop in effect was this device's own.
/// Any stop that lands between the reads (someone at this computer pressing
/// Stop) makes the count jump by more than one, so it is not recorded and a
/// remote resume stays refused.
fn remote_glide_halt(token: &str) -> Value {
    let key = sha256_bytes(token.as_bytes());
    let _flip = REMOTE_FLIP.lock().unwrap_or_else(|e| e.into_inner());
    let before = crate::glide_native::stops();
    let was_halted = crate::glide_native::is_halted();
    let confirmed = crate::glide_native::halt();
    let after = crate::glide_native::stops();
    let mut last = LAST_REMOTE_STOP.lock().unwrap_or_else(|e| e.into_inner());
    let own_stop = last.as_ref().is_some_and(|(n, k)| *n == before && ct_eq(k, &key));
    if after == before.wrapping_add(1) && (!was_halted || own_stop) {
        *last = Some((after, key));
    }
    json!({"ok": true, "halted": true, "confirmed": confirmed})
}

/// Lifts a stop that this paired device made. A stop made here, or by another
/// device, wins. Waits at most `REMOTE_RESUME_WAIT` for the engine call in
/// flight here, then answers `busy` so the device can try again.
fn remote_glide_resume(token: &str) -> Value {
    let key = sha256_bytes(token.as_bytes());
    let stops = {
        let _flip = REMOTE_FLIP.lock().unwrap_or_else(|e| e.into_inner());
        let stops = crate::glide_native::stops();
        if crate::glide_native::is_halted() {
            let last = LAST_REMOTE_STOP.lock().unwrap_or_else(|e| e.into_inner());
            let own = last.as_ref().is_some_and(|(n, k)| *n == stops && ct_eq(k, &key));
            if !own {
                return glide_refusal("halted", "Glide was stopped on this computer or from another device. Resume it on this computer.");
            }
        }
        stops
    };
    // `resume_for` waits for the engine call in flight. It runs on its own
    // thread so this reply is not held past the device's timeout; if it ends
    // later it still lifts the stop only when no stop came after `stops`.
    let (tx, rx) = std::sync::mpsc::channel();
    std::thread::spawn(move || {
        let _ = tx.send(crate::glide_native::resume_for(stops));
    });
    match rx.recv_timeout(REMOTE_RESUME_WAIT) {
        Ok(true) => json!({"ok": true, "halted": false}),
        Ok(false) => glide_refusal("halted", "Glide was stopped again on this computer."),
        Err(_) => glide_refusal("busy", "Glide is finishing a step on this computer. Try again."),
    }
}

/// Status and reply for one /api/glide or /api/glide/halt request.
///
/// A bad token does not count toward the shared login lockout: behind a
/// tunnel every peer is 127.0.0.1, so anyone could lock out every paired
/// device. Tokens are 256-bit, so guessing is not the threat the lockout is
/// for; `glide_rate_ok` still limits each peer's calls.
fn handle_glide(req: &HttpRequest, peer_ip: &str) -> (u16, Value) {
    let halt_path = req.path == "/api/glide/halt";
    let token = bearer_token(&req.headers).unwrap_or_default();
    // The stop is always allowed for a paired device, also when this peer is
    // over a limit or Glide from paired devices is off.
    let body: Option<Value> = if halt_path { None } else { serde_json::from_slice(&req.body).ok() };
    let is_halt = halt_path || body.as_ref().is_some_and(|v| v["op"] == "halt");
    if !verify_bearer(token) {
        return (401, glide_refusal("unauthorized", "This device is not paired with this computer."));
    }
    if is_halt {
        GLIDE_REMOTE_AT.store(now_ms(), Ordering::SeqCst);
        return (200, remote_glide_halt(token));
    }
    if !glide_remote_enabled() {
        return (403, glide_refusal("permission", "Glide from paired devices is off on this computer."));
    }
    if req.body.len() > GLIDE_MAX_BODY {
        return (413, glide_refusal("bad_request", "The Glide request is too large."));
    }
    let Some(request) = body.filter(Value::is_object) else {
        return (400, glide_refusal("bad_request", "Send one Glide request as a JSON object."));
    };
    let op = request["op"].as_str().unwrap_or_default().to_string();
    if !REMOTE_GLIDE_OPS.contains(&op.as_str()) {
        return (400, glide_refusal("bad_request", &format!("Glide does not run \"{op}\" for paired devices.")));
    }
    if !glide_rate_ok(peer_ip) {
        return (429, glide_refusal("rate_limited", "Too many Glide calls. Slow down."));
    }
    // A probe reads no screen and acts on nothing, so it never takes the lease.
    if op != "probe" && !glide_lease(token) {
        return (409, glide_refusal("busy", "Another device is using Glide on this computer."));
    }
    GLIDE_REMOTE_AT.store(now_ms(), Ordering::SeqCst);
    if op == "resume" {
        return (200, remote_glide_resume(token));
    }
    match glide_engine_step(&request, token) {
        Ok(mut reply) => {
            if op == "probe"
                && let Some(obj) = reply.as_object_mut()
            {
                obj.insert("host".into(), json!(host_name()));
                obj.insert("os".into(), json!(std::env::consts::OS));
            }
            (200, reply)
        }
        Err(e) => (403, glide_refusal("permission", &e)),
    }
}

/// The input lease owner for the device holding `token`: a short hash, never
/// the token itself.
fn remote_owner(token: &str) -> crate::glide_lease::Owner {
    let key = sha256_bytes(token.as_bytes());
    crate::glide_lease::Owner::Remote(key[..4].iter().map(|b| format!("{b:02x}")).collect())
}

/// The same entry the Glide panel uses on this computer, under this
/// computer's input lease: the person here preempts the device, the device's
/// element actions run as Ghost while someone else holds the Live lease, and
/// its Live input waits, then gets `busy`. A probe reads nothing and skips it.
fn glide_engine_step(request: &Value, token: &str) -> Result<Value, String> {
    if request["op"] == "probe" {
        return crate::computer::glide_step(request);
    }
    crate::computer::glide_step_as(&remote_owner(token), &crate::i18n::tr("Paired device"), request, None)
}

fn serve_listener(listener: TcpListener, stop: Arc<AtomicBool>, rate_limiter: Arc<RateLimiter>) {
    let clients=Arc::new(());
    // Blocking accept: a request is picked up at once, with no polling delay
    // (Glide calls are latency bound). `wake_listener` ends the wait after
    // `stop` is set.
    let _ = listener.set_nonblocking(false);
    loop {
        let accepted = listener.accept();
        if stop.load(Ordering::Relaxed) {
            break;
        }
        match accepted {
            Ok((mut stream, addr)) => {
                if Arc::strong_count(&clients)>16 {
                    let _=stream.set_write_timeout(Some(Duration::from_millis(150)));
                    write_http_response(&mut stream,503,None,None);
                    continue;
                }
                let permit=clients.clone();
                let _=stream.set_write_timeout(Some(Duration::from_secs(10)));
                let _ = stream.set_nodelay(true);
                let rl = rate_limiter.clone();
                let ip = addr.ip().to_string();
                let _=std::thread::Builder::new().name("vouy-client".into()).spawn(move || {
                    let _permit=permit;
                    handle_client(stream,ip,rl);
                });
            }
            Err(_) => {
                std::thread::sleep(Duration::from_millis(50));
            }
        }
    }
}

/// Wakes a `serve_listener` waiting in accept, so it sees its stop flag.
fn wake_listener(addr: std::net::SocketAddr) {
    let target = if addr.ip().is_unspecified() {
        std::net::SocketAddr::new(std::net::IpAddr::V4(std::net::Ipv4Addr::LOCALHOST), addr.port())
    } else {
        addr
    };
    let _ = TcpStream::connect_timeout(&target, Duration::from_millis(300));
}

pub fn serve(host: &str, port: u16) -> Result<(), String> {
    let listener = TcpListener::bind((host, port)).map_err(|e| format!("Failed to bind {host}:{port}: {e}"))?;
    let stop = Arc::new(AtomicBool::new(false));
    serve_listener(listener, stop, global_rate_limiter());
    Ok(())
}

pub fn start_local_background(port: u16) -> Result<(), String> {
    let mut state = server_state().lock().unwrap_or_else(|e| e.into_inner());
    if state.running {
        return Ok(());
    }
    let listener = TcpListener::bind(("127.0.0.1", port)).map_err(|e| format!("Failed to bind 127.0.0.1:{port}: {e}"))?;
    let stop = Arc::new(AtomicBool::new(false));
    state.stop = Some(stop.clone());
    state.running = true;
    state.addr = listener.local_addr().ok();
    let rl = global_rate_limiter();
    std::thread::spawn(move || {
        serve_listener(listener, stop, rl);
        let mut s = server_state().lock().unwrap_or_else(|e| e.into_inner());
        s.running = false;
        s.stop = None;
    });
    Ok(())
}

pub fn stop_local_background() {
    let mut state = server_state().lock().unwrap_or_else(|e| e.into_inner());
    if let Some(stop) = state.stop.take() {
        stop.store(true, Ordering::Relaxed);
        if let Some(addr) = state.addr.take() {
            wake_listener(addr);
        }
    }
    state.running = false;
}

pub fn is_running() -> bool {
    server_state().lock().unwrap_or_else(|e| e.into_inner()).running
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::Mutex as StdMutex;

    static TEST_GUARD: OnceLock<StdMutex<()>> = OnceLock::new();

    struct TestEnv {
        dir: PathBuf,
    }

    impl TestEnv {
        fn new(name: &str) -> Self {
            let mut nonce = [0u8; 4];
            let _ = getrandom::fill(&mut nonce);
            let dir = std::env::temp_dir().join(format!("vouy-remote-test-{}-{name}-{}", std::process::id(), URL_SAFE_NO_PAD.encode(nonce)));
            let _ = std::fs::remove_dir_all(&dir);
            std::fs::create_dir_all(&dir).unwrap();
            *TEST_CONFIG_PATH.get_or_init(|| Mutex::new(None)).lock().unwrap() = Some(dir.join("remote.json"));
            *TEST_REMOTE_CONTROL.get_or_init(|| Mutex::new(None)).lock().unwrap() = Some(false);
            *TEST_REMOTE_GLIDE.lock().unwrap() = Some(false);
            *GLIDE_LEASE_STATE.lock().unwrap() = None;
            Self { dir }
        }
    }

    impl Drop for TestEnv {
        fn drop(&mut self) {
            *TEST_CONFIG_PATH.get_or_init(|| Mutex::new(None)).lock().unwrap() = None;
            *TEST_REMOTE_CONTROL.get_or_init(|| Mutex::new(None)).lock().unwrap() = None;
            *TEST_TIDES_DIR.get_or_init(|| Mutex::new(None)).lock().unwrap() = None;
            *TEST_ENGINE_REPLY.get_or_init(|| Mutex::new(None)).lock().unwrap() = None;
            *TEST_REMOTE_GLIDE.lock().unwrap() = None;
            *GLIDE_LEASE_STATE.lock().unwrap() = None;
            let _ = std::fs::remove_dir_all(&self.dir);
        }
    }

    fn http_request(addr: std::net::SocketAddr, req: &str) -> (u16, String, Value) {
        let mut stream = TcpStream::connect(addr).unwrap();
        stream.set_read_timeout(Some(Duration::from_secs(5))).unwrap();
        stream.write_all(req.as_bytes()).unwrap();
        stream.flush().unwrap();
        let mut raw = String::new();
        stream.read_to_string(&mut raw).unwrap();
        let (head, body) = raw.split_once("\r\n\r\n").unwrap();
        let status = head.lines().next().unwrap().split_whitespace().nth(1).unwrap().parse::<u16>().unwrap();
        let json_body = serde_json::from_str::<Value>(body).unwrap_or(Value::Null);
        (status, head.to_string(), json_body)
    }

    #[test]
    fn password_hash_and_constant_time_verify() {
        let _lock = TEST_GUARD.get_or_init(|| StdMutex::new(())).lock().unwrap();
        let env = TestEnv::new("pw");
        assert!(!has_password());
        set_password("correct-horse-battery-staple").unwrap();
        assert!(has_password());
        assert!(verify_password("correct-horse-battery-staple"));
        assert!(!verify_password("wrong-password"));
        assert!(!verify_password(""));
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            let mode = std::fs::metadata(env.dir.join("remote.json")).unwrap().permissions().mode() & 0o777;
            assert_eq!(mode, 0o600);
        }
    }

    #[test]
    fn passkey_and_instance_registry() {
        let _lock = TEST_GUARD.get_or_init(|| StdMutex::new(())).lock().unwrap();
        let _env = TestEnv::new("reg");
        let pk = generate_passkey_token();
        assert!(verify_bearer(&pk));
        assert!(!verify_bearer("invalid-token"));

        save_instance(RemoteInstance {
            id: "home".into(),
            name: "Home Mac".into(),
            url: "https://home.trycloudflare.com".into(),
            token: pk.clone(),
            active: true,
        })
        .unwrap();
        save_instance(RemoteInstance {
            id: "office".into(),
            name: "Office".into(),
            url: "https://office.ts.net".into(),
            token: "tok2".into(),
            active: false,
        })
        .unwrap();
        assert_eq!(instances().len(), 2);
        assert_eq!(active_instance().map(|i| i.id), Some("home".into()));
        set_active_instance(Some("office")).unwrap();
        assert_eq!(active_instance().map(|i| i.id), Some("office".into()));
        remove_instance("office").unwrap();
        assert_eq!(active_instance(), None);
        assert_eq!(instances().len(), 1);
    }

    #[test]
    fn aes_gcm_envelope_roundtrip_and_tamper_rejection() {
        let key: [u8; 32] = random_bytes().unwrap();
        let wrong_key: [u8; 32] = random_bytes().unwrap();
        let plaintext = b"secret remote payload";
        let sealed = encrypt_envelope(&key, plaintext).unwrap();
        let opened = decrypt_envelope(&key, &sealed).unwrap();
        assert_eq!(opened, plaintext);
        assert!(decrypt_envelope(&wrong_key, &sealed).is_err());

        let mut bytes = URL_SAFE_NO_PAD.decode(&sealed).unwrap();
        let last = bytes.len() - 1;
        bytes[last] ^= 0x01;
        let tampered = URL_SAFE_NO_PAD.encode(bytes);
        assert!(decrypt_envelope(&key, &tampered).is_err());
    }

    #[test]
    fn rate_limiter_lockout() {
        let rl = RateLimiter::new();
        for _ in 0..7 {
            rl.record_failure("10.0.0.1");
            assert!(!rl.is_locked("10.0.0.1"));
        }
        rl.record_failure("10.0.0.1");
        assert!(rl.is_locked("10.0.0.1"));
        assert!(!rl.is_locked("10.0.0.2"));
        rl.clear("10.0.0.1");
        assert!(!rl.is_locked("10.0.0.1"));
    }

    #[test]
    fn tunnel_url_parsing() {
        assert_eq!(
            extract_tunnel_url("2026-01-01 INF | https://smooth-ocean-1234.trycloudflare.com |"),
            Some("https://smooth-ocean-1234.trycloudflare.com".into())
        );
        assert_eq!(
            extract_tunnel_url("Available on the internet: https://macbook.tail123.ts.net/"),
            Some("https://macbook.tail123.ts.net".into())
        );
        assert_eq!(
            extract_tunnel_url("t=2026 lvl=info msg=\"started tunnel\" url=https://abcd-1234.ngrok-free.app"),
            Some("https://abcd-1234.ngrok-free.app".into())
        );
        assert_eq!(extract_tunnel_url("see https://developers.cloudflare.com/docs"), None);
    }

    #[test]
    fn live_http_server_auth_and_remote_control() {
        let _lock = TEST_GUARD.get_or_init(|| StdMutex::new(())).lock().unwrap();
        let _env = TestEnv::new("http");
        set_password("super-secret-pass").unwrap();
        set_remote_control_enabled(false);

        let listener = TcpListener::bind(("127.0.0.1", 0)).unwrap();
        let addr = listener.local_addr().unwrap();
        let stop = Arc::new(AtomicBool::new(false));
        let rl = Arc::new(RateLimiter::new());
        let stop_bg = stop.clone();
        let rl_bg = rl.clone();
        let handle = std::thread::spawn(move || serve_listener(listener, stop_bg, rl_bg));

        let (code, head, health) = http_request(addr, "GET /health HTTP/1.1\r\nHost: localhost\r\n\r\n");
        assert_eq!(code, 200);
        assert_eq!(health["ok"], json!(true));
        assert_eq!(health["remote_control"], json!(false));
        assert!(head.contains("X-Content-Type-Options: nosniff"));
        assert!(head.contains("Cache-Control: no-store"));

        let (code, _, _) = http_request(addr, "GET /api/status HTTP/1.1\r\nHost: localhost\r\n\r\n");
        assert_eq!(code, 401);

        let login_body = r#"{"password":"super-secret-pass"}"#;
        let login_req = format!(
            "POST /auth/login HTTP/1.1\r\nHost: localhost\r\nContent-Type: application/json\r\nContent-Length: {}\r\n\r\n{}",
            login_body.len(),
            login_body
        );
        let (code, _, login_res) = http_request(addr, &login_req);
        assert_eq!(code, 200);
        assert_eq!(login_res["expires_in"], json!(86400));
        let token = login_res["token"].as_str().unwrap().to_string();
        assert!(!token.is_empty());

        let status_req = format!("GET /api/status HTTP/1.1\r\nHost: localhost\r\nAuthorization: Bearer {token}\r\n\r\n");
        let (code, _, status_res) = http_request(addr, &status_req);
        assert_eq!(code, 200);
        assert_eq!(status_res["ok"], json!(true));
        assert_eq!(status_res["remote_control"], json!(false));

        let rc_body = r#"{"action":"ping"}"#;
        let rc_req = format!(
            "POST /api/remote-control HTTP/1.1\r\nHost: localhost\r\nAuthorization: Bearer {token}\r\nContent-Type: application/json\r\nContent-Length: {}\r\n\r\n{}",
            rc_body.len(),
            rc_body
        );
        let (code, _, _) = http_request(addr, &rc_req);
        assert_eq!(code, 403);

        set_remote_control_enabled(true);
        let (code, _, rc_res) = http_request(addr, &rc_req);
        assert_eq!(code, 200);
        assert_eq!(rc_res["pong"], json!(true));

        stop.store(true, Ordering::Relaxed);
        wake_listener(addr);
        let _ = handle.join();
    }

    #[test]
    fn tides_trigger_webhook_requires_auth_and_executes() {
        let _lock = TEST_GUARD.get_or_init(|| StdMutex::new(())).lock().unwrap();
        let env = TestEnv::new("tides");
        let tides_path = env.dir.join("tides");
        std::fs::create_dir_all(&tides_path).unwrap();
        std::fs::write(
            tides_path.join("daily-brief.md"),
            "---\nname: daily-brief\nschedule: 24h\n---\n\nSummarize recent repository activity.\n",
        )
        .unwrap();
        *TEST_TIDES_DIR.get_or_init(|| Mutex::new(None)).lock().unwrap() = Some(tides_path);
        *TEST_ENGINE_REPLY.get_or_init(|| Mutex::new(None)).lock().unwrap() = Some("brief ready".into());
        let token = generate_passkey_token();

        let listener = TcpListener::bind(("127.0.0.1", 0)).unwrap();
        let addr = listener.local_addr().unwrap();
        let stop = Arc::new(AtomicBool::new(false));
        let rl = Arc::new(RateLimiter::new());
        let stop_bg = stop.clone();
        let rl_bg = rl.clone();
        let handle = std::thread::spawn(move || serve_listener(listener, stop_bg, rl_bg));

        let body = r#"{"name":"daily-brief","prompt":"include test status"}"#;
        let unauth_req = format!(
            "POST /api/tides/trigger HTTP/1.1\r\nHost: localhost\r\nContent-Type: application/json\r\nContent-Length: {}\r\n\r\n{}",
            body.len(),
            body
        );
        let (code, _, _) = http_request(addr, &unauth_req);
        assert_eq!(code, 401);

        let auth_req = format!(
            "POST /api/tides/trigger HTTP/1.1\r\nHost: localhost\r\nAuthorization: Bearer {token}\r\nContent-Type: application/json\r\nContent-Length: {}\r\n\r\n{}",
            body.len(),
            body
        );
        let (code, _, _) = http_request(addr, &auth_req);
        assert_eq!(code, 403);

        set_remote_control_enabled(true);
        let (code, _, res) = http_request(addr, &auth_req);
        assert_eq!(code, 200);
        assert_eq!(res["ok"], json!(true));
        assert_eq!(res["triggered"], json!("daily-brief"));
        assert_eq!(res["reply"], json!("brief ready"));

        let fallback_body = r#"{"name":"missing-tide","prompt":"run ad-hoc check"}"#;
        let fallback_req = format!(
            "POST /api/tides/trigger HTTP/1.1\r\nHost: localhost\r\nAuthorization: Bearer {token}\r\nContent-Type: application/json\r\nContent-Length: {}\r\n\r\n{}",
            fallback_body.len(),
            fallback_body
        );
        let (code, _, res) = http_request(addr, &fallback_req);
        assert_eq!(code, 200);
        assert_eq!(res["ok"], json!(true));
        assert_eq!(res["triggered"], json!("missing-tide"));
        assert_eq!(res["reply"], json!("brief ready"));

        stop.store(true, Ordering::Relaxed);
        wake_listener(addr);
        let _ = handle.join();
    }

    fn start_test_server() -> (std::net::SocketAddr, Arc<AtomicBool>, std::thread::JoinHandle<()>) {
        let listener = TcpListener::bind(("127.0.0.1", 0)).unwrap();
        let addr = listener.local_addr().unwrap();
        let stop = Arc::new(AtomicBool::new(false));
        let rl = Arc::new(RateLimiter::new());
        let stop_bg = stop.clone();
        let handle = std::thread::spawn(move || serve_listener(listener, stop_bg, rl));
        (addr, stop, handle)
    }

    fn glide_post(addr: std::net::SocketAddr, path: &str, token: Option<&str>, body: &str) -> (u16, Value) {
        let auth = token.map(|t| format!("Authorization: Bearer {t}\r\n")).unwrap_or_default();
        let req = format!(
            "POST {path} HTTP/1.1\r\nHost: localhost\r\n{auth}Content-Type: application/json\r\nContent-Length: {}\r\n\r\n{body}",
            body.len()
        );
        let (code, _, v) = http_request(addr, &req);
        (code, v)
    }

    #[test]
    fn glide_endpoint_auth_opt_in_and_allowlist() {
        let _lock = TEST_GUARD.get_or_init(|| StdMutex::new(())).lock().unwrap();
        let _latch = crate::glide_native::test_latch();
        let _env = TestEnv::new("glide");
        let token = generate_passkey_token();
        let (addr, stop, handle) = start_test_server();

        let (code, v) = glide_post(addr, "/api/glide", None, r#"{"op":"probe"}"#);
        assert_eq!(code, 401);
        assert_eq!(v["code"], "unauthorized");
        let (code, _) = glide_post(addr, "/api/glide", Some("wrong"), r#"{"op":"probe"}"#);
        assert_eq!(code, 401);

        // Off by default: refused, but the stop still works.
        let (code, v) = glide_post(addr, "/api/glide", Some(&token), r#"{"op":"probe"}"#);
        assert_eq!(code, 403);
        assert_eq!(v["code"], "permission");
        let (code, v) = glide_post(addr, "/api/glide/halt", Some(&token), "");
        assert_eq!(code, 200, "{v}");
        assert_eq!(v["halted"], true);
        assert!(crate::glide_native::is_halted());

        set_glide_remote_enabled(true);
        let (code, v) = glide_post(addr, "/api/glide", Some(&token), r#"{"op":"resume"}"#);
        assert_eq!(code, 200, "{v}");
        assert_eq!(v["ok"], true, "{v}");
        assert!(!crate::glide_native::is_halted());

        let (code, v) = glide_post(addr, "/api/glide", Some(&token), r#"{"op":"probe"}"#);
        assert_eq!(code, 200, "{v}");
        assert!(v["backend"].is_string(), "{v}");
        assert_eq!(v["os"], std::env::consts::OS);
        assert!(v["host"].is_string());
        assert!(v["ms"].is_number());

        let (code, v) = glide_post(addr, "/api/glide", Some(&token), r#"{"op":"classify","text":"Send","role":"button"}"#);
        assert_eq!(code, 200, "{v}");
        assert_eq!(v["destructive"], true, "{v}");
        assert_eq!(v["kind"], "send");

        for bad in [r#"{"op":"config","confirm_destructive":false}"#, r#"{"op":"click","x":1,"y":1}"#, r#"{"op":"applescript"}"#, r#"{"x":1}"#, r#"[{"op":"probe"}]"#, "not json"] {
            let (code, v) = glide_post(addr, "/api/glide", Some(&token), bad);
            assert_eq!(code, 400, "{bad} -> {v}");
            assert_eq!(v["code"], "bad_request");
        }
        let big = format!(r#"{{"op":"find","text":"{}"}}"#, "a".repeat(GLIDE_MAX_BODY));
        let (code, _) = glide_post(addr, "/api/glide", Some(&token), &big);
        assert_eq!(code, 413);

        // A second device waits for the lease; its stop is still accepted.
        let other = generate_passkey_token();
        let (code, v) = glide_post(addr, "/api/glide", Some(&other), r#"{"op":"snapshot","max_nodes":10}"#);
        assert_eq!(code, 409, "{v}");
        assert_eq!(v["code"], "busy");
        // A probe never takes the lease, so other devices can show status.
        let (code, _) = glide_post(addr, "/api/glide", Some(&other), r#"{"op":"probe"}"#);
        assert_eq!(code, 200);
        let (code, _) = glide_post(addr, "/api/glide", Some(&other), r#"{"op":"halt"}"#);
        assert_eq!(code, 200);
        assert!(glide_remote_active());

        stop.store(true, Ordering::Relaxed);
        wake_listener(addr);
        let _ = handle.join();
    }

    #[test]
    fn remote_halt_blocks_until_remote_resume_and_host_stop_wins() {
        let _lock = TEST_GUARD.get_or_init(|| StdMutex::new(())).lock().unwrap();
        let _latch = crate::glide_native::test_latch();
        let _env = TestEnv::new("glide-halt");
        set_glide_remote_enabled(true);
        let token = generate_passkey_token();
        let (addr, stop, handle) = start_test_server();
        let act = r#"{"op":"act","id":"e1","action":"press","ghost":true}"#;

        let (code, _) = glide_post(addr, "/api/glide", Some(&token), r#"{"op":"halt"}"#);
        assert_eq!(code, 200);
        let (_, v) = glide_post(addr, "/api/glide", Some(&token), act);
        assert_eq!(v["code"], "halted", "{v}");
        assert_eq!(v["delivery"], "not_delivered");
        let (_, v) = glide_post(addr, "/api/glide", Some(&token), r#"{"op":"resume"}"#);
        assert_eq!(v["ok"], true, "{v}");
        let (_, v) = glide_post(addr, "/api/glide", Some(&token), act);
        assert_ne!(v["code"], "halted", "{v}");

        // Someone at this computer stops Glide after the device did: the
        // device cannot lift that stop.
        glide_post(addr, "/api/glide/halt", Some(&token), "");
        crate::glide_native::halt();
        let (_, v) = glide_post(addr, "/api/glide", Some(&token), r#"{"op":"resume"}"#);
        assert_eq!(v["code"], "halted", "{v}");
        assert!(crate::glide_native::is_halted());

        stop.store(true, Ordering::Relaxed);
        wake_listener(addr);
        let _ = handle.join();
    }

    #[test]
    fn a_device_halt_never_lifts_a_stop_made_here_or_by_another_device() {
        let _lock = TEST_GUARD.get_or_init(|| StdMutex::new(())).lock().unwrap();
        let _latch = crate::glide_native::test_latch();
        let _env = TestEnv::new("glide-stop-owner");
        set_glide_remote_enabled(true);
        let token = generate_passkey_token();
        let (addr, stop, handle) = start_test_server();

        // The person here presses Stop first. The device's own halt after it
        // does not make that stop the device's, so its resume is refused.
        crate::glide_native::halt();
        let (code, _) = glide_post(addr, "/api/glide/halt", Some(&token), "");
        assert_eq!(code, 200);
        let (_, v) = glide_post(addr, "/api/glide", Some(&token), r#"{"op":"resume"}"#);
        assert_eq!(v["code"], "halted", "{v}");
        assert!(crate::glide_native::is_halted());
        // Halting again changes nothing.
        glide_post(addr, "/api/glide", Some(&token), r#"{"op":"halt"}"#);
        let (_, v) = glide_post(addr, "/api/glide", Some(&token), r#"{"op":"resume"}"#);
        assert_eq!(v["code"], "halted", "{v}");
        assert!(crate::glide_native::is_halted());

        // Only the device that stopped Glide may lift its stop.
        crate::glide_native::resume_for(crate::glide_native::stops());
        let other = generate_passkey_token();
        assert_eq!(remote_glide_halt(&token)["halted"], true);
        assert_eq!(remote_glide_resume(&other)["code"], "halted");
        assert!(crate::glide_native::is_halted());
        // A second device's halt on top of the first is not recorded as its own.
        assert_eq!(remote_glide_halt(&other)["halted"], true);
        assert_eq!(remote_glide_resume(&other)["code"], "halted");
        // The first device halting twice keeps its stop.
        crate::glide_native::resume_for(crate::glide_native::stops());
        remote_glide_halt(&token);
        remote_glide_halt(&token);
        assert_eq!(remote_glide_resume(&token)["ok"], true);
        assert!(!crate::glide_native::is_halted());

        stop.store(true, Ordering::Relaxed);
        wake_listener(addr);
        let _ = handle.join();
    }

    #[test]
    fn bad_tokens_do_not_lock_out_paired_devices() {
        let _lock = TEST_GUARD.get_or_init(|| StdMutex::new(())).lock().unwrap();
        let _latch = crate::glide_native::test_latch();
        let _env = TestEnv::new("glide-lockout");
        set_glide_remote_enabled(true);
        let token = generate_passkey_token();
        let (addr, stop, handle) = start_test_server();
        // Behind a tunnel every peer is 127.0.0.1.
        for i in 0..12 {
            let (code, _) = glide_post(addr, "/api/glide", Some(&format!("junk-{i}")), r#"{"op":"snapshot"}"#);
            assert_eq!(code, 401);
        }
        let (code, v) = glide_post(addr, "/api/glide", Some(&token), r#"{"op":"probe"}"#);
        assert_eq!(code, 200, "{v}");
        stop.store(true, Ordering::Relaxed);
        wake_listener(addr);
        let _ = handle.join();
    }

    #[test]
    fn remote_requests_take_the_host_input_lease() {
        let _lock = TEST_GUARD.get_or_init(|| StdMutex::new(())).lock().unwrap();
        let _latch = crate::glide_native::test_latch();
        let _env = TestEnv::new("glide-lease");
        set_glide_remote_enabled(true);
        let token = try_generate_passkey_token().unwrap();
        assert!(!token.is_empty() && verify_bearer(&token));
        let (addr, stop, handle) = start_test_server();
        let you = crate::glide_lease::Owner::User;
        let leases = crate::glide_lease::global();
        // The person here holds the Live lease: the device's keys wait, then
        // get busy naming the person; nothing is typed.
        drop(leases.begin(&you, "You", &json!({"op": "input", "kind": "key", "combo": "a"}), None, &|| false).unwrap());
        let (code, v) = glide_post(addr, "/api/glide", Some(&token), r#"{"op":"input","kind":"key","combo":"ctrl+a"}"#);
        assert_eq!(code, 200, "{v}");
        assert_eq!(v["code"], "busy", "{v}");
        assert_eq!(v["holder"], "You");
        assert_eq!(v["delivery"], "not_delivered");
        leases.release(&you);
        // The device's owner is a hash of its token, never the token.
        let owner = remote_owner(&token);
        let crate::glide_lease::Owner::Remote(id) = &owner else { panic!("{owner:?}") };
        assert_eq!(id.len(), 8);
        assert!(!token.contains(id.as_str()));
        stop.store(true, Ordering::Relaxed);
        wake_listener(addr);
        let _ = handle.join();
    }

    #[test]
    fn glide_space_client_round_trip_never_takes_the_local_path() {
        use crate::glide_space::{self, GlideSpace};
        let _lock = TEST_GUARD.get_or_init(|| StdMutex::new(())).lock().unwrap();
        let _latch = crate::glide_native::test_latch();
        let _env = TestEnv::new("glide-client");
        set_glide_remote_enabled(true);
        let token = generate_passkey_token();
        let (addr, stop, handle) = start_test_server();
        save_instance(RemoteInstance { id: "vm".into(), name: "Test VM".into(), url: format!("http://127.0.0.1:{}", addr.port()), token: token.clone(), active: false }).unwrap();
        let space = glide_space::resolve("vm");
        assert_eq!(space.name(), "Test VM");
        assert_eq!(glide_space::resolve("Test VM"), space);
        assert_eq!(glide_space::resolve("gone"), GlideSpace::Local);
        assert_eq!(glide_space::spaces().len(), 2);

        let before = glide_space::local_calls();
        let probe = glide_space::call(&space, &serde_json::json!({"op": "probe"})).unwrap();
        assert!(probe["backend"].is_string(), "{probe}");
        assert!(probe["host_ms"].is_number() && probe["ms"].is_number(), "{probe}");
        let classify = glide_space::call(&space, &serde_json::json!({"op": "classify", "text": "Delete", "role": "button"})).unwrap();
        assert_eq!(classify["kind"], "delete", "{classify}");

        assert!(glide_space::halt(&space));
        let reply = glide_space::call(&space, &serde_json::json!({"op": "act", "id": "e1", "action": "press", "ghost": true})).unwrap();
        assert_eq!(reply["code"], "halted", "{reply}");
        assert!(glide_space::resume_for(&space, crate::glide_native::stops()).is_ok());
        assert_eq!(glide_space::local_calls(), before);

        let bad = GlideSpace::Host { id: "vm".into(), name: "Test VM".into(), url: format!("http://127.0.0.1:{}", addr.port()), token: "wrong".into() };
        let reply = glide_space::call(&bad, &serde_json::json!({"op": "probe"})).unwrap();
        assert_eq!(reply["code"], "permission", "{reply}");
        assert!(reply["error"].as_str().unwrap().contains("Pair it again"));

        // Status for the place menu.
        use crate::glide_space::HostStatus;
        let st = glide_space::host_status(&space);
        assert!(matches!(st, HostStatus::Ready | HostStatus::NoScreen(_)), "{st:?}");
        assert_eq!(glide_space::host_status_cached(&space), Some(st));
        let bad2 = GlideSpace::Host { id: "bad".into(), name: "Bad".into(), url: format!("http://127.0.0.1:{}", addr.port()), token: "wrong".into() };
        assert_eq!(glide_space::host_status(&bad2), HostStatus::NotPaired);
        set_glide_remote_enabled(false);
        assert_eq!(glide_space::host_status(&space), HostStatus::GlideOff);
        let gone = GlideSpace::Host { id: "gone".into(), name: "Gone".into(), url: "http://127.0.0.1:9".into(), token: "t".into() };
        assert!(matches!(glide_space::host_status(&gone), HostStatus::Offline(_)));

        stop.store(true, Ordering::Relaxed);
        wake_listener(addr);
        let _ = handle.join();
    }
}
