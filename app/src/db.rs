#![allow(dead_code)]

use std::collections::HashMap;
use std::path::Path;
use std::sync::{Mutex, MutexGuard, OnceLock, RwLock};

use rusqlite::{Connection, params};
use serde_json::Value;

const LATEST: i64 = 4;

#[derive(Clone, PartialEq, Debug)]
pub struct MemoryRow {
    pub id: i64,
    pub scope: String,
    pub project_path: String,
    pub category: String,
    pub content: String,
    pub tags: String,
    pub enabled: bool,
    pub created_ms: u64,
    pub updated_ms: u64,
}

#[derive(Clone, PartialEq, Debug)]
pub struct ThreadRow {
    pub id: String,
    pub cwd: String,
    pub title: String,
    pub updated: u64,
}

#[derive(Clone, Default)]
struct ProjectRow {
    icon: Option<String>,
    color: u32,
    pinned: bool,
    last_used: u64,
}

#[derive(Default)]
struct Cache {
    prefs: HashMap<String, Value>,
    projects: HashMap<String, ProjectRow>,
    threads: Vec<ThreadRow>,
    drafts: HashMap<String, String>,
}

pub struct Store {
    conn: Mutex<Connection>,
    cache: RwLock<Cache>,
}

fn now_ms() -> u64 {
    std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map(|d| d.as_millis() as u64).unwrap_or(0)
}

fn lock<T>(m: &Mutex<T>) -> MutexGuard<'_, T> {
    m.lock().unwrap_or_else(|e| e.into_inner())
}

fn migrate(conn: &Connection, legacy: Option<&Path>) -> rusqlite::Result<()> {
    conn.execute_batch("CREATE TABLE IF NOT EXISTS schema_version(version INTEGER NOT NULL)")?;
    let mut version: i64 = conn.query_row("SELECT COALESCE(MAX(version), 0) FROM schema_version", [], |r| r.get(0))?;
    while version < LATEST {
        let tx = conn.unchecked_transaction()?;
        match version + 1 {
            1 => tx.execute_batch(
                "CREATE TABLE IF NOT EXISTS prefs(key TEXT PRIMARY KEY, value TEXT NOT NULL);
                 CREATE TABLE IF NOT EXISTS projects(path TEXT PRIMARY KEY, icon TEXT, color INTEGER NOT NULL DEFAULT 0, pinned INTEGER NOT NULL DEFAULT 0, last_used INTEGER NOT NULL DEFAULT 0);
                 CREATE TABLE IF NOT EXISTS threads(id TEXT PRIMARY KEY, cwd TEXT NOT NULL, title TEXT NOT NULL, updated INTEGER NOT NULL DEFAULT 0);
                 CREATE INDEX IF NOT EXISTS threads_cwd ON threads(cwd);
                 CREATE TABLE IF NOT EXISTS drafts(cwd TEXT PRIMARY KEY, text TEXT NOT NULL, updated INTEGER NOT NULL DEFAULT 0);",
            )?,
            2 => {
                if let Some(path) = legacy {
                    import_legacy(&tx, path)?;
                }
            }
            3 => tx.execute_batch(
                "CREATE TABLE IF NOT EXISTS memories(
                    id INTEGER PRIMARY KEY AUTOINCREMENT,
                    scope TEXT NOT NULL DEFAULT 'global',
                    project_path TEXT NOT NULL DEFAULT '',
                    category TEXT NOT NULL DEFAULT 'note',
                    content TEXT NOT NULL,
                    tags TEXT NOT NULL DEFAULT '',
                    enabled INTEGER NOT NULL DEFAULT 1,
                    created_ms INTEGER NOT NULL DEFAULT 0,
                    updated_ms INTEGER NOT NULL DEFAULT 0
                );
                CREATE INDEX IF NOT EXISTS memories_scope_project ON memories(scope, project_path);",
            )?,
            // Glide shortcuts (app/src/glide_macro.rs). A row with no memory_id
            // is a candidate and stays hidden; a promoted one points at its
            // `glide_macro` memory row, which is the user's on/off switch.
            4 => tx.execute_batch(
                "CREATE TABLE IF NOT EXISTS glide_macros(
                    id INTEGER PRIMARY KEY AUTOINCREMENT,
                    memory_id INTEGER,
                    phrase_key TEXT UNIQUE NOT NULL,
                    phrase TEXT NOT NULL DEFAULT '',
                    app TEXT NOT NULL DEFAULT '',
                    steps TEXT NOT NULL,
                    sig TEXT NOT NULL,
                    successes INTEGER NOT NULL DEFAULT 0,
                    failures INTEGER NOT NULL DEFAULT 0,
                    created_ms INTEGER NOT NULL DEFAULT 0,
                    updated_ms INTEGER NOT NULL DEFAULT 0,
                    last_used_ms INTEGER NOT NULL DEFAULT 0
                );",
            )?,
            _ => {}
        }
        tx.execute("DELETE FROM schema_version", [])?;
        tx.execute("INSERT INTO schema_version(version) VALUES(?1)", [version + 1])?;
        tx.commit()?;
        version += 1;
    }
    Ok(())
}

fn import_legacy(conn: &Connection, path: &Path) -> rusqlite::Result<()> {
    let Some(v) = std::fs::read_to_string(path).ok().and_then(|t| serde_json::from_str::<Value>(&t).ok()) else { return Ok(()) };
    let Some(map) = v.as_object() else { return Ok(()) };
    for key in ["onboarded", "notifications", "language"] {
        if let Some(value) = map.get(key) {
            conn.execute("INSERT OR IGNORE INTO prefs(key, value) VALUES(?1, ?2)", params![key, value.to_string()])?;
        }
    }
    if let Some(projects) = map.get("projects").and_then(Value::as_object) {
        for (p, style) in projects {
            let icon = style["icon"].as_str();
            let color = style["color"].as_u64().unwrap_or(0) as i64;
            conn.execute("INSERT OR IGNORE INTO projects(path, icon, color, pinned, last_used) VALUES(?1, ?2, ?3, 0, 0)", params![p, icon, color])?;
        }
    }
    Ok(())
}

fn load_cache(conn: &Connection) -> rusqlite::Result<Cache> {
    let mut cache = Cache::default();
    let mut st = conn.prepare("SELECT key, value FROM prefs")?;
    for row in st.query_map([], |r| Ok((r.get::<_, String>(0)?, r.get::<_, String>(1)?)))? {
        let (k, v) = row?;
        if let Ok(v) = serde_json::from_str(&v) {
            cache.prefs.insert(k, v);
        }
    }
    let mut st = conn.prepare("SELECT path, icon, color, pinned, last_used FROM projects")?;
    for row in st.query_map([], |r| Ok((r.get::<_, String>(0)?, ProjectRow { icon: r.get(1)?, color: r.get::<_, i64>(2)? as u32, pinned: r.get::<_, i64>(3)? != 0, last_used: r.get::<_, i64>(4)? as u64 })))? {
        let (p, row) = row?;
        cache.projects.insert(p, row);
    }
    let mut st = conn.prepare("SELECT id, cwd, title, updated FROM threads ORDER BY updated DESC")?;
    for row in st.query_map([], |r| Ok(ThreadRow { id: r.get(0)?, cwd: r.get(1)?, title: r.get(2)?, updated: r.get::<_, i64>(3)? as u64 }))? {
        cache.threads.push(row?);
    }
    let mut st = conn.prepare("SELECT cwd, text FROM drafts")?;
    for row in st.query_map([], |r| Ok((r.get::<_, String>(0)?, r.get::<_, String>(1)?)))? {
        let (k, v) = row?;
        cache.drafts.insert(k, v);
    }
    Ok(cache)
}

impl Store {
    pub fn open(path: &Path, legacy: Option<&Path>) -> rusqlite::Result<Store> {
        if let Some(parent) = path.parent() {
            let _ = std::fs::create_dir_all(parent);
        }
        Store::with_connection(Connection::open(path)?, legacy)
    }

    pub fn memory() -> rusqlite::Result<Store> {
        Store::with_connection(Connection::open_in_memory()?, None)
    }

    fn with_connection(conn: Connection, legacy: Option<&Path>) -> rusqlite::Result<Store> {
        conn.busy_timeout(std::time::Duration::from_secs(5))?;
        let _: String = conn.query_row("PRAGMA journal_mode=WAL", [], |r| r.get(0))?;
        conn.execute_batch("PRAGMA synchronous=NORMAL; PRAGMA foreign_keys=ON;")?;
        migrate(&conn, legacy)?;
        let cache = load_cache(&conn)?;
        Ok(Store { conn: Mutex::new(conn), cache: RwLock::new(cache) })
    }

    fn read(&self) -> std::sync::RwLockReadGuard<'_, Cache> {
        self.cache.read().unwrap_or_else(|e| e.into_inner())
    }

    fn write(&self) -> std::sync::RwLockWriteGuard<'_, Cache> {
        self.cache.write().unwrap_or_else(|e| e.into_inner())
    }

    pub fn pref(&self, key: &str) -> Option<Value> {
        self.read().prefs.get(key).cloned()
    }

    pub fn set_pref(&self, key: &str, value: Value) -> Result<(), String> {
        lock(&self.conn).execute("INSERT INTO prefs(key, value) VALUES(?1, ?2) ON CONFLICT(key) DO UPDATE SET value=excluded.value", params![key, value.to_string()]).map_err(|e| e.to_string())?;
        self.write().prefs.insert(key.to_string(), value);
        Ok(())
    }

    pub fn project_style(&self, path: &str) -> (Option<String>, u32) {
        self.read().projects.get(path).map(|p| (p.icon.clone(), p.color)).unwrap_or((None, 0))
    }

    pub fn set_project_style(&self, path: &str, icon: Option<&str>, color: Option<u32>) -> Result<(), String> {
        let mut row = self.read().projects.get(path).cloned().unwrap_or_default();
        if let Some(i) = icon {
            row.icon = Some(i.to_string());
        }
        if let Some(c) = color {
            row.color = c;
        }
        lock(&self.conn)
            .execute(
                "INSERT INTO projects(path, icon, color, pinned, last_used) VALUES(?1, ?2, ?3, ?4, ?5) ON CONFLICT(path) DO UPDATE SET icon=excluded.icon, color=excluded.color",
                params![path, row.icon, row.color as i64, row.pinned as i64, row.last_used as i64],
            )
            .map_err(|e| e.to_string())?;
        self.write().projects.insert(path.to_string(), row);
        Ok(())
    }

    pub fn project_pinned(&self, path: &str) -> bool {
        self.read().projects.get(path).is_some_and(|p| p.pinned)
    }

    pub fn set_project_pinned(&self, path: &str, pinned: bool) -> Result<(), String> {
        let mut row = self.read().projects.get(path).cloned().unwrap_or_default();
        row.pinned = pinned;
        lock(&self.conn)
            .execute(
                "INSERT INTO projects(path, icon, color, pinned, last_used) VALUES(?1, ?2, ?3, ?4, ?5) ON CONFLICT(path) DO UPDATE SET pinned=excluded.pinned",
                params![path, row.icon, row.color as i64, row.pinned as i64, row.last_used as i64],
            )
            .map_err(|e| e.to_string())?;
        self.write().projects.insert(path.to_string(), row);
        Ok(())
    }

    pub fn cached_threads(&self) -> Vec<ThreadRow> {
        self.read().threads.clone()
    }

    pub fn replace_threads(&self, mut rows: Vec<ThreadRow>) -> Result<(), String> {
        rows.sort_by(|a, b| b.updated.cmp(&a.updated).then_with(|| a.id.cmp(&b.id)));
        if self.read().threads == rows {
            return Ok(());
        }
        {
            let conn = lock(&self.conn);
            let tx = conn.unchecked_transaction().map_err(|e| e.to_string())?;
            tx.execute("DELETE FROM threads", []).map_err(|e| e.to_string())?;
            {
                let mut st = tx.prepare("INSERT OR REPLACE INTO threads(id, cwd, title, updated) VALUES(?1, ?2, ?3, ?4)").map_err(|e| e.to_string())?;
                for r in &rows {
                    st.execute(params![r.id, r.cwd, r.title, r.updated as i64]).map_err(|e| e.to_string())?;
                }
            }
            tx.commit().map_err(|e| e.to_string())?;
        }
        self.write().threads = rows;
        Ok(())
    }

    pub fn draft(&self, cwd: &str) -> Option<String> {
        self.read().drafts.get(cwd).cloned()
    }

    pub fn set_draft(&self, cwd: &str, text: &str) -> Result<(), String> {
        if self.read().drafts.get(cwd).map(String::as_str) == Some(text) || (text.is_empty() && !self.read().drafts.contains_key(cwd)) {
            return Ok(());
        }
        if text.is_empty() {
            lock(&self.conn).execute("DELETE FROM drafts WHERE cwd=?1", [cwd]).map_err(|e| e.to_string())?;
            self.write().drafts.remove(cwd);
        } else {
            lock(&self.conn)
                .execute("INSERT INTO drafts(cwd, text, updated) VALUES(?1, ?2, ?3) ON CONFLICT(cwd) DO UPDATE SET text=excluded.text, updated=excluded.updated", params![cwd, text, now_ms() as i64])
                .map_err(|e| e.to_string())?;
            self.write().drafts.insert(cwd.to_string(), text.to_string());
        }
        Ok(())
    }

    pub fn list_memories(&self) -> Vec<MemoryRow> {
        let conn = lock(&self.conn);
        let Ok(mut st) = conn.prepare(
            "SELECT id, scope, project_path, category, content, tags, enabled, created_ms, updated_ms FROM memories ORDER BY updated_ms DESC, id DESC",
        ) else {
            return vec![];
        };
        st.query_map([], |r| {
            Ok(MemoryRow {
                id: r.get(0)?,
                scope: r.get(1)?,
                project_path: r.get(2)?,
                category: r.get(3)?,
                content: r.get(4)?,
                tags: r.get(5)?,
                enabled: r.get::<_, i64>(6)? != 0,
                created_ms: r.get::<_, i64>(7)? as u64,
                updated_ms: r.get::<_, i64>(8)? as u64,
            })
        })
        .map(|rows| rows.flatten().collect())
        .unwrap_or_default()
    }

    pub fn add_memory(&self, scope: &str, project_path: &str, category: &str, content: &str, tags: &str) -> Result<MemoryRow, String> {
        let now = now_ms();
        let conn = lock(&self.conn);
        conn.execute(
            "INSERT INTO memories(scope, project_path, category, content, tags, enabled, created_ms, updated_ms) VALUES(?1, ?2, ?3, ?4, ?5, 1, ?6, ?7)",
            params![scope, project_path, category, content, tags, now as i64, now as i64],
        )
        .map_err(|e| e.to_string())?;
        let id = conn.last_insert_rowid();
        Ok(MemoryRow {
            id,
            scope: scope.to_string(),
            project_path: project_path.to_string(),
            category: category.to_string(),
            content: content.to_string(),
            tags: tags.to_string(),
            enabled: true,
            created_ms: now,
            updated_ms: now,
        })
    }

    pub fn update_memory(&self, id: i64, content: &str, category: Option<&str>, tags: Option<&str>) -> Result<(), String> {
        let now = now_ms();
        let conn = lock(&self.conn);
        match (category, tags) {
            (Some(c), Some(t)) => conn.execute(
                "UPDATE memories SET content=?1, category=?2, tags=?3, updated_ms=?4 WHERE id=?5",
                params![content, c, t, now as i64, id],
            ),
            (Some(c), None) => conn.execute(
                "UPDATE memories SET content=?1, category=?2, updated_ms=?3 WHERE id=?4",
                params![content, c, now as i64, id],
            ),
            (None, Some(t)) => conn.execute(
                "UPDATE memories SET content=?1, tags=?2, updated_ms=?3 WHERE id=?4",
                params![content, t, now as i64, id],
            ),
            (None, None) => conn.execute(
                "UPDATE memories SET content=?1, updated_ms=?2 WHERE id=?3",
                params![content, now as i64, id],
            ),
        }
        .map_err(|e| e.to_string())?;
        Ok(())
    }

    pub fn set_memory_enabled(&self, id: i64, enabled: bool) -> Result<(), String> {
        lock(&self.conn)
            .execute(
                "UPDATE memories SET enabled=?1, updated_ms=?2 WHERE id=?3",
                params![enabled as i64, now_ms() as i64, id],
            )
            .map_err(|e| e.to_string())?;
        Ok(())
    }

    pub fn delete_memory(&self, id: i64) -> Result<(), String> {
        lock(&self.conn)
            .execute("DELETE FROM memories WHERE id=?1", params![id])
            .map_err(|e| e.to_string())?;
        Ok(())
    }
}

/// One Glide shortcut row (see app/src/glide_macro.rs). `memory_enabled` is
/// the linked memory row's switch: `None` when there is no memory row (a
/// candidate, or the user deleted it).
#[derive(Clone, PartialEq, Debug, Default)]
pub struct GlideMacroRow {
    pub id: i64,
    pub memory_id: Option<i64>,
    pub memory_enabled: Option<bool>,
    pub phrase_key: String,
    pub phrase: String,
    pub app: String,
    pub steps: String,
    pub sig: String,
    pub successes: i64,
    pub failures: i64,
    pub created_ms: u64,
    pub updated_ms: u64,
    pub last_used_ms: u64,
}

const GLIDE_MACRO_COLUMNS: &str = "g.id, g.memory_id, m.enabled, g.phrase_key, g.phrase, g.app, g.steps, g.sig, g.successes, g.failures, g.created_ms, g.updated_ms, g.last_used_ms";

fn glide_macro_row(r: &rusqlite::Row<'_>) -> rusqlite::Result<GlideMacroRow> {
    Ok(GlideMacroRow {
        id: r.get(0)?,
        memory_id: r.get(1)?,
        memory_enabled: r.get::<_, Option<i64>>(2)?.map(|v| v != 0),
        phrase_key: r.get(3)?,
        phrase: r.get(4)?,
        app: r.get(5)?,
        steps: r.get(6)?,
        sig: r.get(7)?,
        successes: r.get(8)?,
        failures: r.get(9)?,
        created_ms: r.get::<_, i64>(10)? as u64,
        updated_ms: r.get::<_, i64>(11)? as u64,
        last_used_ms: r.get::<_, i64>(12)? as u64,
    })
}

impl Store {
    pub fn glide_macro(&self, phrase_key: &str) -> Option<GlideMacroRow> {
        let conn = lock(&self.conn);
        let sql = format!("SELECT {GLIDE_MACRO_COLUMNS} FROM glide_macros g LEFT JOIN memories m ON m.id = g.memory_id WHERE g.phrase_key = ?1");
        conn.query_row(&sql, [phrase_key], glide_macro_row).ok()
    }

    pub fn glide_macros(&self) -> Vec<GlideMacroRow> {
        let conn = lock(&self.conn);
        let sql = format!("SELECT {GLIDE_MACRO_COLUMNS} FROM glide_macros g LEFT JOIN memories m ON m.id = g.memory_id ORDER BY g.updated_ms DESC, g.id DESC");
        let Ok(mut st) = conn.prepare(&sql) else { return vec![] };
        st.query_map([], glide_macro_row).map(|rows| rows.flatten().collect()).unwrap_or_default()
    }

    /// Inserts or replaces the row with the same `phrase_key`; returns its id.
    pub fn put_glide_macro(&self, row: &GlideMacroRow) -> Result<i64, String> {
        let now = now_ms();
        let created = if row.created_ms == 0 { now } else { row.created_ms };
        let conn = lock(&self.conn);
        conn.execute(
            "INSERT INTO glide_macros(memory_id, phrase_key, phrase, app, steps, sig, successes, failures, created_ms, updated_ms, last_used_ms)
             VALUES(?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11)
             ON CONFLICT(phrase_key) DO UPDATE SET memory_id=excluded.memory_id, phrase=excluded.phrase, app=excluded.app, steps=excluded.steps,
               sig=excluded.sig, successes=excluded.successes, failures=excluded.failures, updated_ms=excluded.updated_ms, last_used_ms=excluded.last_used_ms",
            params![
                row.memory_id,
                row.phrase_key,
                row.phrase,
                row.app,
                row.steps,
                row.sig,
                row.successes,
                row.failures,
                created as i64,
                now as i64,
                row.last_used_ms as i64
            ],
        )
        .map_err(|e| e.to_string())?;
        conn.query_row("SELECT id FROM glide_macros WHERE phrase_key = ?1", [&row.phrase_key], |r| r.get(0)).map_err(|e| e.to_string())
    }

    pub fn delete_glide_macro(&self, phrase_key: &str) -> Result<(), String> {
        lock(&self.conn).execute("DELETE FROM glide_macros WHERE phrase_key = ?1", [phrase_key]).map_err(|e| e.to_string())?;
        Ok(())
    }
}

static STORE: OnceLock<Store> = OnceLock::new();

/// The app's store, for modules whose logic takes `&Store` (so tests can pass
/// `Store::memory()`).
pub fn shared() -> &'static Store {
    store()
}

fn store() -> &'static Store {
    STORE.get_or_init(|| {
        let dir = crate::config::dir();
        Store::open(&dir.join("vouy.db"), Some(&dir.join("app.json"))).or_else(|_| Store::memory()).expect("in-memory database")
    })
}

pub fn init() {
    store();
}

pub fn pref(key: &str) -> Option<Value> {
    store().pref(key)
}

pub fn set_pref(key: &str, value: Value) -> Result<(), String> {
    store().set_pref(key, value)
}

pub fn project_style(path: &str) -> (Option<String>, u32) {
    store().project_style(path)
}

pub fn set_project_style(path: &str, icon: Option<&str>, color: Option<u32>) -> Result<(), String> {
    store().set_project_style(path, icon, color)
}

pub fn project_pinned(path: &str) -> bool {
    store().project_pinned(path)
}

pub fn set_project_pinned(path: &str, pinned: bool) -> Result<(), String> {
    store().set_project_pinned(path, pinned)
}

pub fn cached_threads() -> Vec<ThreadRow> {
    store().cached_threads()
}

pub fn replace_threads(rows: Vec<ThreadRow>) -> Result<(), String> {
    store().replace_threads(rows)
}

pub fn draft(cwd: &str) -> Option<String> {
    store().draft(cwd)
}

pub fn set_draft(cwd: &str, text: &str) -> Result<(), String> {
    store().set_draft(cwd, text)
}

pub fn list_memories() -> Vec<MemoryRow> {
    store().list_memories()
}

pub fn add_memory(scope: &str, project_path: &str, category: &str, content: &str, tags: &str) -> Result<MemoryRow, String> {
    store().add_memory(scope, project_path, category, content, tags)
}

pub fn update_memory(id: i64, content: &str, category: Option<&str>, tags: Option<&str>) -> Result<(), String> {
    store().update_memory(id, content, category, tags)
}

pub fn set_memory_enabled(id: i64, enabled: bool) -> Result<(), String> {
    store().set_memory_enabled(id, enabled)
}

pub fn delete_memory(id: i64) -> Result<(), String> {
    store().delete_memory(id)
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    fn temp(name: &str) -> std::path::PathBuf {
        let dir = std::env::temp_dir().join(format!("vouy-db-test-{}-{name}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        dir
    }

    #[test]
    fn prefs_persist_across_reopen() {
        let dir = temp("prefs");
        let path = dir.join("v.db");
        {
            let s = Store::open(&path, None).unwrap();
            assert_eq!(s.pref("onboarded"), None);
            s.set_pref("onboarded", json!(true)).unwrap();
            s.set_pref("language", json!("fr")).unwrap();
            s.set_pref("language", json!("de")).unwrap();
        }
        let s = Store::open(&path, None).unwrap();
        assert_eq!(s.pref("onboarded"), Some(json!(true)));
        assert_eq!(s.pref("language"), Some(json!("de")));
        let _ = std::fs::remove_dir_all(dir);
    }

    #[test]
    fn imports_legacy_app_json_once() {
        let dir = temp("legacy");
        let legacy = dir.join("app.json");
        std::fs::write(&legacy, r#"{"onboarded":true,"notifications":false,"language":"es","projects":{"/a":{"icon":"bolt","color":16730412},"/b":{"color":5}}}"#).unwrap();
        let path = dir.join("v.db");
        {
            let s = Store::open(&path, Some(&legacy)).unwrap();
            assert_eq!(s.pref("notifications"), Some(json!(false)));
            assert_eq!(s.pref("language"), Some(json!("es")));
            assert_eq!(s.project_style("/a"), (Some("bolt".to_string()), 16730412));
            assert_eq!(s.project_style("/b"), (None, 5));
            s.set_pref("notifications", json!(true)).unwrap();
        }
        std::fs::write(&legacy, r#"{"notifications":false}"#).unwrap();
        let s = Store::open(&path, Some(&legacy)).unwrap();
        assert_eq!(s.pref("notifications"), Some(json!(true)));
        assert!(legacy.exists());
        let _ = std::fs::remove_dir_all(dir);
    }

    #[test]
    fn project_style_updates_partially() {
        let dir = temp("style");
        let path = dir.join("v.db");
        {
            let s = Store::open(&path, None).unwrap();
            assert_eq!(s.project_style("/x"), (None, 0));
            s.set_project_style("/x", Some("cube"), None).unwrap();
            s.set_project_style("/x", None, Some(7)).unwrap();
            s.set_project_pinned("/x", true).unwrap();
            assert_eq!(s.project_style("/x"), (Some("cube".to_string()), 7));
        }
        let s = Store::open(&path, None).unwrap();
        assert_eq!(s.project_style("/x"), (Some("cube".to_string()), 7));
        assert!(s.project_pinned("/x"));
        let _ = std::fs::remove_dir_all(dir);
    }

    #[test]
    fn threads_cache_replaces_and_reloads() {
        let dir = temp("threads");
        let path = dir.join("v.db");
        let row = |id: &str, title: &str, updated: u64| ThreadRow { id: id.into(), cwd: "/w".into(), title: title.into(), updated };
        {
            let s = Store::open(&path, None).unwrap();
            s.replace_threads(vec![row("a", "One", 1), row("b", "Two", 2)]).unwrap();
            s.replace_threads(vec![row("a", "Renamed", 3), row("c", "Three", 1)]).unwrap();
            let got = s.cached_threads();
            assert_eq!(got.iter().map(|r| r.id.as_str()).collect::<Vec<_>>(), ["a", "c"]);
        }
        let s = Store::open(&path, None).unwrap();
        let got = s.cached_threads();
        assert_eq!(got.len(), 2);
        assert_eq!(got[0].title, "Renamed");
        s.replace_threads(vec![]).unwrap();
        assert!(s.cached_threads().is_empty());
        let _ = std::fs::remove_dir_all(dir);
    }

    #[test]
    fn migration_4_adds_glide_macros_to_an_existing_store() {
        let dir = temp("glide-macros");
        let path = dir.join("v.db");
        {
            // A version 3 store with one memory, as shipped before.
            let conn = Connection::open(&path).unwrap();
            conn.execute_batch(
                "CREATE TABLE schema_version(version INTEGER NOT NULL); INSERT INTO schema_version(version) VALUES(3);
                 CREATE TABLE prefs(key TEXT PRIMARY KEY, value TEXT NOT NULL);
                 CREATE TABLE projects(path TEXT PRIMARY KEY, icon TEXT, color INTEGER NOT NULL DEFAULT 0, pinned INTEGER NOT NULL DEFAULT 0, last_used INTEGER NOT NULL DEFAULT 0);
                 CREATE TABLE threads(id TEXT PRIMARY KEY, cwd TEXT NOT NULL, title TEXT NOT NULL, updated INTEGER NOT NULL DEFAULT 0);
                 CREATE TABLE drafts(cwd TEXT PRIMARY KEY, text TEXT NOT NULL, updated INTEGER NOT NULL DEFAULT 0);
                 CREATE TABLE memories(id INTEGER PRIMARY KEY AUTOINCREMENT, scope TEXT NOT NULL DEFAULT 'global', project_path TEXT NOT NULL DEFAULT '',
                   category TEXT NOT NULL DEFAULT 'note', content TEXT NOT NULL, tags TEXT NOT NULL DEFAULT '', enabled INTEGER NOT NULL DEFAULT 1,
                   created_ms INTEGER NOT NULL DEFAULT 0, updated_ms INTEGER NOT NULL DEFAULT 0);
                 INSERT INTO memories(content) VALUES('Prefers Bun');",
            )
            .unwrap();
        }
        let store = Store::open(&path, None).unwrap();
        assert_eq!(store.list_memories().len(), 1, "old rows kept");
        let mem = store.add_memory("global", "", "glide_macro", "Glide shortcut: \"x\"", "glide").unwrap();
        let row = GlideMacroRow { memory_id: Some(mem.id), phrase_key: "x".into(), steps: "[]".into(), sig: "s".into(), successes: 2, ..Default::default() };
        let id = store.put_glide_macro(&row).unwrap();
        assert_eq!(store.put_glide_macro(&GlideMacroRow { successes: 3, ..row.clone() }).unwrap(), id, "same key, same row");
        let got = store.glide_macro("x").unwrap();
        assert_eq!((got.successes, got.memory_enabled), (3, Some(true)));
        store.set_memory_enabled(mem.id, false).unwrap();
        assert_eq!(store.glide_macro("x").unwrap().memory_enabled, Some(false));
        store.delete_memory(mem.id).unwrap();
        assert_eq!(store.glide_macro("x").unwrap().memory_enabled, None);
        assert_eq!(store.glide_macros().len(), 1);
        store.delete_glide_macro("x").unwrap();
        assert!(store.glide_macro("x").is_none());
        drop(store);
        let reopened = Store::open(&path, None).unwrap();
        let version: i64 = lock(&reopened.conn).query_row("SELECT MAX(version) FROM schema_version", [], |r| r.get(0)).unwrap();
        assert_eq!(version, LATEST);
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn drafts_set_read_and_clear() {
        let dir = temp("drafts");
        let path = dir.join("v.db");
        {
            let s = Store::open(&path, None).unwrap();
            assert_eq!(s.draft("/w"), None);
            s.set_draft("/w", "hello").unwrap();
            assert_eq!(s.draft("/w").as_deref(), Some("hello"));
        }
        let s = Store::open(&path, None).unwrap();
        assert_eq!(s.draft("/w").as_deref(), Some("hello"));
        s.set_draft("/w", "").unwrap();
        assert_eq!(s.draft("/w"), None);
        let s = Store::open(&path, None).unwrap();
        assert_eq!(s.draft("/w"), None);
        let _ = std::fs::remove_dir_all(dir);
    }
}
