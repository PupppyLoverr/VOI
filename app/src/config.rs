use std::path::{Path, PathBuf};
use std::time::{SystemTime, UNIX_EPOCH};

use serde_json::{Map, Value, json};

use crate::engine;

#[derive(Clone, PartialEq)]
pub enum Kind {
    Account,
    Key,
    Local,
}

#[derive(Clone)]
pub struct Provider {
    pub name: String,
    pub label: String,
    pub builtin: bool,
    pub kind: Kind,
    pub connected: bool,
    pub key_hint: Option<String>,
    pub base_url: Option<String>,
    pub protocol: Option<String>,
    pub model: Option<String>,
    pub login: Option<&'static str>,
    pub oauth: bool,
}

const BUILTIN: [(&str, &str, &str, &str); 2] = [
    ("grok", "Grok", "grok", "grok"),
    ("codex", "ChatGPT", "codex", "chatgpt"),
];

pub const PROTOCOLS: [(&str, &str); 3] = [("openai-chat-completions", "OpenAI compatible"), ("anthropic-messages", "Anthropic"), ("openai-responses", "OpenAI Responses")];

pub fn dir() -> PathBuf {
    dirs::home_dir().unwrap_or_default().join(".vouy")
}

fn read(path: &Path) -> Value {
    std::fs::read_to_string(path).ok().and_then(|t| serde_json::from_str(&t).ok()).unwrap_or(Value::Null)
}

fn write(path: &Path, value: &Value, private: bool) -> Result<(), String> {
    use std::io::Write;
    use std::sync::atomic::{AtomicU64, Ordering};
    static TMP_SEQ: AtomicU64 = AtomicU64::new(1);

    let parent = path.parent().ok_or("bad path")?;
    std::fs::create_dir_all(parent).map_err(|e| e.to_string())?;
    let seq = TMP_SEQ.fetch_add(1, Ordering::Relaxed);
    let tmp = path.with_extension(format!("{}.{}.tmp", std::process::id(), seq));
    let payload = serde_json::to_string_pretty(value).unwrap_or_default() + "\n";

    let mut opts = std::fs::OpenOptions::new();
    opts.write(true).create_new(true);
    #[cfg(unix)]
    {
        use std::os::unix::fs::OpenOptionsExt;
        opts.mode(if private { 0o600 } else { 0o644 });
    }
    #[cfg(not(unix))]
    let _ = private;

    let mut file = opts.open(&tmp).map_err(|e| e.to_string())?;
    if let Err(e) = file.write_all(payload.as_bytes()).and_then(|_| file.sync_all()) {
        let _ = std::fs::remove_file(&tmp);
        return Err(e.to_string());
    }
    drop(file);
    if let Err(e) = std::fs::rename(&tmp, path) {
        let _ = std::fs::remove_file(&tmp);
        return Err(e.to_string());
    }
    Ok(())
}

pub fn write_private(path: &Path, value: &Value) -> Result<(), String> {
    write(path, value, true)
}

pub fn add_mimo(g: crate::mimo::Granted) -> Result<(), String> {
    if !providers().1.iter().any(|p| p.name == crate::mimo::NAME) {
        add_preset(crate::mimo::NAME)?;
    }
    if let Some(url) = g.base_url {
        let mut s = settings();
        if let Some(p) = s["providers"].get_mut(crate::mimo::NAME) {
            p["base_url"] = json!(url);
            save_settings(&s)?;
        }
    }
    save_key(crate::mimo::NAME, &g.key)
}

pub fn add_ollama_cloud() -> Result<(), String> {
    let mut s = settings();
    obj(&mut s, "providers").insert(crate::ollama_cloud::NAME.into(), crate::ollama_cloud::settings_entry());
    save_settings(&s)?;
    save_key(crate::ollama_cloud::NAME, "signed-in")
}

pub fn add_kimi() -> Result<(), String> {
    let mut s = settings();
    obj(&mut s, "providers").insert(crate::kimi::NAME.into(), crate::kimi::settings_entry());
    save_settings(&s)?;
    save_key(crate::kimi::NAME, "signed-in")
}

pub fn add_copilot(token: &str) -> Result<(), String> {
    let mut s = settings();
    obj(&mut s, "providers").insert(crate::copilot::NAME.into(), crate::copilot::settings_entry());
    save_settings(&s)?;
    let _ = std::fs::remove_file(dir().join("copilot-token.json"));
    save_key(crate::copilot::NAME, token)
}

fn settings() -> Value {
    let v = read(&dir().join("settings.json"));
    if v.is_object() { v } else { json!({"models": {}, "providers": {}}) }
}

fn save_settings(v: &Value) -> Result<(), String> {
    let path = dir().join("settings.json");
    if path.is_file() {
        let backups = dir().join("backups");
        let _ = std::fs::create_dir_all(&backups);
        let stamp = SystemTime::now().duration_since(UNIX_EPOCH).map(|d| d.as_millis()).unwrap_or(0);
        let _ = std::fs::copy(&path, backups.join(format!("settings.{stamp}.json")));
    }
    write(&path, v, false)
}

pub fn keys() -> Map<String, Value> {
    read(&dir().join("keys.json")).as_object().cloned().unwrap_or_default()
}

fn save_keys(k: Map<String, Value>) -> Result<(), String> {
    write(&dir().join("keys.json"), &Value::Object(k), true)
}

fn obj<'a>(v: &'a mut Value, key: &str) -> &'a mut Map<String, Value> {
    if !v[key].is_object() {
        v[key] = json!({});
    }
    v[key].as_object_mut().unwrap()
}

pub fn providers() -> (Option<String>, Vec<Provider>) {
    let s = settings();
    let k = keys();
    let model = |n: &str| s["models"][n].as_str().map(str::to_string);
    let mut out = vec![];
    for (name, label, login, file) in BUILTIN {
        out.push(Provider {
            name: name.into(),
            label: label.into(),
            builtin: true,
            kind: Kind::Account,
            connected: dir().join(format!("{file}-auth.json")).is_file(),
            key_hint: None,
            base_url: None,
            protocol: None,
            model: model(name),
            login: Some(login),
            oauth: false,
        });
    }
    if let Some(custom) = s["providers"].as_object() {
        for (name, p) in custom {
            let auth = p["auth"]["type"].as_str().unwrap_or("none");
            let env_set = p["auth"]["env"].as_str().is_some_and(|e| std::env::var(e).is_ok());
            let key = k.get(name).and_then(Value::as_str);
            let oauth = crate::oauth::supports(name);
            out.push(Provider {
                name: name.clone(),
                label: if name == "apple" { "Apple Intelligence".into() } else { name.clone() },
                builtin: false,
                kind: if oauth { Kind::Account } else if auth == "none" { Kind::Local } else { Kind::Key },
                connected: if oauth { key.is_some() } else { auth == "none" || key.is_some() || env_set },
                key_hint: key.map(|k| {
                    let tail: String = k.chars().rev().take(4).collect::<Vec<_>>().into_iter().rev().collect();
                    format!("…{tail}")
                }),
                base_url: p["base_url"].as_str().map(str::to_string),
                protocol: p["protocol"].as_str().map(str::to_string),
                model: model(name),
                login: None,
                oauth,
            });
        }
    }
    (s["provider"].as_str().map(str::to_string), out)
}

pub fn save_key(name: &str, key: &str) -> Result<(), String> {
    let key = key.trim();
    if key.is_empty() {
        return Err("The key is empty".into());
    }
    let mut k = keys();
    k.insert(name.into(), json!(key));
    save_keys(k)?;
    share_key_with_cli(name);
    Ok(())
}

pub fn shared_auth(name: &str) -> Value {
    let exe = auth_helper_executable();
    json!({"type": "command", "command": [exe, "provider-key", name]})
}

pub fn auth_helper_executable() -> String {
    std::env::var("APPIMAGE")
        .ok()
        .filter(|path| !path.is_empty())
        .unwrap_or_else(|| std::env::current_exe().map(|p| p.display().to_string()).unwrap_or_else(|_| "vouy".into()))
}

pub fn share_saved_keys() {
    let exe = auth_helper_executable();
    if cfg!(target_os = "macos") && !exe.contains(".app/Contents/MacOS/") {
        return;
    }
    let names: Vec<String> = keys().keys().cloned().collect();
    let mut s = settings();
    let Some(providers) = s["providers"].as_object_mut() else { return };
    let mut changed = false;
    for name in names {
        if let Some(p) = providers.get_mut(&name) {
            let stale = p["auth"]["type"].as_str() == Some("command") && p["auth"]["command"].get(1).and_then(|v| v.as_str()) == Some("provider-key") && p["auth"]["command"][0].as_str() != Some(exe.as_str());
            if p["auth"]["type"].as_str() == Some("bearer") || stale {
                p["auth"] = shared_auth(&name);
                changed = true;
            }
        }
    }
    for p in providers.values_mut() {
        let helper = p["auth"]["command"].get(1).and_then(|v| v.as_str());
        if p["auth"]["type"].as_str() == Some("command")
            && matches!(helper, Some("copilot-token" | "kimi-token"))
            && p["auth"]["command"][0].as_str() != Some(exe.as_str())
        {
            p["auth"]["command"][0] = json!(exe);
            changed = true;
        }
    }
    if changed {
        let _ = save_settings(&s);
    }
}

fn share_key_with_cli(name: &str) {
    let mut s = settings();
    let Some(p) = s["providers"].get_mut(name) else { return };
    if p["auth"]["type"].as_str() == Some("bearer") {
        p["auth"] = shared_auth(name);
        let _ = save_settings(&s);
    }
}

pub fn print_provider_key(name: &str) -> i32 {
    match keys().get(name).and_then(|v| v.as_str()).filter(|k| !k.trim().is_empty() && *k != "signed-in") {
        Some(k) => {
            println!("{}", json!({"token": k}));
            0
        }
        None => {
            eprintln!("No key saved for {name}. Add one in Vouy, Settings, Providers.");
            1
        }
    }
}

pub fn remove_key(name: &str) -> Result<(), String> {
    if name == crate::kimi::NAME {
        let _ = std::fs::remove_file(dir().join("kimi-oauth.json"));
    }
    if name == crate::copilot::NAME {
        let _ = std::fs::remove_file(dir().join("copilot-token.json"));
    }
    let mut k = keys();
    k.remove(name);
    save_keys(k)
}

pub fn add_provider(name: &str, base_url: &str, protocol: &str, model: &str, needs_key: bool) -> Result<(), String> {
    let name = name.trim();
    let ok = !name.is_empty() && name.len() <= 40 && name.chars().all(|c| c.is_ascii_alphanumeric() || "._-".contains(c)) && name.chars().next().is_some_and(|c| c.is_ascii_alphanumeric());
    if !ok {
        return Err("Use letters, numbers, dot, dash or underscore for the name".into());
    }
    if BUILTIN.iter().any(|b| b.0 == name) {
        return Err("That name is taken by a built-in provider".into());
    }
    let base_url = base_url.trim();
    if !(base_url.starts_with("http://") || base_url.starts_with("https://")) {
        return Err("The base URL must start with http:// or https://".into());
    }
    let mut s = settings();
    let env = format!("{}_API_KEY", name.to_uppercase().replace(|c: char| !c.is_ascii_alphanumeric(), "_"));
    let mut meta = Map::new();
    let model = model.trim();
    if !model.is_empty() {
        meta.insert(model.into(), json!({"context_window": 128000, "max_output_tokens": 8192, "supports_tool_use": true, "supports_vision": false}));
    }
    let mut entry = json!({
        "protocol": protocol,
        "base_url": base_url,
        "auth": if needs_key { json!({"type": "bearer", "env": env}) } else { json!({"type": "none"}) },
        "model_metadata": meta,
    });
    if protocol == "openai-chat-completions" {
        entry["tool_choice_mode"] = json!("send");
    }
    obj(&mut s, "providers").insert(name.into(), entry);
    if !model.is_empty() {
        obj(&mut s, "models").insert(name.into(), json!(model));
    }
    save_settings(&s)
}

pub fn leave_apple_default() {
    if settings()["provider"].as_str() != Some("apple") {
        return;
    }
    if let Some(last) = crate::db::pref("last_model").and_then(|v| v.as_str().map(str::to_string)).filter(|m| !m.starts_with("apple/")) {
        set_default_model(&last);
    }
}

pub fn migrate_legacy_model() {
    let mut s = settings();
    let Some(provider) = s["provider"].as_str().map(str::to_string) else { return };
    if s["models"][provider.as_str()].as_str().is_some_and(|model| !model.trim().is_empty()) {
        return;
    }
    let Some(model) = s["model"].as_str().map(str::to_string).filter(|model| !model.trim().is_empty()) else { return };
    if !s["providers"].get(&provider).is_some() && !PRESETS.iter().any(|p| p.name == provider) && !BUILTIN.iter().any(|b| b.0 == provider) {
        return;
    }
    let prefix = format!("{provider}/");
    let model = model.strip_prefix(&prefix).unwrap_or(&model).to_string();
    obj(&mut s, "models").insert(provider, json!(model));
    let _ = save_settings(&s);
}

pub fn set_default_model(value: &str) {
    let Some((provider, model)) = value.split_once('/') else { return };
    let mut s = settings();
    if !s["providers"].get(provider).is_some() && !PRESETS.iter().any(|p| p.name == provider) && !BUILTIN.iter().any(|b| b.0 == provider) {
        return;
    }
    s["provider"] = json!(provider);
    s["model"] = json!(model);
    obj(&mut s, "models").insert(provider.to_string(), json!(model));
    let _ = save_settings(&s);
}

pub fn set_model_meta(provider: &str, model: &str, context_window: u64, max_output: u64) -> Result<(), String> {
    let mut s = settings();
    let entry = obj(&mut s, "providers").get_mut(provider).ok_or("unknown provider")?;
    if !entry["model_metadata"].is_object() {
        entry["model_metadata"] = json!({});
    }
    let meta = entry["model_metadata"].as_object_mut().unwrap();
    let slot = meta.entry(model.to_string()).or_insert_with(|| json!({"supports_tool_use": true, "supports_vision": false}));
    if slot["context_window"].as_u64() == Some(context_window) && slot["max_output_tokens"].as_u64() == Some(max_output) {
        return Ok(());
    }
    slot["context_window"] = json!(context_window);
    slot["max_output_tokens"] = json!(max_output);
    save_settings(&s)
}

pub fn remove_provider(name: &str) -> Result<(), String> {
    let mut s = settings();
    obj(&mut s, "providers").remove(name);
    obj(&mut s, "models").remove(name);
    if s["provider"].as_str() == Some(name) {
        let next = s["providers"]
            .as_object()
            .and_then(|m| m.keys().next().cloned());
        if let Some(alt) = next {
            s["provider"] = json!(alt);
        } else if let Some(root) = s.as_object_mut() {
            root.remove("provider");
        }
    }
    save_settings(&s)?;
    remove_key(name)
}

pub fn has_connected_provider() -> bool {
    let (_, list) = providers();
    list.iter().any(|p| p.connected)
}

pub fn compact_composer() -> bool {
    crate::db::pref("compact_composer").and_then(|v| v.as_bool()).unwrap_or(true)
}

pub fn login(login: &str) -> std::io::Result<std::process::Child> {
    engine::command().args(["login", login]).stdin(std::process::Stdio::null()).stdout(std::process::Stdio::null()).stderr(std::process::Stdio::piped()).spawn()
}

pub fn oauth_placeholder(i: usize) -> Provider {
    let p = &PRESETS[i];
    Provider { name: p.name.into(), label: p.label.into(), builtin: false, kind: Kind::Account, connected: false, key_hint: None, base_url: Some(p.url.into()), protocol: None, model: None, login: None, oauth: true }
}

pub fn oauth_sign_in(name: &str) -> Result<(), String> {
    if !crate::oauth::supports(name) {
        return Err("Could not sign in".into());
    }
    let key = crate::oauth::openrouter_login()?;
    if !providers().1.iter().any(|p| p.name == name) {
        add_preset(name)?;
    }
    save_key(name, &key)
}

pub fn add_preset(name: &str) -> Result<(), String> {
    let p = PRESETS.iter().find(|p| p.name == name).ok_or("unknown provider")?;
    add_provider(p.name, p.url, PROTOCOLS[p.protocol].0, p.model, p.key)
}

pub fn google_unavailable(stderr: &str) -> bool {
    stderr.contains("no Google client secret")
}

pub fn logout(login: &str) -> Result<(), String> {
    let out = engine::command().args(["logout", login]).output().map_err(|e| e.to_string())?;
    if out.status.success() { Ok(()) } else { Err(String::from_utf8_lossy(&out.stderr).trim().to_string()) }
}

pub fn proxy() -> (String, String) {
    let d = read(&dir().join("desktop.json"));
    (d["proxy"]["url"].as_str().unwrap_or_default().into(), d["proxy"]["noProxy"].as_str().unwrap_or_default().into())
}

pub fn set_proxy(url: &str, no_proxy: &str) -> Result<(), String> {
    let path = dir().join("desktop.json");
    let mut d = read(&path);
    if !d.is_object() {
        d = json!({});
    }
    let url = url.trim();
    if !url.is_empty() && !(url.starts_with("http://") || url.starts_with("https://") || url.starts_with("socks5://")) {
        return Err("The proxy must start with http://, https:// or socks5://".into());
    }
    d["proxy"] = json!({"url": url, "noProxy": no_proxy.trim()});
    write(&path, &d, true)
}

fn app_pref(key: &str) -> Value {
    crate::db::pref(key).unwrap_or(Value::Null)
}

fn set_app_pref(key: &str, value: Value) -> Result<(), String> {
    crate::db::set_pref(key, value)
}

pub fn onboarded() -> bool {
    app_pref("onboarded").as_bool().unwrap_or(false)
}

pub fn set_onboarded() -> Result<(), String> {
    set_app_pref("onboarded", json!(true))
}

pub fn language() -> Option<String> {
    app_pref("language").as_str().filter(|l| *l != "system").map(str::to_string)
}

pub fn set_language(code: Option<&str>) -> Result<(), String> {
    set_app_pref("language", json!(code.unwrap_or("system")))
}

pub fn notifications() -> bool {
    app_pref("notifications").as_bool().unwrap_or(true)
}

pub fn set_notifications(on: bool) -> Result<(), String> {
    set_app_pref("notifications", json!(on))
}

pub fn play_attention_sound() {
    #[cfg(target_os = "macos")]
    {
        let _ = std::process::Command::new("afplay").args(["-v", "0.5", "/System/Library/Sounds/Ping.aiff"]).spawn();
    }
    #[cfg(target_os = "linux")]
    {
        let _ = std::process::Command::new("canberra-gtk-play").args(["-i", "dialog-question"]).spawn();
    }
}

pub fn notify(title: &str, body: &str) {
    let clean = |s: &str| s.chars().filter(|c| !c.is_control() && *c != '"' && *c != '\\').take(120).collect::<String>();
    let (title, body) = (clean(title), clean(body));
    #[cfg(target_os = "macos")]
    {
        #[cfg(vouy_preview)]
        let native = match (std::ffi::CString::new(title.as_str()), std::ffi::CString::new(body.as_str())) {
            (Ok(t), Ok(b)) => unsafe { vouy_notify(t.as_ptr(), b.as_ptr()) == 1 },
            _ => false,
        };
        #[cfg(not(vouy_preview))]
        let native = false;
        if !native {
            let _ = std::process::Command::new("osascript").args(["-e", &format!("display notification \"{body}\" with title \"Vouy\" subtitle \"{title}\"")]).spawn();
        }
    }
    #[cfg(all(unix, not(target_os = "macos")))]
    let _ = std::process::Command::new("notify-send").args(["-a", "Vouy", &title, &body]).spawn();
    #[cfg(windows)]
    {
        use std::os::windows::process::CommandExt;
        let q = |s: &str| s.replace('\'', "''").replace('<', "").replace('>', "").replace('&', "and");
        let script = format!(
            "[Windows.UI.Notifications.ToastNotificationManager, Windows.UI.Notifications, ContentType = WindowsRuntime] > $null; \
             $x = [Windows.UI.Notifications.ToastNotificationManager]::GetTemplateContent([Windows.UI.Notifications.ToastTemplateType]::ToastText02); \
             $n = $x.GetElementsByTagName('text'); $n.Item(0).AppendChild($x.CreateTextNode('{t}')) > $null; $n.Item(1).AppendChild($x.CreateTextNode('{b}')) > $null; \
             [Windows.UI.Notifications.ToastNotificationManager]::CreateToastNotifier('{{1AC14E77-02E7-4E5D-B744-2EB1AE5198B7}}\\WindowsPowerShell\\v1.0\\powershell.exe').Show([Windows.UI.Notifications.ToastNotification]::new($x))",
            t = q(&title),
            b = q(&body)
        );
        let _ = std::process::Command::new("powershell").args(["-NoProfile", "-NonInteractive", "-WindowStyle", "Hidden", "-Command", &script]).creation_flags(0x0800_0000).spawn();
    }
}

#[cfg(vouy_preview)]
unsafe extern "C" {
    fn vouy_notify(title: *const std::ffi::c_char, body: *const std::ffi::c_char) -> i32;
}

#[derive(Clone)]
pub struct Skill {
    pub name: String,
    pub description: String,
    pub path: PathBuf,
}

pub fn skills_dir() -> PathBuf {
    dir().join("skills")
}

pub fn skills() -> Vec<Skill> {
    let mut out = vec![];
    let Ok(rd) = std::fs::read_dir(skills_dir()) else { return out };
    for e in rd.flatten() {
        let path = e.path();
        if path.join(".vouy-bundled").exists() {
            continue;
        }
        let Ok(text) = std::fs::read_to_string(path.join("SKILL.md")) else { continue };
        let field = |k: &str| text.lines().take(30).find_map(|l| l.strip_prefix(&format!("{k}:")).map(|v| v.trim().trim_matches('"').to_string()));
        out.push(Skill { name: field("name").unwrap_or_else(|| e.file_name().to_string_lossy().to_string()), description: field("description").unwrap_or_default(), path });
    }
    out.sort_by(|a, b| a.name.cmp(&b.name));
    out
}

fn copy_dir(from: &Path, to: &Path) -> std::io::Result<()> {
    std::fs::create_dir_all(to)?;
    for e in std::fs::read_dir(from)? {
        let e = e?;
        let target = to.join(e.file_name());
        if e.file_type()?.is_dir() {
            copy_dir(&e.path(), &target)?;
        } else {
            std::fs::copy(e.path(), target)?;
        }
    }
    Ok(())
}

pub fn add_skill(from: &Path) -> Result<String, String> {
    if !from.join("SKILL.md").is_file() {
        return Err("That folder has no SKILL.md".into());
    }
    let name = from.file_name().map(|n| n.to_string_lossy().to_string()).ok_or("Bad folder")?;
    let target = skills_dir().join(&name);
    if target.exists() {
        return Err(format!("A skill named {name} is already installed"));
    }
    copy_dir(from, &target).map_err(|e| e.to_string())?;
    Ok(name)
}

pub fn remove_skill(path: &Path) -> Result<(), String> {
    let trash = dir().join("trash");
    std::fs::create_dir_all(&trash).map_err(|e| e.to_string())?;
    let stamp = SystemTime::now().duration_since(UNIX_EPOCH).map(|d| d.as_millis()).unwrap_or(0);
    let name = path.file_name().map(|n| n.to_string_lossy().to_string()).unwrap_or_default();
    std::fs::rename(path, trash.join(format!("{name}.{stamp}"))).map_err(|e| e.to_string())
}

pub fn reveal(path: &Path) {
    #[cfg(target_os = "macos")]
    let _ = std::process::Command::new("open").arg(path).spawn();
    #[cfg(all(unix, not(target_os = "macos")))]
    let _ = std::process::Command::new("xdg-open").arg(path).spawn();
    #[cfg(windows)]
    let _ = std::process::Command::new("explorer").arg(path).spawn();
}

pub const PROJECT_ICONS: [&str; 12] = ["folder", "terminal", "cube", "globe", "code", "bolt", "file", "laptop", "chat", "book", "puzzle", "user"];
pub const PROJECT_COLORS: [u32; 7] = [0, 0xe8e8e8, 0xf9452c, 0xf2a93b, 0x5aa9e6, 0xb38cf0, 0xf07ab8];

pub fn project_style(path: &str) -> (Option<String>, u32) {
    crate::db::project_style(path)
}

pub fn set_project_style(path: &str, icon: Option<&str>, color: Option<u32>) -> Result<(), String> {
    crate::db::set_project_style(path, icon, color)
}

pub struct Preset {
    pub name: &'static str,
    pub label: &'static str,
    pub url: &'static str,
    pub protocol: usize,
    pub model: &'static str,
    pub key: bool,
}

pub const PRESETS: [Preset; 36] = [
    Preset { name: "copilot", label: "GitHub Copilot", url: "https://api.githubcopilot.com", protocol: 0, model: "gpt-4.1", key: false },
    Preset { name: "openrouter", label: "OpenRouter", url: "https://openrouter.ai/api/v1", protocol: 0, model: "openrouter/auto", key: true },
    Preset { name: "anthropic", label: "Anthropic (Claude Sonnet, Opus)", url: "https://api.anthropic.com/v1", protocol: 1, model: "claude-sonnet-4-5", key: true },
    Preset { name: "deepseek", label: "DeepSeek", url: "https://api.deepseek.com/v1", protocol: 0, model: "deepseek-chat", key: true },
    Preset { name: "xai", label: "xAI", url: "https://api.x.ai/v1", protocol: 0, model: "", key: true },
    Preset { name: "gemini", label: "Google AI Studio", url: "https://generativelanguage.googleapis.com/v1beta/openai", protocol: 0, model: "gemini-2.5-flash", key: true },
    Preset { name: "mistral", label: "Mistral", url: "https://api.mistral.ai/v1", protocol: 0, model: "mistral-large-latest", key: true },
    Preset { name: "groq", label: "Groq", url: "https://api.groq.com/openai/v1", protocol: 0, model: "", key: true },
    Preset { name: "cerebras", label: "Cerebras", url: "https://api.cerebras.ai/v1", protocol: 0, model: "", key: true },
    Preset { name: "together", label: "Together", url: "https://api.together.xyz/v1", protocol: 0, model: "", key: true },
    Preset { name: "fireworks", label: "Fireworks", url: "https://api.fireworks.ai/inference/v1", protocol: 0, model: "", key: true },
    Preset { name: "deepinfra", label: "DeepInfra", url: "https://api.deepinfra.com/v1/openai", protocol: 0, model: "", key: true },
    Preset { name: "huggingface", label: "Hugging Face", url: "https://router.huggingface.co/v1", protocol: 0, model: "", key: true },
    Preset { name: "nebius", label: "Nebius", url: "https://api.tokenfactory.nebius.com/v1", protocol: 0, model: "", key: true },
    Preset { name: "sambanova", label: "SambaNova", url: "https://api.sambanova.ai/v1", protocol: 0, model: "", key: true },
    Preset { name: "cohere", label: "Cohere", url: "https://api.cohere.ai/compatibility/v1", protocol: 0, model: "command-a-03-2025", key: true },
    Preset { name: "perplexity", label: "Perplexity", url: "https://api.perplexity.ai", protocol: 0, model: "sonar-pro", key: true },
    Preset { name: "requesty", label: "Requesty", url: "https://router.requesty.ai/v1", protocol: 0, model: "", key: true },
    Preset { name: "moonshot", label: "Moonshot Kimi", url: "https://api.moonshot.ai/v1", protocol: 0, model: "", key: true },
    Preset { name: "kimi-code", label: "Kimi Code", url: "https://api.kimi.com/coding/v1", protocol: 0, model: "kimi-for-coding", key: true },
    Preset { name: "zai", label: "Z.ai GLM", url: "https://api.z.ai/api/paas/v4", protocol: 0, model: "glm-4.6", key: true },
    Preset { name: "zai-coding", label: "Z.ai Coding Plan", url: "https://api.z.ai/api/coding/paas/v4", protocol: 0, model: "glm-4.6", key: true },
    Preset { name: "qwen", label: "Alibaba Qwen", url: "https://dashscope-intl.aliyuncs.com/compatible-mode/v1", protocol: 0, model: "qwen3-coder-plus", key: true },
    Preset { name: "minimax", label: "MiniMax", url: "https://api.minimax.io/v1", protocol: 0, model: "MiniMax-M2", key: true },
    Preset { name: "mimo", label: "Xiaomi MiMo", url: "https://api.xiaomimimo.com/v1", protocol: 0, model: "", key: true },
    Preset { name: "github-models", label: "GitHub Models", url: "https://models.github.ai/inference", protocol: 0, model: "openai/gpt-4.1", key: true },
    Preset { name: "opencode-zen", label: "OpenCode Zen", url: "https://opencode.ai/zen/v1", protocol: 0, model: "", key: true },
    Preset { name: "inception", label: "Inception", url: "https://api.inceptionlabs.ai/v1", protocol: 0, model: "", key: true },
    Preset { name: "venice", label: "Venice", url: "https://api.venice.ai/api/v1", protocol: 0, model: "", key: true },
    Preset { name: "novita", label: "Novita AI", url: "https://api.novita.ai/openai", protocol: 0, model: "", key: true },
    Preset { name: "chutes", label: "Chutes", url: "https://llm.chutes.ai/v1", protocol: 0, model: "", key: true },
    Preset { name: "baseten", label: "Baseten", url: "https://inference.baseten.co/v1", protocol: 0, model: "", key: true },
    Preset { name: "siliconflow", label: "SiliconFlow", url: "https://api.siliconflow.com/v1", protocol: 0, model: "", key: true },
    Preset { name: "lmstudio", label: "LM Studio", url: "http://localhost:1234/v1", protocol: 0, model: "", key: false },
    Preset { name: "ollama-local", label: "Ollama", url: "http://localhost:11434/v1", protocol: 0, model: "", key: false },
    Preset { name: "ollama-cloud", label: "Ollama Cloud", url: "http://localhost:11434/v1", protocol: 0, model: "gpt-oss:120b-cloud", key: false },
];

pub fn imessage_to() -> Option<String> {
    crate::db::pref("imessage_to").and_then(|v| v.as_str().map(str::to_string)).filter(|s| !s.trim().is_empty())
}

pub fn valid_handle(to: &str) -> bool {
    let digits = to.chars().filter(|c| c.is_ascii_digit()).count();
    let phone = digits >= 7 && to.chars().all(|c| c.is_ascii_digit() || " +-().".contains(c));
    let email = to.split_once('@').is_some_and(|(a, b)| !a.is_empty() && b.contains('.') && !to.contains(' '));
    phone || email
}

pub fn set_imessage_to(to: &str) -> Result<(), String> {
    if !to.is_empty() && !valid_handle(to) {
        return Err("Enter a phone number or an email".into());
    }
    crate::db::set_pref("imessage_to", serde_json::json!(to)).map_err(|e| e.to_string())
}

static SENT_TEXTS: std::sync::Mutex<Vec<String>> = std::sync::Mutex::new(Vec::new());

pub fn remember_sent(text: &str) {
    if let Ok(mut v) = SENT_TEXTS.lock() {
        v.push(text.trim().to_string());
        if v.len() > 40 {
            v.remove(0);
        }
    }
}

pub fn was_sent(text: &str) -> bool {
    SENT_TEXTS.lock().map(|v| v.iter().any(|s| s == text.trim())).unwrap_or(false)
}

pub fn human_status(title: &str, ok: bool) -> String {
    let n = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map(|d| d.subsec_nanos() as usize).unwrap_or(0);
    let done = [
        format!("Hey, I finished {title}. Take a look when you get a sec."),
        format!("All done with {title}. Let me know if you want anything changed."),
        format!("{title} is ready for you. Nothing scary happened."),
    ];
    let stuck = [
        format!("Heads up, I stopped partway through {title}. Want me to try again?"),
        format!("I hit a snag on {title}. Check in when you can."),
    ];
    if ok { done[n % done.len()].clone() } else { stuck[n % stuck.len()].clone() }
}

pub fn send_imessage(to: &str, text: &str) -> Result<(), String> {
    if !cfg!(target_os = "macos") {
        return Err("iMessage works only on a Mac".into());
    }
    remember_sent(text);
    let out = std::process::Command::new("osascript")
        .args([
            "-e",
            "on run argv",
            "-e",
            "tell application \"Messages\" to send (item 2 of argv) to participant (item 1 of argv) of (1st account whose service type = iMessage)",
            "-e",
            "end run",
            to,
            text,
        ])
        .stdin(std::process::Stdio::null())
        .output()
        .map_err(|e| e.to_string())?;
    if out.status.success() { Ok(()) } else { Err("Messages could not send it. Open Messages and sign in to iMessage.".into()) }
}

pub fn email_to() -> Vec<String> {
    crate::db::pref("email_to")
        .and_then(|v| v.as_str().map(str::to_string))
        .unwrap_or_default()
        .split(',')
        .map(|s| s.trim().to_string())
        .filter(|s| !s.is_empty())
        .collect()
}

pub fn email_from() -> Option<String> {
    crate::db::pref("email_from").and_then(|v| v.as_str().map(str::to_string)).filter(|s| !s.trim().is_empty())
}

pub fn set_email(to: &str, from: &str) -> Result<(), String> {
    let list: Vec<&str> = to.split(',').map(str::trim).filter(|s| !s.is_empty()).collect();
    if list.iter().any(|a| !valid_handle(a) || !a.contains('@')) {
        return Err("Enter valid email addresses separated by commas".into());
    }
    let from = from.trim();
    if !from.is_empty() && !from.contains('@') {
        return Err("Enter the email address of an account set up in Mail".into());
    }
    crate::db::set_pref("email_to", serde_json::json!(list.join(", "))).map_err(|e| e.to_string())?;
    crate::db::set_pref("email_from", serde_json::json!(from)).map_err(|e| e.to_string())
}

pub fn send_email(to: &str, from: Option<&str>, subject: &str, body: &str) -> Result<(), String> {
    if !cfg!(target_os = "macos") {
        return Err("Mail sending works only on a Mac".into());
    }
    if !to.contains('@') {
        return Err("Enter a valid email address".into());
    }
    let out = std::process::Command::new("osascript")
        .args([
            "-e",
            "on run argv",
            "-e",
            "tell application \"Mail\"",
            "-e",
            "set m to make new outgoing message with properties {subject:(item 2 of argv), content:(item 3 of argv), visible:false}",
            "-e",
            "tell m to make new to recipient at end of to recipients with properties {address:(item 1 of argv)}",
            "-e",
            "if (item 4 of argv) is not \"\" then set sender of m to (item 4 of argv)",
            "-e",
            "send m",
            "-e",
            "end tell",
            "-e",
            "end run",
            to,
            subject,
            body,
            from.unwrap_or(""),
        ])
        .stdin(std::process::Stdio::null())
        .output()
        .map_err(|e| e.to_string())?;
    if out.status.success() { Ok(()) } else { Err("Mail could not send it. Open Mail, add the account, and allow automation.".into()) }
}

pub fn email_all(subject: &str, body: &str) -> Result<usize, String> {
    let from = email_from();
    let list = email_to();
    if list.is_empty() {
        return Err("Add an email address first".into());
    }
    let mut sent = 0;
    let mut last = String::new();
    for to in &list {
        match send_email(to, from.as_deref(), subject, body) {
            Ok(()) => sent += 1,
            Err(e) => last = e,
        }
    }
    if sent == 0 { Err(last) } else { Ok(sent) }
}

fn bundled_done_sound() -> Option<PathBuf> {
    let custom_aiff = dir().join("sounds/done.aiff");
    if custom_aiff.exists() {
        return Some(custom_aiff);
    }
    let custom_wav = dir().join("sounds/done.wav");
    if custom_wav.exists() {
        return Some(custom_wav);
    }
    let cached = dir().join("cache/done.wav");
    if !cached.exists() {
        let _ = std::fs::create_dir_all(cached.parent()?);
        std::fs::write(&cached, include_bytes!("../assets/sounds/done.wav")).ok()?;
    }
    Some(cached)
}

pub fn auto_compact_percent() -> u8 {
    let v = read(&dir().join("settings.json"));
    v["auto_compact_percent"].as_u64().map(|n| n.clamp(10, 80) as u8).unwrap_or(65)
}

pub fn set_auto_compact_percent(pct: u8) -> Result<(), String> {
    let path = dir().join("settings.json");
    let mut v = read(&path);
    if !v.is_object() {
        v = json!({});
    }
    v["auto_compact_percent"] = json!(pct.clamp(10, 80));
    write(&path, &v, false)
}

pub fn computer_use_enabled() -> bool {
    crate::db::pref("computer_use").and_then(|v| v.as_bool()).unwrap_or(true)
}

pub fn agent_team_enabled() -> bool {
    crate::db::pref("agent_team").and_then(|v| v.as_bool()).unwrap_or(true)
}

pub fn persistent_mode_enabled() -> bool {
    crate::db::pref("persistent_mode").and_then(|v| v.as_bool()).unwrap_or(false)
}

pub fn crew_beta_enabled() -> bool {
    crate::db::pref("beta_crew").and_then(|v| v.as_bool()).unwrap_or(true)
}

pub fn set_crew_beta_enabled(v: bool) {
    let _ = crate::db::set_pref("beta_crew", json!(v));
}

pub fn glide_beta_enabled() -> bool {
    crate::db::pref("beta_glide").and_then(|v| v.as_bool()).unwrap_or(true)
}

pub fn set_glide_beta_enabled(v: bool) {
    let _ = crate::db::set_pref("beta_glide", json!(v));
}

/// When Glide may send a screenshot to the model: "auto" (only when the
/// Desktop DOM is sparse or the user asks a visual question), "always" or
/// "never".
pub fn glide_vision() -> &'static str {
    match crate::db::pref("glide_vision").as_ref().and_then(|v| v.as_str()) {
        Some("always") => "always",
        Some("never") => "never",
        _ => "auto",
    }
}

pub fn set_glide_vision(v: &str) {
    let v = if matches!(v, "always" | "never") { v } else { "auto" };
    let _ = crate::db::set_pref("glide_vision", json!(v));
}

/// Whether Glide reads Chromium browser pages through the DevTools protocol:
/// "auto" (the default) or "off" (the engine's `config` `"web"`).
pub fn glide_web() -> &'static str {
    match crate::db::pref("glide_web").as_ref().and_then(|v| v.as_str()) {
        Some("off") => "off",
        _ => "auto",
    }
}

pub fn set_glide_web(v: &str) {
    let v = if v == "off" { "off" } else { "auto" };
    let _ = crate::db::set_pref("glide_web", json!(v));
}

/// The browser profile folder Glide's own browser uses (`web_open`), sent to
/// the engine as `web_profiles`. Chromium creates it on first use.
pub fn glide_browser_profile() -> PathBuf {
    dir().join("glide").join("browser")
}

/// Ghost mode acts on elements only and never moves the pointer. Off means
/// Live mode (synthetic input), the default.
pub fn glide_ghost_mode() -> bool {
    crate::db::pref("glide_ghost").and_then(|v| v.as_bool()).unwrap_or(false)
}

pub fn set_glide_ghost_mode(v: bool) {
    let _ = crate::db::set_pref("glide_ghost", json!(v));
}

/// "Switch to Ghost when I'm busy": after two takeovers within 20 s in Live
/// mode, Glide switches to Ghost by itself instead of asking. Off by default.
pub fn glide_auto_ghost() -> bool {
    crate::db::pref("glide_auto_ghost").and_then(|v| v.as_bool()).unwrap_or(false)
}

pub fn set_glide_auto_ghost(v: bool) {
    let _ = crate::db::set_pref("glide_auto_ghost", json!(v));
}

pub fn trivial_fast_path_enabled() -> bool {
    crate::db::pref("trivial_fast_path").and_then(|v| v.as_bool()).unwrap_or(true)
}

pub fn set_trivial_fast_path_enabled(v: bool) {
    let _ = crate::db::set_pref("trivial_fast_path", json!(v));
}

pub fn prompt_caching_enabled() -> bool {
    crate::db::pref("prompt_caching").and_then(|v| v.as_bool()).unwrap_or(true)
}

pub fn set_prompt_caching_enabled(v: bool) {
    let _ = crate::db::set_pref("prompt_caching", json!(v));
}

pub fn cache_warming_enabled() -> bool {
    crate::db::pref("cache_warming").and_then(|v| v.as_bool()).unwrap_or(false)
}

pub fn set_cache_warming_enabled(v: bool) {
    let _ = crate::db::set_pref("cache_warming", json!(v));
}

pub fn reduced_motion_enabled() -> bool {
    crate::db::pref("reduced_motion").and_then(|v| v.as_bool()).unwrap_or(false)
}

pub fn set_reduced_motion_enabled(v: bool) {
    let _ = crate::db::set_pref("reduced_motion", json!(v));
}

pub fn play_done_sound() {
    let Some(path) = bundled_done_sound() else { return };
    #[cfg(target_os = "macos")]
    {
        let _ = std::process::Command::new("afplay").args(["-v", "0.65"]).arg(&path).spawn();
    }
    #[cfg(all(unix, not(target_os = "macos")))]
    {
        if std::process::Command::new("paplay").arg(&path).spawn().is_err() {
            let _ = std::process::Command::new("aplay").args(["-q"]).arg(&path).spawn();
        }
    }
    #[cfg(windows)]
    {
        use std::os::windows::process::CommandExt;
        let p = path.to_string_lossy().replace('\'', "''");
        let _ = std::process::Command::new("powershell")
            .args(["-NoProfile", "-WindowStyle", "Hidden", "-Command", &format!("(New-Object Media.SoundPlayer '{p}').PlaySync()")])
            .creation_flags(0x0800_0000)
            .spawn();
    }
}

pub fn keep_awake() -> Option<std::process::Child> {
    #[cfg(target_os = "macos")]
    return std::process::Command::new("caffeinate").args(["-i", "-w", &std::process::id().to_string()]).spawn().ok();
    #[cfg(all(unix, not(target_os = "macos")))]
    return std::process::Command::new("systemd-inhibit").args(["--what=idle:sleep", "--why=Vouy task running", "sleep", "infinity"]).spawn().ok();
    #[cfg(windows)]
    return None;
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn google_secret_error_is_detected() {
        assert!(google_unavailable("vouy login google: this build has no Google client secret, so it cannot sign in with Google."));
        assert!(!google_unavailable("Sign-in was canceled."));
    }

    #[test]
    fn presets_are_unique_and_valid() {
        let mut seen = std::collections::HashSet::new();
        for p in PRESETS.iter() {
            assert!(seen.insert(p.name), "{}", p.name);
            assert!(p.url.starts_with("http"));
            assert!(p.protocol < PROTOCOLS.len());
            assert!(!BUILTIN.iter().any(|b| b.0 == p.name));
        }
    }
}

#[cfg(test)]
mod imessage_tests {
    #[test]
    fn accepts_phones_and_emails_only() {
        assert!(super::valid_handle("+1 (555) 010-2000"));
        assert!(super::valid_handle("me@icloud.com"));
        assert!(!super::valid_handle("hello"));
        assert!(!super::valid_handle("12"));
        assert!(!super::valid_handle("a b@c.com"));
    }
}

// On-device voice (voice_local): which engine Glide and dictation use.
// "auto" picks on-device voice on Linux and Windows once it is installed;
// "local" and "system" force one side. macOS keeps Apple's speech under auto.
pub fn voice_engine() -> String {
    crate::db::pref("voice_engine").and_then(|v| v.as_str().map(str::to_string)).filter(|v| matches!(v.as_str(), "auto" | "local" | "system")).unwrap_or_else(|| "auto".into())
}

pub fn set_voice_engine(v: &str) {
    let _ = crate::db::set_pref("voice_engine", json!(v));
}

/// Speaker id for Glide's own on-device voice (the model clamps it).
pub fn voice_local_speaker() -> i32 {
    crate::db::pref("voice_local_speaker").and_then(|v| v.as_i64()).map(|v| v.clamp(0, 9999) as i32).unwrap_or(0)
}

pub fn set_voice_local_speaker(v: i32) {
    let _ = crate::db::set_pref("voice_local_speaker", json!(v.clamp(0, 9999)));
}

/// On-device voice model: "piper" (default, fast) or "kokoro".
pub fn voice_local_tts() -> String {
    crate::db::pref("voice_local_tts").and_then(|v| v.as_str().map(str::to_string)).filter(|v| v == "kokoro").unwrap_or_else(|| "piper".into())
}

pub fn set_voice_local_tts(v: &str) {
    let _ = crate::db::set_pref("voice_local_tts", json!(if v == "kokoro" { "kokoro" } else { "piper" }));
}

// Glide space (glide_space.rs): the paired host new Glide runs act on, by its
// id under Settings > Remote instances. None means this computer.
pub fn glide_space() -> Option<String> {
    crate::db::pref("glide_space").and_then(|v| v.as_str().map(str::to_string)).filter(|v| !v.trim().is_empty())
}

pub fn set_glide_space(id: Option<&str>) {
    let _ = crate::db::set_pref("glide_space", id.map(|s| json!(s)).unwrap_or(Value::Null));
}
