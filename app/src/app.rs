use std::collections::{HashMap, HashSet};
use std::sync::Arc;
use std::time::{Duration, Instant};

use futures::StreamExt;
use futures::channel::mpsc;
use base64::Engine as _;
use gpui::{AppContext, Context, Entity, PathPromptOptions, ScrollHandle, Subscription, Window};
use serde_json::json;

use crate::engine::{Engine, Incoming};
use crate::session::{ConfigOption, Item, Permission, Session};
use crate::threads::{self, Project, Thread};
use crate::ui::text_input::{InputEvent, TextInput};
use crate::view_settings::Prefs;

#[derive(Clone, Copy, PartialEq, Eq)]
pub enum RightTab {
    Review,
    Files,
    Browser,
    Simulator,
    Folios,
    Tasks,
}

#[derive(Clone)]
pub struct GitChange {
    pub path: String,
    pub status: String,
    pub adds: usize,
    pub dels: usize,
    pub diff: String,
}

#[derive(Debug, Default, PartialEq, Eq)]
enum ComposerChrome {
    #[default]
    Empty,
    Text,
    Slash(String),
    Mention(String),
}

fn composer_chrome(text: &str) -> ComposerChrome {
    if text.is_empty() {
        ComposerChrome::Empty
    } else if let Some(query) = text.strip_prefix('/').filter(|q| !q.contains(' ')) {
        ComposerChrome::Slash(query.to_lowercase())
    } else if let Some((before, query)) = text.rsplit_once('@')
        && (before.is_empty() || before.ends_with(' ')) && !query.contains(' ')
    {
        ComposerChrome::Mention(query.to_lowercase())
    } else {
        ComposerChrome::Text
    }
}

fn draft_writer() -> std::sync::mpsc::Sender<(String, String)> {
    let (tx, rx) = std::sync::mpsc::channel::<(String, String)>();
    std::thread::spawn(move || {
        while let Ok((cwd, text)) = rx.recv() {
            let mut drafts = HashMap::from([(cwd, text)]);
            std::thread::sleep(Duration::from_millis(180));
            drafts.extend(rx.try_iter());
            for (cwd, text) in drafts {
                let _ = crate::db::set_draft(&cwd, &text);
            }
        }
    });
    tx
}

pub struct VouyApp {
    pub input: Entity<TextInput>,
    pub projects: Vec<Project>,
    pub projects_hidden: bool,
    pub sky_origin: std::rc::Rc<std::cell::Cell<gpui::Point<gpui::Pixels>>>,
    pub sky_hover: Option<(f32,f32,std::time::Instant)>,
    pub sky_wave: Option<(f32,f32,std::time::Instant)>,
    pub wave_clock: Instant,
    pub glyph_cache: crate::view_chat::GlyphCache,
    pub pixel_active: bool,
    pub backdrop_idx: usize,
    pub idea_offset: usize,
    pub collapsed: HashSet<String>,
    pub expanded: HashSet<String>,
    pub sessions: HashMap<String, Session>,
    pub active: Option<String>,
    pub cwd: String,
    pub sidebar: bool,
    pub right_panel: bool,
    pub right_tab: RightTab,
    pub open_tabs: Vec<RightTab>,
    pub right_width: f32,
    pub right_anim: Option<(Instant, bool)>,
    pub right_resizing: bool,
    pub git_changes: Vec<GitChange>,
    pub git_cwd: String,
    pub file_search: Entity<TextInput>,
    pub expanded_dirs: HashSet<String>,
    pub dir_cache: HashMap<String, Vec<(String, bool)>>,
    pub viewing_file: Option<(String, String)>,
    pub preview_id: Option<i64>,
    pub preview_url: Entity<TextInput>,
    pub answer_input: Entity<TextInput>,
    pub preview_loaded: String,
    pub preview_bounds: Option<gpui::Bounds<gpui::Pixels>>,
    pub preview_state: crate::preview::PreviewState,
    pub preview_inspect: bool,
    pub preview_console_open: bool,
    pub preview_console: Vec<String>,
    pub preview_errors: usize,
    pub folios: Vec<crate::folios::Folio>,
    pub active_folio: Option<String>,
    pub folio_scope: String,
    pub folio_editing: bool,
    pub folio_source_view: bool,
    pub folio_slide: usize,
    pub folio_edit_input: Entity<TextInput>,

    pub sim_devices: Vec<crate::ios_sim::SimDevice>,
    pub sim_selected: Option<String>,
    pub sim_frame: Option<Arc<gpui::Image>>,
    pub sim_shots: Vec<std::path::PathBuf>,
    pub sim_busy: bool,
    pub sim_polling: bool,
    pub sim_error: Option<String>,
    pub menu: Option<String>,
    pub open_tools: HashSet<String>,
    pub engine_error: Option<String>,
    pub update: crate::update::State,
    pub nav_back: Vec<Place>,
    pub nav_fwd: Vec<Place>,
    pub nav_lock: bool,
    pub err_timer: Option<String>,
    pub awake: Option<std::process::Child>,
    pub scroll: ScrollHandle,
    pub last_config: Vec<ConfigOption>,
    pub search: Entity<TextInput>,
    pub rename_input: Entity<TextInput>,
    pub renaming: Option<String>,
    pub shown_turns: std::collections::HashMap<String, usize>,
    pub searching: bool,
    pub settings_open: bool,
    pub prefs: Prefs,
    pub ext: crate::view_extensions::Ext,
    pub tides: crate::view_tides::Tides,
    pub crew: crate::view_crew::CrewState,
    pub glide: crate::view_glide::GlideState,
    pub dictation: crate::dictation::Dictation,
    pub attachments: Vec<String>,
    recent: Vec<String>,
    pub sidebar_anim: Option<(Instant, bool)>,
    pub hover_model: Option<String>,
    pub effort_dragging: bool,
    pub hover_thread: Option<String>,
    pub context_pinned: bool,
    pub plan_open: bool,
    pub link_seq: u64,
    pub model_search: Entity<TextInput>,
    pub catalog_at: Option<Instant>,
    pub archived: std::collections::HashSet<String>,
    pub content_hits: (String, std::collections::HashSet<String>),
    pub show_archived: bool,
    pub shortcuts_open: bool,
    pub unseen: std::collections::HashSet<String>,
    pub mention_files: Option<(String, std::sync::Arc<Vec<String>>)>,
    pub onboarding: Option<usize>,
    pub onboarding_at: Instant,
    restoring: bool,
    composer_chrome: ComposerChrome,
    drafts: HashMap<String, String>,
    draft_writer: std::sync::mpsc::Sender<(String, String)>,
    inputs: HashMap<String, String>,
    tx: mpsc::UnboundedSender<(u64, Incoming)>,
    owners: HashMap<u64, String>,
    starting: bool,
    _subs: Vec<Subscription>,
}

fn attachment_image_mime(path: &std::path::Path) -> Option<&'static str> {
    match path.extension()?.to_str()?.to_ascii_lowercase().as_str() {
        "png" => Some("image/png"),
        "jpg" | "jpeg" => Some("image/jpeg"),
        "gif" => Some("image/gif"),
        "webp" => Some("image/webp"),
        _ => None,
    }
}

fn normalize_attachment_image(bytes: &[u8]) -> Result<Vec<u8>, String> {
    let image = image::load_from_memory(bytes).map_err(|error| error.to_string())?;
    let mut png = std::io::Cursor::new(Vec::new());
    image.write_to(&mut png, image::ImageFormat::Png).map_err(|error| error.to_string())?;
    Ok(png.into_inner())
}

pub(crate) fn local_file_uri(path: &std::path::Path) -> String {
    let absolute = if path.is_absolute() { path.to_path_buf() } else { std::env::current_dir().unwrap_or_default().join(path) };
    let mut uri = String::from("file://");
    for byte in absolute.to_string_lossy().bytes() {
        if byte.is_ascii_alphanumeric() || matches!(byte, b'/' | b'-' | b'_' | b'.' | b'~') {
            uri.push(byte as char);
        } else {
            uri.push_str(&format!("%{byte:02X}"));
        }
    }
    uri
}

impl VouyApp {
    pub fn new(window: &mut Window, cx: &mut Context<Self>) -> Self {
        cx.observe_window_appearance(window, |_, _, cx| {
            let pref = crate::theme::Theme::pref();
            if pref == "system" {
                crate::theme::Theme::apply(&pref, cx);
            }
        })
        .detach();
        cx.set_global(crate::markdown::LinkRequest(None, 0));
        // The engine's on-screen agent cursor follows the theme (Linux, Windows).
        crate::glide_native::sync_overlay(crate::theme::Theme::get(cx), cx.reduce_motion() || crate::config::reduced_motion_enabled());
        // Browser pages through CDP, and Vouy's own browser profile.
        crate::glide_native::sync_web();
        cx.observe_global::<crate::theme::Theme>(|_, cx| {
            crate::glide_native::sync_overlay(crate::theme::Theme::get(cx), cx.reduce_motion() || crate::config::reduced_motion_enabled());
        })
        .detach();
        cx.defer_in(window, |app, _, cx| {
            app.start_tray(cx);
            if crate::update::auto() {
                app.check_update(true, cx);
            }
        });
        cx.observe_global::<crate::markdown::LinkRequest>(|this, cx| {
            let req = cx.global::<crate::markdown::LinkRequest>();
            if req.1 != this.link_seq
                && let Some(url) = req.0.clone()
            {
                this.link_seq = req.1;
                this.open_link(url, cx);
            }
        })
        .detach();
        let input = cx.new(|cx| TextInput::new("Ask anything, / for commands", cx).translated().multiline());
        let sub = cx.subscribe(&input, |this, _, ev: &InputEvent, cx| match ev {
            InputEvent::Submit(text) => this.send(text.clone(), cx),
            InputEvent::PastedImage(path) => {
                let p = path.display().to_string();
                if !this.attachments.contains(&p) {
                    this.attachments.push(p);
                }
                cx.notify();
            }
            InputEvent::Changed => {
                if this.dictation.active && this.input.read(cx).text() != this.dictation.rendered {
                    this.finish_dictation(false, cx);
                }
                let text = this.input.read(cx).text();
                let chrome = composer_chrome(text);
                if this.is_empty_thread() && !this.restoring && !this.dictation.active {
                    this.save_draft(text.to_string());
                }
                if this.composer_chrome != chrome || cfg!(debug_assertions) && std::env::var_os("VOUY_COMPACT_COMPOSER").is_some() {
                    this.composer_chrome = chrome;
                    cx.notify();
                }
            }
        });
        let model_search = cx.new(|cx| TextInput::new("Search models", cx).translated());
        let model_search_sub = cx.subscribe(&model_search, |_, _, _: &InputEvent, cx| cx.notify());
        cx.set_global(crate::model_catalog::Live::default());
        let search = cx.new(|cx| TextInput::new("Search tasks", cx).translated());
        let search_sub = cx.subscribe(&search, |this, _, _: &InputEvent, cx| {
            let q = this.search.read(cx).text().trim().to_lowercase();
            if q.len() < 3 {
                this.content_hits = Default::default();
            } else if q != this.content_hits.0 {
                this.content_hits.1.clear();
                this.content_hits.0 = q.clone();
                cx.spawn(async move |this, cx| {
                    cx.background_executor().timer(Duration::from_millis(300)).await;
                    if !this.update(cx, |app, _| app.content_hits.0 == q).unwrap_or(false) { return; }
                    let query = q.clone();
                    let hits = cx.background_executor().spawn(async move { crate::threads::search_content(&query) }).await;
                    let _ = this.update(cx, |app, cx| {
                        if app.content_hits.0 == q {
                            app.content_hits.1 = hits;
                            cx.notify();
                        }
                    });
                })
                .detach();
            }
            cx.notify()
        });
        let file_search = cx.new(|cx| TextInput::new("Search files", cx).translated());
        let file_search_sub = cx.subscribe(&file_search, |_, _, _: &InputEvent, cx| cx.notify());
        let preview_url = cx.new(|cx| TextInput::new("Enter URL or localhost port", cx).translated());
        let rename_input = cx.new(|cx| TextInput::new("Project name", cx).translated());
        let rename_sub = cx.subscribe(&rename_input, |this, _, ev: &InputEvent, cx| match ev {
            InputEvent::Submit(_) => this.finish_rename(cx),
            _ => cx.notify(),
        });
        let answer_input = cx.new(|cx| TextInput::new("Type your own answer", cx).translated());
        let answer_sub = cx.subscribe(&answer_input, |this, _, ev: &InputEvent, cx| match ev {
            InputEvent::Submit(text) if !text.trim().is_empty() => this.answer(Some(format!("__text__:{}", text.trim())), cx),
            _ => cx.notify(),
        });
        let preview_sub = cx.subscribe(&preview_url, |this, _, ev: &InputEvent, cx| {
            if let InputEvent::Submit(text) = ev {
                this.load_preview_url(text.clone(), cx);
            }
        });
        let folio_edit_input = cx.new(|cx| TextInput::new("Edit folio content...", cx).translated());
        let folio_edit_sub = cx.subscribe(&folio_edit_input, |_, _, _: &InputEvent, cx| cx.notify());
        let (prefs, mut prefs_subs) = Prefs::new(cx);
        let (ext, ext_subs) = crate::view_extensions::Ext::new(cx);
        prefs_subs.extend(ext_subs);
        let (tides, tides_subs) = crate::view_tides::Tides::new(cx);
        prefs_subs.extend(tides_subs);
        let (crew, crew_subs) = crate::view_crew::CrewState::new(cx);
        prefs_subs.extend(crew_subs);
        let (glide, glide_subs) = crate::view_glide::GlideState::new(cx);
        prefs_subs.extend(glide_subs);
        let (tx, mut rx) = mpsc::unbounded::<(u64, Incoming)>();
        cx.spawn(async move |this, cx| {
            while let Some((key, msg)) = rx.next().await {
                if this.update(cx, |app, cx| app.incoming(key, msg, cx)).is_err() {
                    break;
                }
            }
        })
        .detach();
        cx.spawn(async move |this, cx| {
            loop {
                cx.background_executor().timer(Duration::from_millis(180)).await;
                if this.update(cx, |app, cx| {
                    if app.sessions.values().any(|s| s.running) {
                        cx.notify();
                    }
                }).is_err() { break; }
            }
        })
        .detach();
        let projects = threads::load();
        let saved_cwd = crate::db::pref("last_cwd").and_then(|v| v.as_str().map(str::to_string)).filter(|p| std::path::Path::new(p).is_dir());
        let cwd = saved_cwd
            .or_else(|| threads::last_cwd().filter(|c| projects.iter().any(|p| &p.path == c)))
            .or_else(|| projects.first().map(|p| p.path.clone()))
            .unwrap_or_else(|| dirs::home_dir().map(|p| p.to_string_lossy().to_string()).unwrap_or_default());
        let mut app = Self {
            input,
            projects,
            projects_hidden: false,
            idea_offset: 0,
            sky_origin: Default::default(),
            sky_hover: None,
            sky_wave: None,
            wave_clock: Instant::now(),
            glyph_cache: Default::default(),
            pixel_active: false,
            backdrop_idx: (std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map(|d| d.as_secs() as usize).unwrap_or(0)) % 10,
            collapsed: HashSet::new(),
            expanded: HashSet::new(),
            sessions: HashMap::new(),
            active: None,
            cwd,
            sidebar: true,
            right_panel: false,
            right_tab: RightTab::Review,
            open_tabs: vec![RightTab::Review],
            right_width: 440.,
            right_anim: None,
            right_resizing: false,
            git_changes: vec![],
            git_cwd: String::new(),
            file_search,
            expanded_dirs: HashSet::new(),
            dir_cache: HashMap::new(),
            viewing_file: None,
            preview_id: None,
            preview_url,
            rename_input,
            renaming: None,
            shown_turns: Default::default(),
            answer_input,
            preview_loaded: String::new(),
            preview_bounds: None,
            preview_state: Default::default(),
            preview_inspect: false,
            preview_console_open: false,
            preview_console: vec![],
            preview_errors: 0,
            folios: vec![],
            active_folio: None,
            folio_scope: String::new(),
            folio_editing: false,
            folio_source_view: false,
            folio_slide: 0,
            folio_edit_input,

            sim_devices: vec![],
            sim_selected: crate::db::pref("last_sim_udid").and_then(|v| v.as_str().map(str::to_string)),
            sim_frame: None,
            sim_shots: vec![],
            sim_busy: false,
            sim_polling: false,
            sim_error: None,
            menu: None,
            open_tools: HashSet::new(),
            update: Default::default(),
            nav_back: vec![],
            nav_fwd: vec![],
            nav_lock: false,
            engine_error: crate::crash::unseen().map(|_| crate::i18n::tr("Vouy quit unexpectedly last time. The report is in Settings, About.")),
            err_timer: None,
            awake: None,
            scroll: ScrollHandle::new(),
            last_config: vec![],
            search,
            searching: false,
            settings_open: false,
            prefs,
            ext,
            tides,
            crew,
            glide,
            dictation: Default::default(),
            attachments: vec![],
            recent: vec![],
            sidebar_anim: None,
            hover_model: None,
            effort_dragging: false,
            hover_thread: None,
            context_pinned: false,
            plan_open: false,
            link_seq: 0,
            model_search,
            catalog_at: None,
            archived: crate::threads::archived(),
            content_hits: (String::new(), Default::default()),
            show_archived: false,
            shortcuts_open: false,
            unseen: Default::default(),
            mention_files: None,
            onboarding_at: Instant::now(),
            restoring: false,
            composer_chrome: ComposerChrome::default(),
            drafts: HashMap::new(),
            draft_writer: draft_writer(),
            inputs: HashMap::new(),
            onboarding: (!crate::config::onboarded()).then_some(0),
            tx,
            owners: HashMap::new(),
            starting: false,
            _subs: {
                prefs_subs.push(sub);
                prefs_subs.push(search_sub);
                prefs_subs.push(model_search_sub);

                prefs_subs.push(file_search_sub);
                prefs_subs.push(preview_sub);
                prefs_subs.push(answer_sub);
                prefs_subs.push(rename_sub);
                prefs_subs.push(folio_edit_sub);
                prefs_subs
            },
        };
        app.start_draft(cx);
        app.refresh_git(cx);
        std::thread::spawn(crate::tides::ensure_runner);
        #[cfg(target_os = "linux")]
        cx.spawn(async move |this, cx| {
            let mut last_ver: u64 = 0;
            loop {
                cx.background_executor().timer(std::time::Duration::from_millis(160)).await;
                let cont = this.update(cx, |app, cx| {
                    if app.right_panel
                        && app.right_tab == RightTab::Browser
                        && let Some(id) = app.preview_id
                    {
                        let ver = crate::preview::frame_version(id);
                        if ver != last_ver {
                            last_ver = ver;
                            app.preview_state = crate::preview::state(id);
                            app.preview_errors = crate::preview::error_count(id);
                            if app.preview_console_open {
                                app.preview_console = crate::preview::console_logs(id);
                            }
                            cx.notify();
                        }
                    }
                });
                if cont.is_err() {
                    break;
                }
            }
        })
        .detach();
        app
    }

    pub fn session(&self) -> Option<&Session> {
        self.active.as_ref().and_then(|id| self.sessions.get(id))
    }

    pub fn active_cwd(&self) -> String {
        self.session().map(|s| s.cwd.clone()).unwrap_or_else(|| self.cwd.clone())
    }

    pub fn config(&self, category: &str) -> Option<&ConfigOption> {
        self.session().map(|s| &s.config).filter(|c| !c.is_empty()).unwrap_or(&self.last_config).iter().find(|c| c.category == category || c.id == category)
    }

    pub fn project_name(&self) -> String {
        if self.cwd.is_empty() { String::new() } else { crate::threads::display_name(&self.cwd) }
    }

    pub fn finish_rename(&mut self, cx: &mut Context<Self>) {
        if let Some(path) = self.renaming.take() {
            let name = self.rename_input.read(cx).text().to_string();
            crate::threads::set_display_name(&path, &name);
            let shown = crate::threads::display_name(&path);
            if let Some(p) = self.projects.iter_mut().find(|p| p.path == path) {
                p.name = shown;
            }
        }
        self.menu = None;
        cx.notify();
    }

    pub fn title(&self) -> String {
        self.session().and_then(|s| s.title.clone()).filter(|title| !threads::placeholder(title)).unwrap_or_else(|| crate::i18n::tr("New task"))
    }

    pub fn is_empty_thread(&self) -> bool {
        self.session().is_none_or(|s| s.items.is_empty() && s.permission.is_none())
    }

    fn spawn_engine(&self) -> Result<Arc<Engine>, String> {
        Engine::spawn(self.tx.clone())
    }

    pub fn start_draft(&mut self, cx: &mut Context<Self>) {
        if let Some(s) = self.session()
            && s.draft
            && s.items.is_empty()
            && s.cwd == self.cwd
        {
            return;
        }
        if self.starting {
            return;
        }
        self.starting = true;
        let engine = match self.spawn_engine() {
            Ok(e) => e,
            Err(e) => {
                self.engine_error = Some(e);
                self.starting = false;
                cx.notify();
                return;
            }
        };
        let cwd = self.cwd.clone();
        cx.spawn(async move |this, cx| {
            let res = async {
                engine.initialize().await?;
                engine.request("session/new", json!({"cwd": cwd, "mcpServers": []})).await
            }
            .await;
            let _ = this.update(cx, |app, cx| {
                app.starting = false;
                match res {
                    Ok(v) => {
                        let id = v["sessionId"].as_str().unwrap_or_default().to_string();
                        let mut s = Session::new(id.clone(), cwd.clone(), None, engine.clone());
                        s.draft = true;
                        s.loaded = true;
                        s.config = v["configOptions"].as_array().into_iter().flatten().map(ConfigOption::parse).collect();
                        let restore = remembered_choices(&mut s.config);
                        if !s.config.is_empty() {
                            app.last_config = s.config.clone();
                        }
                        if !restore.is_empty() {
                            let (engine, sid) = (engine.clone(), id.clone());
                            cx.spawn(async move |_, _| {
                                for (cid, value) in restore {
                                    let _ = engine.request("session/set_config_option", json!({"sessionId": sid, "configId": cid, "value": value})).await;
                                }
                            })
                            .detach();
                        }
                        app.owners.insert(engine.key, id.clone());
                        let stale: Vec<String> = app.sessions.iter().filter(|(_, s)| s.draft && s.items.is_empty()).map(|(k, _)| k.clone()).collect();
                        for k in stale {
                            app.sessions.remove(&k);
                        }
                        app.sessions.insert(id.clone(), s);
                        if app.is_empty_thread() || app.active.is_none() {
                            app.active = Some(id);
                        }
                        app.engine_error = None;
                    }
                    Err(e) => app.engine_error = Some(e),
                }
                cx.notify();
            });
        })
        .detach();
    }

    pub fn reset_draft(&mut self, cx: &mut Context<Self>) {
        let drafts: Vec<String> = self.sessions.iter().filter(|(_, s)| s.draft && s.items.is_empty()).map(|(k, _)| k.clone()).collect();
        let was_active = self.active.as_ref().is_some_and(|a| drafts.contains(a));
        for k in drafts {
            self.sessions.remove(&k);
        }
        if was_active {
            self.active = None;
        }
        self.start_draft(cx);
    }

    pub fn pick_folder(&mut self, cx: &mut Context<Self>) {
        self.menu = None;
        let rx = cx.prompt_for_paths(PathPromptOptions { files: false, directories: true, multiple: false, prompt: Some(crate::i18n::tr("Open").into()) });
        cx.spawn(async move |this, cx| {
            if let Ok(Ok(Some(paths))) = rx.await
                && let Some(path) = paths.first()
            {
                let path = path.to_string_lossy().to_string();
                let _ = this.update(cx, |app, cx| {
                    crate::threads::set_hidden(&path, false);
                    if !app.projects.iter().any(|p| p.path == path) {
                        let name = std::path::Path::new(&path).file_name().map(|n| n.to_string_lossy().to_string()).unwrap_or_default();
                        app.projects.insert(0, Project { path: path.clone(), name, threads: vec![] });
                    }
                    app.new_thread_in(path, cx);
                });
            }
        })
        .detach();
        cx.notify();
    }

    pub fn create_project(&mut self, cx: &mut Context<Self>) {
        self.menu = None;
        let base = dirs::home_dir().map(|h| h.join("Desktop")).unwrap_or_default();
        let rx = cx.prompt_for_new_path(&base, Some(&crate::i18n::tr("New project")));
        cx.spawn(async move |this, cx| {
            if let Ok(Ok(Some(path))) = rx.await {
                if let Err(e) = std::fs::create_dir_all(&path) {
                    let _ = this.update(cx, |app, cx| {
                        app.engine_error = Some(e.to_string());
                        cx.notify();
                    });
                    return;
                }
                let path = path.to_string_lossy().to_string();
                let _ = this.update(cx, |app, cx| {
                    crate::threads::set_hidden(&path, false);
                    if !app.projects.iter().any(|p| p.path == path) {
                        let name = std::path::Path::new(&path).file_name().map(|n| n.to_string_lossy().to_string()).unwrap_or_default();
                        app.projects.insert(0, Project { path: path.clone(), name, threads: vec![] });
                    }
                    app.new_thread_in(path, cx);
                });
            }
        })
        .detach();
        cx.notify();
    }

    pub fn place(&self) -> Place {
        if self.settings_open {
            Place::Settings(self.prefs.section)
        } else if let Some(id) = self.active.clone().filter(|_| !self.is_empty_thread()) {
            Place::Thread(id)
        } else {
            Place::Home
        }
    }

    pub fn remember_place(&mut self) {
        if self.nav_lock {
            return;
        }
        let p = self.place();
        if self.nav_back.last() != Some(&p) {
            self.nav_back.push(p);
            if self.nav_back.len() > 60 {
                self.nav_back.remove(0);
            }
        }
        self.nav_fwd.clear();
    }

    fn go_to(&mut self, p: Place, cx: &mut Context<Self>) {
        self.finish_dictation(false, cx);
        self.nav_lock = true;
        match p {
            Place::Settings(s) => self.show_settings(s, cx),
            Place::Home => self.new_thread(cx),
            Place::Thread(id) => {
                let t = self.projects.iter().flat_map(|p| p.threads.iter()).find(|t| t.id == id).cloned();
                match t {
                    Some(t) => {
                        self.settings_open = false;
                        self.open(&t, cx);
                    }
                    None => self.new_thread(cx),
                }
            }
        }
        self.nav_lock = false;
        cx.notify();
    }

    pub fn go_back(&mut self, cx: &mut Context<Self>) {
        let cur = self.place();
        while let Some(p) = self.nav_back.pop() {
            if p != cur {
                self.nav_fwd.push(cur);
                self.go_to(p, cx);
                return;
            }
        }
        if self.settings_open || self.ext.open {
            self.nav_fwd.push(cur);
            self.settings_open = false;
            self.ext.open = false;
            cx.notify();
        }
    }

    pub fn go_forward(&mut self, cx: &mut Context<Self>) {
        let cur = self.place();
        while let Some(p) = self.nav_fwd.pop() {
            if p != cur {
                self.nav_back.push(cur);
                self.go_to(p, cx);
                return;
            }
        }
    }

    pub fn new_thread(&mut self, cx: &mut Context<Self>) {
        self.remember_place();
        self.backdrop_idx = (self.backdrop_idx + 1) % 10;
        self.stash_input(cx);
        self.menu = None;
        self.settings_open = false;
        self.tides.open = false;
        self.crew.open = false;
        self.glide.open = false;
        if let Some(id) = self.sessions.iter().find(|(_, s)| s.draft && s.items.is_empty() && s.cwd == self.cwd).map(|(k, _)| k.clone()) {
            self.active = Some(id);
        } else {
            self.active = None;
            self.start_draft(cx);
        }
        self.restore_draft(cx);
        self.refresh_git(cx);
        cx.notify();
    }

    pub(crate) fn save_draft(&mut self, text: String) {
        if self.drafts.get(&self.cwd) != Some(&text) {
            self.drafts.insert(self.cwd.clone(), text.clone());
            let _ = self.draft_writer.send((self.cwd.clone(), text));
        }
    }

    pub fn restore_draft(&mut self, cx: &mut Context<Self>) {
        let text = self.drafts.get(&self.cwd).cloned().or_else(|| crate::db::draft(&self.cwd)).unwrap_or_default();
        self.restoring = true;
        self.input.update(cx, |i, cx| i.set_text(text, cx));
        self.restoring = false;
    }

    pub fn new_thread_in(&mut self, cwd: String, cx: &mut Context<Self>) {
        self.finish_dictation(false, cx);
        crate::threads::remember(&cwd);
        let _ = crate::db::set_pref("last_cwd", json!(&cwd));
        self.cwd = cwd;
        self.new_thread(cx);
    }

    fn stash_input(&mut self, cx: &mut Context<Self>) {
        self.finish_dictation(false, cx);
        let Some(id) = self.active.clone() else { return };
        let text = self.input.read(cx).text().to_string();
        if text.is_empty() {
            self.inputs.remove(&id);
        } else {
            self.inputs.insert(id, text);
        }
    }

    pub fn open(&mut self, t: &Thread, cx: &mut Context<Self>) {
        self.remember_place();
        self.unseen.remove(&t.id);
        self.stash_input(cx);
        let text = self.inputs.get(&t.id).cloned().unwrap_or_default();
        self.restoring = true;
        self.input.update(cx, |i, cx| i.set_text(text, cx));
        self.restoring = false;
        self.menu = None;
        self.settings_open = false;
        self.tides.open = false;
        self.crew.open = false;
        self.glide.open = false;
        self.cwd = t.workspace.clone();
        self.active = Some(t.id.clone());
        if self.sessions.contains_key(&t.id) {
            self.touch(&t.id.clone());
            self.refresh_git(cx);
            cx.notify();
            return;
        }
        self.refresh_git(cx);
        let engine = match self.spawn_engine() {
            Ok(e) => e,
            Err(e) => {
                self.engine_error = Some(e);
                cx.notify();
                return;
            }
        };
        self.owners.insert(engine.key, t.id.clone());
        self.sessions.insert(t.id.clone(), Session::new(t.id.clone(), t.workspace.clone(), Some(t.title.clone()), engine.clone()));
        self.touch(&t.id.clone());
        let (id, cwd) = (t.id.clone(), t.workspace.clone());
        cx.spawn(async move |this, cx| {
            let res = async {
                engine.initialize().await?;
                engine.request("session/load", json!({"sessionId": id, "cwd": cwd, "mcpServers": []})).await
            }
            .await;
            let _ = this.update(cx, |app, cx| {
                if let Some(s) = app.sessions.get_mut(&id) {
                    s.loaded = true;
                    s.close_thoughts();
                    match res {
                        Ok(v) => {
                            let cfg: Vec<ConfigOption> = v["configOptions"].as_array().into_iter().flatten().map(ConfigOption::parse).collect();
                            if !cfg.is_empty() {
                                s.config = cfg;
                            }
                        }
                        Err(e) => s.items.push(Item::Error(e)),
                    }
                }
                app.scroll.scroll_to_bottom();
                cx.notify();
            });
        })
        .detach();
        cx.notify();
    }

    pub fn send(&mut self, text: String, cx: &mut Context<Self>) {
        self.finish_dictation(false, cx);
        let text = text.trim().to_string();
        if text.is_empty() && self.attachments.is_empty() {
            return;
        }
        if !crate::config::has_connected_provider() && self.config("model").is_none() {
            self.engine_error = Some("No AI provider connected yet. Connect a provider or add your own API key / HTTP(S) endpoint in Settings -> Providers.".into());
            self.show_settings(crate::view_settings::Section::Providers, cx);
            cx.notify();
            return;
        }
        let Some(id) = self.active.clone().filter(|id| self.sessions.contains_key(id)) else {
            self.engine_error.get_or_insert_with(|| "Getting your workspace ready — try sending again in a moment.".into());
            if !self.starting {
                self.start_draft(cx);
            }
            cx.notify();
            return;
        };
        if !text.is_empty() && self.typed_setting(&text, cx) {
            return;
        }

        let mut prompt = Vec::new();
        if !text.is_empty() {
            prompt.push(json!({"type": "text", "text": text}));
        }
        let mut shown = text.clone();
        for path in &self.attachments {
            let file = std::path::Path::new(path);
            let name = file.file_name().map(|n| n.to_string_lossy().to_string()).unwrap_or_else(|| path.clone());
            if attachment_image_mime(file).is_some() {
                let source = match std::fs::read(file) {
                    Ok(bytes) => bytes,
                    Err(error) => {
                        self.engine_error = Some(format!("Could not read {name}: {error}"));
                        cx.notify();
                        return;
                    }
                };
                let bytes = match normalize_attachment_image(&source) {
                    Ok(bytes) => bytes,
                    Err(error) => {
                        self.engine_error = Some(format!("Could not decode image {name}: {error}"));
                        cx.notify();
                        return;
                    }
                };
                if bytes.len() > 5 * 1024 * 1024 {
                    self.engine_error = Some(format!("{name} is too large to send as an image (5 MiB limit)."));
                    cx.notify();
                    return;
                }
                prompt.push(json!({"type": "image", "mimeType": "image/png", "data": base64::engine::general_purpose::STANDARD.encode(bytes)}));
                if !shown.is_empty() { shown.push('\n'); }
                shown.push_str(&format!("![Image]({})", local_file_uri(file)));
            } else {
                prompt.push(json!({"type": "resource", "resource": {
                    "uri": local_file_uri(file),
                    "text": format!("Attached file: {name}. Please inspect this file as part of the request.")
                }}));
                if !shown.is_empty() { shown.push('\n'); }
                shown.push_str(&format!("📎 {name}"));
            }
        }
        self.input.update(cx, |i, cx| i.clear(cx));
        self.save_draft(String::new());
        self.inputs.remove(&id);
        self.attachments.clear();
        let text = shown;
        let s = self.sessions.get_mut(&id).unwrap();
        if s.running {
            s.queue.push_back((text, json!(prompt)));
            cx.notify();
            return;
        }
        let was_draft = s.draft;
        s.draft = false;
        let touch_id = id.clone();
        s.add_user(text.clone());
        s.running = true;
        s.started = Some(Instant::now());
        s.turn_user = s.items.len().saturating_sub(1);
        let needs_title = s.title.is_none();
        if needs_title {
            s.title = crate::team::quick_title(&text);
        }
        let engine = s.engine.clone();
        let cwd = s.cwd.clone();
        let title = s.title.clone().unwrap_or_default();
        if was_draft {
            self.insert_thread(&id, &cwd, title);
        }
        if was_draft {
            self.start_draft(cx);
        }
        self.touch(&touch_id);
        self.scroll.scroll_to_bottom();
        let sid = id.clone();
        self.sync_awake_on();
        let _ = engine;
        if let Some(s) = self.sessions.get_mut(&sid) {
            s.route_tried.clear();
        }
        // A message the user sends now lifts the desktop emergency stop
        // (Glide's Stop or double Esc), so computer_use works again. Queued
        // messages, retries and scheduled runs do not: they may predate the
        // stop. A thread, because it waits for an engine call still running.
        let stops = crate::glide_native::stops();
        std::thread::spawn(move || crate::glide_native::resume_for(stops));
        self.start_turn(sid, json!(prompt), cx);
        cx.notify();
    }

    fn start_turn(&mut self, sid: String, prompt: serde_json::Value, cx: &mut Context<Self>) {
        let Some(engine) = self.sessions.get(&sid).map(|s| s.engine.clone()) else { return };
        cx.spawn(async move |this, cx| {
            let res = engine.request("session/prompt", json!({"sessionId": sid, "prompt": prompt.clone()})).await;
            let _ = this.update(cx, |app, cx| {
                if let Err(e) = &res
                    && app.route_retry(&sid, e, prompt.clone(), cx)
                {
                    return;
                }
                if let Some(s) = app.sessions.get_mut(&sid) {
                    s.running = false;
                    s.recovery = None;
                    crate::computer::hide_overlay();
                    // The turn is over: its computer use lets go of the input lease.
                    crate::computer::release_lease(&sid);
                    crate::computer::decline_local_confirms(&sid, &mut s.permission);
                    if let Some(st) = s.started {
                        let u = s.turn_user;
                        s.turn_secs.insert(u, st.elapsed().as_secs());
                        let ord = s.items[..u.min(s.items.len())].iter().filter(|i| matches!(i, Item::User { .. })).count();
                        crate::session::save_turn_secs(&s.id, ord, st.elapsed().as_secs());
                    }
                    s.close_thoughts();
                    let title = s.title.clone().unwrap_or_else(|| crate::i18n::tr("Task"));
                    if app.active.as_deref() != Some(sid.as_str()) || cx.active_window().is_none() {
                        app.unseen.insert(sid.clone());
                    }
                    let ok = res.is_ok();
                    if let Err(e) = res {
                        s.items.push(Item::Error(e));
                    }
                    let long = s.started.is_some_and(|st| st.elapsed().as_secs() >= 120);
                    if (cx.active_window().is_none() || long) && crate::config::notifications() {
                        crate::config::notify(&crate::i18n::tr(if ok { "Task finished" } else { "Task stopped" }), &title);
                    }
                    if ok && crate::db::pref("sound").and_then(|v| v.as_bool()).unwrap_or(true) {
                        crate::config::play_done_sound();
                    }
                    if let Some(to) = crate::config::imessage_to() {
                        let text = crate::config::human_status(&title, ok);
                        let mail_text = text.clone();
                        std::thread::spawn(move || {
                            let _ = crate::config::send_imessage(&to, &text);
                        });
                        if !crate::config::email_to().is_empty() {
                            std::thread::spawn(move || {
                                let _ = crate::config::email_all("Vouy", &mail_text);
                            });
                        }
                    } else if !crate::config::email_to().is_empty() {
                        let text = crate::config::human_status(&title, ok);
                        std::thread::spawn(move || {
                            let _ = crate::config::email_all("Vouy", &text);
                        });
                    }
                }
                if let Some(s) = app.sessions.get_mut(&sid)
                    && let Some((text, prompt)) = s.queue.pop_front()
                {
                    s.add_user(text);
                    s.running = true;
                    s.started = Some(Instant::now());
                    s.turn_user = s.items.len().saturating_sub(1);
                    s.route_tried.clear();
                    app.start_turn(sid, prompt, cx);
                }
                app.sync_awake();
                app.refresh_threads();
                cx.notify();
            });
        })
        .detach();
    }

    fn route_retry(&mut self, sid: &str, error: &str, prompt: serde_json::Value, cx: &mut Context<Self>) -> bool {
        if !crate::route::enabled() || crate::route::is_cancel(error) {
            return false;
        }
        let Some(s) = self.sessions.get_mut(sid) else { return false };
        if s.route_tried.len() >= 2 || s.items.iter().skip(s.turn_user).any(|item| matches!(item, Item::Tool(_))) {
            return false;
        }
        let message=error.to_ascii_lowercase();
        if ["step limit", "input limit", "step_limit", "input_limit", "budget"].iter().any(|s|message.contains(s)) { return false; }
        let Some(model_opt) = s.config.iter().find(|c| c.category == "model").cloned() else { return false };
        let current = model_opt.current.clone();
        if !s.route_tried.contains(&current) {
            s.route_tried.push(current.clone());
        }
        let offered: Vec<String> = model_opt.options.iter().map(|o| o.value.clone()).collect();
        let Some(next) = crate::route::next(&crate::route::list(), &offered, &s.route_tried) else { return false };
        s.route_tried.push(next.clone());
        let name = |v: &str| model_opt.options.iter().find(|o| o.value == v).map(|o| o.name.clone()).unwrap_or_else(|| v.to_string());
        s.items.push(Item::Error(crate::tf!("{from} failed: {error}. Route switched to {to} and is trying again.", from = name(&current), error = crate::route::short(error), to = name(&next))));
        for c in s.config.iter_mut() {
            if c.category == "model" {
                c.current = next.clone();
            }
        }
        let engine = s.engine.clone();
        let (sid, config_id) = (sid.to_string(), model_opt.id.clone());
        cx.spawn(async move |this, cx| {
            let switched = engine.request("session/set_config_option", json!({"sessionId": sid, "configId": config_id, "value": next})).await;
            let _ = this.update(cx, |app, cx| {
                if let Ok(v) = &switched
                    && let (Some(list), Some(s)) = (v["configOptions"].as_array().filter(|l| !l.is_empty()), app.sessions.get_mut(&sid))
                {
                    s.config = list.iter().map(ConfigOption::parse).collect();
                }
                if let Err(error) = switched {
                    if let Some(s) = app.sessions.get_mut(&sid) {
                        s.running = false;
                        s.items.push(Item::Error(error));
                        if let Some(model) = s.config.iter_mut().find(|c| c.category == "model") {
                            model.current = current;
                        }
                    }
                    app.sync_awake();
                } else {
                    app.start_turn(sid, prompt, cx);
                }
                cx.notify();
            });
        })
        .detach();
        cx.notify();
        true
    }

    pub fn check_update(&mut self, quiet: bool, cx: &mut Context<Self>) {
        if matches!(self.update, crate::update::State::Checking | crate::update::State::Installing) {
            return;
        }
        if !quiet {
            self.update = crate::update::State::Checking;
        }
        cx.spawn(async move |this, cx| {
            if quiet {
                cx.background_executor().timer(std::time::Duration::from_secs(8)).await;
            }
            let res = cx.background_executor().spawn(async { crate::update::check() }).await;
            let _ = this.update(cx, |app, cx| {
                app.update = match res {
                    Ok(Some(r)) => crate::update::State::Available(r),
                    Ok(None) => if quiet { crate::update::State::Idle } else { crate::update::State::Latest },
                    Err(e) => if quiet { crate::update::State::Idle } else { crate::update::State::Failed(e) },
                };
                cx.notify();
            });
        })
        .detach();
    }

    pub fn install_update(&mut self, cx: &mut Context<Self>) {
        let crate::update::State::Available(release) = self.update.clone() else { return };
        if self.sessions.values().any(|s| s.running) {
            self.update = crate::update::State::Failed(crate::i18n::tr("Wait for running tasks to finish, then update"));
            cx.notify();
            return;
        }
        self.update = crate::update::State::Installing;
        cx.notify();
        cx.spawn(async move |this, cx| {
            let res = cx.background_executor().spawn(async move { crate::update::install(&release) }).await;
            let _ = this.update(cx, |app, cx| match res {
                Ok(()) => cx.quit(),
                Err(e) => {
                    app.update = crate::update::State::Failed(e);
                    cx.notify();
                }
            });
        })
        .detach();
    }

    pub fn start_tray(&mut self, cx: &mut Context<Self>) {
        if let Some(mut rx) = crate::tray::install() {
            crate::tray::set_running(self.sessions.values().filter(|s| s.running).count());
            cx.spawn(async move |this, cx| {
                use futures::StreamExt;
                while let Some(pick) = rx.next().await {
                    if this.update(cx, |app, cx| app.tray_pick(pick, cx)).is_err() {
                        break;
                    }
                }
            })
            .detach();
        }
    }

    fn tray_pick(&mut self, pick: crate::tray::Pick, cx: &mut Context<Self>) {
        use crate::tray::Pick;
        if pick == Pick::Quit {
            cx.quit();
            return;
        }
        cx.activate(true);
        match pick {
            Pick::NewTask => self.new_thread(cx),
            Pick::Settings => self.show_settings(crate::view_settings::Section::General, cx),
            _ => {}
        }
        cx.notify();
    }

    fn sync_awake_on(&mut self) {
        crate::tray::set_running(self.sessions.values().filter(|s| s.running).count().max(1));
        if self.awake.is_none() && crate::db::pref("keep_awake").and_then(|v| v.as_bool()).unwrap_or(true) {
            self.awake = crate::config::keep_awake();
        }
    }

    pub fn sync_keep_awake(&mut self) {
        let on = crate::db::pref("keep_awake").and_then(|v| v.as_bool()).unwrap_or(true);
        if on {
            if self.awake.is_none() {
                self.awake = crate::config::keep_awake();
            }
        } else if let Some(mut c) = self.awake.take() {
            let _ = c.kill();
            let _ = c.wait();
        }
    }

    pub fn sync_awake(&mut self) {
        crate::tray::set_running(self.sessions.values().filter(|s| s.running).count());
        if !self.sessions.values().any(|s| s.running)
            && let Some(mut c) = self.awake.take()
        {
            let _ = c.kill();
            let _ = c.wait();
        }
    }

    fn touch(&mut self, id: &str) {
        self.recent.retain(|r| r != id);
        self.recent.push(id.to_string());
        let keep = 4;
        let idle: Vec<String> = self
            .recent
            .iter()
            .rev()
            .skip(keep)
            .filter(|r| self.active.as_deref() != Some(r.as_str()) && self.sessions.get(*r).is_some_and(|s| !s.running && !s.draft && s.permission.is_none()))
            .cloned()
            .collect();
        for r in idle {
            self.sessions.remove(&r);
            self.owners.retain(|_, v| v != &r);
            self.recent.retain(|x| x != &r);
            self.shown_turns.remove(&r);
        }
        if self.dir_cache.len() > 256 {
            self.dir_cache.clear();
        }
    }

    pub fn pick_files(&mut self, cx: &mut Context<Self>) {
        let crew = self.crew.open;
        let rx = cx.prompt_for_paths(PathPromptOptions { files: true, directories: false, multiple: true, prompt: Some(crate::i18n::tr("Attach").into()) });
        cx.spawn(async move |this, cx| {
            if let Ok(Ok(Some(paths))) = rx.await {
                let _ = this.update(cx, |app, cx| {
                    let files = if crew { &mut app.crew.attachments } else { &mut app.attachments };
                    for p in paths {
                        let p = p.to_string_lossy().to_string();
                        if !files.contains(&p) {
                            files.push(p);
                        }
                    }
                    cx.notify();
                });
            }
        })
        .detach();
    }

    pub fn refresh_catalog(&mut self, cx: &mut Context<Self>) {
        if self.catalog_at.is_some_and(|t| t.elapsed().as_secs() < 60) {
            return;
        }
        self.catalog_at = Some(Instant::now());
        cx.spawn(async move |this, cx| {
            let live = cx.background_executor().spawn(async { crate::model_catalog::fetch() }).await;
            let _ = this.update(cx, |_, cx| {
                cx.set_global(live);
                cx.notify();
            });
        })
        .detach();
    }

    pub fn mention_list(&mut self) -> std::sync::Arc<Vec<String>> {
        let cwd = self.active_cwd();
        if let Some((c, list)) = &self.mention_files
            && *c == cwd
        {
            return list.clone();
        }
        let mut files: Vec<String> = crate::engine::silent_cmd("git")
            .args(["ls-files", "--cached", "--others", "--exclude-standard"])
            .current_dir(&cwd)
            .output()
            .ok()
            .filter(|o| o.status.success())
            .map(|o| String::from_utf8_lossy(&o.stdout).lines().take(20000).map(str::to_string).collect())
            .unwrap_or_default();
        if files.is_empty() {
            fn walk(root: &std::path::Path, dir: &std::path::Path, depth: usize, out: &mut Vec<String>) {
                if depth > 4 || out.len() > 5000 {
                    return;
                }
                let Ok(rd) = std::fs::read_dir(dir) else { return };
                for e in rd.flatten() {
                    let name = e.file_name().to_string_lossy().to_string();
                    if name.starts_with('.') || matches!(name.as_str(), "node_modules" | "target" | "dist" | "build") {
                        continue;
                    }
                    let p = e.path();
                    if p.is_dir() {
                        walk(root, &p, depth + 1, out);
                    } else if let Ok(rel) = p.strip_prefix(root) {
                        out.push(rel.display().to_string());
                    }
                }
            }
            walk(std::path::Path::new(&cwd), std::path::Path::new(&cwd), 0, &mut files);
        }
        let mut dirs: std::collections::BTreeSet<String> = Default::default();
        for f in &files {
            let mut p = std::path::Path::new(f).parent();
            while let Some(d) = p.filter(|d| !d.as_os_str().is_empty()) {
                dirs.insert(format!("{}/", d.display()));
                p = d.parent();
            }
        }
        files.extend(dirs);
        let list = std::sync::Arc::new(files);
        self.mention_files = Some((cwd, list.clone()));
        list
    }

    pub fn pick_mention(&mut self, rel: String, window: &mut Window, cx: &mut Context<Self>) {
        let text = self.input.read(cx).text().to_string();
        let start = text.rfind('@').unwrap_or(text.len());
        let mut kept = text[..start].to_string();
        let path = std::path::Path::new(&self.active_cwd()).join(rel.trim_end_matches('/')).display().to_string();
        if std::path::Path::new(&path).exists() {
            if !self.attachments.contains(&path) {
                self.attachments.push(path);
            }
        } else {
            kept.push_str(&format!("@{rel} "));
        }
        self.input.update(cx, |i, cx| i.set_text(kept, cx));
        window.focus(&gpui::Focusable::focus_handle(self.input.read(cx), cx), cx);
        cx.notify();
    }

    pub fn edit_message(&mut self, text: String, window: &mut Window, cx: &mut Context<Self>) {
        let text: String = text.lines().filter(|l| !l.starts_with('@')).collect::<Vec<_>>().join(" ");
        self.input.update(cx, |i, cx| i.set_text(text, cx));
        window.focus(&gpui::Focusable::focus_handle(self.input.read(cx), cx), cx);
        cx.notify();
    }

    pub fn toggle_sidebar(&mut self, cx: &mut Context<Self>) {
        self.sidebar = !self.sidebar;
        self.sidebar_anim = Some((Instant::now(), self.sidebar));
        cx.notify();
    }

    pub fn open_link(&mut self, url: String, cx: &mut Context<Self>) {
        if let Some(rel) = url.strip_prefix("vouy-file:") {
            let p = std::path::Path::new(rel);
            let full = if p.is_absolute() { p.to_path_buf() } else { std::path::Path::new(&self.cwd).join(p) };
            if full.is_file() {
                self.show_file(full.display().to_string(), cx);
                if !self.right_panel {
                    self.toggle_right_panel(cx);
                }
            } else {
                self.engine_error = Some(crate::tf!("{file} is not in this project", file = rel));
            }
            cx.notify();
            return;
        }
        if !crate::preview::supported() {
            if let Some(u) = crate::preview::normalize_url(&url) {
                crate::config::reveal(std::path::Path::new(&u));
            }
            return;
        }
        if !self.open_tabs.contains(&RightTab::Browser) {
            self.open_tabs.push(RightTab::Browser);
        }
        self.right_tab = RightTab::Browser;
        self.load_preview_url(url, cx);
        if !self.right_panel {
            self.toggle_right_panel(cx);
        }
        cx.notify();
    }

    pub fn toggle_right_panel(&mut self, cx: &mut Context<Self>) {
        self.right_panel = !self.right_panel;
        self.right_anim = Some((Instant::now(), self.right_panel));
        if self.right_panel {
            self.refresh_git(cx);
            if self.right_tab == RightTab::Files {
                let cwd = self.active_cwd();
                self.load_dir(cwd, cx);
            }
            if self.right_tab == RightTab::Browser && self.preview_loaded.is_empty()
                && let Some(u) = self.session().and_then(|s| s.detect_preview_url())
            {
                self.load_preview_url(u, cx);
            }
        }
        cx.notify();
    }

    pub fn right_panel_width(&mut self) -> Option<f32> {
        let full = self.right_width;
        match self.right_anim {
            Some((start, opening)) => {
                let t = (start.elapsed().as_secs_f32() / 0.22).min(1.);
                let e = 1. - (1. - t).powi(3);
                if t >= 1. {
                    self.right_anim = None;
                    return self.right_panel.then_some(full);
                }
                Some(full * if opening { e } else { 1. - e })
            }
            None => self.right_panel.then_some(full),
        }
    }

    pub fn open_preview(&mut self, url: Option<String>, cx: &mut Context<Self>) {
        if !self.open_tabs.contains(&RightTab::Browser) {
            self.open_tabs.push(RightTab::Browser);
        }
        self.right_tab = RightTab::Browser;
        if !self.right_panel {
            self.right_panel = true;
            self.right_anim = Some((Instant::now(), true));
        }
        let target = url.or_else(|| self.session().and_then(|s| s.detect_preview_url()));
        if let Some(u) = target {
            self.load_preview_url(u, cx);
        }
        cx.notify();
    }

    pub fn load_dir(&mut self, dir: String, cx: &mut Context<Self>) {
        if dir.is_empty() {
            return;
        }
        let d = dir.clone();
        cx.spawn(async move |this, cx| {
            let entries = cx.background_executor().spawn(async move { read_dir_entries(&d) }).await;
            let _ = this.update(cx, |app, cx| {
                app.dir_cache.insert(dir, entries);
                cx.notify();
            });
        })
        .detach();
    }

    pub fn toggle_dir(&mut self, dir: String, cx: &mut Context<Self>) {
        if !self.expanded_dirs.remove(&dir) {
            self.expanded_dirs.insert(dir.clone());
            if !self.dir_cache.contains_key(&dir) {
                self.load_dir(dir, cx);
            }
        }
        cx.notify();
    }


    pub fn load_preview_url(&mut self, raw: String, cx: &mut Context<Self>) {
        let Some(url) = crate::preview::normalize_url(&raw) else { return };
        self.preview_loaded = url.clone();
        self.preview_url.update(cx, |i, cx| i.set_text(url.clone(), cx));
        if let Some(id) = self.preview_id {
            crate::preview::load(id, &url);
        }
        cx.notify();
    }

    pub fn sync_preview(&mut self, window: &mut Window, bounds: Option<gpui::Bounds<gpui::Pixels>>, visible: bool) {
        if let Some(b) = bounds {
            self.preview_bounds = Some(b);
        }
        if visible && self.preview_id.is_none() && crate::preview::supported() {
            self.preview_id = crate::preview::create(window);
            if let Some(id) = self.preview_id {
                if self.preview_loaded.is_empty()
                    && let Some(u) = self.session().and_then(|s| s.detect_preview_url())
                {
                    self.preview_loaded = u;
                }
                if !self.preview_loaded.is_empty() {
                    crate::preview::load(id, &self.preview_loaded);
                }
            }
        }
        if let Some(id) = self.preview_id {
            crate::preview::sync_frame(id, Some(window), self.preview_bounds, visible);
            if visible {
                let st = crate::preview::state(id);
                self.preview_state = st;
                self.preview_errors = crate::preview::error_count(id);
                if self.preview_console_open {
                    self.preview_console = crate::preview::console_logs(id);
                }
            }
        }
    }

    pub fn poll_preview_inspect(&mut self, cx: &mut Context<Self>) {
        let Some(id) = self.preview_id else { return };
        if let Some(raw) = crate::preview::take_inspected(id) {
            self.preview_inspect = false;
            let info: serde_json::Value = serde_json::from_str(&raw).unwrap_or_default();
            let sel = info["selector"].as_str().unwrap_or("element");
            let txt = info["text"].as_str().unwrap_or("");
            let url = if self.preview_state.url.is_empty() { self.preview_loaded.as_str() } else { self.preview_state.url.as_str() };
            let note = if txt.is_empty() {
                format!("Inspecting `{sel}` on {url}: ")
            } else {
                format!("Inspecting `{sel}` (\"{txt}\") on {url}: ")
            };
            self.attach_preview_screenshot(cx);
            self.input.update(cx, |i, cx| {
                let cur = i.text().to_string();
                let next = if cur.trim().is_empty() { note } else { format!("{cur}\n{note}") };
                i.set_text(next, cx);
            });
            cx.notify();
        }
    }

    pub fn attach_preview_screenshot(&mut self, cx: &mut Context<Self>) {
        let Some(id) = self.preview_id else { return };
        let ts = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map(|d| d.as_millis()).unwrap_or(0);
        let path = crate::config::dir().join("cache/preview").join(format!("shot-{ts}.png"));
        cx.spawn(async move |this, cx| {
            let saved = cx
                .background_executor()
                .spawn(async move { crate::preview::snapshot(id, &path).then(|| path.to_string_lossy().to_string()) })
                .await;
            if let Some(p) = saved {
                let _ = this.update(cx, |app, cx| {
                    if !app.attachments.contains(&p) {
                        app.attachments.push(p);
                    }
                    cx.notify();
                });
            }
        })
        .detach();
    }

    pub fn folio_key(&self) -> String {
        self.active.clone().unwrap_or_else(|| {
            let cwd = self.active_cwd();
            if cwd.is_empty() { "default".into() } else { cwd }
        })
    }

    pub fn open_right_tab(&mut self, tab: RightTab, cx: &mut Context<Self>) {
        if !self.open_tabs.contains(&tab) {
            self.open_tabs.push(tab);
        }
        self.right_tab = tab;
        if !self.right_panel {
            self.right_panel = true;
            self.right_anim = Some((Instant::now(), true));
        }
        match tab {
            RightTab::Review => self.refresh_git(cx),
            RightTab::Files => {
                let cwd = self.active_cwd();
                self.load_dir(cwd, cx);
            }
            RightTab::Simulator => self.refresh_simulators(cx),
            RightTab::Folios => {
                self.folio_scope.clear();
                self.refresh_folios();
            }
            _ => {}
        }
        cx.notify();
    }

    pub fn close_right_tab(&mut self, tab: RightTab, cx: &mut Context<Self>) {
        if self.open_tabs.len() <= 1 {
            self.toggle_right_panel(cx);
            return;
        }
        self.open_tabs.retain(|t| *t != tab);
        if self.right_tab == tab {
            self.right_tab = self.open_tabs[0];
        }
        cx.notify();
    }

    pub fn refresh_simulators(&mut self, cx: &mut Context<Self>) {
        if !crate::ios_sim::available() {
            return;
        }
        cx.spawn(async move |this, cx| {
            let devs = cx.background_executor().spawn(async { crate::ios_sim::list_devices() }).await;
            let _ = this.update(cx, |app, cx| {
                app.sim_devices = devs;
                let selected_booted = app.sim_devices.iter().any(|d| Some(d.udid.as_str()) == app.sim_selected.as_deref() && d.booted);
                if !selected_booted
                    && let Some(booted) = app.sim_devices.iter().find(|d| d.booted)
                {
                    app.sim_selected = Some(booted.udid.clone());
                } else if !app.sim_devices.iter().any(|d| Some(d.udid.as_str()) == app.sim_selected.as_deref()) {
                    let saved = crate::db::pref("last_sim_udid").and_then(|v| v.as_str().map(str::to_string));
                    app.sim_selected = saved
                        .filter(|u| app.sim_devices.iter().any(|d| &d.udid == u))
                        .or_else(|| app.sim_devices.first().map(|d| d.udid.clone()));
                }
                if app.sim_devices.iter().any(|d| Some(d.udid.as_str()) == app.sim_selected.as_deref() && d.booted) {
                    app.ensure_sim_poll(cx);
                }
                cx.notify();
            });
        })
        .detach();
    }

    pub fn sim_boot_or_stop(&mut self, boot: bool, cx: &mut Context<Self>) {
        let Some(udid) = self.sim_selected.clone() else { return };
        self.sim_busy = true;
        self.sim_error = None;
        cx.notify();
        cx.spawn(async move |this, cx| {
            let res = cx
                .background_executor()
                .spawn(async move {
                    if boot {
                        crate::ios_sim::boot(&udid)
                    } else {
                        crate::ios_sim::shutdown(&udid)
                    }
                })
                .await;
            let _ = this.update(cx, |app, cx| {
                app.sim_busy = false;
                if let Err(e) = res {
                    app.sim_error = Some(e);
                } else if !boot {
                    app.sim_frame = None;
                }
                app.refresh_simulators(cx);
                cx.notify();
            });
        })
        .detach();
    }

    pub fn ensure_sim_poll(&mut self, cx: &mut Context<Self>) {
        if self.sim_polling {
            return;
        }
        self.sim_polling = true;
        cx.spawn(async move |this, cx| {
            loop {
                let state = this.update(cx, |app, _| {
                    let visible = app.right_panel && app.right_tab == RightTab::Simulator && !app.settings_open && !app.tides.open;
                    let udid = app.sim_selected.clone().filter(|u| app.sim_devices.iter().any(|d| &d.udid == u && d.booted));
                    (visible, udid)
                });
                let Ok((visible, Some(udid))) = state else {
                    let _ = this.update(cx, |app, _| app.sim_polling = false);
                    break;
                };
                if visible {
                    let u2 = udid.clone();
                    let bytes = cx.background_executor().spawn(async move { crate::ios_sim::live_frame_bytes(&u2).ok() }).await;
                    let _ = this.update(cx, |app, cx| {
                        if let Some(b) = bytes {
                            app.sim_frame = Some(Arc::new(gpui::Image::from_bytes(gpui::ImageFormat::Jpeg, b)));
                            cx.notify();
                        }
                    });
                }
                cx.background_executor().timer(Duration::from_millis(1600)).await;
            }
        })
        .detach();
    }

    pub fn open_simulator_panel(&mut self, udid: Option<String>, cx: &mut Context<Self>) {
        if !crate::ios_sim::available() {
            return;
        }
        if let Some(u) = udid {
            self.sim_selected = Some(u.clone());
            let _ = crate::db::set_pref("last_sim_udid", json!(u));
        }
        self.open_right_tab(RightTab::Simulator, cx);
    }

    pub fn refresh_folios(&mut self) {
        let key = self.folio_key();
        if self.folio_scope != key {
            self.folio_scope = key.clone();
            self.folios = crate::folios::load_all(&key);
            if !self.folios.iter().any(|f| Some(f.id.as_str()) == self.active_folio.as_deref()) {
                self.active_folio = self.folios.first().map(|f| f.id.clone());
            }
        }
    }

    pub fn refresh_git(&mut self, cx: &mut Context<Self>) {
        let cwd = self.active_cwd();
        if cwd.is_empty() {
            return;
        }
        if self.git_cwd != cwd {
            self.git_changes.clear();
            self.idea_offset=0;
        }
        self.git_cwd = cwd.clone();
        let requested=cwd.clone();
        cx.spawn(async move |this, cx| {
            let list = cx
                .background_executor()
                .spawn(async move { collect_git_changes(&cwd) })
                .await;
            let _ = this.update(cx, |app, cx| {
                if app.active_cwd() == requested && app.git_cwd == requested {
                    app.git_changes = list;
                    cx.notify();
                }
            });
        })
        .detach();
    }

    pub fn sidebar_width(&mut self) -> Option<f32> {
        let full = 260.;
        match self.sidebar_anim {
            Some((start, opening)) => {
                let t = (start.elapsed().as_secs_f32() / 0.22).min(1.);
                let e = 1. - (1. - t).powi(3);
                if t >= 1. {
                    self.sidebar_anim = None;
                    return self.sidebar.then_some(full);
                }
                Some(full * if opening { e } else { 1. - e })
            }
            None => self.sidebar.then_some(full),
        }
    }

    fn insert_thread(&mut self, id: &str, cwd: &str, title: String) {
        crate::threads::remember(cwd);
        let title = if threads::placeholder(&title) { crate::i18n::tr("New task") } else { title };
        let t = Thread { id: id.into(), title, workspace: cwd.into(), updated: threads::now_ms() };
        if let Some(p) = self.projects.iter_mut().find(|p| p.path == cwd) {
            p.threads.insert(0, t);
        } else {
            let name = std::path::Path::new(cwd).file_name().map(|n| n.to_string_lossy().to_string()).unwrap_or_default();
            self.projects.insert(0, Project { path: cwd.into(), name, threads: vec![t] });
        }
    }

    pub fn refresh_threads(&mut self) {
        let fresh = threads::load();
        if !fresh.is_empty() {
            let pending: Vec<(String, String, String)> = self
                .sessions
                .values()
                .filter(|s| !s.draft && !fresh.iter().any(|p| p.threads.iter().any(|t| t.id == s.id)))
                .map(|s| (s.id.clone(), s.cwd.clone(), s.title.clone().unwrap_or_default()))
                .collect();
            self.projects = fresh;
            for (id, cwd, title) in pending {
                self.insert_thread(&id, &cwd, title);
            }
        }
        for p in &mut self.projects {
            for t in &mut p.threads {
                if let Some(s) = self.sessions.get(&t.id)
                    && let Some(title) = &s.title
                    && !threads::placeholder(title)
                {
                    t.title = title.clone();
                }
            }
        }
    }

    pub fn fork_thread(&mut self, id: String, cx: &mut Context<Self>) {
        let before: std::collections::HashSet<String> = self.projects.iter().flat_map(|p| p.threads.iter().map(|t| t.id.clone())).collect();
        let cwd = self.projects.iter().find(|p| p.threads.iter().any(|t| t.id == id)).map(|p| p.path.clone()).unwrap_or_else(|| self.cwd.clone());
        cx.spawn(async move |this, cx| {
            let dir = cwd.clone();
            let res = cx
                .background_executor()
                .spawn(async move {
                    let out = crate::engine::command().args(["session", "fork", &id]).current_dir(&dir).stdin(std::process::Stdio::null()).output().map_err(|e| e.to_string())?;
                    if out.status.success() { Ok(()) } else { Err(String::from_utf8_lossy(&out.stderr).trim().to_string()) }
                })
                .await;
            let _ = this.update(cx, |app, cx| {
                match res {
                    Ok(()) => {
                        app.refresh_threads();
                        let fresh = app.projects.iter().flat_map(|p| p.threads.iter()).filter(|t| !before.contains(&t.id)).max_by_key(|t| t.updated).cloned();
                        match fresh {
                            Some(t) => app.open(&t, cx),
                            None => app.engine_error = Some(crate::i18n::tr("Could not fork this chat")),
                        }
                    }
                    Err(e) => app.engine_error = Some(if e.is_empty() { crate::i18n::tr("Could not fork this chat") } else { e }),
                }
                cx.notify();
            });
        })
        .detach();
    }

    pub fn toggle_archive(&mut self, id: String, cx: &mut Context<Self>) {
        let archive = !self.archived.contains(&id);
        crate::threads::set_archived(&id, archive);
        if archive {
            self.archived.insert(id);
        } else {
            self.archived.remove(&id);
        }
        cx.notify();
    }

    pub fn delete_thread(&mut self, id: String, cx: &mut Context<Self>) {
        self.menu = None;
        if let Err(e) = crate::threads::delete(&id) {
            self.engine_error = Some(e);
        }
        if let Some(s) = self.sessions.remove(&id) {
            s.engine.notify("session/cancel", json!({"sessionId": s.id}));
        }
        for p in &mut self.projects {
            p.threads.retain(|t| t.id != id);
        }
        if self.active.as_deref() == Some(id.as_str()) {
            self.active = None;
            self.new_thread(cx);
        }
        cx.notify();
    }

    pub fn hide_project(&mut self, path: String, cx: &mut Context<Self>) {
        self.menu = None;
        crate::threads::set_hidden(&path, true);
        self.projects.retain(|p| p.path != path);
        cx.notify();
    }

    pub fn toggle_pin(&mut self, path: String, cx: &mut Context<Self>) {
        self.menu = None;
        let _ = crate::db::set_project_pinned(&path, !crate::db::project_pinned(&path));
        self.refresh_threads();
        cx.notify();
    }

    pub fn cancel(&mut self, cx: &mut Context<Self>) {
        crate::computer::hide_overlay();
        if let Some(s) = self.active.as_ref().and_then(|id| self.sessions.get_mut(id)) {
            s.queue.clear();
            // A computer use step waiting for the user is declined, not left
            // up to be approved after the stop.
            crate::computer::decline_local_confirms(&s.id, &mut s.permission);
            s.engine.notify("session/cancel", json!({"sessionId": s.id}));
        }
        cx.notify();
    }

    fn typed_setting(&mut self, text: &str, cx: &mut Context<Self>) -> bool {
        let Some((cmd, arg)) = text.strip_prefix('/').and_then(|t| t.split_once(' ')) else { return false };
        let arg = arg.trim();
        let category = match cmd {
            "model" => "model",
            "effort" => "thought_level",
            "permissions" | "mode" => "mode",
            "fast" => "fast",
            _ => return false,
        };
        let opt = if category == "fast" {
            self.session().and_then(|s| s.config.iter().find(|c| c.id.contains("fast") || c.name.to_lowercase().contains("fast")).cloned())
        } else {
            self.config(category).cloned()
        };
        let Some(opt) = opt else { return false };
        let Some(value) = pick_choice(&opt.options, arg) else {
            self.engine_error = Some(crate::tf!("No {setting} matches \"{value}\"", setting = opt.name.to_lowercase(), value = arg));
            self.input.update(cx, |i, cx| i.clear(cx));
            cx.notify();
            return true;
        };
        self.input.update(cx, |i, cx| i.clear(cx));
        if category == "model" {
            self.set_model_effort(value, None, cx);
        } else {
            self.set_config(opt.id.clone(), value, cx);
        }
        true
    }

    pub fn set_config(&mut self, config_id: String, value: String, cx: &mut Context<Self>) {
        self.menu = None;
        let Some(s) = self.active.as_ref().and_then(|id| self.sessions.get_mut(id)) else { return };
        if let Some(c) = s.config.iter_mut().find(|c| c.id == config_id) {
            c.current = value.clone();
            if c.category == "model" {
                let _ = crate::db::set_pref("last_model", json!(value));
                crate::config::set_default_model(&value);
            } else if c.category != "thought_level" {
                let _ = crate::db::set_pref(&format!("last_cfg_{config_id}"), json!(value));
            }
        }
        self.last_config = s.config.clone();
        let engine = s.engine.clone();
        let sid = s.id.clone();
        cx.spawn(async move |this, cx| {
            let res = engine.request("session/set_config_option", json!({"sessionId": sid, "configId": config_id, "value": value})).await;
            let _ = this.update(cx, |app, cx| {
                if let (Ok(v), Some(s)) = (res, app.sessions.get_mut(&sid))
                    && let Some(list) = v["configOptions"].as_array().filter(|l| !l.is_empty())
                {
                    s.config = list.iter().map(ConfigOption::parse).collect();
                    app.last_config = s.config.clone();
                }
                cx.notify();
            });
        })
        .detach();
        cx.notify();
    }

    pub fn set_model_effort(&mut self, model: String, effort: Option<String>, cx: &mut Context<Self>) {
        self.menu = None;
        self.hover_model = None;
        if self.crew.open
            && let Some(sel) = self.crew.selected.clone()
            && let Some(bot) = self.crew.bots.iter_mut().find(|b| b.id == sel)
        {
            bot.model = Some(model.clone());
            let _ = crate::crew::save_bots(&self.crew.bots);
            cx.notify();
            return;
        }
        if self.glide.open {
            self.glide.selected_model = model.clone();
            if let Some(ref eff) = effort {
                self.glide.thinking_mode = !matches!(eff.as_str(), "instant" | "low" | "none" | "minimal");
            }
            cx.notify();
            return;
        }
        let Some(s) = self.active.as_ref().and_then(|id| self.sessions.get_mut(id)) else { return };
        let model_config_id = s.config.iter().find(|c| c.category == "model").map(|c| c.id.clone());
        let old_model = s.config.iter().find(|c| c.category == "model").map(|c| c.current.clone());
        let engine = s.engine.clone();
        let sid = s.id.clone();
        for c in s.config.iter_mut() {
            if c.category == "model" {
                c.current = model.clone();
            }
        }
        s.usage = None;
        self.last_config = s.config.clone();
        cx.notify();
        let Some(model_config_id) = model_config_id else { return };
        cx.spawn(async move |this, cx| {
            let model_result = engine
                .request("session/set_config_option", json!({"sessionId": sid, "configId": model_config_id, "value": model}))
                .await;
            let final_result = model_result;
            let _ = this.update(cx, |app, cx| {
                match final_result {
                    Ok(value) => {
                        let _ = crate::db::set_pref("last_model", json!(model));

                        crate::config::set_default_model(&model);
                        if let (Some(session), Some(options)) = (app.sessions.get_mut(&sid), value["configOptions"].as_array().filter(|options| !options.is_empty())) {
                            session.config = options.iter().map(ConfigOption::parse).collect();
                            if app.active.as_deref() == Some(&sid) {
                                app.last_config = session.config.clone();
                            }
                        }
                    }
                    Err(error) => {
                        if let Some(session) = app.sessions.get_mut(&sid) {
                            for config in &mut session.config {
                                if config.category == "model"
                                    && let Some(value) = &old_model
                                {
                                    config.current = value.clone();
                                }
                            }
                            if app.active.as_deref() == Some(&sid) {
                                app.last_config = session.config.clone();
                            }
                        }
                        app.engine_error = Some(error);
                    }
                }
                cx.notify();
            });
        })
        .detach();
    }

    pub fn answer(&mut self, option: Option<String>, cx: &mut Context<Self>) {
        let Some(s) = self.active.as_ref().and_then(|id| self.sessions.get_mut(id)) else { return };
        if let Some(p) = s.permission.take() {
            // A computer use step the app itself asked about.
            if let Some(key) = crate::computer::local_confirm_key(&p.rpc_id) {
                crate::computer::answer_local_confirm(key, option.as_deref() == Some("allow"));
                cx.notify();
                return;
            }
            let outcome = match option {
                Some(id) => json!({"outcome": {"outcome": "selected", "optionId": id}}),
                None => json!({"outcome": {"outcome": "cancelled"}}),
            };
            p.engine.respond(p.rpc_id, outcome);
        }
        cx.notify();
    }

    fn incoming(&mut self, key: u64, msg: Incoming, cx: &mut Context<Self>) {
        let owner = self.owners.get(&key).cloned();
        match msg {
            Incoming::Notification { method, params } => {
                if method == "session/update" {
                    let sid = params["sessionId"].as_str().map(str::to_string).or(owner);
                    if let Some(s) = sid.and_then(|id| self.sessions.get_mut(&id)) {
                        let before = s.title.clone();
                        let update_kind = params["update"]["sessionUpdate"].as_str().unwrap_or_default();
                        let update_status = params["update"]["status"].as_str().unwrap_or_default();
                        s.apply(&params["update"]);
                        if s.title.as_deref().is_some_and(threads::placeholder) { s.title = before.clone(); }
                        if s.title != before {
                            let (id, title) = (s.id.clone(), s.title.clone().unwrap_or_default());
                            for p in &mut self.projects {
                                if let Some(t) = p.threads.iter_mut().find(|t| t.id == id) {
                                    t.title = title.clone();
                                }
                            }
                        }
                        if self.active.as_deref() == Some(s.id.as_str()) {
                            if s.running {
                                self.scroll.scroll_to_bottom();
                            }
                            if update_kind == "tool_call_update" && matches!(update_status, "completed" | "failed") {
                                self.refresh_git(cx);
                            }
                        }
                    }
                }
            }
            Incoming::Request { id, method, params } => {
                let sid = params["sessionId"].as_str().map(str::to_string).or(owner);
                let Some(s) = sid.and_then(|sid| self.sessions.get_mut(&sid)) else { return };
                if method == "session/request_permission" {
                    let tc = &params["toolCall"];
                    let call = crate::session::ToolCall {
                        id: String::new(),
                        name: tc["name"].as_str().unwrap_or_default().into(),
                        title: tc["title"].as_str().unwrap_or("Tool").into(),
                        kind: tc["kind"].as_str().unwrap_or("other").into(),
                        status: String::new(),
                        input: tc["rawInput"].clone(),
                        output: String::new(),
                        diffs: vec![],
                        locations: vec![],
                    };
                    // A computer use prompt still up is declined first, so
                    // its waiting call is answered, not orphaned.
                    if let Some(key) = s.permission.as_ref().and_then(|p| crate::computer::local_confirm_key(&p.rpc_id)) {
                        s.permission = None;
                        crate::computer::answer_local_confirm(key, false);
                    }
                    s.permission = Some(Permission {
                        rpc_id: id,
                        engine: s.engine.clone(),
                        title: call.title.clone(),
                        kind: call.kind.clone(),
                        subject: call.subject(),
                        options: params["options"]
                            .as_array()
                            .into_iter()
                            .flatten()
                            .map(|o| (o["optionId"].as_str().unwrap_or_default().into(), o["name"].as_str().unwrap_or_default().into(), o["kind"].as_str().unwrap_or_default().into()))
                            .collect(),
                        question: tc["_meta"]["vouy"]["question"].as_bool().unwrap_or(false),
                    });
                    let question = tc["_meta"]["vouy"]["question"].as_bool().unwrap_or(false);
                    let title = s.title.clone();
                    if cx.active_window().is_none() && crate::config::notifications() {
                        crate::config::notify(&crate::i18n::tr(if question { "Vouy has a question" } else { "Vouy needs your OK" }), &title.unwrap_or_else(|| crate::i18n::tr("Task")));
                    }
                    self.answer_input.update(cx, |i, cx| i.clear(cx));
                    self.scroll.scroll_to_bottom();
                    if crate::db::pref("sound").and_then(|v| v.as_bool()).unwrap_or(true) {
                        crate::config::play_attention_sound();
                    }
                } else if method == "libvouy/tool_call" && params["name"].as_str() == Some("todo") {
                    let entries: Vec<crate::session::PlanEntry> = params["input"]["items"].as_array().into_iter().flatten().map(|e| crate::session::PlanEntry { content: e["content"].as_str().unwrap_or_default().to_string(), status: e["status"].as_str().unwrap_or("pending").to_string() }).filter(|e| !e.content.is_empty()).collect();
                    s.set_plan(entries);
                    s.engine.respond(id, json!({"content": "Checklist updated."}));
                    cx.notify();
                } else if method == "libvouy/tool_call" && params["name"].as_str() == Some("browser_inspect") {
                    let engine = s.engine.clone();
                    if let Some(u) = params["input"]["url"].as_str().filter(|u| !u.trim().is_empty()) {
                        self.open_preview(Some(u.to_string()), cx);
                    }
                    if let Some(pid) = self.preview_id {
                        let st = crate::preview::state(pid);
                        let logs = crate::view_right::inspection_logs(&crate::preview::console_logs(pid));
                        let errs = crate::preview::error_count(pid);
                        let url = if st.url.is_empty() { self.preview_loaded.clone() } else { st.url };
                        cx.background_executor()
                            .spawn(async move {
                                let dom = crate::preview::dom_summary(pid);
                                let reply = json!({"url": url, "loading": st.loading, "errorCount": errs, "console": logs, "dom": serde_json::from_str::<serde_json::Value>(&dom).unwrap_or(json!(dom))}).to_string();
                                engine.respond(id, json!({"content": reply}));
                            })
                            .detach();
                    } else {
                        engine.respond(id, json!({"content": "No built-in browser preview is open yet. Pass a url parameter to open one."}));
                    }
                    cx.notify();
                } else if method == "libvouy/tool_call" && params["name"].as_str() == Some("browser_screenshot") {
                    let engine = s.engine.clone();
                    if let Some(pid) = self.preview_id {
                        let errs = crate::preview::error_count(pid);
                        let url = if self.preview_state.url.is_empty() { self.preview_loaded.clone() } else { self.preview_state.url.clone() };
                        let ts = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map(|d| d.as_millis()).unwrap_or(0);
                        let path = crate::config::dir().join("cache/preview").join(format!("shot-{ts}.png"));
                        cx.background_executor()
                            .spawn(async move {
                                let reply = if crate::preview::snapshot(pid, &path) {
                                    json!({"path": path.to_string_lossy(), "url": url, "errorCount": errs}).to_string()
                                } else {
                                    "Could not capture browser screenshot.".to_string()
                                };
                                engine.respond(id, json!({"content": reply}));
                            })
                            .detach();
                    } else {
                        engine.respond(id, json!({"content": "No built-in browser preview is open to screenshot."}));
                    }
                    cx.notify();
                } else if method == "libvouy/tool_call" && params["name"].as_str() == Some("folio") {
                    let engine = s.engine.clone();
                    let scope = s.id.clone();
                    let action = params["input"]["action"].as_str().unwrap_or("list");
                    let reply = match action {
                        "create" | "update" => {
                            let fid = params["input"]["id"].as_str();
                            let title = params["input"]["title"].as_str().unwrap_or("Untitled");
                            let kind = params["input"]["kind"].as_str().unwrap_or("markdown");
                            let content = params["input"]["content"].as_str().unwrap_or("");
                            match crate::folios::upsert(&scope, fid, title, kind, content) {
                                Ok(f) => {
                                    self.folio_scope = scope.clone();
                                    self.folios = crate::folios::load_all(&scope);
                                    self.active_folio = Some(f.id.clone());
                                    self.folio_editing = false;
                                    self.folio_slide = 0;
                                    if !self.open_tabs.contains(&RightTab::Folios) {
                                        self.open_tabs.push(RightTab::Folios);
                                    }
                                    self.right_tab = RightTab::Folios;
                                    if !self.right_panel {
                                        self.right_panel = true;
                                        self.right_anim = Some((Instant::now(), true));
                                    }
                                    format!("Folio '{}' saved (id: {}).", f.title, f.id)
                                }
                                Err(e) => format!("Failed to save folio: {e}"),
                            }
                        }
                        "delete" => {
                            let fid = params["input"]["id"].as_str().unwrap_or("");
                            crate::folios::remove(&scope, fid);
                            self.folio_scope = scope.clone();
                            self.folios = crate::folios::load_all(&scope);
                            if self.active_folio.as_deref() == Some(fid) {
                                self.active_folio = self.folios.first().map(|f| f.id.clone());
                            }
                            format!("Deleted folio '{fid}'.")
                        }
                        _ => {
                            let list = crate::folios::load_all(&scope);
                            let summary: Vec<serde_json::Value> = list.iter().map(|f| json!({"id": f.id, "title": f.title, "kind": f.kind})).collect();
                            json!(summary).to_string()
                        }
                    };
                    engine.respond(id, json!({"content": reply}));
                    cx.notify();
                } else if method == "libvouy/tool_call" && params["name"].as_str() == Some("team_ask") {
                    let engine = s.engine.clone();
                    let prompt = params["input"]["prompt"].as_str().unwrap_or("").to_string();
                    let models: Vec<String> = params["input"]["models"].as_array().into_iter().flatten().filter_map(|v| v.as_str().map(str::to_string)).collect();
                    cx.background_executor()
                        .spawn(async move {
                            let reply = crate::team::ask(&prompt, &models);
                            engine.respond(id, json!({"content": reply}));
                        })
                        .detach();
                } else if method == "libvouy/tool_call" && params["name"].as_str() == Some("crew_delegate") {
                    let engine = s.engine.clone();
                    let input = params["input"].clone();
                    let cwd = s.cwd.clone();
                    cx.background_executor()
                        .spawn(async move {
                            let reply = crate::crew::delegate_tool(&input, &cwd).unwrap_or_else(|e| format!("Crew delegation error: {e}"));
                            engine.respond(id, json!({"content": reply}));
                        })
                        .detach();
                } else if method == "libvouy/tool_call" && params["name"].as_str() == Some("memory_manage") {
                    let engine = s.engine.clone();
                    let input = params["input"].clone();
                    let cwd = s.cwd.clone();
                    cx.background_executor()
                        .spawn(async move {
                            let reply = crate::memory::run_tool(&input, &cwd).unwrap_or_else(|e| format!("Memory error: {e}"));
                            engine.respond(id, json!({"content": reply}));
                        })
                        .detach();
                } else if method == "libvouy/tool_call" && params["name"].as_str() == Some("media_generate") {
                    let engine = s.engine.clone();
                    let mut input = params["input"].clone();
                    if input["modality"] == "image" && input["model"].as_str().is_none_or(|m| m.trim().is_empty())
                        && let Some(active) = s.config.iter().find(|c| c.category == "model" || c.id == "model")
                        && let Some((provider, model)) = active.current.split_once('/')
                        && matches!(provider, "openrouter" | "openai" | "xai" | "grok")
                        && crate::multimodal::detect_capabilities(model).native_image_gen
                    {
                        input["model"] = json!(active.current);
                    }
                    let cwd = s.cwd.clone();
                    cx.background_executor()
                        .spawn(async move {
                            let reply = crate::multimodal::run_media_tool(&input, &cwd).unwrap_or_else(|e| format!("Media tool error: {e}"));
                            engine.respond(id, json!({"content": reply}));
                        })
                        .detach();
                } else if method == "libvouy/tool_call" && params["name"].as_str() == Some("document_create") {
                    let engine = s.engine.clone();
                    let input = params["input"].clone();
                    let cwd = s.cwd.clone();
                    cx.background_executor()
                        .spawn(async move {
                            let reply = crate::multimodal::run_document_tool(&input, &cwd).unwrap_or_else(|e| format!("Document tool error: {e}"));
                            engine.respond(id, json!({"content": reply}));
                        })
                        .detach();
                } else if method == "libvouy/tool_call" && params["name"].as_str() == Some("computer_use") {
                    let engine = s.engine.clone();
                    let sid = s.id.clone();
                    let action = params["input"]["action"].as_str().unwrap_or("").to_string();
                    let input = params["input"].clone();
                    // Destructive steps wait for the user's OK in the permission prompt.
                    self.computer_use_call(sid, engine, id, action, input, cx);
                } else if method == "libvouy/tool_call" && params["name"].as_str() == Some("bg_task") {
                    let engine = s.engine.clone();
                    let action = params["input"]["action"].as_str().unwrap_or("list").to_string();
                    let input = params["input"].clone();
                    let cwd = s.cwd.clone();
                    cx.background_executor()
                        .spawn(async move {
                            let reply = crate::bg_task::run_tool(&action, &input, &cwd);
                            engine.respond(id, json!({"content": reply}));
                        })
                        .detach();
                } else if method == "libvouy/tool_call" && params["name"].as_str() == Some("imessage_send") {
                    let engine = s.engine.clone();
                    let input = params["input"].clone();
                    cx.background_executor()
                        .spawn(async move {
                            let reply = crate::imessage_bridge::run_imessage_tool(&input);
                            engine.respond(id, json!({"content": reply}));
                        })
                        .detach();
                } else if method == "libvouy/tool_call" && params["name"].as_str() == Some("email_send") {
                    let engine = s.engine.clone();
                    let subject = params["input"]["subject"].as_str().unwrap_or("Vouy").to_string();
                    let body = params["input"]["message"].as_str().unwrap_or("").to_string();
                    cx.background_executor()
                        .spawn(async move {
                            let reply = match crate::config::email_all(&subject, &body) {
                                Ok(n) => format!("Sent to {n} address(es)."),
                                Err(e) => e,
                            };
                            engine.respond(id, json!({"content": reply}));
                        })
                        .detach();
                } else if method == "libvouy/tool_call" && params["name"].as_str() == Some("voice_call") {
                    let engine = s.engine.clone();
                    let input = params["input"].clone();
                    cx.background_executor()
                        .spawn(async move {
                            let reply = crate::imessage_bridge::run_voice_tool(&input);
                            engine.respond(id, json!({"content": reply}));
                        })
                        .detach();
                } else if method == "libvouy/tool_call" && params["name"].as_str() == Some("ios_simulator") {
                    let engine = s.engine.clone();
                    let action = params["input"]["action"].as_str().unwrap_or("list").to_string();
                    let input = params["input"].clone();
                    cx.spawn(async move |this, cx| {
                        let (reply, udid) = cx.background_executor().spawn(async move { crate::ios_sim::run_tool(&action, &input) }).await;
                        if let Some(u) = udid {
                            let _ = this.update(cx, |app, cx| app.open_simulator_panel(Some(u), cx));
                        }
                        engine.respond(id, json!({"content": reply}));
                    })
                    .detach();
                } else {
                    s.engine.respond_error(id);
                }
            }
            Incoming::Exited(tail) => {
                if let Some(id) = &owner {
                    // The engine is gone: its computer use lets go of the input lease.
                    crate::computer::release_lease(id);
                }
                if let Some(s) = owner.and_then(|id| self.sessions.get_mut(&id))
                    && s.running
                {
                    s.running = false;
                    s.recovery = None;
                    crate::computer::hide_overlay();
                    let sid = s.id.clone();
                    crate::computer::decline_local_confirms(&sid, &mut s.permission);
                    if let Some(st) = s.started {
                        let u = s.turn_user;
                        s.turn_secs.insert(u, st.elapsed().as_secs());
                        let ord = s.items[..u.min(s.items.len())].iter().filter(|i| matches!(i, Item::User { .. })).count();
                        crate::session::save_turn_secs(&s.id, ord, st.elapsed().as_secs());
                    }
                    s.close_thoughts();
                    s.items.push(Item::Error(if tail.is_empty() { "Session disconnected. Send again to reconnect.".into() } else { tail }));
                }
            }
        }
        cx.notify();
    }
}

impl Drop for VouyApp {
    fn drop(&mut self) {
        crate::computer::shutdown();
        crate::remote_server::stop_tunnel();
        crate::remote_server::stop_local_background();
        if let Some(mut awake) = self.awake.take() {
            let _ = awake.kill();
            let _ = awake.wait();
        }
        if let Some(id) = self.preview_id.take() {
            crate::preview::destroy(id);
        }
    }
}

fn read_dir_entries(dir: &str) -> Vec<(String, bool)> {
    let Ok(rd) = std::fs::read_dir(dir) else { return vec![] };
    let mut dirs = vec![];
    let mut files = vec![];
    for entry in rd.flatten() {
        let name = entry.file_name().to_string_lossy().to_string();
        if matches!(name.as_str(), ".git" | "node_modules" | "target" | ".zig-cache" | "zig-out" | ".next" | ".DS_Store") {
            continue;
        }
        let is_dir = entry.file_type().map(|t| t.is_dir()).unwrap_or(false);
        if is_dir {
            dirs.push((name, true));
        } else {
            files.push((name, false));
        }
    }
    dirs.sort_by(|a, b| a.0.to_lowercase().cmp(&b.0.to_lowercase()));
    files.sort_by(|a, b| a.0.to_lowercase().cmp(&b.0.to_lowercase()));
    dirs.extend(files);
    dirs
}

fn has_git_dir(cwd: &str) -> bool {
    let mut cur = Some(std::path::Path::new(cwd));
    while let Some(dir) = cur {
        if dir.join(".git").exists() {
            return true;
        }
        cur = dir.parent();
    }
    false
}

fn collect_git_changes(cwd: &str) -> Vec<GitChange> {
    if cwd.trim().is_empty() || !has_git_dir(cwd) {
        return vec![];
    }
    let Ok(st) = crate::engine::silent_cmd("git").args(["--no-optional-locks", "-C", cwd, "-c", "status.relativePaths=true", "-c", "color.status=false", "status", "--short", "--", "."]).output() else {
        return vec![];
    };
    if !st.status.success() || st.stdout.is_empty() {
        return vec![];
    }
    let mut numstat: std::collections::HashMap<String, (usize, usize)> = Default::default();
    for args in [vec!["-C", cwd, "diff", "--relative", "--numstat", "--", "."], vec!["-C", cwd, "diff", "--relative", "--cached", "--numstat", "--", "."]] {
        if let Ok(ns) = crate::engine::silent_cmd("git").args(args).output()
            && ns.status.success()
        {
            for line in String::from_utf8_lossy(&ns.stdout).lines() {
                let mut parts = line.split('\t');
                let (Some(a), Some(d), Some(p)) = (parts.next(), parts.next(), parts.next()) else { continue };
                let adds = a.parse::<usize>().unwrap_or(0);
                let dels = d.parse::<usize>().unwrap_or(0);
                let e = numstat.entry(p.to_string()).or_default();
                e.0 += adds;
                e.1 += dels;
            }
        }
    }
    let mut diffs_by_path: std::collections::HashMap<String, Vec<String>> = Default::default();
    if let Ok(d_out) = crate::engine::silent_cmd("git").args(["-C", cwd, "diff", "--relative", "HEAD", "--", "."]).output()
        && d_out.status.success()
    {
        let mut current_path: Option<String> = None;
        for line in String::from_utf8_lossy(&d_out.stdout).lines() {
            if let Some(rest) = line.strip_prefix("diff --git ") {
                current_path = rest.split(" b/").nth(1).map(str::to_string);
            } else if let Some(ref p) = current_path
                && ((line.starts_with('+') && !line.starts_with("+++"))
                    || (line.starts_with('-') && !line.starts_with("---"))
                    || line.starts_with("@@"))
            {
                let slot = diffs_by_path.entry(p.clone()).or_default();
                if slot.len() < 120 {
                    slot.push(line.to_string());
                }
            }
        }
    }
    let mut out = vec![];
    for line in String::from_utf8_lossy(&st.stdout).lines().take(120) {
        if line.len() < 4 {
            continue;
        }
        let code = line[..2].trim().to_string();
        let raw_path = line[3..].trim();
        let path = raw_path.rsplit(" -> ").next().unwrap_or(raw_path).trim_matches('"').to_string();
        let (mut adds, dels) = numstat.get(&path).copied().unwrap_or((0, 0));
        let mut diff = String::new();
        if code == "??" {
            let full = std::path::Path::new(cwd).join(&path);
            if full.symlink_metadata().is_ok_and(|m|m.is_file() && m.len()<64_000)
                && let Ok(text) = std::fs::read_to_string(&full)
            {
                adds = text.lines().count();
                diff = text.lines().take(120).map(|l| format!("+{l}")).collect::<Vec<_>>().join("\n");
            }
        } else if let Some(lines) = diffs_by_path.remove(&path) {
            diff = lines.join("\n");
        }
        out.push(GitChange { path, status: code, adds, dels, diff });
    }
    out
}

#[derive(Clone, Debug, PartialEq)]
pub enum Place {
    Thread(String),
    Home,
    Settings(crate::view_settings::Section),
}

pub fn remembered_choices(config: &mut [ConfigOption]) -> Vec<(String, String)> {
    let mut out = vec![];
    for c in config.iter_mut() {
        let key = match c.category.as_str() {
            "model" => "last_model".to_string(),
            "thought_level" => continue,
            _ => format!("last_cfg_{}", c.id),
        };
        let Some(want) = crate::db::pref(&key).and_then(|v| v.as_str().map(str::to_string)) else { continue };
        if want != c.current && c.options.iter().any(|o| o.value == want) {
            c.current = want.clone();
            out.push((c.id.clone(), want));
        }
    }
    if let Some(i) = out.iter().position(|(id, _)| config.iter().any(|c| c.category == "model" && &c.id == id)) {
        let m = out.remove(i);
        out.insert(0, m);
    }
    out
}

pub fn pick_choice(options: &[crate::session::Choice], arg: &str) -> Option<String> {
    let a = arg.to_lowercase();
    let a = match a.as_str() {
        "on" | "yes" | "true" => "on".to_string(),
        "off" | "no" | "false" => "off".to_string(),
        _ => a,
    };
    let exact = options.iter().find(|c| c.value.to_lowercase() == a || c.name.to_lowercase() == a);
    let loose = || {
        options.iter().find(|c| {
            let v = c.value.to_lowercase();
            let n = c.name.to_lowercase();
            v.ends_with(&format!("/{a}")) || (a == "on" && (v == "true" || n.contains("on"))) || (a == "off" && (v == "false" || n.contains("off"))) || v.contains(&a) || n.contains(&a)
        })
    };
    exact.or_else(loose).map(|c| c.value.clone())
}

#[cfg(test)]
mod typed_tests {
    use crate::session::Choice;

    fn c(v: &str, n: &str) -> Choice {
        Choice { value: v.into(), name: n.into(), group: None, efforts: None }
    }

    #[test]
    fn picks_choices_from_typed_words() {
        let models = [c("openrouter/qwen/qwen3-coder:free", "Qwen3 Coder (free)"), c("codex/gpt-6", "GPT-6")];
        assert_eq!(super::pick_choice(&models, "gpt-6").as_deref(), Some("codex/gpt-6"));
        assert_eq!(super::pick_choice(&models, "qwen3").as_deref(), Some("openrouter/qwen/qwen3-coder:free"));
        let fast = [c("false", "Off"), c("true", "On")];
        assert_eq!(super::pick_choice(&fast, "on").as_deref(), Some("true"));
        assert_eq!(super::pick_choice(&fast, "off").as_deref(), Some("false"));
        assert_eq!(super::pick_choice(&models, "nothing"), None);
    }
}

#[cfg(test)]
mod composer_tests {
    use super::{ComposerChrome, composer_chrome};

    #[test]
    fn only_changes_in_composer_controls_need_window_refresh() {
        assert_eq!(composer_chrome("hello"), composer_chrome("hello world"));
        assert_ne!(composer_chrome(""), composer_chrome("h"));
        assert_eq!(composer_chrome("/OPEN"), ComposerChrome::Slash("open".into()));
        assert_eq!(composer_chrome("read @SRC"), ComposerChrome::Mention("src".into()));
        assert_eq!(composer_chrome("/open file"), ComposerChrome::Text);
        assert_eq!(composer_chrome("email@example.com"), ComposerChrome::Text);
    }
}
