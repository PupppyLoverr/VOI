#![cfg_attr(windows, windows_subsystem = "windows")]

macro_rules! key {
    ($k:literal) => {
        if cfg!(target_os = "macos") { concat!("cmd-", $k) } else { concat!("ctrl-", $k) }
    };
}

mod app;
mod companion;
mod pip;
mod computer;
mod glide_native;
mod glide_macro;
mod glide_lease;
mod glide_space;
mod glide_ui;
mod copilot;
mod crash;
mod folios;
mod ios_sim;
mod team;
mod greet;
mod hooks;
mod kimi;
mod mimo;
mod ollama_cloud;
mod update;
mod usage;
mod model_catalog;
mod apple_fm;
mod bg_task;
mod assets;
mod brand;
mod config;
mod core_engine;
mod crew;
mod db;
mod engine;
mod i18n;
mod import;
mod imessage_bridge;
#[cfg(target_os = "linux")]
mod linux_voice;
mod markdown;
mod chat_media;
mod memory;
mod multimodal;
mod oauth;
mod preview;
mod remote_server;
mod session;
mod syntax;
mod theme;
mod threads;
mod route;
mod tray;
mod tides;
mod ui;
mod dictation;
mod view_chat;
mod view_crew;
mod view_extensions;
mod view_glide;
mod view_onboarding;
mod view_right;
mod view_settings;
mod view_sidebar;
mod view_tides;
mod voice_local;

use gpui::{App, Bounds, Focusable, KeyBinding, TitlebarOptions, WindowBackgroundAppearance, WindowBounds, WindowOptions, actions, point, prelude::*, px, size};
use gpui_platform::application;

actions!(vouy, [Quit, Hide, HideOthers, ShowAll, Minimize, Zoom, OpenHelp, OpenWebsite, NewThread, ToggleSidebar, ToggleRightPanel, OpenSettings, SearchThreads, OpenFolder, StopTask, FocusComposer, ShowShortcuts, GoBack, GoForward]);

fn main() {
    crash::install();
    let args = core_engine::normalize_args(std::env::args().collect());
    match args.get(1).map(String::as_str) {
        Some("copilot-token") => std::process::exit(copilot::print_token()),
        Some("kimi-token") => std::process::exit(kimi::print_token()),
        Some("provider-key") => std::process::exit(config::print_provider_key(args.get(2).map(String::as_str).unwrap_or_default())),
        Some("login") if args.get(2).map(String::as_str) == Some("openrouter") => {
            let res = oauth::openrouter_login().and_then(|key| {
                if !config::providers().1.iter().any(|p| p.name == oauth::OPENROUTER) {
                    config::add_preset(oauth::OPENROUTER)?;
                }
                config::save_key(oauth::OPENROUTER, &key)
            });
            match res {
                Ok(()) => {
                    println!("Signed in to OpenRouter. Vouy and the vouy CLI both use this key.");
                    std::process::exit(0)
                }
                Err(e) => {
                    eprintln!("{e}");
                    std::process::exit(1)
                }
            }
        }
        Some("import") => {
            db::init();
            let which = args.get(2).map(String::as_str).unwrap_or("scan");
            match which {
                "scan" | "list" => {
                    let scans = import::scan_all();
                    for s in scans {
                        println!("{:<14} projects={:<3} sessions={}", s.label, s.projects, s.sessions);
                    }
                    std::process::exit(0);
                }
                "all" => match import::import_all() {
                    Ok(r) => {
                        println!("Imported {} session(s) and {} project(s) ({} already existed).", r.imported_sessions, r.imported_projects, r.skipped_existing);
                        std::process::exit(0);
                    }
                    Err(e) => {
                        eprintln!("{e}");
                        std::process::exit(1);
                    }
                },
                other => {
                    if let Some(src) = import::Source::parse(other) {
                        match import::import_source(src) {
                            Ok(r) => {
                                println!("Imported from {}: {} session(s), {} project(s) ({} already existed).", src.label(), r.imported_sessions, r.imported_projects, r.skipped_existing);
                                std::process::exit(0);
                            }
                            Err(e) => {
                                eprintln!("{e}");
                                std::process::exit(1);
                            }
                        }
                    } else {
                        println!("Usage: vouy import <scan|all|claude|codex|opencode|antigravity|gemini|cursor|aider|continue>");
                        std::process::exit(0);
                    }
                }
            }
        }
        Some("memory") => {
            db::init();
            let sub = args.get(2).map(String::as_str).unwrap_or("list");
            let cwd = std::env::current_dir().map(|p| p.display().to_string()).unwrap_or_default();
            let payload = match sub {
                "list" | "ls" => serde_json::json!({"action": "list", "scope": args.get(3).map(String::as_str).unwrap_or("all")}),
                "search" => serde_json::json!({"action": "search", "query": args.iter().skip(3).cloned().collect::<Vec<_>>().join(" ")}),
                "add" => {
                    let mut scope = "global";
                    let mut words = Vec::new();
                    let mut i = 3;
                    while i < args.len() {
                        if args[i] == "--project" {
                            scope = "project";
                        } else if args[i] == "--global" {
                            scope = "global";
                        } else {
                            words.push(args[i].clone());
                        }
                        i += 1;
                    }
                    serde_json::json!({"action": "add", "scope": scope, "content": words.join(" ")})
                }
                "rm" | "delete" => {
                    let id = args.get(3).and_then(|s| s.parse::<i64>().ok()).unwrap_or(0);
                    serde_json::json!({"action": "delete", "id": id})
                }
                _ => {
                    println!("Usage: vouy memory <list|search <query>|add [--project|--global] <note>|rm <id>>");
                    std::process::exit(0);
                }
            };
            match memory::run_tool(&payload, &cwd) {
                Ok(out) => {
                    println!("{out}");
                    std::process::exit(0);
                }
                Err(e) => {
                    eprintln!("{e}");
                    std::process::exit(1);
                }
            }
        }
        Some("remote-serve") => {
            db::init();
            let args: Vec<String> = args.iter().skip(2).cloned().collect();
            let mut host = "127.0.0.1".to_string();
            let mut port = remote_server::server_port();
            let mut tunnel: Option<String> = None;
            let mut pair = false;
            let mut i = 0;
            while i < args.len() {
                match args[i].as_str() {
                    "--host" if i + 1 < args.len() => {
                        host = args[i + 1].clone();
                        i += 2;
                    }
                    "--port" if i + 1 < args.len() => {
                        if let Ok(p) = args[i + 1].parse::<u16>() {
                            port = p;
                        }
                        i += 2;
                    }
                    "--tunnel" if i + 1 < args.len() => {
                        tunnel = Some(args[i + 1].clone());
                        i += 2;
                    }
                    "--glide" => {
                        remote_server::set_glide_flag(true);
                        i += 1;
                    }
                    "--pair" => {
                        pair = true;
                        i += 1;
                    }
                    _ => i += 1,
                }
            }
            if pair {
                match remote_server::try_generate_passkey_token() {
                    Ok(token) => println!("Pairing token: {token}"),
                    Err(e) => {
                        eprintln!("Could not make a pairing token: {e}");
                        std::process::exit(1);
                    }
                }
                println!("Add this computer on the other device under Settings > Remote instances. The token is shown once.");
            }
            println!("Starting Vouy host on http://{host}:{port}{}", if remote_server::glide_remote_enabled() { " (Glide for paired devices is on)" } else { "" });
            if let Some(t) = tunnel.as_deref() {
                match remote_server::start_tunnel(t, port) {
                    Ok(url) => println!("Tunnel ({t}): {url}"),
                    Err(e) => eprintln!("Tunnel error: {e}"),
                }
            }
            match remote_server::serve(&host, port) {
                Ok(()) => std::process::exit(0),
                Err(e) => {
                    eprintln!("{e}");
                    std::process::exit(1)
                }
            }
        }
        _ => {}
    }
    core_engine::run_if_requested_with(&args);
    let app = application().with_assets(assets::Assets);
    app.on_reopen(|cx| {
        if cx.windows().is_empty() {
            open_main(cx);
        }
        cx.activate(true);
    });
    app.run(|cx: &mut App| {
        assets::load_fonts(cx);
        config::leave_apple_default();
        config::migrate_legacy_model();
        config::share_saved_keys();
        i18n::init();
        apple_fm::start();
        db::init();
        let system_dark = !matches!(cx.window_appearance(), gpui::WindowAppearance::Light | gpui::WindowAppearance::VibrantLight);
        cx.set_global(theme::Theme::resolve(&theme::Theme::pref(), system_dark));
        ui::text_input::bind_keys(cx);
        glide_ui::bind_keys(cx);
        cx.bind_keys([
            KeyBinding::new(key!("q"), Quit, None),
            KeyBinding::new(key!("n"), NewThread, None),
            KeyBinding::new(key!("["), GoBack, None),
            KeyBinding::new(key!("]"), GoForward, None),
            KeyBinding::new(key!("b"), ToggleSidebar, None),
            KeyBinding::new(key!("j"), ToggleRightPanel, None),
            KeyBinding::new(key!(","), OpenSettings, None),
            KeyBinding::new(key!("k"), SearchThreads, None),
            KeyBinding::new(key!("o"), OpenFolder, None),
            KeyBinding::new(key!("."), StopTask, None),
            KeyBinding::new(key!("l"), FocusComposer, None),
            KeyBinding::new(key!("/"), ShowShortcuts, None),
        ]);
        cx.on_action(|_: &Quit, cx| cx.quit());
        cx.on_action(|_: &Hide, cx| cx.hide());
        cx.on_action(|_: &HideOthers, cx| cx.hide_other_apps());
        cx.on_action(|_: &ShowAll, cx| cx.unhide_other_apps());
        cx.on_action(|_: &OpenHelp, cx| cx.open_url("https://vo.uy/docs"));
        cx.on_action(|_: &OpenWebsite, cx| cx.open_url("https://vo.uy"));
        cx.on_action(|_: &Minimize, cx| {
            if let Some(w) = cx.active_window() {
                let _ = w.update(cx, |_, window, _| window.minimize_window());
            }
        });
        cx.on_action(|_: &Zoom, cx| {
            if let Some(w) = cx.active_window() {
                let _ = w.update(cx, |_, window, _| window.zoom_window());
            }
        });
        use gpui::{Menu, MenuItem};
        use i18n::tr;
        let t = |s: &str| -> gpui::SharedString { tr(s).into() };
        cx.set_menus(vec![
            Menu { name: "Vouy".into(), items: vec![MenuItem::action(t("About Vouy"), OpenWebsite), MenuItem::separator(), MenuItem::action(t("Settings"), OpenSettings), MenuItem::separator(), MenuItem::action(t("Hide Vouy"), Hide), MenuItem::action(t("Hide Others"), HideOthers), MenuItem::action(t("Show All"), ShowAll), MenuItem::separator(), MenuItem::action(t("Quit Vouy"), Quit)], disabled: false },
            Menu { name: t("File"), items: vec![MenuItem::action(t("New task"), NewThread), MenuItem::action(t("Open folder"), OpenFolder), MenuItem::separator(), MenuItem::action(t("Stop task"), StopTask)], disabled: false },
            Menu { name: t("Edit"), items: vec![MenuItem::action(t("Cut"), ui::text_input::Cut), MenuItem::action(t("Copy"), ui::text_input::Copy), MenuItem::action(t("Paste"), ui::text_input::Paste), MenuItem::action(t("Select all"), ui::text_input::SelectAll)], disabled: false },
            Menu { name: t("View"), items: vec![MenuItem::action(t("Toggle sidebar"), ToggleSidebar), MenuItem::action(t("Toggle side panel"), ToggleRightPanel), MenuItem::action(t("Search"), SearchThreads), MenuItem::action(t("Focus message box"), FocusComposer), MenuItem::action(t("Keyboard shortcuts"), ShowShortcuts)], disabled: false },
            Menu { name: t("Window"), items: vec![MenuItem::action(t("Minimize"), Minimize), MenuItem::action(t("Zoom"), Zoom)], disabled: false },
            Menu { name: t("Help"), items: vec![MenuItem::action(t("Vouy help"), OpenHelp), MenuItem::action(t("Website"), OpenWebsite)], disabled: false },
        ]);
        open_main(cx);
        cx.on_window_closed(|cx, _| {
            // The Glide capsule alone does not keep the app open.
            if !cfg!(target_os = "macos") && cx.windows().iter().all(|w| w.downcast::<glide_ui::GlideCapsule>().is_some()) {
                cx.quit();
            }
        })
        .detach();
        cx.activate(true);
    });
}

fn open_main(cx: &mut App) {
    let bounds = Bounds::centered(None, size(px(1280.), px(820.)), cx);
    cx.open_window(
        WindowOptions {
            window_bounds: Some(WindowBounds::Windowed(bounds)),
            titlebar: Some(TitlebarOptions {
                title: Some("Vouy".into()),
                appears_transparent: true,
                traffic_light_position: Some(point(px(17.), px(19.))),
            }),
            window_min_size: Some(size(px(820.), px(540.))),
            window_decorations: if cfg!(target_os = "linux") { Some(gpui::WindowDecorations::Client) } else { None },
            app_id: Some("uy.vo.app".into()),
            window_background: if theme::blur() {
                WindowBackgroundAppearance::Blurred
            } else if cfg!(target_os = "linux") {
                WindowBackgroundAppearance::Transparent
            } else {
                WindowBackgroundAppearance::Opaque
            },
            ..Default::default()
        },
        |window, cx| {
            let view = cx.new(|cx| app::VouyApp::new(window, cx));
            view.update(cx, |app, cx| app.restore_draft(cx));
            let input = view.read(cx).input.clone();
            window.focus(&input.focus_handle(cx), cx);
            view
        },
    )
    .detach_and_log_err(cx);
}

