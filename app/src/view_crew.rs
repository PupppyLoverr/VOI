use std::sync::Arc;
use std::sync::atomic::{AtomicBool, Ordering};

use gpui::{
    AnyElement, AppContext, Context, Entity, FontWeight, IntoElement, ParentElement, SharedString,
    Styled, Subscription, div, prelude::*, px,
};

use crate::app::VouyApp;
use crate::crew::{self, BotProfile, CrewMessage, CrewStreamEvent};
use crate::i18n::tr;
use crate::markdown;
use crate::theme::Theme;
use crate::ui::text_input::{InputEvent, TextInput};
use crate::ui::{appear, button, field, icon, icon_button, working_indicator};

const CREW_COLORS: [(u32, &str); 8] = [
    (0x000000, "Neutral"),
    (0x3B82F6, "Blue"),
    (0x6366F1, "Indigo"),
    (0xA855F7, "Purple"),
    (0xEC4899, "Pink"),
    (0xF97316, "Orange"),
    (0xEAB308, "Gold"),
    (0x14B8A6, "Teal"),
];

pub struct CrewState {
    pub open: bool,
    pub inspector_open: bool,
    pub bots: Vec<BotProfile>,
    pub selected: Option<String>,
    pub messages: Vec<CrewMessage>,
    pub visible_messages: usize,
    pub busy: bool,
    pub attachments: Vec<String>,
    pub queue: std::collections::VecDeque<(BotProfile, String, Vec<String>)>,
    pub stream_text: String,
    pub queue_paused: bool,
    pub stream_tools: Vec<(String, String, bool)>,
    pub cancel_flag: Option<Arc<AtomicBool>>,
    pub creating: bool,
    pub pick_avatar: usize,
    pub pick_color: u32,
    pub pick_instance: Option<String>,
    pub search: Entity<TextInput>,
    pub input: Entity<TextInput>,
    pub new_name: Entity<TextInput>,
    pub new_role: Entity<TextInput>,
    pub new_persona: Entity<TextInput>,
    pub edit_name: Entity<TextInput>,
    pub edit_role: Entity<TextInput>,
    pub edit_persona: Entity<TextInput>,
    pub edit_tag: Entity<TextInput>,
    /// Desktop section: the app a teammate keeps to.
    pub edit_glide_app: Entity<TextInput>,
    /// Paired host names for the place row, read when the inspector opens.
    pub glide_hosts: Vec<String>,
    /// On-device voice is installed (read when the inspector opens).
    pub voice_ready: bool,
}

impl CrewState {
    pub fn new(cx: &mut Context<VouyApp>) -> (Self, Vec<Subscription>) {
        let search = cx.new(|cx| TextInput::new("Search", cx).translated());
        let input = cx.new(|cx| TextInput::new("Message your mate...", cx).translated().multiline());
        let new_name = cx.new(|cx| TextInput::new("Name (e.g. Alex, Design mate)", cx).translated());
        let new_role = cx.new(|cx| TextInput::new("Role (e.g. Frontend, Research, QA)", cx).translated());
        let new_persona = cx.new(|cx| TextInput::new("How they work and talk with you", cx).translated());
        let edit_name = cx.new(|cx| TextInput::new("Name", cx).translated());
        let edit_role = cx.new(|cx| TextInput::new("Role", cx).translated());
        let edit_persona = cx.new(|cx| TextInput::new("Personality & instructions", cx).translated());
        let edit_tag = cx.new(|cx| TextInput::new("Add tag...", cx).translated());
        let edit_glide_app = cx.new(|cx| TextInput::new("Any app", cx).translated());
        let mut subs = vec![
            cx.subscribe(&input, |this, _, ev: &InputEvent, cx| match ev {
                InputEvent::Submit(_) => this.send_crew_message(cx),
                InputEvent::PastedImage(path) => {
                    this.crew.attachments.push(path.to_string_lossy().into_owned());
                    cx.notify();
                }
                _ => cx.notify(),
            }),
            cx.subscribe(&edit_tag, |this, _, ev: &InputEvent, cx| match ev {
                InputEvent::Submit(_) => this.add_crew_tag(cx),
                _ => cx.notify(),
            }),
            cx.subscribe(&edit_glide_app, |this, _, ev: &InputEvent, cx| match ev {
                InputEvent::Submit(_) => this.save_crew_glide_app(cx),
                _ => cx.notify(),
            }),
        ];
        for e in [&search, &new_name, &new_role, &new_persona, &edit_name, &edit_role, &edit_persona] {
            subs.push(cx.subscribe(e, |_, _, _: &InputEvent, cx| cx.notify()));
        }
        (
            Self {
                open: false,
                inspector_open: false,
                bots: vec![],
                selected: None,
                messages: vec![],
                visible_messages: 60,
                busy: false,
                attachments: vec![],
                queue: Default::default(),
                stream_text: String::new(),
                queue_paused: false,
                stream_tools: vec![],
                cancel_flag: None,
                creating: false,
                pick_avatar: 0,
                pick_color: 0,
                pick_instance: None,
                search,
                input,
                new_name,
                new_role,
                new_persona,
                edit_name,
                edit_role,
                edit_persona,
                edit_tag,
                edit_glide_app,
                glide_hosts: vec![],
                voice_ready: false,
            },
            subs,
        )
    }
}

fn avatar_path(idx: usize) -> SharedString {
    SharedString::from(format!("companion/happy{}.png", idx % crate::pip::NAMES.len()))
}

pub(crate) fn welcome_friend(id: &'static str, size: f32) -> Option<AnyElement> {
    crate::companion::selected().map(|idx| crate::companion::Companion(id,size,idx).into_any_element())
}

fn mate_avatar(bot: &BotProfile, size: f32, t: Theme) -> AnyElement {
    if crate::companion::selected().is_none() {
        let initials = bot.name.split_whitespace().filter_map(|s|s.chars().next())
            .take(2).flat_map(char::to_uppercase).take(2).collect::<String>();
        return div().size(px(size)).flex_none().rounded_full().bg(t.selected)
            .flex().justify_center().items_center().text_size(px(size * 0.36))
            .text_color(t.text).child(initials).into_any_element();
    }
    let idx = bot.avatar_idx;
    let mood = bot.mood.as_str();
    let expression = match mood {
        "thinking" | "working" => "busy",
        "mad" | "sad" => "sad",
        _ => "happy",
    };
    gpui::img(SharedString::from(format!("companion/{expression}{}.png", idx % crate::pip::NAMES.len())))
        .size(px(size)).object_fit(gpui::ObjectFit::Contain).flex_none().into_any_element()
}

fn color_swatch(id: impl Into<gpui::ElementId>, c: u32, picked: bool, t: Theme) -> gpui::Stateful<gpui::Div> {
    let fill: gpui::Hsla = if c == 0 { t.muted } else { gpui::rgb(c).into() };
    let halo: gpui::Hsla = if c == 0 { t.selected } else { fill.opacity(0.28) };
    let hover_bg: gpui::Hsla = if c == 0 { t.hover } else { fill.opacity(0.18) };
    let mark: gpui::Hsla = if c == 0 {
        t.canvas
    } else if crate::theme::is_dark(c) {
        gpui::white()
    } else {
        gpui::black()
    };
    div()
        .id(id)
        .size(px(28.))
        .p(px(3.))
        .rounded_full()
        .cursor_pointer()
        .when(picked, |d| d.bg(halo))
        .hover(move |s| s.bg(hover_bg))
        .child(
            div()
                .size_full()
                .rounded_full()
                .bg(fill)
                .flex()
                .items_center()
                .justify_center()
                .when(picked, |d| d.child(icon("check", 11., mark))),
        )
}

fn slug(s: &str) -> String {
    let mut out = String::new();
    let mut dash = false;
    for ch in s.trim().to_ascii_lowercase().chars() {
        if ch.is_ascii_alphanumeric() {
            out.push(ch);
            dash = false;
        } else if !dash && !out.is_empty() {
            out.push('-');
            dash = true;
        }
    }
    let out = out.trim_matches('-').to_string();
    if out.is_empty() { format!("mate-{}", crew::now_ms()) } else { out }
}

fn fmt_time() -> String {
    let secs = (crew::now_ms() / 1000) % 86400;
    format!("{:02}:{:02}", secs / 3600, (secs % 3600) / 60)
}

impl VouyApp {
    pub fn open_crew(&mut self, cx: &mut Context<Self>) {
        self.settings_open = false;
        self.tides.open = false;
        self.ext.open = false;
        self.glide.open = false;
        self.menu = None;
        self.crew.open = true;
        self.crew.creating = false;
        self.crew.inspector_open = false;
        self.crew.bots = crew::load_bots();
        let keep = self.crew.selected.as_deref().is_some_and(|id| self.crew.bots.iter().any(|b| b.id == id));
        if !keep {
            self.crew.selected = self.crew.bots.first().map(|b| b.id.clone());
        }
        self.crew.messages = self.crew.selected.as_deref().map(crew::load_messages).unwrap_or_default();
        if !self.crew.bots.is_empty() && !self.sidebar {
            self.toggle_sidebar(cx);
        }
        cx.notify();
    }

    pub fn select_crew_bot(&mut self, id: String, cx: &mut Context<Self>) {
        self.crew.creating = false;
        self.crew.selected = Some(id.clone());
        if self.crew.inspector_open {
            self.sync_crew_inspector_fields(cx);
        }
        cx.notify();
    }

    fn sync_crew_inspector_fields(&mut self, cx: &mut Context<Self>) {
        let Some(bot) = self.crew.selected.as_deref().and_then(|id| self.crew.bots.iter().find(|b| b.id == id)).cloned() else {
            return;
        };
        self.crew.edit_name.update(cx, |i, cx| i.set_text(bot.name, cx));
        self.crew.edit_role.update(cx, |i, cx| i.set_text(bot.role, cx));
        self.crew.edit_persona.update(cx, |i, cx| i.set_text(bot.personality, cx));
        self.crew.edit_tag.update(cx, |i, cx| i.clear(cx));
        let app = crew::glide_settings(&bot.id).app;
        self.crew.edit_glide_app.update(cx, |i, cx| i.set_text(app, cx));
        self.crew.glide_hosts = crate::glide_space::spaces().iter().filter(|s| !s.is_local()).map(|s| s.name()).collect();
        self.crew.voice_ready = crate::voice_local::installed();
    }

    /// Changes the selected teammate's Glide settings and saves them.
    fn update_crew_glide(&mut self, cx: &mut Context<Self>, f: impl FnOnce(&mut crew::CrewGlide)) {
        let Some(id) = self.crew.selected.clone() else { return };
        let mut glide = crew::glide_settings(&id);
        f(&mut glide);
        if let Err(e) = crew::set_glide_settings(&id, &glide) {
            eprintln!("crew: could not save Desktop settings: {e}");
        }
        cx.notify();
    }

    pub fn set_crew_glide_mode(&mut self, mode: crew::CrewGlideMode, cx: &mut Context<Self>) {
        self.update_crew_glide(cx, |g| g.mode = mode);
    }

    /// Empty for this computer, else a paired host's name.
    pub fn set_crew_glide_space(&mut self, space: String, cx: &mut Context<Self>) {
        self.update_crew_glide(cx, |g| g.space = space);
    }

    pub fn save_crew_glide_app(&mut self, cx: &mut Context<Self>) {
        let app = self.crew.edit_glide_app.read(cx).text().trim().to_string();
        self.update_crew_glide(cx, |g| g.app = app);
    }

    pub fn toggle_crew_speak(&mut self, cx: &mut Context<Self>) {
        self.update_crew_glide(cx, |g| g.speak = !g.speak);
    }

    /// Previous (-1) or next (+1) on-device voice, skipping Glide's own.
    pub fn step_crew_voice(&mut self, delta: i32, cx: &mut Context<Self>) {
        let Some(bot) = self.crew.selected.as_deref().and_then(|id| self.crew.bots.iter().find(|b| b.id == id)).cloned() else { return };
        let own = crate::config::voice_local_speaker();
        let count = crate::voice_local::speaker_count();
        let current = bot.voice_id(&bot.glide(), own, count);
        let next = crew::next_voice(current, delta, own, count);
        self.update_crew_glide(cx, |g| g.voice = Some(next));
    }

    /// Says a short line in the selected teammate's voice.
    pub fn test_crew_voice(&mut self, cx: &mut Context<Self>) {
        let Some(bot) = self.crew.selected.as_deref().and_then(|id| self.crew.bots.iter().find(|b| b.id == id)).cloned() else { return };
        if !crate::voice_local::installed() {
            return;
        }
        let glide = bot.glide();
        let sid = bot.voice_id(&glide, crate::config::voice_local_speaker(), crate::voice_local::speaker_count());
        crate::voice_local::speak_as(&crate::tf!("Hi, I am {name}.", name = bot.name), sid);
        cx.notify();
    }

    pub fn toggle_crew_inspector(&mut self, cx: &mut Context<Self>) {
        self.crew.inspector_open = !self.crew.inspector_open;
        if self.crew.inspector_open {
            self.sync_crew_inspector_fields(cx);
        }
        cx.notify();
    }

    pub fn save_crew_inspector(&mut self, cx: &mut Context<Self>) {
        let Some(id) = self.crew.selected.clone() else { return };
        let Some(mut bot) = self.crew.bots.iter().find(|b| b.id == id).cloned() else { return };
        let name = self.crew.edit_name.read(cx).text().trim().to_string();
        let role = self.crew.edit_role.read(cx).text().trim().to_string();
        let persona = self.crew.edit_persona.read(cx).text().trim().to_string();
        if !name.is_empty() {
            bot.name = name;
        }
        if !role.is_empty() {
            bot.role = role;
        }
        bot.personality = persona;
        if let Ok(list) = crew::upsert_bot(bot) {
            self.crew.bots = list;
        }
        cx.notify();
    }

    pub fn set_crew_avatar(&mut self, idx: usize, cx: &mut Context<Self>) {
        let Some(id) = self.crew.selected.clone() else { return };
        let Some(mut bot) = self.crew.bots.iter().find(|b| b.id == id).cloned() else { return };
        bot.avatar_idx = idx % crate::pip::NAMES.len();
        if let Ok(list) = crew::upsert_bot(bot) {
            self.crew.bots = list;
        }
        cx.notify();
    }

    pub fn set_crew_color(&mut self, hex: u32, cx: &mut Context<Self>) {
        let Some(id) = self.crew.selected.clone() else { return };
        let Some(mut bot) = self.crew.bots.iter().find(|b| b.id == id).cloned() else { return };
        bot.accent_hex = hex;
        if let Ok(list) = crew::upsert_bot(bot) {
            self.crew.bots = list;
        }
        cx.notify();
    }

    #[allow(dead_code)]
    pub fn toggle_crew_thinking(&mut self, cx: &mut Context<Self>) {
        let Some(id) = self.crew.selected.clone() else { return };
        let Some(mut bot) = self.crew.bots.iter().find(|b| b.id == id).cloned() else { return };
        bot.thinking = !bot.thinking;
        if let Ok(list) = crew::upsert_bot(bot) {
            self.crew.bots = list;
        }
        cx.notify();
    }

    pub fn add_crew_tag(&mut self, cx: &mut Context<Self>) {
        let tag = self.crew.edit_tag.read(cx).text().trim().to_string();
        if tag.is_empty() {
            return;
        }
        self.crew.edit_tag.update(cx, |i, cx| i.clear(cx));
        let Some(id) = self.crew.selected.clone() else { return };
        let Some(mut bot) = self.crew.bots.iter().find(|b| b.id == id).cloned() else { return };
        if !bot.tags.iter().any(|t| t.eq_ignore_ascii_case(&tag)) {
            bot.tags.push(tag);
            if let Ok(list) = crew::upsert_bot(bot) {
                self.crew.bots = list;
            }
        }
        cx.notify();
    }

    pub fn remove_crew_tag(&mut self, tag: String, cx: &mut Context<Self>) {
        let Some(id) = self.crew.selected.clone() else { return };
        let Some(mut bot) = self.crew.bots.iter().find(|b| b.id == id).cloned() else { return };
        bot.tags.retain(|t| t != &tag);
        if let Ok(list) = crew::upsert_bot(bot) {
            self.crew.bots = list;
        }
        cx.notify();
    }

    pub fn create_crew_bot(&mut self, cx: &mut Context<Self>) {
        let name = self.crew.new_name.read(cx).text().trim().to_string();
        if name.is_empty() {
            return;
        }
        let role = self.crew.new_role.read(cx).text().trim().to_string();
        let personality = self.crew.new_persona.read(cx).text().trim().to_string();
        let id = slug(&name);
        let inst = self.crew.pick_instance.clone();
        let bot = BotProfile {
            id: id.clone(),
            name,
            role: if role.is_empty() { tr("Teammate") } else { role },
            personality: if personality.is_empty() { "Warm, concise, practical coworker.".into() } else { personality },
            workspace: None,
            instance_id: inst.clone(),
            pinned: self.crew.bots.len() < 4,
            accent_hex: self.crew.pick_color,
            last_message: String::new(),
            last_time: String::new(),
            avatar_idx: self.crew.pick_avatar % crate::pip::NAMES.len(),
            model: self.config("model").map(|c| c.current.clone()).filter(|m| !m.is_empty()),
            status: if inst.is_some() { "Hosted".into() } else { "Idle".into() },
            mood: "idle".into(),
            tags: vec![],
            thinking: false,
        };
        if let Ok(list) = crew::upsert_bot(bot) {
            self.crew.bots = list;
            self.crew.selected = Some(id.clone());
            self.crew.messages = crew::load_messages(&id);
            self.crew.creating = false;
            self.crew.pick_color = 0;
            self.crew.new_name.update(cx, |i, cx| i.clear(cx));
            self.crew.new_role.update(cx, |i, cx| i.clear(cx));
            self.crew.new_persona.update(cx, |i, cx| i.clear(cx));
            if !self.sidebar {
                self.toggle_sidebar(cx);
            }
        }
        cx.notify();
    }

    pub fn delete_crew_bot(&mut self, id: String, cx: &mut Context<Self>) {
        if let Ok(list) = crew::delete_bot(&id) {
            self.crew.bots = list;
            self.crew.queue.retain(|(b, _, _)| b.id != id);
            if self.crew.queue.is_empty() { self.crew.queue_paused = false; }
            self.crew.inspector_open = false;
            if self.crew.selected.as_deref() == Some(id.as_str()) {
                self.crew.selected = self.crew.bots.first().map(|b| b.id.clone());
                self.crew.messages = self.crew.selected.as_deref().map(crew::load_messages).unwrap_or_default();
            }
        }
        cx.notify();
    }

    pub fn toggle_pin_crew_bot(&mut self, id: String, cx: &mut Context<Self>) {
        if let Some(mut bot) = self.crew.bots.iter().find(|b| b.id == id).cloned() {
            bot.pinned = !bot.pinned;
            if let Ok(list) = crew::upsert_bot(bot) {
                self.crew.bots = list;
            }
            cx.notify();
        }
    }

    pub fn cancel_crew(&mut self, cx: &mut Context<Self>) {
        self.crew.queue.clear();
        self.crew.queue_paused = false;
        if let Some(flag) = self.crew.cancel_flag.take() {
            flag.store(true, Ordering::Relaxed);
        }
        cx.notify();
    }

    pub fn load_starter_crew(&mut self, cx: &mut Context<Self>) {
        let bots = crew::starter_bots();
        let _ = crew::save_bots(&bots);
        self.crew.bots = bots;
        self.crew.selected = self.crew.bots.first().map(|b| b.id.clone());
        self.crew.messages = self.crew.selected.as_deref().map(crew::load_messages).unwrap_or_default();
        cx.notify();
    }

    pub fn send_crew_message(&mut self, cx: &mut Context<Self>) {
        let text = self.crew.input.read(cx).text().trim().to_string();
        if text.is_empty() && self.crew.attachments.is_empty() {
            if self.crew.busy { self.cancel_crew(cx); }
            return;
        }
        let Some(mut bot) = self.crew.selected.as_deref().and_then(|id| self.crew.bots.iter().find(|b| b.id == id)).cloned() else { return };
        if bot.model.is_none() { bot.model = self.config("model").map(|m| m.current.clone()); }
        let attachments = std::mem::take(&mut self.crew.attachments);
        self.crew.input.update(cx, |i, cx| i.clear(cx));
        if self.crew.busy || self.crew.queue_paused {
            self.crew.queue.push_back((bot, text, attachments));
            cx.notify();
            return;
        }
        self.start_crew_turn(bot, text, attachments, cx);
    }

    fn start_crew_turn(&mut self, mut bot: BotProfile, text: String, attachments: Vec<String>, cx: &mut Context<Self>) {
        bot.workspace = None;
        let display_text = if text.is_empty() {
            format!("Attached {} file(s).", attachments.len())
        } else {
            text.clone()
        };
        let user_msg = crew::new_message(None, None, display_text.clone());
        let _ = crew::append_message(&bot.id, user_msg.clone());
        self.crew.messages.push(user_msg);
        self.crew.busy = true;
        self.crew.stream_text.clear();
        self.crew.stream_tools.clear();
        let cancel = Arc::new(AtomicBool::new(false));
        self.crew.cancel_flag = Some(cancel.clone());
        if let Some(b) = self.crew.bots.iter_mut().find(|b| b.id == bot.id) {
            b.status = crate::ui::creative_status(&b.name, None, None, 0);
            b.mood = if b.thinking { "thinking".into() } else { "working".into() };
        }
        cx.notify();
        let cwd = dirs::home_dir().unwrap_or_default().to_string_lossy().into_owned();
        let all_bots = self.crew.bots.clone();
        let bid = bot.id.clone();
        let (ev_tx, mut ev_rx) = futures::channel::mpsc::unbounded::<CrewStreamEvent>();

        let stream_id = cancel.clone();
        cx.spawn(async move |this, cx| {
            use futures::StreamExt;
            while let Some(ev) = ev_rx.next().await {
                let _ = this.update(cx, |app, cx| {
                    if !app.crew.cancel_flag.as_ref().is_some_and(|flag|Arc::ptr_eq(flag, &stream_id)) { return; }
                    match ev {
                        CrewStreamEvent::Status(s) => {
                            if let Some(b) = app.crew.bots.iter_mut().find(|b| b.id == bid) {
                                b.status = s;
                            }
                        }
                        CrewStreamEvent::TextDelta(d) => app.crew.stream_text.push_str(&d),
                        CrewStreamEvent::ToolStart { name, detail } => {
                            app.crew.stream_tools.push((name, detail, false));
                        }
                        CrewStreamEvent::ToolDone { name, .. } => {
                            if let Some(slot) = app.crew.stream_tools.iter_mut().rev().find(|(n, _, done)| *n == name && !*done) {
                                slot.2 = true;
                            }
                        }
                    }
                    cx.notify();
                });
            }
        })
        .detach();

        let bid = bot.id.clone();
        cx.spawn(async move |this, cx| {
            let reply = cx.background_executor().spawn(async move {
                let res = crew::run_bot_turn_stream(&bot, &display_text, &cwd, &all_bots, &attachments, cancel.clone(), |ev| {
                    let _ = ev_tx.unbounded_send(ev);
                });
                let ok = res.is_ok();
                let first = res.map(|r| r.text).unwrap_or_else(|e| e);
                // On-device voice, in this teammate's own voice (never Glide's).
                if ok && !cancel.load(Ordering::Relaxed) {
                    let (_, spoken) = crate::ui::extract_status_updates(&first);
                    crew::speak_reply(&bot, &bot.glide(), &spoken);
                }
                let mut mention_ids = crew::extract_mentions(&display_text, &all_bots);
                mention_ids.retain(|id| *id != bot.id);
                mention_ids.truncate(crew::max_concurrent_agents());

                let handoffs: Vec<(String, String, String)> = if ok && !cancel.load(Ordering::Relaxed) && !mention_ids.is_empty() {
                    let targets: Vec<BotProfile> = mention_ids
                        .iter()
                        .filter_map(|mid| all_bots.iter().find(|b| b.id == *mid).cloned())
                        .collect();
                    std::thread::scope(|s| {
                        let handles: Vec<_> = targets
                            .into_iter()
                            .map(|mut target| {
                                target.workspace = None;
                                let all_ref = &all_bots;
                                let cwd_ref = &cwd;

                                let bot_name = bot.name.clone();
                                let first_ref = &first;
                                let user_ref = &display_text;
                                let cancel_ref = cancel.clone();
                                s.spawn(move || {
                                    let handoff_prompt = format!(
                                        "User asked @{}: {}\n\n{} replied:\n{}\n\nPlease handle your part cleanly.",
                                        bot_name, user_ref, bot_name, first_ref
                                    );
                                    let ans = crew::run_bot_turn_stream(&target, &handoff_prompt, cwd_ref, all_ref, &[], cancel_ref, |_| {})
                                        .map(|r| r.text)
                                        .unwrap_or_else(|e| e);
                                    (target.id, target.name, ans)
                                })
                            })
                            .collect();
                        handles.into_iter().filter_map(|h| h.join().ok()).collect()
                    })
                } else {
                    vec![]
                };
                drop(ev_tx);
                (ok, first, handoffs)
            }).await;
            let (ok, first, handoffs) = reply;
            let now = fmt_time();
            let (_, clean_first) = crate::ui::extract_status_updates(&first);
            let first_msg = crew::new_message(Some(bid.clone()), handoffs.first().map(|h| h.1.clone()), clean_first.clone());
            let _ = crew::append_message(&bid, first_msg.clone());
            let mut extra_msgs = vec![];
            for (tid, _, ans) in handoffs {
                let (_, clean_ans) = crate::ui::extract_status_updates(&ans);
                let m = crew::new_message(Some(tid), None, clean_ans);
                let _ = crew::append_message(&bid, m.clone());
                extra_msgs.push(m);
            }
            let _ = this.update(cx, |app, cx| {
                app.crew.busy = false;
                app.crew.cancel_flag = None;
                app.crew.stream_text.clear();
                app.crew.stream_tools.clear();
                if let Some(b) = app.crew.bots.iter_mut().find(|b| b.id == bid) {
                    b.last_message = clean_first.lines().next().unwrap_or("").chars().take(80).collect();
                    b.last_time = now;
                    b.status = if b.instance_id.is_some() { "Hosted".into() } else { "Idle".into() };
                    b.mood = if ok { "happy".into() } else { "mad".into() };
                    let _ = crew::save_bots(&app.crew.bots);
                }
                app.crew.messages.push(first_msg);
                app.crew.messages.extend(extra_msgs);
                if !app.crew.queue_paused && let Some((bot, text, files)) = app.crew.queue.pop_front() {
                    app.start_crew_turn(bot, text, files, cx);
                }
                cx.notify();
            });
        })
        .detach();
    }

    pub fn render_crew_sidebar(&self, cx: &mut Context<Self>) -> AnyElement {
        let t = *Theme::get(cx);
        let q = self.crew.search.read(cx).text().trim().to_ascii_lowercase();
        let filtered: Vec<&BotProfile> = self
            .crew
            .bots
            .iter()
            .filter(|b| q.is_empty() || b.name.to_ascii_lowercase().contains(&q) || b.role.to_ascii_lowercase().contains(&q))
            .collect();
        let pinned: Vec<&BotProfile> = filtered.iter().copied().filter(|b| b.pinned).take(4).collect();
        div()
            .flex_1()
            .min_h_0()
            .flex()
            .flex_col()
            .px(px(10.))
            .gap(px(10.))
            .child(
                div()
                    .flex()
                    .items_center()
                    .gap(px(6.))
                    .child(
                        div()
                            .flex_1()
                            .h(px(32.))
                            .px(px(12.))
                            .rounded_full()
                            .bg(t.field)
                            .flex()
                            .items_center()
                            .gap(px(7.))
                            .child(icon("search", 13., t.faint))
                            .child(div().flex_1().min_w_0().child(self.crew.search.clone())),
                    )
                    .child(
                        div()
                            .id("crew-add-sb")
                            .size(px(32.))
                            .rounded_full()
                            .bg(t.field)
                            .hover(|s| s.bg(t.selected))
                            .cursor_pointer()
                            .flex()
                            .flex_none()
                            .items_center()
                            .justify_center()
                            .child(icon("plus", 14., t.text))
                            .on_click(cx.listener(|this, _, _, cx| {
                                this.crew.creating = true;
                                this.crew.inspector_open = false;
                                cx.notify();
                            })),
                    ),
            )
            .when(!pinned.is_empty(), |d| {
                d.child(
                    div().flex().items_start().justify_center().gap(px(12.)).py(px(4.)).children(pinned.into_iter().map(|b| {
                        let id = b.id.clone();
                        let active = !self.crew.creating && self.crew.selected.as_deref() == Some(b.id.as_str());
                        div()
                            .id(SharedString::from(format!("cr-pin-{}", b.id)))
                            .w(px(56.))
                            .flex()
                            .flex_col()
                            .items_center()
                            .gap(px(2.))
                            .cursor_pointer()
                            .child(mate_avatar(&b, 48., t))
                            .child(
                                div()
                                    .w_full()
                                    .truncate()
                                    .text_center()
                                    .text_size(px(11.))
                                    .font_weight(if active { FontWeight::MEDIUM } else { FontWeight::NORMAL })
                                    .text_color(if active { t.text } else { t.muted })
                                    .child(b.name.clone()),
                            )
                            .on_click(cx.listener(move |this, _, _, cx| this.select_crew_bot(id.clone(), cx)))
                    })),
                )
            })
            .child(
                div().id("crew-sb-list").flex_1().min_h_0().overflow_y_scroll().flex().flex_col().gap(px(2.)).children(filtered.into_iter().map(|b| {
                    let id = b.id.clone();
                    let active = !self.crew.creating && self.crew.selected.as_deref() == Some(b.id.as_str());
                    let sub = if !b.last_message.is_empty() { b.last_message.clone() } else { b.role.clone() };
                    let active_bg = if b.accent_hex != 0 {
                        gpui::Hsla::from(gpui::rgb(b.accent_hex)).opacity(0.18)
                    } else {
                        t.selected
                    };
                    div()
                        .id(SharedString::from(format!("cr-m-{}", b.id)))
                        .px(px(8.))
                        .py(px(7.))
                        .rounded(px(12.))
                        .cursor_pointer()
                        .when(active, |d| d.bg(active_bg))
                        .hover(|s| s.bg(t.hover))
                        .flex()
                        .items_center()
                        .gap(px(9.))
                        .child(mate_avatar(&b, 40., t))
                        .child(
                            div()
                                .flex_1()
                                .min_w_0()
                                .flex()
                                .flex_col()
                                .gap(px(1.))
                                .child(
                                    div()
                                        .flex()
                                        .items_center()
                                        .justify_between()
                                        .gap(px(6.))
                                        .child(div().truncate().text_size(px(13.)).font_weight(FontWeight::MEDIUM).text_color(t.text).child(b.name.clone()))
                                        .when(!b.last_time.is_empty(), |d| d.child(div().flex_none().text_size(px(11.)).text_color(t.faint).child(b.last_time.clone()))),
                                )
                                .child(div().truncate().text_size(px(12.)).text_color(t.muted).child(sub)),
                        )
                        .on_click(cx.listener(move |this, _, _, cx| this.select_crew_bot(id.clone(), cx)))
                })),
            )
            .into_any_element()
    }

    /// The Desktop section of the mate profile: Glide mode, place, kept app
    /// and voice.
    fn render_crew_desktop(&self, active: &BotProfile, cx: &mut Context<Self>) -> AnyElement {
        use crew::CrewGlideMode;
        let t = *Theme::get(cx);
        let glide = active.glide();
        let small = |b: gpui::Stateful<gpui::Div>| b.h(px(26.)).px(px(11.)).text_size(px(12.));
        let label = |s: String| div().text_size(px(11.)).text_color(t.faint).child(s);
        let hint = match glide.mode {
            CrewGlideMode::Off => tr("This mate does not use the desktop."),
            CrewGlideMode::Ghost => tr("Acts on app elements beside you. It never moves your pointer or presses keys."),
            CrewGlideMode::Live => tr("May use the keyboard and pointer when no one else is. You always come first."),
        };
        let modes = [(CrewGlideMode::Off, tr("Off")), (CrewGlideMode::Ghost, tr("Ghost")), (CrewGlideMode::Live, tr("Live"))];
        let mut places: Vec<(String, String)> = vec![(String::new(), tr("Local"))];
        places.extend(self.crew.glide_hosts.iter().map(|h| (h.clone(), h.clone())));
        // A saved host that is no longer paired still shows, so it can be changed.
        if !glide.space.is_empty() && !places.iter().any(|(k, _)| *k == glide.space) {
            places.push((glide.space.clone(), crate::tf!("{host} (not paired)", host = glide.space)));
        }
        let voice_name = {
            let own = crate::config::voice_local_speaker();
            let count = crate::voice_local::speaker_count();
            crate::voice_local::speaker_name(active.voice_id(&glide, own, count))
        };
        let on = glide.mode != CrewGlideMode::Off;

        div()
            .id("cr-desktop")
            .flex()
            .flex_col()
            .gap(px(8.))
            .child(
                div()
                    .flex()
                    .items_center()
                    .justify_between()
                    .child(div().text_size(px(11.5)).font_weight(FontWeight::MEDIUM).text_color(t.muted).child(tr("Desktop")))
                    .when_some(glide.place_label(), |d, place| {
                        d.child(
                            div()
                                .flex()
                                .items_center()
                                .gap(px(5.))
                                .text_size(px(11.))
                                .text_color(t.muted)
                                .child(div().size(px(6.)).rounded_full().bg(if glide.mode == CrewGlideMode::Live { t.accent } else { t.faint }))
                                .child(place),
                        )
                    }),
            )
            .child(div().flex().gap(px(6.)).children(modes.into_iter().enumerate().map(|(i, (mode, name))| {
                small(button(("cr-glide-mode", i), name, glide.mode == mode, cx))
                    .on_click(cx.listener(move |this, _, _, cx| this.set_crew_glide_mode(mode, cx)))
            })))
            .child(div().text_size(px(11.5)).text_color(t.muted).child(hint))
            .when(on, |d| {
                d.child(label(tr("Place")))
                    .child(div().flex().flex_wrap().gap(px(6.)).children(places.into_iter().enumerate().map(|(i, (key, name))| {
                        let picked = glide.space == key;
                        small(button(("cr-glide-place", i), name, picked, cx))
                            .on_click(cx.listener(move |this, _, _, cx| this.set_crew_glide_space(key.clone(), cx)))
                    })))
                    .child(label(tr("Keep to app")))
                    .child(
                        div()
                            .flex()
                            .items_center()
                            .gap(px(6.))
                            .child(div().flex_1().min_w_0().child(field(&self.crew.edit_glide_app, cx)))
                            .child(small(button("cr-glide-app-save", tr("Save"), false, cx)).on_click(cx.listener(|this, _, _, cx| this.save_crew_glide_app(cx)))),
                    )
            })
            .child(label(tr("Voice")))
            .when(!self.crew.voice_ready, |d| {
                d.child(div().text_size(px(11.5)).text_color(t.muted).child(tr("On-device voice is not installed. Add it in Settings, Voice.")))
            })
            .when(self.crew.voice_ready, |d| {
                d.child(
                    div()
                        .flex()
                        .items_center()
                        .gap(px(6.))
                        .child(small(button("cr-voice-speak", if glide.speak { tr("Speaks replies") } else { tr("Speak replies") }, glide.speak, cx)).on_click(cx.listener(|this, _, _, cx| this.toggle_crew_speak(cx))))
                        .child(div().flex_1().min_w_0().text_size(px(12.)).text_color(t.text).child(voice_name)),
                )
                .child(
                    div()
                        .flex()
                        .gap(px(6.))
                        .child(small(button("cr-voice-prev", tr("Previous"), false, cx)).on_click(cx.listener(|this, _, _, cx| this.step_crew_voice(-1, cx))))
                        .child(small(button("cr-voice-next", tr("Next"), false, cx)).on_click(cx.listener(|this, _, _, cx| this.step_crew_voice(1, cx))))
                        .child(small(button("cr-voice-test", tr("Test"), false, cx)).on_click(cx.listener(|this, _, _, cx| this.test_crew_voice(cx)))),
                )
            })
            .into_any_element()
    }

    fn render_crew_inspector(&self, active: &BotProfile, cx: &mut Context<Self>) -> AnyElement {
        let t = *Theme::get(cx);
        let id_pin = active.id.clone();
        let id_del = active.id.clone();
        let look_picked_bg = if active.accent_hex != 0 {
            gpui::Hsla::from(gpui::rgb(active.accent_hex)).opacity(0.20)
        } else {
            t.selected
        };

        div()
            .w(px(302.))
            .h_full()
            .flex_none()
            .p(px(6.))
            .pl(px(0.))
            .child(
                div()
                    .size_full()
                    .rounded(px(16.))
                    .overflow_hidden()
                    .bg(t.sidebar)
                    .flex()
                    .flex_col()
                    .child(
                        div()
                            .id("crew-inspector")
                            .flex_1()
                            .min_h_0()
                            .overflow_y_scroll()
                            .px(px(16.))
                            .py(px(18.))
                            .flex()
                            .flex_col()
                            .gap(px(14.))
                            .child(
                                div()
                                    .flex()
                                    .items_center()
                                    .justify_between()
                                    .child(div().text_size(px(13.5)).font_weight(FontWeight::SEMIBOLD).text_color(t.text).child(tr("Mate profile")))
                                    .child(icon_button("cr-insp-close", "close", 14., cx, cx.listener(|this, _, _, cx| {
                                        this.crew.inspector_open = false;
                                        cx.notify();
                                    })).size(px(26.)).rounded_full()),
                            )
                            .child(
                                div()
                                    .flex()
                                    .flex_col()
                                    .items_center()
                                    .gap(px(6.))
                                    .child(mate_avatar(&active, 92., t))
                                    .child(div().text_size(px(14.)).font_weight(FontWeight::SEMIBOLD).text_color(t.text).child(active.name.clone()))
                                    .child(div().text_size(px(12.)).text_color(t.muted).child(active.role.clone())),
                            )
                            .when(crate::companion::selected().is_some(), |d| d.child(
                                div()
                                    .flex()
                                    .flex_col()
                                    .gap(px(6.))
                                    .child(div().text_size(px(11.5)).font_weight(FontWeight::MEDIUM).text_color(t.muted).child(tr("Look")))
                                    .child(
                                        div().flex().flex_wrap().gap(px(6.)).children((0..crate::pip::NAMES.len()).map(|idx| {
                                            let picked = active.avatar_idx % crate::pip::NAMES.len() == idx;
                                            div()
                                                .id(("cr-insp-av", idx))
                                                .size(px(52.))
                                                .rounded(px(14.))
                                                .cursor_pointer()
                                                .when(picked, |d| d.bg(look_picked_bg))
                                                .hover(|s| s.bg(t.hover))
                                                .flex()
                                                .items_center()
                                                .justify_center()
                                                .child(gpui::img(avatar_path(idx)).size(px(48.)).object_fit(gpui::ObjectFit::Contain))
                                                .on_click(cx.listener(move |this, _, _, cx| this.set_crew_avatar(idx, cx)))
                                        })),
                                    ),
                            ))
                            .child(
                                div()
                                    .flex()
                                    .flex_col()
                                    .gap(px(6.))
                                    .child(div().text_size(px(11.5)).font_weight(FontWeight::MEDIUM).text_color(t.muted).child(tr("Color")))
                                    .child(
                                        div().flex().flex_wrap().items_center().gap(px(6.)).children(CREW_COLORS.iter().enumerate().map(|(i, (hex, _))| {
                                            let c = *hex;
                                            let picked = active.accent_hex == c;
                                            color_swatch(("cr-insp-col", i), c, picked, t)
                                                .on_click(cx.listener(move |this, _, _, cx| this.set_crew_color(c, cx)))
                                        })),
                                    ),
                            )
                            .child(
                                div()
                                    .flex()
                                    .flex_col()
                                    .gap(px(8.))
                                    .child(div().text_size(px(11.5)).font_weight(FontWeight::MEDIUM).text_color(t.muted).child(tr("Details")))
                                    .child(field(&self.crew.edit_name, cx))
                                    .child(field(&self.crew.edit_role, cx))
                                    .child(field(&self.crew.edit_persona, cx))
                                    .child(
                                        div().flex().justify_end().child(
                                            button("cr-insp-save", tr("Save"), true, cx)
                                                .h(px(28.))
                                                .px(px(14.))
                                                .text_size(px(12.))
                                                .on_click(cx.listener(|this, _, _, cx| this.save_crew_inspector(cx))),
                                        ),
                                    ),
                            )
                            .child(
                                div()
                                    .flex()
                                    .flex_col()
                                    .gap(px(6.))
                                    .child(div().text_size(px(11.5)).font_weight(FontWeight::MEDIUM).text_color(t.muted).child(tr("Tags")))
                                    .when(!active.tags.is_empty(), |d| {
                                        d.child(
                                            div().flex().flex_wrap().gap(px(6.)).children(active.tags.iter().enumerate().map(|(i, tag)| {
                                                let tg = tag.clone();
                                                div()
                                                    .id(("cr-tag", i))
                                                    .h(px(24.))
                                                    .px(px(10.))
                                                    .rounded_full()
                                                    .bg(t.field)
                                                    .hover(|s| s.bg(t.hover))
                                                    .cursor_pointer()
                                                    .flex()
                                                    .items_center()
                                                    .gap(px(5.))
                                                    .text_size(px(11.5))
                                                    .text_color(t.text)
                                                    .child(tag.clone())
                                                    .child(icon("close", 10., t.faint))
                                                    .on_click(cx.listener(move |this, _, _, cx| this.remove_crew_tag(tg.clone(), cx)))
                                            })),
                                        )
                                    })
                                    .child(
                                        div()
                                            .flex()
                                            .items_center()
                                            .gap(px(6.))
                                            .child(div().flex_1().min_w_0().child(field(&self.crew.edit_tag, cx)))
                                            .child(
                                                icon_button("cr-tag-add", "plus", 14., cx, cx.listener(|this, _, _, cx| this.add_crew_tag(cx)))
                                                    .size(px(30.))
                                                    .rounded_full()
                                                    .bg(t.field),
                                            ),
                                    ),
                            )
                            .child(self.render_crew_desktop(active, cx))
                            .child(
                                div()
                                    .flex()
                                    .items_center()
                                    .gap(px(6.))
                                    .child(
                                        button(
                                            "cr-pin-toggle",
                                            if active.pinned { tr("Pinned") } else { tr("Pin") },
                                            active.pinned,
                                            cx,
                                        )
                                        .h(px(28.))
                                        .px(px(12.))
                                        .text_size(px(12.))
                                        .on_click(cx.listener(move |this, _, _, cx| this.toggle_pin_crew_bot(id_pin.clone(), cx))),
                                    )
                                    .child(div().flex_1())
                                    .child(
                                        button("cr-del-mate", tr("Delete"), false, cx)
                                            .h(px(28.))
                                            .px(px(12.))
                                            .text_size(px(12.))
                                            .text_color(t.danger)
                                            .on_click(cx.listener(move |this, _, _, cx| this.delete_crew_bot(id_del.clone(), cx))),
                                    ),
                            ),
                    ),
            )
            .into_any_element()
    }

    pub fn render_crew(&self, cx: &mut Context<Self>) -> AnyElement {
        let t = *Theme::get(cx);
        if self.crew.creating {
            let instances = crate::remote_server::instances();
            return div()
                .relative()
                .flex_1()
                .min_h_0()
                .flex()
                .items_center()
                .justify_center()
                .px(px(32.))
                .when(self.crew.bots.is_empty(), |d| {
                    d.child(
                        div()
                            .absolute()
                            .top(px(14.))
                            .right(px(18.))
                            .child(icon_button("cr-empty-home", "close", 19., cx, cx.listener(|this, _, _, cx| {
                                this.crew.open = false;
                                this.crew.creating = false;
                                cx.notify();
                            }))),
                    )
                })
                .child(appear(
                    "crew-new-form",
                    div()
                        .w_full()
                        .max_w(px(460.))
                        .flex()
                        .flex_col()
                        .gap(px(14.))
                        .child(div().text_size(px(20.)).font_weight(FontWeight::SEMIBOLD).text_color(t.text).child(tr("New mate")))
                        .when(crate::companion::selected().is_some(), |d| d.child({
                            let pick_bg = if self.crew.pick_color != 0 {
                                gpui::Hsla::from(gpui::rgb(self.crew.pick_color)).opacity(0.20)
                            } else {
                                t.selected
                            };
                            div().flex().flex_wrap().items_center().gap(px(8.)).children((0..crate::pip::NAMES.len()).map(|idx| {
                                let picked = self.crew.pick_avatar == idx;
                                div()
                                    .id(("cr-av", idx))
                                    .size(px(54.))
                                    .rounded(px(14.))
                                    .cursor_pointer()
                                    .when(picked, |d| d.bg(pick_bg))
                                    .hover(|s| s.bg(t.hover))
                                    .flex()
                                    .items_center()
                                    .justify_center()
                                    .child(gpui::img(avatar_path(idx)).size(px(50.)).object_fit(gpui::ObjectFit::Contain))
                                    .on_click(cx.listener(move |this, _, _, cx| {
                                        this.crew.pick_avatar = idx;
                                        cx.notify();
                                    }))
                            }))
                        }))
                        .child(
                            div()
                                .flex()
                                .flex_col()
                                .gap(px(6.))
                                .child(div().text_size(px(11.5)).font_weight(FontWeight::MEDIUM).text_color(t.muted).child(tr("Color")))
                                .child(
                                    div().flex().flex_wrap().items_center().gap(px(6.)).children(CREW_COLORS.iter().enumerate().map(|(i, (hex, _))| {
                                        let c = *hex;
                                        let picked = self.crew.pick_color == c;
                                        color_swatch(("cr-new-col", i), c, picked, t)
                                            .on_click(cx.listener(move |this, _, _, cx| {
                                                this.crew.pick_color = c;
                                                cx.notify();
                                            }))
                                    })),
                                ),
                        )
                        .child(field(&self.crew.new_name, cx))
                        .child(field(&self.crew.new_role, cx))
                        .child(field(&self.crew.new_persona, cx))
                        .when(!instances.is_empty(), |d| {
                            d.child(
                                div()
                                    .flex()
                                    .items_center()
                                    .flex_wrap()
                                    .gap(px(6.))
                                    .child(
                                        button("cr-host-local", tr("Local"), self.crew.pick_instance.is_none(), cx)
                                            .h(px(28.))
                                            .px(px(12.))
                                            .text_size(px(12.))
                                            .on_click(cx.listener(|this, _, _, cx| {
                                                this.crew.pick_instance = None;
                                                cx.notify();
                                            })),
                                    )
                                    .children(instances.into_iter().enumerate().map(|(i, inst)| {
                                        let id = inst.id.clone();
                                        let on = self.crew.pick_instance.as_deref() == Some(inst.id.as_str());
                                        button(SharedString::from(format!("cr-host-{i}")), inst.name, on, cx)
                                            .h(px(28.))
                                            .px(px(12.))
                                            .text_size(px(12.))
                                            .on_click(cx.listener(move |this, _, _, cx| {
                                                this.crew.pick_instance = Some(id.clone());
                                                cx.notify();
                                            }))
                                    })),
                            )
                        })
                        .child(
                            div()
                                .pt(px(6.))
                                .flex()
                                .justify_end()
                                .gap(px(8.))
                                .child(button("cr-cancel", tr("Cancel"), false, cx).on_click(cx.listener(|this, _, _, cx| {
                                    this.crew.creating = false;
                                    cx.notify();
                                })))
                                .child(button("cr-create", tr("Create"), true, cx).on_click(cx.listener(|this, _, _, cx| this.create_crew_bot(cx)))),
                        ),
                    6.,
                ))
                .into_any_element();
        }

        let Some(active) = self.crew.selected.as_deref().and_then(|id| self.crew.bots.iter().find(|b| b.id == id)).cloned() else {
            return div()
                .relative()
                .flex_1()
                .min_h_0()
                .flex()
                .items_center()
                .justify_center()
                .px(px(32.))
                .child(
                    div()
                        .absolute()
                        .top(px(14.))
                        .right(px(18.))
                        .child(icon_button("cr-empty-home-btn", "close", 19., cx, cx.listener(|this, _, _, cx| {
                            this.crew.open = false;
                            cx.notify();
                        }))),
                )
                .child(appear(
                    "crew-empty",
                    div()
                        .max_w(px(400.))
                        .flex()
                        .flex_col()
                        .items_center()
                        .gap(px(14.))
                        .children(welcome_friend("crew-wave", 156.))
                        .child(div().text_size(px(24.)).font_weight(FontWeight::SEMIBOLD).text_color(t.text).child(tr("Create your first crew")))
                        .child(div().text_center().text_size(px(13.5)).text_color(t.muted).child(tr("Give each teammate a role. Work together in one conversation.")))
                        .child(
                            div()
                                .pt(px(6.))
                                .flex()
                                .items_center()
                                .gap(px(8.))
                                .child(button("cr-first", tr("Create crew"), true, cx).h(px(36.)).px(px(20.)).on_click(cx.listener(|this, _, _, cx| {
                                    this.crew.creating = true;
                                    cx.notify();
                                })))
                                .child(button("cr-starters", tr("Load starter crew"), false, cx).h(px(36.)).px(px(16.)).on_click(cx.listener(|this, _, _, cx| {
                                    this.load_starter_crew(cx);
                                }))),
                        ),
                    6.,
                ))
                .into_any_element();
        };

        let mut feed = div().w_full().max_w(px(720.)).mx_auto().px(px(28.)).pt(px(96.)).pb(px(96.)).flex().flex_col().gap(px(12.));
        let start = self.crew.messages.len().saturating_sub(self.crew.visible_messages);
        if start > 0 {
            feed = feed.child(button("older-crew", tr("Show more"), false, cx).on_click(cx.listener(|this, _, _, cx| {
                this.crew.visible_messages += 60;
                cx.notify();
            })));
        }
        for (i, msg) in self.crew.messages.iter().enumerate().skip(start) {
            let is_user = msg.from_bot.is_none();
            let sender_bot = msg.from_bot.as_deref().and_then(|id| self.crew.bots.iter().find(|b| b.id == id));
            let is_handoff = sender_bot.is_some_and(|b| b.id != active.id);
            if is_user {
                feed = feed.child(
                    div().flex().justify_end().child(
                        div()
                            .max_w(px(480.))
                            .px(px(16.))
                            .py(px(10.))
                            .rounded(px(20.))
                            .bg(t.bubble)
                            .text_size(px(14.))
                            .line_height(px(21.))
                            .text_color(t.text)
                            .child(msg.text.clone()),
                    ),
                );
            } else {
                let mut col = div().flex().flex_col().items_start().gap(px(4.));
                col = col.child(
                    div()
                        .max_w(px(640.))
                        .px(px(16.))
                        .py(px(12.))
                        .rounded(px(18.))
                        .bg(t.field)
                        .text_size(px(14.))
                        .line_height(px(21.))
                        .text_color(t.text)
                        .child(markdown::render(&msg.text, &t, 14.)),
                );
                if is_handoff
                    && let Some(sb) = sender_bot
                {
                    col = col.child(
                        div()
                            .pl(px(8.))
                            .flex()
                            .items_center()
                            .gap(px(5.))
                            .text_size(px(11.5))
                            .text_color(t.muted)
                            .child(crate::tf!("From {name}", name = sb.name.clone()))
                            .child(mate_avatar(&sb, 22., t)),
                    );
                }
                feed = feed.child(div().id(("cr-msg", i)).child(col));
            }
        }
        if self.crew.busy {
            let mut live_col = div().flex().flex_col().items_start().gap(px(6.));
            let (ai_status, clean_stream) = crate::ui::extract_status_updates(&self.crew.stream_text);
            if !clean_stream.is_empty() {
                live_col = live_col.child(
                    div()
                        .max_w(px(640.))
                        .px(px(16.))
                        .py(px(12.))
                        .rounded(px(18.))
                        .bg(t.field)
                        .text_size(px(14.))
                        .line_height(px(21.))
                        .text_color(t.text)
                        .child(markdown::render(&clean_stream, &t, 14.)),
                );
            }
            let live_tool = self
                .crew
                .stream_tools
                .iter()
                .rev()
                .find(|(_, _, done)| !*done)
                .map(|(n, d, _)| (n.as_str(), d.as_str()));
            let status_line = crate::ui::creative_status(
                &active.name,
                live_tool,
                ai_status.as_deref().or(Some(active.status.as_str())),
                self.crew.stream_tools.len(),
            );
            live_col = live_col.child(working_indicator("crew-work", status_line, cx));
            if let Some(summary) = crate::ui::summarize_tools_line(&self.crew.stream_tools) {
                live_col = live_col.child(
                    div()
                        .pl(px(21.))
                        .text_size(px(12.))
                        .text_color(t.faint)
                        .child(summary),
                );
            }
            feed = feed.child(div().pt(px(4.)).child(live_col));
        }

        let mut solid = t.canvas;
        solid.a = 1.0;
        let mut clear = t.canvas;
        clear.a = 0.0;
        let top_fade_tail = gpui::linear_gradient(180., gpui::linear_color_stop(solid, 0.), gpui::linear_color_stop(clear, 1.));
        let bot_fade = gpui::linear_gradient(180., gpui::linear_color_stop(clear, 0.), gpui::linear_color_stop(solid, 0.65));

        let model_pick = self.model_selector(cx);
        let expanded = self.crew.input.read(cx).text().contains('\n');
        let composer = div()
            .absolute()
            .bottom_0()
            .left_0()
            .right_0()
            .pt(px(28.))
            .pb(px(16.))
            .bg(bot_fade)
            .child(
                div()
                    .w_full()
                    .max_w(px(720.))
                    .mx_auto()
                    .px(px(28.))
                    .when_some(self.crew.queue.front(), |d, (bot, text, files)| {
                        let summary = if text.is_empty() { format!("{} attached", files.len()) } else { text.clone() };
                        d.child(div().flex().items_center().text_size(px(12.)).text_color(t.muted)
                            .child(div().flex_1().truncate().child(format!("{} · {}   {}", bot.name, summary, crate::view_chat::pending_count(self.crew.queue.len()))))
                            .child(div().id("crew-queue-pause").px(px(8.)).py(px(5.)).cursor_pointer()
                                .hover(|d| d.text_color(t.text))
                                .child(if self.crew.queue_paused {tr("Resume")} else {tr("Pause")})
                                .on_click(cx.listener(|this,_,_,cx|{
                                    this.crew.queue_paused = !this.crew.queue_paused;
                                    if !this.crew.queue_paused && !this.crew.busy && let Some((bot,text,files)) = this.crew.queue.pop_front() {
                                        this.start_crew_turn(bot,text,files,cx);
                                    }
                                    cx.notify();
                                })))
                            .child(icon_button("crew-clear-queue", "close", 13., cx, cx.listener(|this, _, _, cx| {
                                this.crew.queue.pop_front();
                                if this.crew.queue.is_empty() { this.crew.queue_paused = false; }
                                cx.notify();
                            }))))
                    })
                    .when(!self.crew.attachments.is_empty(), |d| d.child(div().flex().items_center()
                        .child(div().flex_1().truncate().text_size(px(12.)).child(self.crew.attachments.join(", ")))
                        .child(icon_button("crew-clear-files", "close", 13., cx, cx.listener(|this, _, _, cx| {
                            this.crew.attachments.clear();
                            cx.notify();
                        })))))
                    .child(
                        div()
                            .w_full()
                            .px(px(10.))
                            .py(px(8.))
                            .rounded(px(24.))
                            .when(expanded, |d| d.py(px(14.)).items_end())
                            .bg(t.composer)
                            .flex()
                            .when(!expanded, |d| d.items_center())
                            .gap(px(8.))
                            .child(icon_button("cr-attach", "plus", 16., cx, cx.listener(|this, _, _, cx| this.pick_files(cx))).size(px(28.)).rounded_full())
                            .child(div().flex_1().min_w_0().child(self.crew.input.clone()))
                            .children(model_pick)
                            .child(
                                div()
                                    .id("cr-send")
                                    .size(px(30.))
                                    .rounded_full()
                                    .bg(t.accent)
                                    .hover(|s| s.opacity(0.88))
                                    .cursor_pointer()
                                    .flex()
                                    .flex_none()
                                    .items_center()
                                    .justify_center()
                                    .child(if self.crew.busy && self.crew.input.read(cx).is_empty() && self.crew.attachments.is_empty() {
                                        div().size(px(11.)).rounded(px(3.)).bg(t.on_accent).into_any_element()
                                    } else {
                                        icon("send", 15., t.on_accent).into_any_element()
                                    })
                                    .on_click(cx.listener(|this, _, _, cx| this.send_crew_message(cx))),
                            ),
                    ),
            );

        let (pill_bg, pill_hover) = if active.accent_hex != 0 {
            let accent: gpui::Hsla = gpui::rgb(active.accent_hex).into();
            (
                if self.crew.inspector_open { accent.opacity(0.26) } else { accent.opacity(0.16) },
                accent.opacity(0.24),
            )
        } else {
            (
                if self.crew.inspector_open { t.selected } else { t.field },
                t.selected,
            )
        };
        let top_header = div()
            .absolute()
            .top_0()
            .left_0()
            .right_0()
            .pt(px(6.))
            .pb(px(24.))
            .bg(top_fade_tail)
            .flex()
            .flex_col()
            .items_center()
            .gap(px(5.))
            .child(mate_avatar(&active, 44., t))
            .child(
                div()
                    .id("cr-name-pill")
                    .px(px(12.))
                    .py(px(4.))
                    .rounded_full()
                    .bg(pill_bg)
                    .hover(move |s| s.bg(pill_hover))
                    .cursor_pointer()
                    .flex()
                    .items_center()
                    .gap(px(6.))
                    .text_size(px(12.5))
                    .font_weight(FontWeight::MEDIUM)
                    .text_color(t.text)
                    .child(active.name.clone())
                    .on_click(cx.listener(|this, _, _, cx| this.toggle_crew_inspector(cx))),
            );

        let chat_pane = div()
            .relative()
            .flex_1()
            .min_h_0()
            .flex()
            .flex_col()
            .child(div().id("crew-feed").size_full().overflow_y_scroll().child(feed))
            .child(top_header)
            .child(composer);

        div()
            .flex_1()
            .min_h_0()
            .flex()
            .flex_row()
            .child(chat_pane)
            .when(self.crew.inspector_open, |d| d.child(self.render_crew_inspector(&active, cx)))
            .into_any_element()
    }
}
