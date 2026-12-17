use gpui::{Anchor, AnyElement, AppContext, Context, Entity, Focusable, IntoElement, ParentElement, SharedString, Styled, Subscription, anchored, deferred, div, prelude::*, px};

use crate::app::VouyApp;
use crate::config::{self, Kind, PROTOCOLS, Provider};
use crate::engine;
use crate::oauth;
use crate::i18n::{self, tr};
use crate::theme::Theme;
use crate::ui::text_input::{InputEvent, TextInput};
use crate::ui::{button, chip, field, icon, icon_button, menu_item, spacer, spinner, toggle};

#[derive(Clone, Copy, PartialEq, Debug)]
pub enum Section {
    General,
    Appearance,
    Memory,
    Import,
    Providers,
    Runtime,
    Skills,
    Shortcuts,
    Usage,
    About,
}

pub struct Prefs {
    pub section: Section,
    pub active: Option<String>,
    pub providers: Vec<Provider>,
    pub key_for: Option<String>,
    pub adding: bool,
    pub protocol: usize,
    pub needs_key: bool,
    pub signing_in: Option<String>,
    pub scans: Option<Vec<crate::import::SourceScan>>,
    pub importing: bool,
    pub usage: Option<crate::usage::Summary>,
    pub status: Option<(bool, String)>,
    pub engine_path: String,
    pub engine_version: Option<String>,
    pub key: Entity<TextInput>,
    pub name: Entity<TextInput>,
    pub url: Entity<TextInput>,
    pub model: Entity<TextInput>,
    pub proxy: Entity<TextInput>,
    pub no_proxy: Entity<TextInput>,
    pub imessage: Entity<TextInput>,
    pub email_to: Entity<TextInput>,
    pub email_from: Entity<TextInput>,
    pub memory_note: Entity<TextInput>,
    pub remote_pw: Entity<TextInput>,
    pub inst_name: Entity<TextInput>,
    pub inst_url: Entity<TextInput>,
    pub inst_token: Entity<TextInput>,
    pub hex: Entity<TextInput>,
    pub search: Entity<TextInput>,
    pub provider_search: Entity<TextInput>,
    pub color_target: Option<&'static str>,
}

impl Prefs {
    pub fn new(cx: &mut Context<VouyApp>) -> (Self, Vec<Subscription>) {
        let key = cx.new(|cx| TextInput::new("Paste API key", cx).translated().masked());
        let name = cx.new(|cx| TextInput::new("openrouter", cx));
        let url = cx.new(|cx| TextInput::new("http(s)://api.example.com/v1", cx));
        let model = cx.new(|cx| TextInput::new("model-id", cx));
        let proxy = cx.new(|cx| TextInput::new("http://127.0.0.1:8080", cx));
        let no_proxy = cx.new(|cx| TextInput::new("localhost,127.0.0.1", cx));
        let imessage = cx.new(|cx| {
            let mut i = TextInput::new("Phone number or Apple Account email", cx).translated();
            i.set_text(crate::config::imessage_to().unwrap_or_default(), cx);
            i
        });
        let email_to = cx.new(|cx| {
            let mut i = TextInput::new("Email addresses, separated by commas", cx).translated();
            i.set_text(crate::config::email_to().join(", "), cx);
            i
        });
        let email_from = cx.new(|cx| {
            let mut i = TextInput::new("Send from (account in Mail, optional)", cx).translated();
            i.set_text(crate::config::email_from().unwrap_or_default(), cx);
            i
        });
        let memory_note = cx.new(|cx| TextInput::new("Add something Vouy should remember about you...", cx).translated());
        let remote_pw = cx.new(|cx| TextInput::new("Set server password", cx).translated().masked());
        let inst_name = cx.new(|cx| TextInput::new("Home server", cx).translated());
        let inst_url = cx.new(|cx| TextInput::new("https://vouy.example.com", cx));
        let inst_token = cx.new(|cx| TextInput::new("Paste passkey or bearer token", cx).translated().masked());
        let hex = cx.new(|cx| TextInput::new("#4f8cff", cx));
        let search = cx.new(|cx| TextInput::new("Search settings...", cx).translated());
        let provider_search = cx.new(|cx| TextInput::new("Search providers...", cx).translated());
        let mut subs = vec![
            cx.subscribe(&key, |this, _, ev: &InputEvent, cx| match ev {
                InputEvent::Submit(_) => this.save_key(cx),
                _ => cx.notify(),
            }),
            cx.subscribe(&memory_note, |this, _, ev: &InputEvent, cx| match ev {
                InputEvent::Submit(_) => this.add_memory_note("global", cx),
                _ => cx.notify(),
            }),
        ];
        for e in [&name, &url, &model, &proxy, &no_proxy, &imessage, &email_to, &email_from, &remote_pw, &inst_name, &inst_url, &inst_token, &hex, &search, &provider_search] {
            subs.push(cx.subscribe(e, |_, _, _: &InputEvent, cx| cx.notify()));
        }
        let (active, providers) = config::providers();
        (
            Self {
                section: Section::Providers,
                active,
                providers,
                key_for: None,
                adding: false,
                protocol: 0,
                needs_key: true,
                signing_in: None,
                scans: None,
                importing: false,
                usage: None,
                status: None,
                engine_path: String::new(),
                engine_version: None,
                key,
                name,
                url,
                model,
                proxy,
                no_proxy,
                imessage,
                email_to,
                email_from,
                memory_note,
                remote_pw,
                inst_name,
                inst_url,
                inst_token,
                hex,
                search,
                provider_search,
                color_target: None,
            },
            subs,
        )
    }
}

impl VouyApp {
    pub fn show_settings(&mut self, section: Section, cx: &mut Context<Self>) {
        self.remember_place();
        self.settings_open = true;
        self.ext.open = false;
        self.crew.open = false;
        self.glide.open = false;
        if !self.sidebar {
            self.toggle_sidebar(cx);
        }
        self.menu = None;
        self.prefs.section = section;
        self.prefs.status = None;
        if section == Section::Import && !self.prefs.importing {
            self.prefs.scans = None;
            self.prefs.importing = true;
            cx.spawn(async move |this, cx| {
                let scans = cx.background_executor().spawn(async { crate::import::scan_all() }).await;
                let _ = this.update(cx, |app, cx| {
                    app.prefs.scans = Some(scans);
                    app.prefs.importing = false;
                    cx.notify();
                });
            }).detach();
        }
        if section == Section::Usage {
            cx.spawn(async move |this, cx| {
                let s = cx.background_executor().spawn(async { crate::usage::load() }).await;
                let _ = this.update(cx, |app, cx| {
                    app.prefs.usage = Some(s);
                    cx.notify();
                });
            })
            .detach();
        }
        self.reload_providers();
        self.prefs.engine_path = engine::binary().display().to_string();
        let (url, np) = config::proxy();
        self.prefs.proxy.update(cx, |i, cx| i.set_text(url, cx));
        self.prefs.no_proxy.update(cx, |i, cx| i.set_text(np, cx));
        if self.prefs.engine_version.is_none() {
            cx.spawn(async move |this, cx| {
                let v = cx.background_executor().spawn(async { engine::version() }).await;
                let _ = this.update(cx, |app, cx| {
                    app.prefs.engine_version = v;
                    cx.notify();
                });
            })
            .detach();
        }
        cx.notify();
    }

    pub fn reload_providers(&mut self) {
        let (active, providers) = config::providers();
        self.prefs.active = active;
        self.prefs.providers = providers;
    }

    fn add_memory_note(&mut self, scope: &str, cx: &mut Context<Self>) {
        let text = self.prefs.memory_note.read(cx).text().trim().to_string();
        if text.is_empty() {
            return;
        }
        let cwd = self.active_cwd();
        let res = crate::memory::add(scope, &cwd, "note", &text, "").map(|_| ());
        if res.is_ok() {
            self.prefs.memory_note.update(cx, |i, cx| i.set_text(String::new(), cx));
        }
        self.done(res, "Memory saved", false, cx);
    }

    fn done(&mut self, res: Result<(), String>, ok: &str, restart: bool, cx: &mut Context<Self>) {
        let succeeded = res.is_ok();
        self.prefs.status = match res {
            Ok(()) => if ok.trim().is_empty() { None } else { Some((true, tr(ok))) },
            Err(e) => Some((false, tr(&e))),
        };
        self.reload_providers();
        if restart && succeeded {
            self.last_config.clear();
            self.reset_draft(cx);
        }
        cx.notify();
    }

    fn save_key(&mut self, cx: &mut Context<Self>) {
        let Some(name) = self.prefs.key_for.clone() else { return };
        let key = self.prefs.key.read(cx).text().to_string();
        let res = config::save_key(&name, &key);
        if res.is_ok() {
            self.prefs.key_for = None;
            self.prefs.key.update(cx, |i, cx| i.clear(cx));
        }
        self.done(res, "Key saved on this device", true, cx);
    }

    fn oauth_sign_in(&mut self, p: &Provider, cx: &mut Context<Self>) {
        if p.name == crate::copilot::NAME {
            self.copilot_sign_in(cx);
            return;
        }
        if p.name == crate::kimi::NAME {
            self.kimi_sign_in(p.label.clone(), cx);
            return;
        }
        if p.name == crate::mimo::NAME {
            self.prefs.signing_in = Some(p.name.clone());
            self.prefs.status = Some((true, crate::tf!("Finish signing in to {name} in your browser", name = p.label)));
            cx.spawn(async move |this, cx| {
                let res = cx.background_executor().spawn(async { crate::mimo::sign_in().and_then(crate::config::add_mimo) }).await;
                let _ = this.update(cx, |app, cx| {
                    app.prefs.signing_in = None;
                    app.done(res, "Account updated", true, cx);
                });
            })
            .detach();
            cx.notify();
            return;
        }
        if p.name == crate::ollama_cloud::NAME {
            self.prefs.signing_in = Some(p.name.clone());
            self.prefs.status = Some((true, crate::tf!("Finish signing in to {name} in your browser", name = p.label)));
            cx.spawn(async move |this, cx| {
                let res = cx.background_executor().spawn(async { crate::ollama_cloud::sign_in() }).await;
                let _ = this.update(cx, |app, cx| {
                    app.prefs.signing_in = None;
                    app.done(res, "Account updated", true, cx);
                });
            })
            .detach();
            cx.notify();
            return;
        }
        let name = p.name.clone();
        self.prefs.signing_in = Some(name.clone());
        self.prefs.status = Some((true, crate::tf!("Finish signing in to {name} in your browser", name = p.label)));
        cx.spawn(async move |this, cx| {
            let res = cx.background_executor().spawn(async move { config::oauth_sign_in(&name) }).await;
            let _ = this.update(cx, |app, cx| {
                app.prefs.signing_in = None;
                app.done(res, "Account updated", true, cx);
            });
        })
        .detach();
        cx.notify();
    }

    fn kimi_sign_in(&mut self, label: String, cx: &mut Context<Self>) {
        self.prefs.signing_in = Some(crate::kimi::NAME.into());
        self.prefs.status = Some((true, crate::tf!("Finish signing in to {name} in your browser", name = label)));
        cx.spawn(async move |this, cx| {
            let started = cx.background_executor().spawn(async { crate::kimi::start() }).await;
            let device = match started {
                Ok(d) => d,
                Err(e) => {
                    let _ = this.update(cx, |app, cx| {
                        app.prefs.signing_in = None;
                        app.done(Err(e), "", false, cx);
                    });
                    return;
                }
            };
            let _ = this.update(cx, |app, cx| {
                cx.write_to_clipboard(gpui::ClipboardItem::new_string(device.user_code.clone()));
                crate::config::reveal(std::path::Path::new(&device.uri));
                cx.notify();
                let _ = app;
            });
            let res = cx.background_executor().spawn(async move { crate::kimi::finish(&device).and_then(|_| crate::config::add_kimi()) }).await;
            let _ = this.update(cx, |app, cx| {
                app.prefs.signing_in = None;
                app.done(res, "Account updated", true, cx);
            });
        })
        .detach();
        cx.notify();
    }

    fn copilot_sign_in(&mut self, cx: &mut Context<Self>) {
        self.prefs.signing_in = Some(crate::copilot::NAME.into());
        self.prefs.status = Some((true, tr("Connecting to GitHub")));
        cx.spawn(async move |this, cx| {
            let started = cx.background_executor().spawn(async { crate::copilot::start() }).await;
            let device = match started {
                Ok(d) => d,
                Err(e) => {
                    let _ = this.update(cx, |app, cx| {
                        app.prefs.signing_in = None;
                        app.done(Err(e), "", false, cx);
                    });
                    return;
                }
            };
            let _ = this.update(cx, |app, cx| {
                cx.write_to_clipboard(gpui::ClipboardItem::new_string(device.user_code.clone()));
                app.prefs.status = Some((true, crate::tf!("Enter code {code} on GitHub. It is copied.", code = device.user_code)));
                crate::config::reveal(std::path::Path::new(&device.uri));
                cx.notify();
            });
            let res = cx.background_executor().spawn(async move { crate::copilot::finish(&device).and_then(|t| crate::config::add_copilot(&t)) }).await;
            let _ = this.update(cx, |app, cx| {
                app.prefs.signing_in = None;
                app.done(res, "Account updated", true, cx);
            });
        })
        .detach();
        cx.notify();
    }

    pub fn sign_in(&mut self, p: &Provider, cx: &mut Context<Self>) {
        if p.oauth {
            self.oauth_sign_in(p, cx);
            return;
        }
        let Some(login) = p.login else { return };
        match config::login(login) {
            Ok(child) => {
                self.prefs.signing_in = Some(p.name.clone());
                self.prefs.status = Some((true, crate::tf!("Finish signing in to {name} in your browser", name = p.label)));
                let label = p.label.clone();
                let google = login == "google";
                cx.spawn(async move |this, cx| {
                    let out = cx.background_executor().spawn(async move { child.wait_with_output() }).await;
                    let _ = this.update(cx, |app, cx| {
                        app.prefs.signing_in = None;
                        let (ok, err) = match &out {
                            Ok(o) => (o.status.success(), String::from_utf8_lossy(&o.stderr).to_string()),
                            Err(e) => (false, e.to_string()),
                        };
                        if ok {
                            app.done(Ok(()), "Account updated", true, cx);
                        } else if google && config::google_unavailable(&err) {
                            let exists = app.prefs.providers.iter().any(|p| p.name == "gemini");
                            let res = if exists { Ok(()) } else { config::add_preset("gemini") };
                            if res.is_ok() {
                                app.prefs.key_for = Some("gemini".into());
                            }
                            app.done(Err("This build cannot sign in with Google. Paste a Google AI Studio key instead.".into()), "", res.is_ok(), cx);
                        } else {
                            app.done(Err(crate::tf!("Could not sign in to {name}", name = label)), "", false, cx);
                        }
                    });
                })
                .detach();
                cx.notify();
            }
            Err(e) => self.done(Err(e.to_string()), "", false, cx),
        }
    }

    fn add_provider(&mut self, cx: &mut Context<Self>) {
        let name = self.prefs.name.read(cx).text().to_string();
        let url = self.prefs.url.read(cx).text().to_string();
        let model = self.prefs.model.read(cx).text().to_string();
        let res = config::add_provider(&name, &url, PROTOCOLS[self.prefs.protocol].0, &model, self.prefs.needs_key);
        if res.is_ok() {
            self.prefs.adding = false;
            for i in [self.prefs.name.clone(), self.prefs.url.clone(), self.prefs.model.clone()] {
                i.update(cx, |i, cx| i.clear(cx));
            }
            if self.prefs.needs_key {
                self.prefs.key_for = Some(name.trim().to_string());
            }
        }
        self.done(res, "Provider added", true, cx);
    }

    pub fn set_language(&mut self, code: Option<&'static str>, cx: &mut Context<Self>) {
        let _ = config::set_language(code);
        i18n::set_language(code);
        self.menu = None;
        self.prefs.status = None;
        self.refresh_threads();
        self.last_config.clear();
        self.reset_draft(cx);
        cx.notify();
    }

    fn language_picker(&self, cx: &mut Context<Self>) -> AnyElement {
        let t = *Theme::get(cx);
        let open = self.menu.as_deref() == Some("language");
        let pref = config::language();
        let pref = pref.as_deref().and_then(|c| i18n::LANGS.iter().find(|(l, _)| l.eq_ignore_ascii_case(c)).map(|(l, _)| *l));
        let current = match pref {
            Some(c) => i18n::LANGS.iter().find(|(l, _)| *l == c).map(|(_, n)| n.to_string()).unwrap_or_default(),
            None => tr("System default"),
        };
        let menu = open.then(|| {
            let mut items: Vec<AnyElement> = vec![menu_item("lang-system", tr("System default"), pref.is_none(), cx).on_click(cx.listener(|this, _, _, cx| this.set_language(None, cx))).into_any_element()];
            for (code, name) in i18n::LANGS {
                items.push(menu_item(SharedString::from(format!("lang-{code}")), name, pref == Some(code), cx).on_click(cx.listener(move |this, _, _, cx| this.set_language(Some(code), cx))).into_any_element());
            }
            let list = div()
                .id("menu-language")
                .min_w(px(220.))
                .max_h(px(360.))
                .overflow_y_scroll()
                .p(px(5.))
                .rounded(px(16.))
                .bg(t.menu)
                .shadow_sm()
                .occlude()
                .on_mouse_down_out(cx.listener(|this, _, _, cx| {
                    this.menu = None;
                    cx.notify();
                }))
                .children(items);
            deferred(anchored().anchor(Anchor::TopLeft).snap_to_window_with_margin(px(8.)).child(div().pt(px(6.)).child(list))).priority(1)
        });
        div()
            .relative()
            .child(chip("chip-language", current, open, cx).on_click(cx.listener(|this, _, _, cx| {
                this.menu = if this.menu.as_deref() == Some("language") { None } else { Some("language".into()) };
                cx.notify();
            })))
            .children(menu)
            .into_any_element()
    }

    fn heading(&self, title: &str, sub: &str, cx: &mut Context<Self>) -> AnyElement {
        let t = *Theme::get(cx);
        div()
            .flex()
            .flex_col()
            .gap(px(5.))
            .pb(px(22.))
            .child(div().text_size(px(24.)).font_weight(gpui::FontWeight::MEDIUM).text_color(t.text).child(tr(title)))
            .child(div().text_size(px(13.)).text_color(t.muted).child(tr(sub)))
            .into_any_element()
    }

    fn group(&self, label: &str, rows: Vec<AnyElement>, cx: &mut Context<Self>) -> AnyElement {
        let t = *Theme::get(cx);
        div()
            .flex()
            .flex_col()
            .gap(px(10.))
            .pb(px(24.))
            .child(div().pl(px(2.)).text_size(px(13.)).font_weight(gpui::FontWeight::MEDIUM).text_color(t.text).child(tr(label)))
            .child(
                div()
                    .flex()
                    .flex_col()
                    .px(px(18.))
                    .rounded(px(14.))
                    .bg(t.hover)
                    .children(rows),
            )
            .into_any_element()
    }

    fn row(&self, title: impl Into<SharedString>, sub: Option<String>, right: AnyElement, cx: &mut Context<Self>) -> gpui::Div {
        let t = *Theme::get(cx);
        div()
            .min_h(px(46.))
            .py(px(8.))
            .flex()
            .items_center()
            .gap(px(12.))
            .child(
                div()
                    .flex_1()
                    .min_w_0()
                    .flex()
                    .flex_col()
                    .gap(px(2.))
                    .child(div().text_size(px(13.5)).font_weight(gpui::FontWeight::MEDIUM).text_color(t.text).child(title.into()))
                    .children(sub.map(|s| div().text_size(px(12.5)).line_height(px(18.)).text_color(t.muted).child(s))),
            )
            .child(right)
    }

    fn icon_row(&self, ic: &str, title: impl Into<SharedString>, sub: Option<String>, badge: Option<&str>, right: AnyElement, cx: &mut Context<Self>) -> gpui::Div {
        let t = *Theme::get(cx);
        div()
            .min_h(px(46.))
            .py(px(8.))
            .flex()
            .items_center()
            .gap(px(12.))
            .child(icon(ic, 16., t.soft))
            .child(
                div()
                    .flex_1()
                    .min_w_0()
                    .flex()
                    .flex_col()
                    .gap(px(2.))
                    .child(
                        div()
                            .flex()
                            .items_center()
                            .gap(px(6.))
                            .child(div().text_size(px(13.5)).font_weight(gpui::FontWeight::MEDIUM).text_color(t.text).child(title.into()))
                            .when_some(badge, |d, b| {
                                d.child(div().px(px(6.)).py(px(1.)).rounded(px(5.)).bg(t.accent.opacity(0.15)).text_size(px(10.5)).font_weight(gpui::FontWeight::MEDIUM).text_color(t.accent).child(b.to_string()))
                            }),
                    )
                    .children(sub.map(|s| div().text_size(px(12.5)).line_height(px(18.)).text_color(t.muted).child(s))),
            )
            .child(right)
    }

    fn link(&self, id: impl Into<gpui::ElementId>, label: impl Into<SharedString>, strong: bool, cx: &mut Context<Self>) -> gpui::Stateful<gpui::Div> {
        let t = *Theme::get(cx);
        div()
            .id(id)
            .px(px(8.))
            .py(px(4.))
            .cursor_pointer()
            .text_size(px(12.5))
            .font_weight(gpui::FontWeight::MEDIUM)
            .text_color(if strong { t.text } else { t.muted })
            .hover(|s| s.text_color(t.text))
            .child(label.into())
    }

    fn lead(&self, name: &str, model: &str, cx: &mut Context<Self>) -> AnyElement {
        let t = *Theme::get(cx);
        let slot = div().w(px(20.)).h(px(20.)).flex().flex_none().items_center().justify_center();
        match crate::brand::provider_icon(name, model) {
            Some(i) => slot.child(icon(&crate::brand::icon_path(i), 18., t.text)).into_any_element(),
            None => slot.text_size(px(12.)).text_color(t.muted).child(name.chars().next().map(|c| c.to_uppercase().to_string()).unwrap_or_default()).into_any_element(),
        }
    }

    fn host(url: &str) -> String {
        url.trim_start_matches("https://").trim_start_matches("http://").trim_end_matches('/').to_string()
    }

    fn provider_row(&self, p: &Provider, cx: &mut Context<Self>) -> AnyElement {
        let t = *Theme::get(cx);
        let sub = match p.kind {
            Kind::Account => Some(match (p.connected, &p.model) {
                (true, Some(m)) => format!("{}  ·  {m}", tr("Signed in")),
                (true, None) => tr("Signed in"),
                _ => tr("Not signed in"),
            }),
            Kind::Key => Some(format!("{}{}", p.base_url.as_deref().map(Self::host).unwrap_or_default(), match &p.key_hint {
                Some(h) => format!("  ·  {} {h}", tr("key")),
                None if p.connected => format!("  ·  {}", tr("key from environment")),
                None => format!("  ·  {}", tr("no key yet")),
            })),
            Kind::Local => Some(format!("{}  ·  {}", p.base_url.as_deref().map(Self::host).unwrap_or_default(), tr("no key needed"))),
        };
        let n = p.name.clone();
        let mut right = div().flex().items_center();
        match p.kind {
            Kind::Account => {
                if self.prefs.signing_in.as_deref() == Some(p.name.as_str()) {
                    right = right.child(div().px(px(8.)).child(spinner(SharedString::from(format!("si-{n}")), 15., t.muted)));
                } else if p.connected {
                    let login = p.login.unwrap_or_default();
                    let oauth = p.oauth;
                    let n3 = n.clone();
                    right = right.child(self.link(SharedString::from(format!("out-{n}")), tr("Disconnect"), false, cx).on_click(cx.listener(move |this, _, _, cx| {
                        let res = if oauth { config::remove_key(&n3) } else { config::logout(login) };
                        this.done(res, "Disconnected", true, cx);
                    })));
                } else {
                    let p2 = p.clone();
                    right = right.child(self.link(SharedString::from(format!("in-{n}")), tr("Connect"), true, cx).on_click(cx.listener(move |this, _, _, cx| this.sign_in(&p2, cx))));
                }
            }
            Kind::Key => {
                let n2 = n.clone();
                right = right.child(self.link(SharedString::from(format!("key-{n}")), tr(if p.key_hint.is_some() { "Change key" } else { "Add key" }), p.key_hint.is_none() && !p.connected, cx).on_click(cx.listener(move |this, _, window, cx| {
                    this.prefs.key_for = Some(n2.clone());
                    this.prefs.key.update(cx, |i, cx| i.clear(cx));
                    window.focus(&this.prefs.key.focus_handle(cx), cx);
                    cx.notify();
                })));
            }
            Kind::Local => {}
        }
        if !p.builtin {
            let n3 = n.clone();
            right = right.child(icon_button(SharedString::from(format!("rm-{n}")), "trash", 15., cx, cx.listener(move |this, _, _, cx| {
                let res = config::remove_provider(&n3);
                this.done(res, "Provider removed", true, cx);
            })));
        }
        let editing = self.prefs.key_for.as_deref() == Some(p.name.as_str());
        let lead = self.lead(&p.name, &p.model.clone().unwrap_or_default(), cx);
        let label = if p.builtin { p.label.clone() } else { config::PRESETS.iter().find(|x| x.name == p.name).map(|x| x.label.to_string()).unwrap_or_else(|| p.label.clone()) };
        let row = self.row(label, sub, right.into_any_element(), cx);
        div()
            .flex()
            .flex_col()
            .child(div().flex().items_center().gap(px(12.)).child(lead).child(row.flex_1()))
            .when(editing, |d| {
                d.child(
                    div()
                        .pb(px(12.))
                        .pl(px(32.))
                        .flex()
                        .items_center()
                        .gap(px(8.))
                        .child(field(&self.prefs.key, cx).flex_1())
                        .child(button("key-save", tr("Save"), true, cx).on_click(cx.listener(|this, _, _, cx| this.save_key(cx))))
                        .child(self.link("key-cancel", tr("Cancel"), false, cx).on_click(cx.listener(|this, _, _, cx| {
                            this.prefs.key_for = None;
                            this.prefs.key.update(cx, |i, cx| i.clear(cx));
                            cx.notify();
                        }))),
                )
            })
            .into_any_element()
    }

    fn preset_row(&self, i: usize, cx: &mut Context<Self>) -> AnyElement {
        let p = &config::PRESETS[i];
        let name = p.name;
        let needs_key = p.key;
        let right = self.link(SharedString::from(format!("preset-{name}")), tr(if needs_key { "Add key" } else { "Add" }), false, cx).on_click(cx.listener(move |this, _, window, cx| {
            let res = config::add_preset(name);
            if res.is_ok() && needs_key {
                this.prefs.key_for = Some(name.to_string());
                this.prefs.key.update(cx, |i, cx| i.clear(cx));
                window.focus(&this.prefs.key.focus_handle(cx), cx);
            }
            this.done(res, "Provider added", true, cx);
        }));
        let lead = self.lead(name, p.model, cx);
        let row = self.row(p.label, Some(Self::host(p.url)), right.into_any_element(), cx);
        div().flex().items_center().gap(px(12.)).child(lead).child(row.flex_1()).into_any_element()
    }

    fn add_form(&self, cx: &mut Context<Self>) -> AnyElement {
        let t = *Theme::get(cx);
        let label = |s: &'static str| div().text_size(px(12.)).text_color(t.muted).child(tr(s));
        let mut seg = div().flex().p(px(3.)).gap(px(2.)).rounded(px(16.)).bg(t.field);
        for (i, (_, name)) in PROTOCOLS.iter().enumerate() {
            let on = self.prefs.protocol == i;
            seg = seg.child(
                div()
                    .id(("proto", i))
                    .flex_1()
                    .h(px(28.))
                    .flex()
                    .items_center()
                    .justify_center()
                    .rounded(px(8.))
                    .cursor_pointer()
                    .text_size(px(12.5))
                    .text_color(if on { t.text } else { t.muted })
                    .when(on, |d| d.bg(t.selected))
                    .when(!on, |d| d.hover(|s| s.text_color(t.text)))
                    .child(tr(name))
                    .on_click(cx.listener(move |this, _, _, cx| {
                        this.prefs.protocol = i;
                        cx.notify();
                    })),
            );
        }
        div()
            .flex()
            .flex_col()
            .gap(px(12.))
            .pb(px(26.))
            .child(div().text_size(px(14.)).text_color(t.text).child(tr("Add a provider")))
            .child(div().flex().flex_col().gap(px(6.)).child(label("Format")).child(seg))
            .child(div().flex().gap(px(10.)).child(div().flex_1().flex().flex_col().gap(px(6.)).child(label("Name")).child(field(&self.prefs.name, cx))).child(div().flex_1().flex().flex_col().gap(px(6.)).child(label("Model")).child(field(&self.prefs.model, cx))))
            .child(div().flex().flex_col().gap(px(6.)).child(label("Base URL")).child(field(&self.prefs.url, cx)))
            .child(
                div()
                    .flex()
                    .items_center()
                    .gap(px(10.))
                    .child(toggle("needs-key", self.prefs.needs_key, cx).on_click(cx.listener(|this, _, _, cx| {
                        this.prefs.needs_key = !this.prefs.needs_key;
                        cx.notify();
                    })))
                    .child(div().text_size(px(13.)).text_color(t.soft).child(tr("Needs an API key")))
                    .child(spacer())
                    .child(button("add-cancel", tr("Cancel"), false, cx).on_click(cx.listener(|this, _, _, cx| {
                        this.prefs.adding = false;
                        cx.notify();
                    })))
                    .child(button("add-save", tr("Add provider"), true, cx).on_click(cx.listener(|this, _, _, cx| this.add_provider(cx)))),
            )
            .into_any_element()
    }

    fn page_providers(&self, cx: &mut Context<Self>) -> Vec<AnyElement> {
        let t = *Theme::get(cx);
        let q = self.prefs.provider_search.read(cx).text().trim().to_ascii_lowercase();
        let hits = |name: &str, label: &str| q.is_empty() || name.to_ascii_lowercase().contains(&q) || label.to_ascii_lowercase().contains(&q);
        let mut builtin: Vec<Provider> = self.prefs.providers.iter().filter(|p| p.builtin || p.oauth).cloned().collect();
        for i in 0..config::PRESETS.len() {
            let name = config::PRESETS[i].name;
            if oauth::supports(name) && !builtin.iter().any(|p| p.name == name) {
                builtin.push(config::oauth_placeholder(i));
            }
        }
        let custom: Vec<Provider> = self.prefs.providers.iter().filter(|p| !p.builtin && !p.oauth).cloned().collect();
        let mut out = vec![self.heading("Providers", "Connect accounts or add API keys. Keys stay on this device.", cx)];
        out.push(
            div()
                .h(px(36.))
                .mb(px(18.))
                .px(px(14.))
                .flex()
                .items_center()
                .gap(px(8.))
                .rounded_full()
                .bg(t.field)
                .child(icon("search", 14., t.faint))
                .child(div().flex_1().min_w_0().child(self.prefs.provider_search.clone()))
                .into_any_element(),
        );
        let rows: Vec<AnyElement> = builtin.iter().filter(|p| hits(&p.name, &p.label)).map(|p| self.provider_row(p, cx)).collect();
        if !rows.is_empty() {
            out.push(self.group("Connect", rows, cx));
        }
        let mut rows: Vec<AnyElement> = custom.iter().filter(|p| hits(&p.name, &p.label)).map(|p| self.provider_row(p, cx)).collect();
        for i in 0..config::PRESETS.len() {
            let p = &config::PRESETS[i];
            let dup_ollama = p.name == "ollama-local" && custom.iter().any(|c| c.name == "ollama");
            if !dup_ollama && !custom.iter().any(|c| c.name == p.name) && !oauth::supports(p.name) && hits(p.name, p.label) {
                rows.push(self.preset_row(i, cx));
            }
        }
        if !rows.is_empty() {
            out.push(self.group("API keys", rows, cx));
        }
        if self.prefs.adding {
            out.push(self.add_form(cx));
        } else {
            out.push(
                div()
                    .child(self.link("add-provider", tr("Add a custom provider"), false, cx).on_click(cx.listener(|this, _, window, cx| {
                        this.prefs.adding = true;
                        window.focus(&this.prefs.name.focus_handle(cx), cx);
                        cx.notify();
                    })))
                    .into_any_element(),
            );
        }
        out
    }

    fn color_dot(&self, id: SharedString, color: u32, on: bool, size: f32, _cx: &mut Context<Self>) -> gpui::Stateful<gpui::Div> {
        let c: gpui::Hsla = gpui::rgb(color).into();
        let mark: gpui::Hsla = if crate::theme::is_dark(color) { gpui::white() } else { gpui::black() };
        div()
            .id(id)
            .size(px(size))
            .flex_none()
            .rounded_full()
            .cursor_pointer()
            .bg(c)
            .flex()
            .items_center()
            .justify_center()
            .hover(|s| s.opacity(0.85))
            .when(on, |d| d.child(icon("check", size * 0.55, mark)))
    }

    fn theme_tile(&self, key: &'static str, label: String, colors: (bool, u32, u32, u32), on: bool, cx: &mut Context<Self>) -> AnyElement {
        let t = *Theme::get(cx);
        let (dark, bg, text, accent) = colors;
        let th = crate::theme::build(dark, bg, text, accent, false);
        div()
            .id(SharedString::from(format!("tc-{key}")))
            .w(px(128.))
            .p(px(6.))
            .rounded(px(14.))
            .flex()
            .flex_col()
            .gap(px(8.))
            .cursor_pointer()
            .bg(if on { t.selected } else { t.hover })
            .hover(|s| s.bg(t.selected))
            .on_click(cx.listener(move |_, _, _, cx| crate::theme::Theme::apply(key, cx)))
            .child(
                div()
                    .h(px(70.))
                    .rounded(px(9.))
                    .overflow_hidden()
                    .bg(th.canvas)
                    .flex()
                    .child(div().w(px(30.)).h_full().rounded_l(px(9.)).bg(th.sidebar).flex().flex_col().gap(px(4.)).p(px(6.)).child(div().h(px(3.)).rounded(px(2.)).bg(th.faint)).child(div().h(px(3.)).rounded(px(2.)).bg(th.faint)))
                    .child(
                        div()
                            .flex_1()
                            .p(px(7.))
                            .flex()
                            .flex_col()
                            .gap(px(5.))
                            .child(div().w(px(46.)).h(px(4.)).rounded(px(2.)).bg(th.text))
                            .child(div().w(px(34.)).h(px(4.)).rounded(px(2.)).bg(th.muted))
                            .child(div().mt_auto().h(px(15.)).rounded(px(6.)).bg(th.composer).flex().justify_end().p(px(3.)).child(div().size(px(9.)).rounded_full().bg(th.accent))),
                    ),
            )
            .child(
                div()
                    .px(px(4.))
                    .pb(px(2.))
                    .flex()
                    .items_center()
                    .justify_between()
                    .child(div().text_size(px(12.5)).font_weight(if on { gpui::FontWeight::MEDIUM } else { gpui::FontWeight::NORMAL }).text_color(if on { t.text } else { t.muted }).child(label))
                    .when(on, |d| d.child(icon("check", 13., t.text))),
            )
            .into_any_element()
    }

    pub fn apply_color(&mut self, target: &str, c: u32, cx: &mut Context<Self>) {
        let (bg, text, accent) = crate::theme::colors();
        let custom = crate::theme::Theme::pref() == "custom";
        match target {
            "accent" if !custom => crate::theme::Theme::set_accent(Some(c), cx),
            "accent" => {
                crate::theme::set_custom(bg, text, c);
                crate::theme::Theme::apply("custom", cx);
            }
            "bg" => {
                let text = if crate::theme::is_dark(c) != crate::theme::is_dark(bg) { if crate::theme::is_dark(c) { 0xeceae6 } else { 0x1b1a18 } } else { text };
                crate::theme::set_custom(c, text, accent);
                crate::theme::Theme::apply("custom", cx);
            }
            _ => {
                crate::theme::set_custom(bg, c, accent);
                crate::theme::Theme::apply("custom", cx);
            }
        }
        cx.notify();
    }

    fn color_picker(&self, target: &'static str, current: u32, cx: &mut Context<Self>) -> AnyElement {
        let t = *Theme::get(cx);
        let mut grid = div().flex().flex_col().gap(px(5.));
        for row in crate::theme::palette() {
            let mut r = div().flex().gap(px(5.));
            for c in row {
                r = r.child(self.color_dot(SharedString::from(format!("pk-{target}-{c:06x}")), c, c == current, 22., cx).on_click(cx.listener(move |this, _, _, cx| this.apply_color(target, c, cx))));
            }
            grid = grid.child(r);
        }
        div()
            .py(px(12.))
            .flex()
            .flex_col()
            .gap(px(12.))
            .child(grid)
            .child(
                div()
                    .flex()
                    .items_center()
                    .gap(px(8.))
                    .child(div().w(px(160.)).child(field(&self.prefs.hex, cx)))
                    .child(button("pk-apply", tr("Use this color"), false, cx).on_click(cx.listener(move |this, _, _, cx| {
                        let text = this.prefs.hex.read(cx).text().to_string();
                        match crate::theme::parse_hex(&text) {
                            Some(c) => this.apply_color(target, c, cx),
                            None => this.done(Err(tr("Use a hex color like #4f8cff")), "", false, cx),
                        }
                    })))
                    .child(div().text_size(px(12.)).text_color(t.faint).child(tr("Hex, like #4f8cff"))),
            )
            .into_any_element()
    }

    fn color_row(&self, target: &'static str, label: &str, color: u32, cx: &mut Context<Self>) -> AnyElement {
        let t = *Theme::get(cx);
        let open = self.prefs.color_target == Some(target);
        let chip = div()
            .id(SharedString::from(format!("cr-{target}")))
            .h(px(30.))
            .pl(px(5.))
            .pr(px(10.))
            .flex()
            .items_center()
            .gap(px(8.))
            .rounded(px(15.))
            .cursor_pointer()
            .bg(if open { t.selected } else { t.hover })
            .hover(|s| s.bg(t.selected))
            .child(div().size(px(20.)).rounded_full().bg(gpui::rgb(color)))
            .child(div().text_size(px(12.5)).text_color(t.soft).child(format!("#{color:06x}")))
            .on_click(cx.listener(move |this, _, _, cx| {
                this.prefs.color_target = if this.prefs.color_target == Some(target) { None } else { Some(target) };
                let hex = format!("#{color:06x}");
                this.prefs.hex.update(cx, |i, cx| i.set_text(hex, cx));
                cx.notify();
            }));
        let mut col = div().flex().flex_col().child(self.row(tr(label), None, chip.into_any_element(), cx));
        if open {
            col = col.child(self.color_picker(target, color, cx));
        }
        col.into_any_element()
    }

    fn pick_background_image(&mut self, cx: &mut Context<Self>) {
        let rx = cx.prompt_for_paths(gpui::PathPromptOptions { files: true, directories: false, multiple: false, prompt: Some(tr("Choose").into()) });
        cx.spawn(async move |this, cx| {
            let Ok(Ok(Some(paths))) = rx.await else { return };
            let Some(src) = paths.first().cloned() else { return };
            let ok = src.extension().and_then(|e| e.to_str()).is_some_and(|e| matches!(e.to_ascii_lowercase().as_str(), "png" | "jpg" | "jpeg" | "webp" | "gif" | "bmp"));
            let _ = this.update(cx, |app, cx| {
                if !ok {
                    app.done(Err(tr("Choose a PNG, JPEG, WebP or GIF image")), "", false, cx);
                    return;
                }
                let dir = crate::config::dir().join("backgrounds");
                let _ = std::fs::create_dir_all(&dir);
                let dest = dir.join(src.file_name().unwrap_or_default());
                match std::fs::copy(&src, &dest) {
                    Ok(_) => {
                        let _ = crate::db::set_pref("bg_image", serde_json::json!(dest.to_string_lossy()));
                        crate::theme::Theme::refresh(cx);
                    }
                    Err(e) => app.done(Err(e.to_string()), "", false, cx),
                }
                cx.notify();
            });
        })
        .detach();
    }

    fn page_appearance(&self, cx: &mut Context<Self>) -> Vec<AnyElement> {
        let t = *Theme::get(cx);
        let current = crate::theme::Theme::pref();
        let (bg, text, accent) = crate::theme::colors();
        let mut out = vec![self.heading("Appearance", "Themes, colors, and window layout.", cx)];
        let mut mode_seg = div().flex().p(px(3.)).gap(px(2.)).rounded(px(10.)).bg(t.selected);
        for (key, label) in [("system", "System"), ("light", "Light"), ("dark", "Dark")] {
            let on = current == key || (key == "dark" && !matches!(current.as_str(), "system" | "light"));
            mode_seg = mode_seg.child(
                div()
                    .id(SharedString::from(format!("mode-{key}")))
                    .h(px(26.))
                    .px(px(12.))
                    .flex()
                    .items_center()
                    .rounded(px(7.))
                    .cursor_pointer()
                    .text_size(px(12.5))
                    .text_color(if on { t.text } else { t.muted })
                    .when(on, |d| d.bg(t.canvas))
                    .hover(|s| s.text_color(t.text))
                    .child(tr(label))
                    .on_click(cx.listener(move |_, _, _, cx| crate::theme::Theme::apply(key, cx))),
            );
        }
        let presets_grid = div()
            .py(px(10.))
            .flex()
            .flex_wrap()
            .gap(px(8.))
            .children(crate::theme::PRESETS.iter().map(|p| {
                self.theme_tile(p.key, tr(p.label), (p.dark, p.bg, p.text, p.accent), current == p.key, cx)
            }));
        out.push(self.group(
            "Theme",
            vec![
                self.row(tr("Color mode"), Some(tr("Choose light, dark, or match your system")), mode_seg.into_any_element(), cx).into_any_element(),
                presets_grid.into_any_element(),
            ],
            cx,
        ));
        let selected = crate::companion::selected();
        let switch = toggle("enable-companion", selected.is_some(), cx).on_click(cx.listener(move |_,_,_,cx|{
            let _ = crate::db::set_pref("companion_alpha", serde_json::json!(selected.is_none()));
            cx.notify();
        }));
        let mut rows = vec![self.icon_row("user",tr("Show characters"), Some(tr("Enable the companion and Crew avatars")), Some("Alpha"), switch.into_any_element(), cx).into_any_element()];
        if let Some(current) = selected {
            let glasses=crate::db::pref("companion_glasses").and_then(|v|v.as_bool()).unwrap_or(false);
            rows.push(self.icon_row("round-glasses",tr("Round glasses"),None,None,toggle("glasses",glasses,cx).on_click(cx.listener(move |_,_,_,cx|{
                let _=crate::db::set_pref("companion_glasses",serde_json::json!(!glasses));
                cx.notify();
            })).into_any_element(),cx).into_any_element());
            rows.push(div().py(px(12.)).flex().flex_wrap().gap(px(6.)).children(crate::pip::NAMES.iter().enumerate().map(|(idx,&name)| {
                div().id(("companion-option",idx)).w(px(66.)).py(px(5.)).flex().flex_col().items_center().rounded(px(10.)).cursor_pointer()
                    .when(idx == current,|d|d.bg(t.selected)).when(idx != current,|d|d.hover(|s|s.bg(t.hover)))
                    .child(gpui::img(SharedString::from(format!("companion/happy{idx}.png"))).size(px(54.)))
                    .child(div().text_size(px(11.)).text_color(t.text).child(name))
                    .on_click(cx.listener(move|_,_,_,cx|{
                        let _=crate::db::set_pref("companion_style",serde_json::json!(idx));
                        cx.notify();
                    }))
            })).into_any_element());
        }
        out.push(self.group("Alpha testing", rows, cx));
        out.push(self.group(
            "Colors",
            vec![self.color_row("accent", "Main color", accent, cx), self.color_row("bg", "Background", bg, cx), self.color_row("text", "Text", text, cx)],
            cx,
        ));
        let image = crate::theme::bg_image();
        let image_action = div()
            .flex()
            .gap(px(8.))
            .child(button("bgimg-pick", tr(if image.is_some() { "Change" } else { "Choose image" }), false, cx).on_click(cx.listener(|this, _, _, cx| this.pick_background_image(cx))))
            .when(image.is_some(), |d| {
                d.child(button("bgimg-remove", tr("Remove"), false, cx).on_click(cx.listener(|_, _, _, cx| {
                    let _ = crate::db::set_pref("bg_image", serde_json::Value::Null);
                    crate::theme::Theme::refresh(cx);
                })))
            });
        let image_name = image.as_ref().and_then(|p| p.file_name()).map(|n| n.to_string_lossy().to_string());
        out.push(self.group(
            "Background image",
            vec![self.row(tr("Picture behind your chats"), Some(image_name.unwrap_or_else(|| tr("None"))), image_action.into_any_element(), cx).into_any_element()],
            cx,
        ));
        let rounded = crate::theme::rounded_canvas();
        let dither = crate::theme::dither_backdrop();
        let blur = crate::theme::blur();
        let show_title = crate::theme::show_task_title();
        out.push(self.group(
            "Window",
            vec![
                self.row(tr("Show new task title"), Some(tr("What shall we work on?")), toggle("task-title", show_title, cx).on_click(cx.listener(move |_, _, _, cx| {
                    let _ = crate::db::set_pref("show_task_title", serde_json::json!(!show_title));
                    cx.notify();
                })).into_any_element(), cx).into_any_element(),
                self.row(tr("Use my name"), Some(tr("Occasionally greet me by my local account name when memory is on")),
                    toggle("greeting-name", crate::theme::use_account_name(), cx).on_click(cx.listener(|_,_,_,cx|{
                        let _=crate::db::set_pref("use_account_name",serde_json::json!(!crate::theme::use_account_name()));
                        cx.notify();
                    })).into_any_element(),cx).into_any_element(),
                self.row(tr("Rounded canvas"), Some(tr("Frame pages inside a soft rounded canvas")), toggle("rounded-canvas", rounded, cx).on_click(cx.listener(move |_, _, _, cx| {
                    let _ = crate::db::set_pref("rounded_canvas", serde_json::json!(!rounded));
                    cx.notify();
                })).into_any_element(), cx).into_any_element(),
                self.row(tr("ASCII horizon"), Some(tr("Move the pointer over the letters or click for a ripple")), toggle("dither-bg", dither, cx).on_click(cx.listener(move |_, _, _, cx| {
                    let _ = crate::db::set_pref("dither_backdrop", serde_json::json!(!dither));
                    cx.notify();
                })).into_any_element(), cx).into_any_element(),
                self.row(tr("Horizon motion"), Some(tr("Let the characters shimmer and react to your pointer")),
                    toggle("idle-pixel", crate::theme::idle_pixel(), cx).on_click(cx.listener(|_,_,_,cx|{
                        let _=crate::db::set_pref("idle_pixel",serde_json::json!(!crate::theme::idle_pixel()));
                        cx.notify();
                    })).into_any_element(),cx).into_any_element(),
                self.row(tr("See-through sidebar"), Some(tr("Let the desktop show through the sidebar")), toggle("blur", blur, cx).on_click(cx.listener(move |_, _, window, cx| {
                    let _ = crate::db::set_pref("blur", serde_json::json!(!blur));
                    window.set_background_appearance(if blur { if cfg!(target_os = "linux") { gpui::WindowBackgroundAppearance::Transparent } else { gpui::WindowBackgroundAppearance::Opaque } } else { gpui::WindowBackgroundAppearance::Blurred });
                    crate::theme::Theme::refresh(cx);
                })).into_any_element(), cx).into_any_element(),
            ],
            cx,
        ));
        out.push(
            div()
                .pt(px(4.))
                .flex()
                .items_center()
                .gap(px(10.))
                .child(button("appearance-reset", tr("Reset appearance"), false, cx).on_click(cx.listener(|this, _, window, cx| {
                    this.prefs.color_target = None;
                    window.set_background_appearance(gpui::WindowBackgroundAppearance::Blurred);
                    crate::theme::reset(cx);
                    cx.notify();
                })))
                .child(div().text_size(px(12.5)).text_color(t.faint).child(tr("Restore default colors and sidebar, and turn characters off")))
                .into_any_element(),
        );
        out
    }

    fn route_group(&self, cx: &mut Context<Self>) -> AnyElement {
        let t = *Theme::get(cx);
        let on = crate::route::enabled();
        let route = crate::route::list();
        let options: Vec<(String, String)> = self.last_config.iter().find(|c| c.category == "model").map(|c| c.options.iter().map(|o| (o.value.clone(), o.name.clone())).collect()).unwrap_or_default();
        let name = |v: &str| options.iter().find(|(val, _)| val == v).map(|(_, n)| n.clone()).unwrap_or_else(|| v.to_string());
        let mut rows = vec![self.row(tr("Switch models when one fails"), Some(tr("When a model is rate limited, out of room or down, Route moves the same chat, with its history, to your next model and tries again.")), toggle("route-on", on, cx).on_click(cx.listener(move |_, _, _, cx| {
            crate::route::set_enabled(!on);
            cx.notify();
        })).into_any_element(), cx).into_any_element()];
        if on {
            if route.is_empty() {
                rows.push(div().py(px(8.)).text_size(px(13.)).text_color(t.muted).child(tr("Add two or more models below, in the order to try them.")).into_any_element());
            }
            for (i, m) in route.iter().enumerate() {
                let (up, rm) = (m.clone(), m.clone());
                let actions = div()
                    .flex()
                    .gap(px(4.))
                    .when(i > 0, |d| d.child(icon_button(SharedString::from(format!("route-up-{i}")), "arrow-up", 14., cx, cx.listener(move |_, _, _, cx| {
                        crate::route::move_up(&up);
                        cx.notify();
                    }))))
                    .child(button(SharedString::from(format!("route-rm-{i}")), tr("Remove"), false, cx).on_click(cx.listener(move |_, _, _, cx| {
                        crate::route::toggle(&rm);
                        cx.notify();
                    })))
                    .into_any_element();
                rows.push(self.row(name(m), Some(if i == 0 { tr("Tried first after the model in use") } else { crate::tf!("Then this, step {n}", n = i + 1) }), actions, cx).into_any_element());
            }
            let mut add = div().flex().flex_wrap().gap(px(6.)).py(px(10.));
            for (val, label) in options.iter().filter(|(v, _)| !route.contains(v)).take(40) {
                let v = val.clone();
                add = add.child(
                    div()
                        .id(SharedString::from(format!("route-add-{val}")))
                        .h(px(28.))
                        .px(px(10.))
                        .flex()
                        .items_center()
                        .gap(px(5.))
                        .rounded(px(14.))
                        .cursor_pointer()
                        .bg(t.hover)
                        .hover(|s| s.bg(t.selected))
                        .text_size(px(12.5))
                        .text_color(t.soft)
                        .child(icon("plus", 12., t.muted))
                        .child(label.clone())
                        .on_click(cx.listener(move |_, _, _, cx| {
                            crate::route::toggle(&v);
                            cx.notify();
                        })),
                );
            }
            if options.is_empty() {
                rows.push(div().py(px(8.)).text_size(px(13.)).text_color(t.muted).child(tr("Open a chat once so Vouy can list your models.")).into_any_element());
            } else {
                rows.push(add.into_any_element());
            }
        }
        self.group("Route", rows, cx)
    }

    fn page_general(&self, cx: &mut Context<Self>) -> Vec<AnyElement> {
        let t = *Theme::get(cx);
        let mut out = vec![self.heading("General", "Choose how you write, work and get notified.", cx)];
        let picker = self.language_picker(cx);
        let compact=crate::config::compact_composer();
        out.push(self.group("Writing",vec![
            self.icon_row("composer-mini",tr("Compact composer"),Some(tr("Use a single row in new tasks and chats. Shift+Enter expands it.")),Some("Beta"),
                toggle("beta-composer",compact,cx).on_click(cx.listener(move |_,_,_,cx|{
                    let _=crate::db::set_pref("compact_composer",serde_json::json!(!compact));
                    cx.notify();
                })).into_any_element(),cx).into_any_element()
        ],cx));
        let current_font = crate::db::pref("reply_font").and_then(|v| v.as_str().map(str::to_string)).unwrap_or_else(|| "geist".into());
        let mut font_seg = div().flex().p(px(3.)).gap(px(2.)).rounded(px(10.)).bg(t.hover);
        for (key, label) in crate::markdown::REPLY_FONTS {
            let on = current_font == key;
            font_seg = font_seg.child(
                div()
                    .id(SharedString::from(format!("font-{key}")))
                    .h(px(24.))
                    .px(px(10.))
                    .flex()
                    .items_center()
                    .rounded(px(7.))
                    .cursor_pointer()
                    .text_size(px(12.5))
                    .text_color(if on { t.text } else { t.muted })
                    .when(on, |d| d.bg(t.selected))
                    .hover(|s| s.text_color(t.text))
                    .child(tr(label))
                    .on_click(cx.listener(move |_, _, _, cx| {
                        let _ = crate::db::set_pref("reply_font", serde_json::json!(key));
                        crate::markdown::set_reply_font(key);
                        cx.notify();
                    })),
            );
        }
        out.push(self.group("App", vec![self.row(tr("Reply font"), None, font_seg.into_any_element(), cx).into_any_element(), self.row(tr("Language"), Some(tr("Menus, messages and the agent")), picker, cx).into_any_element()], cx));
        let crew_beta = config::crew_beta_enabled();
        let glide_beta = config::glide_beta_enabled();
        let mut features = vec![
            self.icon_row(
                "crew",
                tr("Crew"),
                Some(tr("Dedicated AI teammates with custom roles, looks, and memory")),
                None,
                toggle("beta-crew", crew_beta, cx)
                    .on_click(cx.listener(move |this, _, _, cx| {
                        let next = !crew_beta;
                        config::set_crew_beta_enabled(next);
                        if !next && this.crew.open {
                            this.crew.open = false;
                            this.crew.inspector_open = false;
                        }
                        cx.notify();
                    }))
                    .into_any_element(),
                cx,
            )
            .into_any_element(),
            self.icon_row(
                "glide",
                tr("Glide"),
                Some(tr("Use apps on your desktop by voice or text")),
                Some("Beta"),
                toggle("beta-glide", glide_beta, cx)
                    .on_click(cx.listener(move |this, _, _, cx| {
                        let next = !glide_beta;
                        config::set_glide_beta_enabled(next);
                        if !next {
                            if this.glide.hud_open {
                                this.close_glide_hud(cx);
                            }
                            if this.glide.open {
                                this.glide.open = false;
                            }
                            // A request still running would keep acting on the desktop.
                            this.cancel_glide_request(cx);
                        }
                        cx.notify();
                    }))
                    .into_any_element(),
                cx,
            )
            .into_any_element(),
        ];
        if glide_beta {
            features.extend(self.glide_rows(cx));
        }
        out.push(self.group("Features", features, cx));
        out.push(self.voice_local_group(cx));
        out.push(self.route_group(cx));
        let on = config::notifications();
        out.push(self.group(
            "Notifications",
            vec![self.row(tr("Notify when a task finishes"), Some(tr("Only while Vouy is in the background")), toggle("notif", on, cx).on_click(cx.listener(move |this, _, _, cx| {
                let res = config::set_notifications(!on);
                this.done(res, if on { "Notifications off" } else { "Notifications on" }, false, cx);
            })).into_any_element(), cx).into_any_element(),
            {
                let snd = crate::db::pref("sound").and_then(|v| v.as_bool()).unwrap_or(true);
                self.row(tr("Play a sound when a task finishes"), Some(tr("Plays the Vouy chime when a task completes")), toggle("sound", snd, cx).on_click(cx.listener(move |_, _, _, cx| {
                    let _ = crate::db::set_pref("sound", serde_json::json!(!snd));
                    if !snd {
                        crate::config::play_done_sound();
                    }
                    cx.notify();
                })).into_any_element(), cx).into_any_element()
            },
            {
                let shown = crate::tray::enabled();
                self.row(tr("Show Vouy in the menu bar"), Some(tr("See running tasks and start a new one from the menu bar")), toggle("menubar", shown, cx).on_click(cx.listener(move |this, _, _, cx| {
                    let _ = crate::db::set_pref("menu_bar", serde_json::json!(!shown));
                    if shown {
                        crate::tray::remove();
                    } else {
                        this.start_tray(cx);
                    }
                    cx.notify();
                })).into_any_element(), cx).into_any_element()
            },
            {
                let awake = crate::db::pref("keep_awake").and_then(|v| v.as_bool()).unwrap_or(true);
                let awake_label = if cfg!(target_os = "macos") {
                    tr("Keep your Mac awake while a task runs")
                } else {
                    tr("Keep computer awake while a task runs")
                };
                self.row(awake_label, Some(tr("Prevents idle sleep during active tasks")), toggle("awake", awake, cx).on_click(cx.listener(move |this, _, _, cx| {
                    let _ = crate::db::set_pref("keep_awake", serde_json::json!(!awake));
                    this.sync_keep_awake();
                    cx.notify();
                })).into_any_element(), cx).into_any_element()
            },
            {
                let rm = crate::config::reduced_motion_enabled();
                self.row(tr("Reduced motion"), Some(tr("Pause automatic character motion and reduce transitions")), toggle("reduced-motion", rm, cx).on_click(cx.listener(move |_, _, _, cx| {
                    crate::config::set_reduced_motion_enabled(!rm);
                    crate::glide_native::sync_overlay(Theme::get(cx), !rm || cx.reduce_motion());
                    cx.notify();
                })).into_any_element(), cx).into_any_element()
            }],
            cx,
        ));
        {
            let count = crate::greet::memory().lines().filter(|l| !l.trim().is_empty()).count();
            let open = button("memory-open", tr("Manage"), false, cx).on_click(cx.listener(|this, _, _, cx| {
                this.show_settings(Section::Memory, cx);
            }));
            let clear_cache = button("cache-clear", tr("Clear cache"), false, cx).on_click(cx.listener(|this, _, _, cx| {
                let dir = crate::config::dir().join("cache");
                let mut bytes: u64 = 0;
                if let Ok(rd) = std::fs::read_dir(&dir) {
                    for e in rd.flatten() {
                        let p = e.path();
                        if p.is_dir() {
                            if let Ok(sub) = std::fs::read_dir(&p) {
                                for f in sub.flatten() {
                                    bytes += f.metadata().map(|m| m.len()).unwrap_or(0);
                                }
                            }
                            let _ = std::fs::remove_dir_all(&p);
                        } else {
                            bytes += e.metadata().map(|m| m.len()).unwrap_or(0);
                            let _ = std::fs::remove_file(&p);
                        }
                    }
                }
                let mb = bytes as f64 / (1024.0 * 1024.0);
                this.done(Ok(()), &format!("Cleared {mb:.1} MB of cache"), false, cx);
            }));
            out.push(self.group(
                "Memory & Storage",
                vec![
                    self.row(tr("What Vouy remembers about you"), Some(if count == 0 { tr("Nothing yet. Add notes or tell Vouy to remember something.") } else { crate::tf!("{count} notes", count = count) }), open.into_any_element(), cx).into_any_element(),
                    self.row(tr("Local cache"), Some(tr("Remove temporary screenshots, greetings, and simulator frames")), clear_cache.into_any_element(), cx).into_any_element(),
                ],
                cx,
            ));
        }
        if cfg!(target_os = "macos") {
            let saved = crate::config::imessage_to();
            let bridge_on = crate::imessage_bridge::enabled();
            let wake_on = crate::imessage_bridge::wake_mac_enabled();
            let has_fda = crate::imessage_bridge::has_full_disk_access();
            let voice_tools = crate::imessage_bridge::detect_local_voice_tools();
            let voice_sub = if voice_tools.is_empty() {
                tr("FaceTime Audio calls from your Mac.")
            } else {
                crate::tf!("Local voice engines: {engines}", engines = voice_tools.join(", "))
            };
            let mut imsg_rows = vec![
                div()
                    .py(px(10.))
                    .flex()
                    .flex_col()
                    .gap(px(10.))
                    .child(
                        div()
                            .flex()
                            .flex_col()
                            .gap(px(2.))
                            .child(div().text_size(px(13.5)).text_color(t.text).child(tr("Text me when a task finishes")))
                            .child(div().text_size(px(12.)).text_color(t.muted).child(tr("Messages sends the task name to this number or email from your Mac."))),
                    )
                    .child(field(&self.prefs.imessage, cx))
                    .child(
                        div()
                            .flex()
                            .justify_end()
                            .gap(px(8.))
                            .when(saved.is_some(), |d| {
                                d.child(button("imsg-test", tr("Send a test"), false, cx).on_click(cx.listener(|this, _, _, cx| {
                                    let res = crate::config::imessage_to().ok_or_else(|| "Add a number or email first".to_string()).and_then(|to| crate::config::send_imessage(&to, &crate::i18n::tr("Hey, it's Vouy. Just checking this reaches you.")));
                                    this.done(res, "Test message sent", false, cx);
                                })))
                            })
                            .child(button("imsg-save", tr("Save"), true, cx).on_click(cx.listener(|this, _, _, cx| {
                                let to = this.prefs.imessage.read(cx).text().trim().to_string();
                                let res = crate::config::set_imessage_to(&to);
                                this.done(res, if to.is_empty() { "iMessage updates off" } else { "iMessage updates on" }, false, cx);
                            }))),
                    )
                    .into_any_element(),
                self.row(
                    tr("24/7 iMessage bridge"),
                    Some(tr("Answer incoming texts from your number even when Vouy is closed. Supports 'in project: task', 'dynamic: task', and 'remind'.")),
                    toggle("imsg-bridge", bridge_on, cx)
                        .on_click(cx.listener(move |this, _, _, cx| {
                            let next = !bridge_on;
                            crate::imessage_bridge::set_enabled(next);
                            if next {
                                let res = if !crate::tides::background_enabled() { crate::tides::set_background(true) } else { Ok(()) };
                                crate::tides::ensure_runner();
                                this.done(res, "24/7 iMessage bridge on", false, cx);
                            } else {
                                this.done(Ok(()), "24/7 iMessage bridge off", false, cx);
                            }
                        }))
                        .into_any_element(),
                    cx,
                )
                .into_any_element(),
                self.row(
                    tr("Wake Mac on incoming text"),
                    Some(tr("Wake your Mac and keep it awake while an iMessage task runs.")),
                    toggle("imsg-wake", wake_on, cx)
                        .on_click(cx.listener(move |_, _, _, cx| {
                            crate::imessage_bridge::set_wake_mac_enabled(!wake_on);
                            cx.notify();
                        }))
                        .into_any_element(),
                    cx,
                )
                .into_any_element(),
            ];
            if bridge_on && !has_fda {
                imsg_rows.push(
                    self.row(
                        tr("Full Disk Access needed"),
                        Some(tr("Allow Vouy to read ~/Library/Messages/chat.db so incoming texts can be answered.")),
                        button("imsg-fda", tr("Open Privacy settings"), false, cx)
                            .on_click(cx.listener(|_, _, _, _| {
                                crate::imessage_bridge::open_full_disk_access_settings();
                            }))
                            .into_any_element(),
                        cx,
                    )
                    .into_any_element(),
                );
            }
            imsg_rows.push(
                self.row(
                    tr("Voice and phone calls"),
                    Some(voice_sub),
                    button("voice-test-call", tr("Test call"), false, cx)
                        .on_click(cx.listener(|this, _, _, cx| {
                            let res = crate::config::imessage_to()
                                .ok_or_else(|| "Add a number or email first".to_string())
                                .and_then(|to| crate::imessage_bridge::call_user(&to, Some("Hey, it's Vouy. Just testing the call.")))
                                .map(|_| ());
                            this.done(res, "Starting FaceTime Audio call", false, cx);
                        }))
                        .into_any_element(),
                    cx,
                )
                .into_any_element(),
            );
            out.push(self.group("iMessage", imsg_rows, cx));
            if cfg!(target_os = "macos") {
                let have_mail = !crate::config::email_to().is_empty();
                let mail_rows = vec![
                    div()
                        .py(px(10.))
                        .flex()
                        .flex_col()
                        .gap(px(10.))
                        .child(div().flex().flex_col().gap(px(2.)).child(div().text_size(px(13.5)).text_color(t.text).child(tr("Email me updates"))).child(div().text_size(px(12.)).text_color(t.muted).child(tr("Sent through Apple Mail with any account you added there, such as iCloud or Gmail."))))
                        .child(field(&self.prefs.email_to, cx))
                        .child(field(&self.prefs.email_from, cx))
                        .child(
                            div()
                                .flex()
                                .justify_end()
                                .gap(px(8.))
                                .when(have_mail, |d| {
                                    d.child(button("mail-test", tr("Send a test"), false, cx).on_click(cx.listener(|this, _, _, cx| {
                                        let res = crate::config::email_all("Vouy", &crate::i18n::tr("Hey, it's Vouy. Just checking this reaches you.")).map(|_| ());
                                        this.done(res, "Test email sent", false, cx);
                                    })))
                                })
                                .child(button("mail-save", tr("Save"), true, cx).on_click(cx.listener(|this, _, _, cx| {
                                    let to = this.prefs.email_to.read(cx).text().trim().to_string();
                                    let from = this.prefs.email_from.read(cx).text().trim().to_string();
                                    let res = crate::config::set_email(&to, &from);
                                    this.done(res, "Email updates saved", false, cx);
                                }))),
                        )
                        .into_any_element(),
                ];
                out.push(self.group("Email", mail_rows, cx));
            }
        }
        {
            let srv_on = crate::remote_server::is_running();
            let port = crate::remote_server::server_port();
            let rc_on = crate::remote_server::remote_control_enabled();
            let glide_remote_on = crate::remote_server::glide_remote_enabled();
            let tools = crate::remote_server::detect_tunnel_tools();
            let tun_url = crate::remote_server::tunnel_url();
            let srv_sub = if srv_on {
                format!("Running on http://127.0.0.1:{port}")
            } else {
                format!("Encrypted personal instance on port {port} (also via `vouy-app remote-serve`)")
            };
            let tun_sub = if let Some(u) = tun_url.as_ref() {
                u.clone()
            } else if tools.is_empty() {
                tr("Install cloudflared, tailscale, or ngrok to expose a secure HTTPS tunnel for mobile or web.")
            } else {
                crate::tf!("Available: {tools}", tools = tools.join(", "))
            };
            let first_tool = tools.first().cloned().unwrap_or_else(|| "cloudflared".into());
            let tun_active = tun_url.is_some();
            let has_pw = crate::remote_server::has_password();
            let pw_sub = if has_pw {
                tr("Password protected")
            } else {
                tr("Protect remote access with a salted server password.")
            };
            let voice_tools = crate::imessage_bridge::detect_local_voice_tools();
            #[cfg(target_os = "linux")]
            let linux_kokoro = crate::linux_voice::models_installed();
            #[cfg(not(target_os = "linux"))]
            let linux_kokoro = false;
            let kokoro_ready = linux_kokoro || voice_tools.iter().any(|tool| tool == "kokoro" || tool == "mlx_audio");
            let kokoro_sub = if kokoro_ready {
                tr("Kokoro voice ready for live calls and mobile audio.")
            } else if !voice_tools.is_empty() {
                crate::tf!("Kokoro not installed. Available: {engines}", engines = voice_tools.join(", "))
            } else {
                tr("Kokoro not installed. Install kokoro or mlx_audio for local voice synthesis.")
            };
            let remote_rows = vec![
                self.row(
                    tr("Personal Vouy server"),
                    Some(srv_sub),
                    toggle("remote-srv", srv_on, cx)
                        .on_click(cx.listener(move |this, _, _, cx| {
                            if srv_on {
                                crate::remote_server::stop_local_background();
                                this.done(Ok(()), "Remote server stopped", false, cx);
                            } else {
                                let res = crate::remote_server::start_local_background(port);
                                this.done(res, "Remote server running", false, cx);
                            }
                        }))
                        .into_any_element(),
                    cx,
                )
                .into_any_element(),
                self.row(
                    tr("Desktop remote control"),
                    Some(tr("Allow paired mobile or web clients to remote-control this desktop instance.")),
                    toggle("remote-ctrl", rc_on, cx)
                        .on_click(cx.listener(move |_, _, _, cx| {
                            crate::remote_server::set_remote_control_enabled(!rc_on);
                            cx.notify();
                        }))
                        .into_any_element(),
                    cx,
                )
                .into_any_element(),
                self.row(
                    tr("Glide from paired devices"),
                    Some(tr("Let paired devices read this computer's screen as text and act on it with Glide.")),
                    toggle("remote-glide", glide_remote_on, cx)
                        .on_click(cx.listener(move |_, _, _, cx| {
                            crate::remote_server::set_glide_remote_enabled(!glide_remote_on);
                            cx.notify();
                        }))
                        .into_any_element(),
                    cx,
                )
                .into_any_element(),
                div()
                    .py(px(10.))
                    .flex()
                    .flex_col()
                    .gap(px(10.))
                    .child(
                        div()
                            .flex()
                            .flex_col()
                            .gap(px(2.))
                            .child(div().text_size(px(13.5)).font_weight(gpui::FontWeight::MEDIUM).text_color(t.text).child(tr("Server password")))
                            .child(div().text_size(px(12.)).text_color(t.muted).child(pw_sub)),
                    )
                    .child(
                        div()
                            .flex()
                            .items_center()
                            .gap(px(8.))
                            .child(div().flex_1().child(field(&self.prefs.remote_pw, cx)))
                            .child(button("remote-pw-save", tr("Save password"), false, cx).on_click(cx.listener(|this, _, _, cx| {
                                let pw = this.prefs.remote_pw.read(cx).text().to_string();
                                let res = crate::remote_server::set_password(&pw);
                                if res.is_ok() {
                                    this.prefs.remote_pw.update(cx, |i, cx| i.set_text(String::new(), cx));
                                }
                                this.done(res, "Server password saved", false, cx);
                            }))),
                    )
                    .into_any_element(),
                self.row(
                    tr("Passkey pairing token"),
                    Some(tr("256-bit cryptographic token for pairing mobile or web clients (AES-256-GCM + salted auth).")),
                    button("remote-passkey", tr("Generate & copy"), false, cx)
                        .on_click(cx.listener(|this, _, _, cx| {
                            // A failed token is never copied: the error shows instead.
                            match crate::remote_server::try_generate_passkey_token() {
                                Ok(tok) => {
                                    cx.write_to_clipboard(gpui::ClipboardItem::new_string(tok));
                                    this.done(Ok(()), "Passkey token copied", false, cx);
                                }
                                Err(e) => this.done(Err(e), "", false, cx),
                            }
                        }))
                        .into_any_element(),
                    cx,
                )
                .into_any_element(),
                self.row(
                    tr("Secure mobile tunnel"),
                    Some(tun_sub),
                    button("remote-tunnel", tr(if tun_active { "Stop tunnel" } else { "Start tunnel" }), !tun_active && !tools.is_empty(), cx)
                        .on_click(cx.listener(move |this, _, _, cx| {
                            if tun_active {
                                crate::remote_server::stop_tunnel();
                                this.done(Ok(()), "Tunnel stopped", false, cx);
                            } else {
                                if !crate::remote_server::is_running() {
                                    let _ = crate::remote_server::start_local_background(port);
                                }
                                let res = crate::remote_server::start_tunnel(&first_tool, port).map(|_| ());
                                this.done(res, "Tunnel started", false, cx);
                            }
                        }))
                        .into_any_element(),
                    cx,
                )
                .into_any_element(),
                self.row(
                    tr("Kokoro voice"),
                    Some(kokoro_sub),
                    div()
                        .px(px(10.))
                        .py(px(4.))
                        .rounded_full()
                        .bg(t.field)
                        .text_size(px(11.5))
                        .font_weight(gpui::FontWeight::MEDIUM)
                        .text_color(if kokoro_ready { t.text } else { t.muted })
                        .child(tr(if kokoro_ready { "Ready" } else { "Not installed" }))
                        .into_any_element(),
                    cx,
                )
                .into_any_element(),
            ];
            out.push(self.group("Remote server & mobile", remote_rows, cx));
            let saved_instances = crate::remote_server::instances();
            let mut inst_rows: Vec<AnyElement> = saved_instances
                .into_iter()
                .enumerate()
                .map(|(idx, inst)| {
                    let id_use = inst.id.clone();
                    let id_del = inst.id.clone();
                    let is_active = inst.active;
                    let title = if inst.name.trim().is_empty() { inst.url.clone() } else { inst.name.clone() };
                    let sub = (!inst.name.trim().is_empty()).then_some(inst.url.clone());
                    self.row(
                        title,
                        sub,
                        div()
                            .flex()
                            .items_center()
                            .gap(px(8.))
                            .child(
                                button(
                                    SharedString::from(format!("remote-inst-use-{idx}")),
                                    tr(if is_active { "Active" } else { "Use" }),
                                    is_active,
                                    cx,
                                )
                                .on_click(cx.listener(move |this, _, _, cx| {
                                    let target = if is_active { None } else { Some(id_use.as_str()) };
                                    let res = crate::remote_server::set_active_instance(target);
                                    this.done(
                                        res,
                                        if is_active { "Switched to local instance" } else { "Active remote instance updated" },
                                        false,
                                        cx,
                                    );
                                })),
                            )
                            .child(
                                button(SharedString::from(format!("remote-inst-del-{idx}")), tr("Remove"), false, cx).on_click(
                                    cx.listener(move |this, _, _, cx| {
                                        let res = crate::remote_server::remove_instance(&id_del);
                                        this.done(res, "Remote instance removed", false, cx);
                                    }),
                                ),
                            )
                            .into_any_element(),
                        cx,
                    )
                    .into_any_element()
                })
                .collect();
            inst_rows.push(
                div()
                    .py(px(10.))
                    .flex()
                    .flex_col()
                    .gap(px(8.))
                    .child(
                        div()
                            .flex()
                            .flex_col()
                            .gap(px(2.))
                            .child(div().text_size(px(13.5)).font_weight(gpui::FontWeight::MEDIUM).text_color(t.text).child(tr("Add remote server")))
                            .child(div().text_size(px(12.)).text_color(t.muted).child(tr("Connect to another Vouy instance over HTTPS or a tunnel."))),
                    )
                    .child(
                        div()
                            .flex()
                            .items_center()
                            .gap(px(8.))
                            .child(div().flex_1().child(field(&self.prefs.inst_name, cx)))
                            .child(div().flex_1().child(field(&self.prefs.inst_url, cx))),
                    )
                    .child(
                        div()
                            .flex()
                            .items_center()
                            .gap(px(8.))
                            .child(div().flex_1().child(field(&self.prefs.inst_token, cx)))
                            .child(button("remote-inst-add", tr("Add"), true, cx).on_click(cx.listener(|this, _, _, cx| {
                                let name = this.prefs.inst_name.read(cx).text().trim().to_string();
                                let url = this.prefs.inst_url.read(cx).text().trim().to_string();
                                let token = this.prefs.inst_token.read(cx).text().trim().to_string();
                                if url.is_empty() {
                                    this.done(Err("Enter a server URL".into()), "", false, cx);
                                    return;
                                }
                                let inst = crate::remote_server::RemoteInstance {
                                    id: String::new(),
                                    name: if name.is_empty() { url.clone() } else { name },
                                    url,
                                    token,
                                    active: crate::remote_server::instances().is_empty(),
                                };
                                let res = crate::remote_server::save_instance(inst);
                                if res.is_ok() {
                                    this.prefs.inst_name.update(cx, |i, cx| i.set_text(String::new(), cx));
                                    this.prefs.inst_url.update(cx, |i, cx| i.set_text(String::new(), cx));
                                    this.prefs.inst_token.update(cx, |i, cx| i.set_text(String::new(), cx));
                                }
                                this.done(res, "Remote server added", false, cx);
                            }))),
                    )
                    .into_any_element(),
            );
            out.push(self.group("Remote instances", inst_rows, cx));
        }
        let label = |s: &'static str| div().text_size(px(12.)).text_color(t.muted).child(tr(s));
        out.push(self.group(
            "Network",
            vec![
                div()
                    .pt(px(6.))
                    .flex()
                    .flex_col()
                    .gap(px(10.))
                    .child(div().flex().flex_col().gap(px(6.)).child(label("Proxy")).child(field(&self.prefs.proxy, cx)))
                    .child(div().flex().flex_col().gap(px(6.)).child(label("Skip proxy for")).child(field(&self.prefs.no_proxy, cx)))
                    .child(div().flex().justify_end().child(button("proxy-save", tr("Save"), true, cx).on_click(cx.listener(|this, _, _, cx| {
                        let url = this.prefs.proxy.read(cx).text().to_string();
                        let np = this.prefs.no_proxy.read(cx).text().to_string();
                        let res = config::set_proxy(&url, &np);
                        this.done(res, "Network settings saved", true, cx);
                    }))))
                    .into_any_element(),
            ],
            cx,
        ));
        out
    }

    fn update_row(&self, cx: &mut Context<Self>) -> AnyElement {
        use crate::update::State;
        let check = |label: String, cx: &mut Context<Self>| button("update-check", label, false, cx).on_click(cx.listener(|this, _, _, cx| this.check_update(false, cx))).into_any_element();
        let (title, sub, action) = match &self.update {
            State::Idle => (tr("Updates"), None, check(tr("Check now"), cx)),
            State::Checking => (tr("Checking for updates"), None, div().into_any_element()),
            State::Latest => (tr("Vouy is up to date"), None, check(tr("Check again"), cx)),
            State::Available(r) => (
                crate::tf!("Vouy {version} is ready", version = r.version),
                (!r.notes.is_empty()).then(|| r.notes.clone()),
                button("update-install", tr("Update and restart"), true, cx).on_click(cx.listener(|this, _, _, cx| this.install_update(cx))).into_any_element(),
            ),
            State::Installing => (tr("Downloading the update"), Some(tr("Vouy restarts when it is ready")), div().into_any_element()),
            State::Failed(e) => (tr("The update did not finish"), Some(tr(e)), check(tr("Try again"), cx)),
        };
        self.row(title, sub, action, cx).into_any_element()
    }

    fn page_about(&self, cx: &mut Context<Self>) -> Vec<AnyElement> {
        let t = *Theme::get(cx);
        let changelog: &[(&str, &str)] = &[
            ("0.1.16", "Characters are now opt-in under Alpha testing. New privacy, motion and Crew controls."),
            ("0.1.15", "Round glasses, upright naps and clearer sidebar labels."),
            ("0.1.14", "Circular context usage, an animated effort slider and an optional new task title."),
            ("0.1.13", "Softer companion lighting, friendlier expressions and project-specific ideas."),
            ("0.1.12", "Larger companions, calmer idle motion and new sleep and sneeze reactions."),
            ("0.1.11", "Rounded inputs, a smaller effort slider below the model list and a simpler welcome screen."),
            ("0.1.10", "A more compact composer, simpler menus, optional companions and run budgets."),
            ("0.1.9", "Interactive 3D companion, compact composer beta and model-specific effort controls."),
            ("0.1.8", "Shared Crew history, queued messages and local project recovery."),
            ("0.1.7", "Image previews and click-to-load video players in AI replies, plus clearer links and a softer desktop overlay."),
            ("0.1.6", "Smoother typing, a borderless composer, and compact sidebar rows with full titles on hover."),
            ("0.1.5", "Linux desktop control hides the system pointer briefly on X11. On Wayland, a blue marker replaces the duplicate arrow."),
            ("0.1.4", "Clearer desktop activity titles, a new action icon, and Firefox History support on Linux."),
            ("0.1.3", "Blue cursor aura, faster desktop hands, live Linux browser & snappier thoughts."),
            ("0.1.2", "Effort slider in the model menu, calmer crew updates & clean emoji rendering."),
            ("0.1.1", "Zero-popup Windows engine, multi-CLI session import & prompt caching controls."),
            ("0.1.0", "First native desktop release with Folios, Crew AI & local workspace tools."),
        ];
        let changelog_rows: Vec<AnyElement> = changelog
            .iter()
            .map(|(ver, note)| {
                self.row(
                    format!("v{ver}"),
                    Some((*note).to_string()),
                    div().into_any_element(),
                    cx,
                )
                .into_any_element()
            })
            .collect();
        vec![
            div()
                .pt(px(24.))
                .flex()
                .flex_col()
                .items_center()
                .gap(px(18.))
                .child(gpui::img("icon/vouy-full.png").size(px(112.)))
                .child(crate::ui::wordmark(34., t.text))
                .child(div().text_size(px(13.5)).text_color(t.muted).child(crate::tf!("by {company}", company = "Woozlit")))
                .child(div().text_size(px(12.)).text_color(t.faint).child(crate::tf!("Version {version}", version = env!("CARGO_PKG_VERSION"))))
                .into_any_element(),
            div().h(px(28.)).into_any_element(),
            self.group("Updates", vec![self.update_row(cx), {
                let on = crate::update::auto();
                self.row(tr("Check for updates when Vouy opens"), Some(tr("Vouy asks vo.uy/agents for the newest version. Nothing about you is sent.")), toggle("auto-update", on, cx).on_click(cx.listener(move |_, _, _, cx| {
                    let _ = crate::db::set_pref("auto_update", serde_json::json!(!on));
                    cx.notify();
                })).into_any_element(), cx).into_any_element()
            }], cx),
            self.group("What's new", changelog_rows, cx),
            self.group(
                "Crash reports",
                vec![match crate::crash::latest() {
                    Some((path, secs)) => {
                        let p = path.clone();
                        let actions = div()
                            .flex()
                            .gap(px(8.))
                            .child(button("crash-show", tr("Show file"), false, cx).on_click(move |_, _, _| crate::config::reveal(p.parent().unwrap_or(&p))))
                            .child(button("crash-copy", tr("Copy report"), true, cx).on_click(cx.listener(move |this, _, _, cx| {
                                cx.write_to_clipboard(gpui::ClipboardItem::new_string(crate::crash::read(&path)));
                                crate::crash::mark_seen(secs);
                                this.done(Ok(()), "Report copied", false, cx);
                            })))
                            .into_any_element();
                        self.row(tr("Last crash"), Some(crate::crash::ago(secs)), actions, cx).into_any_element()
                    }
                    None => self.row(tr("No crashes"), Some(tr("Reports stay on this computer. Nothing is sent.")), div().into_any_element(), cx).into_any_element(),
                }],
                cx,
            ),
        ]
    }

    fn page_skills(&self, cx: &mut Context<Self>) -> Vec<AnyElement> {
        let t = *Theme::get(cx);
        let mut out = vec![self.heading("Skills", "Instructions the agent loads when a task needs them.", cx)];
        let skills = config::skills();
        let rows: Vec<AnyElement> = if skills.is_empty() {
            vec![div().py(px(10.)).text_size(px(13.)).text_color(t.muted).child(tr("No skills installed yet")).into_any_element()]
        } else {
            skills
                .iter()
                .enumerate()
                .map(|(i, sk)| {
                    let path = sk.path.clone();
                    let mut desc = sk.description.clone();
                    if desc.chars().count() > 110 {
                        desc = desc.chars().take(110).collect::<String>() + "…";
                    }
                    self.row(sk.name.clone(), Some(desc), icon_button(("rm-skill", i), "trash", 15., cx, cx.listener(move |this, _, _, cx| {
                        let res = config::remove_skill(&path);
                        this.done(res, "Skill moved to ~/.vouy/trash", false, cx);
                    })).into_any_element(), cx)
                    .into_any_element()
                })
                .collect()
        };
        out.push(self.group(&format!("{}  {}", tr("Installed"), skills.len()), rows, cx));
        out.push(
            div()
                .flex()
                .gap(px(8.))
                .child(button("add-skill", tr("Add skill folder"), false, cx).on_click(cx.listener(|_, _, _, cx| {
                    let rx = cx.prompt_for_paths(gpui::PathPromptOptions { files: false, directories: true, multiple: false, prompt: Some(tr("Add skill").into()) });
                    cx.spawn(async move |this, cx| {
                        if let Ok(Ok(Some(paths))) = rx.await
                            && let Some(p) = paths.first().cloned()
                        {
                            let _ = this.update(cx, |app, cx| {
                                let res = config::add_skill(&p).map(|_| ());
                                app.done(res, "Skill added", false, cx);
                            });
                        }
                    })
                    .detach();
                })))
                .child(button("open-skills", tr("Open skills folder"), false, cx).on_click(|_, _, _| {
                    let _ = std::fs::create_dir_all(config::skills_dir());
                    config::reveal(&config::skills_dir());
                }))
                .into_any_element(),
        );
        out
    }

    fn page_shortcuts(&self, cx: &mut Context<Self>) -> Vec<AnyElement> {
        let t = *Theme::get(cx);
        let m = if cfg!(target_os = "macos") { "⌘" } else { "Ctrl " };
        let list = [
            ("New task", format!("{m}N")),
            ("Search tasks", format!("{m}K")),
            ("Open folder", format!("{m}O")),
            ("Focus the composer", format!("{m}L")),
            ("Stop the running task", format!("{m}.")),
            ("Show or hide the sidebar", format!("{m}B")),
            ("Show or hide the right panel", format!("{m}J")),
            ("Settings", format!("{m},")),
            ("Send", "Enter".into()),
            ("Commands", "/".into()),
            ("Quit", format!("{m}Q")),
        ];
        let rows = list.iter().map(|(a, k)| self.row(tr(a), None, div().font_family("Geist Mono").text_size(px(12.5)).text_color(t.muted).child(k.clone()).into_any_element(), cx).into_any_element()).collect();
        vec![self.heading("Shortcuts", "Everything you can do without the mouse.", cx), self.group("Keyboard", rows, cx)]
    }

    fn page_usage(&self, cx: &mut Context<Self>) -> Vec<AnyElement> {
        let t = *Theme::get(cx);
        let mut out = vec![self.heading("Usage", "Local tokens, daily activity, and estimated cost.", cx)];
        let Some(u) = self.prefs.usage.clone() else {
            out.push(div().py(px(24.)).flex().justify_center().child(spinner("usage-spin", 16., t.muted)).into_any_element());
            return out;
        };
        let stat = |label: String, value: String, sub: String, sep: bool| {
            div()
                .flex_1()
                .when(sep, |d| d.pl(px(20.)).border_l_1().border_color(t.line_strong))
                .py(px(4.))
                .flex()
                .flex_col()
                .gap(px(4.))
                .child(div().text_size(px(12.)).text_color(t.muted).child(label))
                .child(div().text_size(px(24.)).font_weight(gpui::FontWeight::MEDIUM).text_color(t.text).child(value))
                .child(div().text_size(px(12.5)).text_color(t.soft).child(sub))
        };
        out.push(
            div()
                .pb(px(28.))
                .flex()
                .gap(px(20.))
                .child(stat(tr("Last 7 days"), crate::usage::short(u.week_input + u.week_output), crate::usage::usd(u.week_cost), false))
                .child(stat(tr("All time"), crate::usage::short(u.total_input + u.total_output), crate::usage::usd(u.total_cost), true))
                .child(stat(tr("Tasks"), u.tasks.to_string(), tr("Local sessions"), true))
                .into_any_element(),
        );
        if !u.daily.is_empty() {
            let max_day = u.daily.iter().copied().max().unwrap_or(0).max(1);
            let weeks = u.daily.len() / 7;
            let mut cols = div().w_full().flex().justify_between().gap(px(3.)).py(px(6.));
            for w in 0..weeks {
                let mut col = div().flex().flex_col().gap(px(3.));
                for d in 0..7 {
                    let v = u.daily[w * 7 + d];
                    let color = if v == 0 {
                        t.hover
                    } else {
                        let ratio = (v as f32 / max_day as f32).clamp(0.18, 1.0);
                        t.accent.opacity(0.28 + ratio * 0.72)
                    };
                    col = col.child(div().size(px(12.)).rounded(px(3.)).bg(color));
                }
                cols = cols.child(col);
            }
            out.push(
                div()
                    .pb(px(28.))
                    .flex()
                    .flex_col()
                    .gap(px(10.))
                    .child(div().text_size(px(13.)).font_weight(gpui::FontWeight::MEDIUM).text_color(t.text).child(tr("Activity")))
                    .child(cols)
                    .into_any_element(),
            );
        }
        let pair_cost = |i: u64, o: u64, c: f64| {
            div()
                .flex()
                .items_center()
                .gap(px(10.))
                .text_size(px(12.5))
                .child(div().text_color(t.muted).child(crate::tf!("{input} in, {output} out", input = crate::usage::short(i), output = crate::usage::short(o))))
                .child(div().font_weight(gpui::FontWeight::MEDIUM).text_color(t.text).child(crate::usage::usd(c)))
                .into_any_element()
        };
        if !u.rows.is_empty() {
            let rows = u
                .rows
                .iter()
                .take(30)
                .map(|r| {
                    let label = self.prefs.providers.iter().find(|p| p.name == r.provider).map(|p| p.label.clone()).unwrap_or_else(|| r.provider.clone());
                    let sub = crate::tf!("{provider}, {calls} requests", provider = label, calls = r.calls);
                    self.row(r.model.clone(), Some(sub), pair_cost(r.input, r.output, r.cost), cx).into_any_element()
                })
                .collect();
            out.push(self.group("By model", rows, cx));
        }
        if !u.task_rows.is_empty() {
            let rows = u
                .task_rows
                .iter()
                .take(20)
                .map(|r| {
                    let sub = if r.calls == 1 { tr("1 request") } else { crate::tf!("{calls} requests", calls = r.calls) };
                    self.row(r.title.clone(), Some(sub), pair_cost(r.input, r.output, r.cost), cx).into_any_element()
                })
                .collect();
            out.push(self.group("By task", rows, cx));
        }
        out
    }

    fn page_runtime(&self, cx: &mut Context<Self>) -> Vec<AnyElement> {
        let t = *Theme::get(cx);
        let pct = config::auto_compact_percent();
        let mut compact_seg = div().flex().p(px(3.)).gap(px(2.)).rounded(px(10.)).bg(t.hover);
        for (val, label) in [(45u8, "45%"), (65u8, "65%"), (80u8, "80%")] {
            let on = pct == val;
            compact_seg = compact_seg.child(
                div()
                    .id(SharedString::from(format!("cmp-{val}")))
                    .h(px(24.))
                    .px(px(10.))
                    .flex()
                    .items_center()
                    .rounded(px(7.))
                    .cursor_pointer()
                    .text_size(px(12.5))
                    .text_color(if on { t.text } else { t.muted })
                    .when(on, |d| d.bg(t.selected))
                    .hover(|s| s.text_color(t.text))
                    .child(label)
                    .on_click(cx.listener(move |this, _, _, cx| {
                        let res = config::set_auto_compact_percent(val);
                        this.done(res, "Compaction threshold updated", true, cx);
                    })),
            );
        }
        let team = config::agent_team_enabled();
        let persist = config::persistent_mode_enabled();
        let comp = config::computer_use_enabled();
        let mut out = vec![self.heading("Agent & Runtime", "Choose how much work a turn can do and which tools it can use.", cx)];
        let budget = crate::db::pref("run_budget").unwrap_or_else(||serde_json::json!("standard"));
        let mut limits = div().flex().gap(px(3.)).rounded(px(10.)).bg(t.selected).p(px(3.));
        for (key,label) in [("quick","Quick"),("focused","Focused"),("standard","Standard")] {
            limits=limits.child(div().id(key).px(px(9.)).py(px(5.)).rounded(px(7.)).text_size(px(12.))
                .text_color(t.soft).cursor_pointer().when(budget==key,|d|d.bg(t.canvas).text_color(t.text))
                .hover(|d|d.text_color(t.text))
                .on_click(cx.listener(move|this,_,_,cx|{
                    let res=crate::db::set_pref("run_budget",serde_json::json!(key));
                    this.done(res,"Run budget saved. Restart Vouy to apply it to all chats.",false,cx);
                })).child(tr(label)));
        }
        let detail=match budget.as_str(){
            Some("quick")=>"6 steps and 32k estimated input tokens per turn.",
            Some("focused")=>"16 steps and 128k estimated input tokens per turn.",
            _=>"24 steps per turn. No input token limit.",
        };
        out.push(self.group("Run budget",vec![
            self.row(tr("Agent limits"),Some(tr(detail)),limits.into_any_element(),cx).into_any_element(),
            div().py(px(10.)).text_size(px(12.)).text_color(t.muted)
                .child(tr("Estimates include repeated input. Output, compaction and separate agents can add cost. Restart after changing limits.")).into_any_element()
        ],cx));
        out.push(self.group(
            "Autonomy & Speed",
            vec![
                self.icon_row(
                    "sliders",
                    tr("Persistent mode"),
                    Some(tr("Keep working autonomously, self-heal errors, and verify before finishing")),
                    None,
                    toggle("cap-persist", persist, cx)
                        .on_click(cx.listener(move |_, _, _, cx| {
                            let _ = crate::db::set_pref("persistent_mode", serde_json::json!(!persist));
                            cx.notify();
                        }))
                        .into_any_element(),
                    cx,
                )
                .into_any_element(),
                self.icon_row(
                    "clock",
                    tr("Auto-compaction threshold"),
                    Some(tr("Compact older turns earlier to save tokens and keep replies fast")),
                    None,
                    compact_seg.into_any_element(),
                    cx,
                )
                .into_any_element(),
            ],
            cx,
        ));
        let fast_path = crate::config::trivial_fast_path_enabled();
        let prompt_caching = crate::config::prompt_caching_enabled();
        let cache_warming = crate::config::cache_warming_enabled();
        let max_agents = crate::crew::max_concurrent_agents();
        let mut conc_seg = div().flex().p(px(3.)).gap(px(2.)).rounded(px(10.)).bg(t.selected);
        for n in [2usize, 4, 6, 8] {
            let on = max_agents == n;
            conc_seg = conc_seg.child(
                div()
                    .id(SharedString::from(format!("conc-{n}")))
                    .h(px(26.))
                    .px(px(10.))
                    .flex()
                    .items_center()
                    .rounded(px(7.))
                    .cursor_pointer()
                    .text_size(px(12.))
                    .text_color(if on { t.text } else { t.muted })
                    .when(on, |d| d.bg(t.canvas))
                    .hover(|s| s.text_color(t.text))
                    .child(format!("{n}"))
                    .on_click(cx.listener(move |_, _, _, cx| {
                        let _ = crate::db::set_pref("max_concurrent_agents", serde_json::json!(n));
                        cx.notify();
                    })),
            );
        }

        if let Some(chip) = self.config_chip("thought_level", cx) {
            out.push(self.group("Reasoning & effort", vec![chip], cx));
        }

        let img_model = crate::multimodal::configured_image_model();
        let mut img_seg = div().flex().flex_wrap().p(px(3.)).gap(px(2.)).rounded(px(10.)).bg(t.selected);
        for (val, lbl) in [
            ("openai/gpt-image-1", "GPT Image 1"),
            ("openai/dall-e-3", "DALL-E 3"),
            ("openrouter/black-forest-labs/flux.2-pro", "Flux 2 Pro"),
        ] {
            let on = img_model == val;
            let v = val.to_string();
            img_seg = img_seg.child(
                div()
                    .id(SharedString::from(format!("imgm-{val}")))
                    .h(px(26.))
                    .px(px(9.))
                    .flex()
                    .items_center()
                    .rounded(px(7.))
                    .cursor_pointer()
                    .text_size(px(12.))
                    .text_color(if on { t.text } else { t.muted })
                    .when(on, |d| d.bg(t.canvas))
                    .child(lbl)
                    .on_click(cx.listener(move |_, _, _, cx| {
                        let _ = crate::db::set_pref("image_model", serde_json::json!(v));
                        cx.notify();
                    })),
            );
        }

        let aud_model = crate::multimodal::configured_audio_model();
        let mut aud_seg = div().flex().p(px(3.)).gap(px(2.)).rounded(px(10.)).bg(t.selected);
        for (val, lbl) in [("local/kokoro", "Local Neural"), ("openai/tts-1", "OpenAI TTS")] {
            let on = aud_model == val;
            let v = val.to_string();
            aud_seg = aud_seg.child(
                div()
                    .id(SharedString::from(format!("audm-{val}")))
                    .h(px(26.))
                    .px(px(9.))
                    .flex()
                    .items_center()
                    .rounded(px(7.))
                    .cursor_pointer()
                    .text_size(px(12.))
                    .text_color(if on { t.text } else { t.muted })
                    .when(on, |d| d.bg(t.canvas))
                    .child(lbl)
                    .on_click(cx.listener(move |_, _, _, cx| {
                        let _ = crate::db::set_pref("audio_model", serde_json::json!(v));
                        cx.notify();
                    })),
            );
        }

        let vid_model = crate::multimodal::configured_video_model();
        let mut vid_seg = div().flex().p(px(3.)).gap(px(2.)).rounded(px(10.)).bg(t.selected);
        for (val, lbl) in [("", "Off"), ("gemini/veo-2", "Veo"), ("openai/sora", "Sora")] {
            let on = vid_model == val;
            let v = val.to_string();
            vid_seg = vid_seg.child(
                div()
                    .id(SharedString::from(format!("vidm-{lbl}")))
                    .h(px(26.))
                    .px(px(9.))
                    .flex()
                    .items_center()
                    .rounded(px(7.))
                    .cursor_pointer()
                    .text_size(px(12.))
                    .text_color(if on { t.text } else { t.muted })
                    .when(on, |d| d.bg(t.canvas))
                    .child(lbl)
                    .on_click(cx.listener(move |_, _, _, cx| {
                        let _ = crate::db::set_pref("video_model", serde_json::json!(v));
                        cx.notify();
                    })),
            );
        }

        out.push(self.group(
            "Multimodal models",
            vec![
                self.icon_row("image", tr("Image generation"), Some(tr("Provider used when generating or editing images")), None, img_seg.into_any_element(), cx).into_any_element(),
                self.icon_row("mic", tr("Audio & voice"), Some(tr("Local Kokoro/Whisper or cloud speech synthesis")), None, aud_seg.into_any_element(), cx).into_any_element(),
                self.icon_row("cube", tr("Video generation"), Some(tr("Honest routing to configured video provider")), None, vid_seg.into_any_element(), cx).into_any_element(),
            ],
            cx,
        ));

        let caps = vec![
            self.icon_row(
                "bolt",
                tr("Prompt caching"),
                Some(tr("Reuse system prompt, skills, and conversation prefixes across turns to cut latency and input token cost")),
                None,
                toggle("cap-pcache", prompt_caching, cx)
                    .on_click(cx.listener(move |_, _, _, cx| {
                        crate::config::set_prompt_caching_enabled(!prompt_caching);
                        cx.notify();
                    }))
                    .into_any_element(),
                cx,
            )
            .into_any_element(),
            self.icon_row(
                "clock",
                tr("Keep Anthropic cache warm"),
                Some(tr("Gently refreshes Claude's 5-minute prompt cache during short pauses in active coding sessions so follow-up turns avoid full cache writes")),
                None,
                toggle("cap-warmer", cache_warming, cx)
                    .on_click(cx.listener(move |_, _, _, cx| {
                        crate::config::set_cache_warming_enabled(!cache_warming);
                        cx.notify();
                    }))
                    .into_any_element(),
                cx,
            )
            .into_any_element(),
            self.icon_row(
                "bolt",
                tr("Compact greeting context"),
                Some(tr("Trim heavy workspace dumps on simple greetings like 'hi' while keeping full skills, thinking, and tools active for real tasks")),
                None,
                toggle("cap-fastpath", fast_path, cx)
                    .on_click(cx.listener(move |_, _, _, cx| {
                        crate::config::set_trivial_fast_path_enabled(!fast_path);
                        cx.notify();
                    }))
                    .into_any_element(),
                cx,
            )
            .into_any_element(),
            self.icon_row(
                "crew",
                tr("Max parallel agents"),
                Some(tr("Maximum concurrent Crew agents and parallel delegations")),
                None,
                conc_seg.into_any_element(),
                cx,
            )
            .into_any_element(),
            self.icon_row(
                "agent",
                tr("Currents"),
                Some(tr("Consult multiple models in parallel and synthesize the strongest answer")),
                None,
                toggle("cap-team", team, cx)
                    .on_click(cx.listener(move |_, _, _, cx| {
                        let _ = crate::db::set_pref("agent_team", serde_json::json!(!team));
                        cx.notify();
                    }))
                    .into_any_element(),
                cx,
            )
            .into_any_element(),
            self.icon_row(
                "laptop",
                tr("Computer use"),
                Some(tr("Allow Vouy and Glide to inspect open apps, capture the screen, and automate desktop actions across macOS, Linux, and Windows")),
                None,
                toggle("cap-cu", comp, cx)
                    .on_click(cx.listener(move |_, _, _, cx| {
                        let _ = crate::db::set_pref("computer_use", serde_json::json!(!comp));
                        cx.notify();
                    }))
                    .into_any_element(),
                cx,
            )
            .into_any_element(),
        ];
        out.push(self.group("Capabilities & limits", caps, cx));
        out
    }

    /// Glide sub-settings: when screenshots may be sent, and Ghost mode.
    fn glide_rows(&self, cx: &mut Context<Self>) -> Vec<AnyElement> {
        let t = *Theme::get(cx);
        let vision = config::glide_vision();
        let mut seg = div().flex().p(px(3.)).gap(px(2.)).rounded(px(10.)).bg(t.hover);
        for (key, label) in [("auto", "Auto"), ("always", "Always"), ("never", "Never")] {
            let on = vision == key;
            seg = seg.child(
                div()
                    .id(SharedString::from(format!("glide-vision-{key}")))
                    .h(px(24.))
                    .px(px(10.))
                    .flex()
                    .items_center()
                    .rounded(px(7.))
                    .cursor_pointer()
                    .text_size(px(12.5))
                    .text_color(if on { t.text } else { t.muted })
                    .when(on, |d| d.bg(t.selected))
                    .hover(|s| s.text_color(t.text))
                    .child(tr(label))
                    .on_click(cx.listener(move |_, _, _, cx| {
                        config::set_glide_vision(key);
                        cx.notify();
                    })),
            );
        }
        let ghost = config::glide_ghost_mode();
        vec![
            self.icon_row(
                "image",
                tr("Glide screenshots"),
                Some(tr("Glide reads apps as text. Auto sends a screenshot only when an app shows little text or you ask how something looks.")),
                None,
                seg.into_any_element(),
                cx,
            )
            .into_any_element(),
            self.icon_row(
                "desktop-action",
                tr("Ghost mode"),
                Some(tr("Act on buttons and fields without moving your pointer or typing. Some apps only work in Live mode.")),
                None,
                toggle("glide-ghost", ghost, cx)
                    .on_click(cx.listener(move |this, _, _, cx| {
                        let mode = if ghost { crate::glide_ui::GlideMode::Live } else { crate::glide_ui::GlideMode::Ghost };
                        this.set_glide_mode(mode, cx);
                    }))
                    .into_any_element(),
                cx,
            )
            .into_any_element(),
            {
                let auto = config::glide_auto_ghost();
                self.icon_row(
                    "desktop-action",
                    tr("Switch to Ghost when I'm busy"),
                    Some(tr("If you take back the mouse or keyboard twice in 20 seconds, Glide moves to Ghost mode instead of asking.")),
                    None,
                    toggle("glide-auto-ghost", auto, cx)
                        .on_click(cx.listener(move |_, _, _, cx| {
                            config::set_glide_auto_ghost(!auto);
                            cx.notify();
                        }))
                        .into_any_element(),
                    cx,
                )
                .into_any_element()
            },
            {
                let web = config::glide_web() == "auto";
                self.icon_row(
                    "globe",
                    tr("Read browser pages"),
                    Some(tr("In Chrome, Edge, Brave and other Chromium browsers with remote debugging on, Glide reads the page itself and clicks without moving your pointer.")),
                    None,
                    toggle("glide-web", web, cx)
                        .on_click(cx.listener(move |_, _, _, cx| {
                            config::set_glide_web(if web { "off" } else { "auto" });
                            crate::glide_native::sync_web();
                            cx.notify();
                        }))
                        .into_any_element(),
                    cx,
                )
                .into_any_element()
            },
        ]
    }

    fn page_memory(&self, cx: &mut Context<Self>) -> Vec<AnyElement> {
        let t = *Theme::get(cx);
        let mem_on = crate::memory::enabled();
        let rows_data = crate::memory::list_all();
        let mut out = vec![self.heading("Memory", "Persistent global and project-scoped memory stored in local SQLite. API keys and secrets are automatically blocked.", cx)];
        out.push(self.group(
            "Memory settings",
            vec![self.row(
                tr("Enable persistent memory"),
                Some(tr("Retrieve relevant preferences and project decisions across sessions without bloating every prompt")),
                toggle("mem-master", mem_on, cx)
                    .on_click(cx.listener(move |_, _, _, cx| {
                        crate::memory::set_enabled(!mem_on);
                        cx.notify();
                    }))
                    .into_any_element(),
                cx,
            )
            .into_any_element()],
            cx,
        ));
        let add_row = div()
            .py(px(10.))
            .flex()
            .items_center()
            .gap(px(8.))
            .child(div().flex_1().child(field(&self.prefs.memory_note, cx)))
            .child(button("mem-add-global", tr("Add Global"), true, cx).on_click(cx.listener(|this, _, _, cx| this.add_memory_note("global", cx))))
            .child(button("mem-add-proj", tr("Add Project"), false, cx).on_click(cx.listener(|this, _, _, cx| this.add_memory_note("project", cx))));
        out.push(self.group("Add a memory", vec![add_row.into_any_element()], cx));
        if rows_data.is_empty() {
            out.push(div().pt(px(12.)).text_size(px(13.)).text_color(t.muted).child(tr("Nothing saved yet. Add a note above or tell Vouy to remember something in chat.")).into_any_element());
        } else {
            let rows: Vec<AnyElement> = rows_data
                .into_iter()
                .map(|row| {
                    let id = row.id;
                    let enabled = row.enabled;
                    let scope_label = if row.scope == "project" {
                        let folder = std::path::Path::new(&row.project_path)
                            .file_name()
                            .map(|n| n.to_string_lossy().to_string())
                            .unwrap_or_else(|| "Project".into());
                        format!("Project · {folder}")
                    } else {
                        "Global".into()
                    };
                    div()
                        .py(px(10.))
                        .flex()
                        .items_center()
                        .justify_between()
                        .gap(px(10.))
                        .child(
                            div()
                                .flex_1()
                                .min_w_0()
                                .flex()
                                .flex_col()
                                .gap(px(3.))
                                .child(
                                    div()
                                        .text_size(px(13.5))
                                        .text_color(if enabled { t.text } else { t.faint })
                                        .child(row.content),
                                )
                                .child(
                                    div()
                                        .flex()
                                        .items_center()
                                        .gap(px(6.))
                                        .text_size(px(11.5))
                                        .text_color(t.faint)
                                        .child(scope_label)
                                        .child("·")
                                        // A stored Glide shortcut reads as one, not as its category key.
                                        .child(if row.category == crate::glide_macro::CATEGORY { tr("Glide shortcut") } else { row.category }),
                                ),
                        )
                        .child(
                            toggle(SharedString::from(format!("mem-en-{id}")), enabled, cx).on_click(cx.listener(move |_, _, _, cx| {
                                let _ = crate::memory::set_item_enabled(id, !enabled);
                                cx.notify();
                            })),
                        )
                        .child(
                            icon_button(SharedString::from(format!("mem-del-{id}")), "close", 13., cx, cx.listener(move |this, _, _, cx| {
                                let res = crate::memory::remove(id);
                                this.done(res, "Memory deleted", false, cx);
                            }))
                            .size(px(24.))
                            .rounded_full(),
                        )
                        .into_any_element()
                })
                .collect();
            out.push(self.group("Saved memories", rows, cx));
        }
        out
    }

    fn start_import(&mut self, source: Option<crate::import::Source>, cx: &mut Context<Self>) {
        if self.prefs.importing { return; }
        self.prefs.importing = true;
        cx.notify();
        cx.spawn(async move |this, cx| {
            let result = cx.background_executor().spawn(async move {
                let result = source.map_or_else(crate::import::import_all, crate::import::import_source);
                (result, crate::threads::load())
            }).await;
            let _ = this.update(cx, |app, cx| {
                app.prefs.importing = false;
                app.projects = result.1;
                match result.0 {
                    Ok(r) => app.done(Ok(()), &format!("Imported {} sessions and {} projects.", r.imported_sessions, r.imported_projects), false, cx),
                    Err(e) => app.done(Err(e), "", false, cx),
                }
            });
        }).detach();
    }

    fn page_import(&self, cx: &mut Context<Self>) -> Vec<AnyElement> {
        if self.prefs.importing {
            return vec![crate::ui::working_indicator("import-progress", tr("Reading chat history"), cx).into_any_element()];
        }
        let scans = self.prefs.scans.clone().unwrap_or_default();
        let total_sessions: usize = scans.iter().map(|s| s.sessions).sum();
        let total_projects: usize = scans.iter().map(|s| s.projects).sum();
        let mut out = vec![self.heading(
            "Import",
            "Bring your existing projects, chats, and session history from Claude Code, Codex, OpenCode, Antigravity, Gemini CLI, Cursor, Aider, and Continue right into Vouy so you can keep going.",
            cx,
        )];
        let summary = if total_sessions == 0 && total_projects == 0 {
            tr("No external sessions detected on this machine yet.")
        } else {
            format!("Found {total_sessions} session(s) and {total_projects} project(s) ready to import.")
        };
        out.push(self.group(
            "Import all",
            vec![self
                .row(
                    tr("Import everything"),
                    Some(summary),
                    button("imp-all", tr("Import all"), total_sessions > 0 || total_projects > 0, cx)
                        .on_click(cx.listener(|this, _, _, cx| this.start_import(None, cx)))
                        .into_any_element(),
                    cx,
                )
                .into_any_element()],
            cx,
        ));
        let rows: Vec<AnyElement> = scans
            .into_iter()
            .filter_map(|scan| {
                let src = scan.source?;
                let found = scan.sessions > 0 || scan.projects > 0;
                let detail = if found {
                    format!("{} session(s) · {} project(s)", scan.sessions, scan.projects)
                } else {
                    tr("Not detected")
                };
                Some(
                    self.row(
                        scan.label.clone(),
                        Some(detail),
                        button(SharedString::from(format!("imp-{}", scan.id)), tr("Import"), false, cx)
                            .on_click(cx.listener(move |this, _, _, cx| this.start_import(Some(src), cx)))
                            .into_any_element(),
                        cx,
                    )
                    .into_any_element(),
                )
            })
            .collect();
        out.push(self.group("Supported apps & CLIs", rows, cx));
        out
    }

    pub fn render_settings(&self, cx: &mut Context<Self>) -> AnyElement {
        if self.ext.open {
            return self.render_extensions(cx);
        }
        let t = *Theme::get(cx);
        let body = match self.prefs.section {
            Section::General => self.page_general(cx),
            Section::Appearance => self.page_appearance(cx),
            Section::Memory => self.page_memory(cx),
            Section::Import => self.page_import(cx),
            Section::Providers => self.page_providers(cx),
            Section::Runtime => self.page_runtime(cx),
            Section::Skills => self.page_skills(cx),
            Section::Shortcuts => self.page_shortcuts(cx),
            Section::Usage => self.page_usage(cx),
            Section::About => self.page_about(cx),
        };
        let body = crate::ui::appear(SharedString::from(format!("set-{:?}", self.prefs.section)), div().flex().flex_col().children(body), 6.).into_any_element();
        let status = self.prefs.status.clone();
        div()
            .id("settings")
            .flex_1()
            .overflow_y_scroll()
            .child(
                div()
                    .w_full()
                    .max_w(px(680.))
                    .mx_auto()
                    .px(px(32.))
                    .pt(px(40.))
                    .pb(px(48.))
                    .flex()
                    .flex_col()
                    .children(status.map(|(ok, msg)| {
                        div()
                            .mb(px(16.))
                            .flex()
                            .items_center()
                            .gap(px(8.))
                            .text_size(px(12.5))
                            .text_color(if ok { t.soft } else { t.danger })
                            .child(icon(if ok { "info" } else { "alert" }, 14., if ok { t.good } else { t.danger }))
                            .child(msg)
                    }))
                    .child(body),
            )
            .into_any_element()
    }
}

// On-device voice (voice_local): install, engine choice, voice model and
// Glide's voice. Everything here runs on this computer.
impl VouyApp {
    fn voice_local_group(&self, cx: &mut Context<Self>) -> AnyElement {
        let t = *Theme::get(cx);
        let supported = crate::voice_local::supported();
        let installed = crate::voice_local::installed();
        let p = crate::voice_local::install_progress();
        let mb = |b: u64| (b + 500_000) / 1_000_000;
        let status = if !supported {
            tr("Not available for this computer yet.")
        } else if p.active {
            let pct = if p.total > 0 { p.done * 100 / p.total } else { 0 };
            format!("{} {pct}%", p.step)
        } else if let Some(e) = p.error.clone() {
            crate::tf!("Install failed: {e}", e = e)
        } else if installed {
            let tm = crate::voice_local::timings();
            let mut s = crate::tf!("Installed. Uses {mb} MB on disk. Nothing leaves this computer.", mb = mb(crate::voice_local::disk_use_cached()));
            if tm.first_audio_ms > 0.0 {
                s.push(' ');
                s.push_str(&crate::tf!("Last reply started in {ms} ms.", ms = tm.first_audio_ms.round() as i64));
            }
            if tm.stt_ms > 0.0 {
                s.push(' ');
                s.push_str(&crate::tf!("Last transcript took {ms} ms.", ms = tm.stt_ms.round() as i64));
            }
            s
        } else {
            crate::tf!("Speech to text and voice replies run on this computer. Download about {mb} MB.", mb = mb(crate::voice_local::fetch::download_size()))
        };
        let action: AnyElement = if !supported {
            div().into_any_element()
        } else if p.active {
            spinner("vl-spin", 16., t.muted).into_any_element()
        } else if installed {
            button("vl-remove", tr("Remove"), false, cx)
                .on_click(cx.listener(|this, _, _, cx| {
                    let res = crate::voice_local::remove();
                    this.done(res, "On-device voice removed", false, cx);
                }))
                .into_any_element()
        } else {
            button("vl-install", tr("Install"), true, cx)
                .on_click(cx.listener(|this, _, _, cx| {
                    crate::voice_local::start_install();
                    this.watch_voice_install(cx);
                }))
                .into_any_element()
        };
        let mut rows = vec![self.row(tr("On-device voice (Vouy)"), Some(status), action, cx).into_any_element()];
        if installed && !p.active {
            let engine = config::voice_engine();
            let engines = voice_seg(&t).children([("auto", "Auto"), ("local", "On-device"), ("system", "System")].map(|(key, label)| {
                voice_seg_item(SharedString::from(format!("vl-engine-{key}")), tr(label), engine == key, &t)
                    .on_click(cx.listener(move |_, _, _, cx| {
                        config::set_voice_engine(key);
                        cx.notify();
                    }))
                    .into_any_element()
            }));
            let engine_sub = if cfg!(target_os = "macos") {
                tr("Auto keeps Apple speech on this Mac.")
            } else {
                tr("Auto uses on-device voice. System uses the older voice setup.")
            };
            rows.push(self.row(tr("Voice engine"), Some(engine_sub), engines.into_any_element(), cx).into_any_element());
            let model = config::voice_local_tts();
            let models = voice_seg(&t).children([("piper", "Piper"), ("kokoro", "Kokoro")].map(|(key, label)| {
                voice_seg_item(SharedString::from(format!("vl-model-{key}")), tr(label), model == key, &t)
                    .on_click(cx.listener(move |this, _, _, cx| {
                        crate::voice_local::set_tts_model(key);
                        if !crate::voice_local::installed() {
                            crate::voice_local::start_install();
                            this.watch_voice_install(cx);
                        }
                        cx.notify();
                    }))
                    .into_any_element()
            }));
            rows.push(self.row(tr("Voice model"), Some(tr("Piper is fast. Kokoro sounds more natural but is slower.")), models.into_any_element(), cx).into_any_element());
            let sid = config::voice_local_speaker();
            let count = crate::voice_local::speaker_count();
            let step = move |d: i32| {
                let next = (sid + d).rem_euclid(count.max(1));
                config::set_voice_local_speaker(next);
                crate::voice_local::speak_as(&tr("Hi, I am Glide. My voice runs on this computer."), next);
            };
            // Plain buttons: none of these is a selected option.
            let voices = div()
                .flex()
                .items_center()
                .gap(px(6.))
                .child(button("vl-voice-prev", tr("Previous"), false, cx).h(px(28.)).text_size(px(12.5)).on_click(cx.listener(move |_, _, _, cx| {
                    step(-1);
                    cx.notify();
                })))
                .child(button("vl-voice-next", tr("Next"), false, cx).h(px(28.)).text_size(px(12.5)).on_click(cx.listener(move |_, _, _, cx| {
                    step(1);
                    cx.notify();
                })))
                .child(button("vl-voice-test", tr("Test"), false, cx).h(px(28.)).text_size(px(12.5)).on_click(cx.listener(move |_, _, _, cx| {
                    step(0);
                    cx.notify();
                })));
            rows.push(self.row(tr("Glide's voice"), Some(crate::voice_local::speaker_name(sid)), voices.into_any_element(), cx).into_any_element());
        }
        self.group("On-device voice", rows, cx)
    }

    /// Repaints settings while an on-device voice install runs.
    fn watch_voice_install(&mut self, cx: &mut Context<Self>) {
        cx.spawn(async move |this, cx| {
            loop {
                cx.background_executor().timer(std::time::Duration::from_millis(400)).await;
                let active = crate::voice_local::install_progress().active;
                if this.update(cx, |_, cx| cx.notify()).is_err() || !active {
                    break;
                }
            }
        })
        .detach();
        cx.notify();
    }
}

/// The segmented control used for the on-device voice choices, in the same
/// style as the Glide screenshots row: a tinted track with the chosen item
/// filled.
fn voice_seg(t: &Theme) -> gpui::Div {
    div().flex().p(px(3.)).gap(px(2.)).rounded(px(10.)).bg(t.hover)
}

fn voice_seg_item(id: SharedString, label: String, on: bool, t: &Theme) -> gpui::Stateful<gpui::Div> {
    let t = *t;
    div()
        .id(id)
        .h(px(24.))
        .px(px(10.))
        .flex()
        .items_center()
        .rounded(px(7.))
        .cursor_pointer()
        .text_size(px(12.5))
        .text_color(if on { t.text } else { t.muted })
        .when(on, |d| d.bg(t.selected))
        .hover(move |s| s.text_color(t.text))
        .child(label)
}
