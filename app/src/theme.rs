use gpui::{App, Global, Hsla, Rgba};

#[derive(Clone, Copy)]
pub struct Theme {
    pub canvas: Hsla,
    pub sidebar: Hsla,
    pub hover: Hsla,
    pub selected: Hsla,
    pub composer: Hsla,
    pub field: Hsla,
    pub line_strong: Hsla,
    pub text: Hsla,
    pub soft: Hsla,
    pub muted: Hsla,
    pub faint: Hsla,
    pub selection: Hsla,
    pub bubble: Hsla,
    pub code_bg: Hsla,
    pub link: Hsla,
    pub accent: Hsla,
    pub on_accent: Hsla,
    pub danger: Hsla,
    pub good: Hsla,
    pub menu: Hsla,
    /// Caution: steps that wait for the user's OK.
    pub warn: Hsla,
}

impl Global for Theme {}

impl Theme {
    pub fn is_dark(&self) -> bool {
        self.canvas.l < 0.5
    }
}

pub struct Preset {
    pub key: &'static str,
    pub label: &'static str,
    pub dark: bool,
    pub bg: u32,
    pub text: u32,
    pub accent: u32,
}

pub const PRESETS: [Preset; 11] = [
    Preset { key: "dark", label: "Graphite", dark: true, bg: 0x0a0a0a, text: 0xf2f2f2, accent: 0xf2f2f2 },
    Preset { key: "black", label: "Pitch", dark: true, bg: 0x000000, text: 0xf5f5f5, accent: 0xf5f5f5 },
    Preset { key: "midnight", label: "Midnight", dark: true, bg: 0x0a0e17, text: 0xf0f4fa, accent: 0x58a6ff },
    Preset { key: "moss", label: "Moss", dark: true, bg: 0x0b120e, text: 0xedf5f0, accent: 0x34d399 },
    Preset { key: "ember", label: "Ember", dark: true, bg: 0x140e0b, text: 0xf7efe9, accent: 0xfb923c },
    Preset { key: "plum", label: "Plum", dark: true, bg: 0x110c16, text: 0xf3edfa, accent: 0xa78bfa },
    Preset { key: "light", label: "Paper", dark: false, bg: 0xffffff, text: 0x111111, accent: 0x111111 },
    Preset { key: "linen", label: "Linen", dark: false, bg: 0xf8f5ef, text: 0x1f1914, accent: 0xc2591a },
    Preset { key: "sky", label: "Sky", dark: false, bg: 0xf4f8fd, text: 0x0f1b2d, accent: 0x2563eb },
    Preset { key: "sage", label: "Sage", dark: false, bg: 0xf3f8f4, text: 0x122218, accent: 0x16804a },
    Preset { key: "rose", label: "Rose", dark: false, bg: 0xfdf6f8, text: 0x241419, accent: 0xd6336c },
];



fn ch(c: u32, s: u32) -> f32 {
    ((c >> s) & 0xff) as f32
}

pub fn mix(a: u32, b: u32, t: f32) -> u32 {
    let m = |s| ((ch(a, s) * (1. - t) + ch(b, s) * t).round() as u32).min(255) << s;
    m(16) | m(8) | m(0)
}

fn hex(c: u32) -> Hsla {
    Rgba { r: ch(c, 16) / 255., g: ch(c, 8) / 255., b: ch(c, 0) / 255., a: 1. }.into()
}

fn alpha(c: u32, a: f32) -> Hsla {
    let mut h = hex(c);
    h.a = a;
    h
}

fn luminance(c: u32) -> f32 {
    let f = |s| {
        let v = ch(c, s) / 255.;
        if v <= 0.03928 { v / 12.92 } else { ((v + 0.055) / 1.055).powf(2.4) }
    };
    0.2126 * f(16) + 0.7152 * f(8) + 0.0722 * f(0)
}

pub fn build(dark: bool, bg: u32, text: u32, accent: u32, blur: bool) -> Theme {
    let on_accent = if luminance(accent) > 0.45 { 0x0a0a0a } else { 0xffffff };
    if dark {
        Theme {
            canvas: hex(bg),
            sidebar: alpha(mix(bg, 0xffffff, 0.03), if blur { 0.55 } else { 1. }),
            hover: alpha(0xffffff, 0.065),
            selected: alpha(0xffffff, 0.115),
            composer: hex(mix(bg, 0xffffff, 0.07)),
            field: hex(mix(bg, 0xffffff, 0.085)),
            line_strong: alpha(0xffffff, 0.14),
            text: hex(text),
            soft: hex(mix(text, bg, 0.10)),
            muted: hex(mix(text, bg, 0.28)),
            faint: hex(mix(text, bg, 0.42)),
            selection: alpha(accent, 0.34),
            bubble: hex(mix(bg, 0xffffff, 0.085)),
            code_bg: hex(mix(bg, 0xffffff, 0.045)),
            link: hex(accent),
            accent: hex(accent),
            on_accent: hex(on_accent),
            danger: hex(0xf87171),
            good: hex(mix(text, bg, 0.14)),
            menu: hex(mix(bg, 0xffffff, 0.095)),
            warn: hex(0xfbbf24),
        }
    } else {
        Theme {
            canvas: hex(bg),
            sidebar: alpha(mix(bg, 0x000000, 0.035), if blur { 0.62 } else { 1. }),
            hover: alpha(0x000000, 0.055),
            selected: alpha(0x000000, 0.095),
            composer: hex(mix(bg, 0x000000, 0.045)),
            field: hex(mix(bg, 0x000000, 0.055)),
            line_strong: alpha(0x000000, 0.13),
            text: hex(text),
            soft: hex(mix(text, bg, 0.14)),
            muted: hex(mix(text, bg, 0.34)),
            faint: hex(mix(text, bg, 0.48)),
            selection: alpha(accent, 0.24),
            bubble: hex(mix(bg, 0x000000, 0.05)),
            code_bg: hex(mix(bg, 0x000000, 0.035)),
            link: hex(accent),
            accent: hex(accent),
            on_accent: hex(on_accent),
            danger: hex(0xdc2626),
            good: hex(mix(text, bg, 0.18)),
            menu: hex(mix(bg, 0x000000, 0.065)),
            // 5.6:1 or better on the light menus, for small text.
            warn: hex(0x92400e),
        }
    }
}

fn pref_u32(key: &str) -> Option<u32> {
    crate::db::pref(key).and_then(|v| v.as_str().and_then(|s| u32::from_str_radix(s.trim_start_matches('#'), 16).ok()))
}

pub fn show_task_title() -> bool {
    crate::db::pref("show_task_title").and_then(|v|v.as_bool()).unwrap_or(true)
}

pub fn blur() -> bool {
    crate::db::pref("blur").and_then(|v| v.as_bool()).unwrap_or(true)
}

pub fn rounded_canvas() -> bool {
    crate::db::pref("rounded_canvas").and_then(|v| v.as_bool()).unwrap_or(true)
}

pub fn use_account_name() -> bool {
    crate::db::pref("use_account_name").and_then(|v|v.as_bool()).unwrap_or(false)
}

pub fn idle_pixel() -> bool {
    crate::db::pref("idle_pixel").and_then(|v|v.as_bool()).unwrap_or(true)
}

pub fn dither_backdrop() -> bool {
    crate::db::pref("dither_backdrop").and_then(|v| v.as_bool()).unwrap_or(true)
}

fn hsl(h: f32, s: f32, l: f32) -> u32 {
    let c = (1. - (2. * l - 1.).abs()) * s;
    let x = c * (1. - ((h / 60.) % 2. - 1.).abs());
    let m = l - c / 2.;
    let (r, g, b) = match (h / 60.) as u32 {
        0 => (c, x, 0.),
        1 => (x, c, 0.),
        2 => (0., c, x),
        3 => (0., x, c),
        4 => (x, 0., c),
        _ => (c, 0., x),
    };
    let f = |v: f32| (((v + m) * 255.).round() as u32).min(255);
    (f(r) << 16) | (f(g) << 8) | f(b)
}

pub fn palette() -> Vec<Vec<u32>> {
    let mut rows: Vec<Vec<u32>> = [0.92, 0.82, 0.68, 0.55, 0.42, 0.28, 0.14].iter().map(|&l| (0..12).map(|i| hsl(i as f32 * 30., if l > 0.85 || l < 0.2 { 0.55 } else { 0.72 }, l)).collect()).collect();
    rows.push((0..12).map(|i| mix(0x000000, 0xffffff, i as f32 / 11.)).collect());
    rows
}

/// Vouy blue for the on-screen agent cursor when the theme's accent would
/// not show: about 5:1 on white and 4:1 on black.
pub const OVERLAY_BLUE: u32 = 0x2563eb;

/// The colour for Glide's agent cursor halo, ripple, target ring and drag
/// path. These draw over other apps, light or dark, so a grey accent
/// (Graphite, Pitch, Paper) or one that vanishes on white or black is
/// replaced with Vouy blue.
pub fn overlay_accent(accent: u32) -> u32 {
    let (r, g, b) = (ch(accent, 16) / 255., ch(accent, 8) / 255., ch(accent, 0) / 255.);
    let (max, min) = (r.max(g).max(b), r.min(g).min(b));
    let l = (max + min) / 2.;
    let sat = if max == min { 0. } else { (max - min) / (1. - (2. * l - 1.).abs()) };
    let lum = luminance(accent);
    let on_white = 1.05 / (lum + 0.05);
    let on_black = (lum + 0.05) / 0.05;
    if sat < 0.2 || on_white < 1.5 || on_black < 1.5 { OVERLAY_BLUE } else { accent }
}

pub fn is_dark(bg: u32) -> bool {
    luminance(bg) < 0.35
}

pub fn parse_hex(s: &str) -> Option<u32> {
    let h = s.trim().trim_start_matches('#');
    let h = if h.len() == 3 { h.chars().flat_map(|c| [c, c]).collect::<String>() } else { h.to_string() };
    (h.len() == 6).then(|| u32::from_str_radix(&h, 16).ok()).flatten()
}

pub fn colors() -> (u32, u32, u32) {
    let pref = Theme::pref();
    let accent_override = pref_u32("accent");
    if pref == "custom" {
        let v = crate::db::pref("custom_theme").unwrap_or_default();
        let get = |k: &str| v[k].as_str().and_then(parse_hex);
        let bg = get("bg").unwrap_or(0x101418);
        let text = get("text").unwrap_or(if is_dark(bg) { 0xeceae6 } else { 0x1b1a18 });
        return (bg, text, accent_override.unwrap_or(get("accent").unwrap_or(0x6cb6ff)));
    }
    let key = if pref == "system" { "dark" } else { pref.as_str() };
    let p = PRESETS.iter().find(|p| p.key == key).unwrap_or(&PRESETS[0]);
    (p.bg, p.text, accent_override.unwrap_or(p.accent))
}

pub fn set_custom(bg: u32, text: u32, accent: u32) {
    let _ = crate::db::set_pref("custom_theme", serde_json::json!({"bg": format!("{bg:06x}"), "text": format!("{text:06x}"), "accent": format!("{accent:06x}")}));
    let _ = crate::db::set_pref("accent", serde_json::Value::Null);
}

pub fn bg_image() -> Option<std::path::PathBuf> {
    crate::db::pref("bg_image").and_then(|v| v.as_str().map(std::path::PathBuf::from)).filter(|p| p.is_file())
}

pub fn reset(cx: &mut App) {
    for k in ["accent", "custom_theme", "bg_image", "blur", "companion_alpha", "idle_pixel", "use_account_name", "dither_backdrop", "show_task_title", "rounded_canvas"] {
        let _ = crate::db::set_pref(k, serde_json::Value::Null);
    }
    Theme::apply("dark", cx);
}

impl Theme {
    pub fn resolve(pref: &str, system_dark: bool) -> Self {
        let blur = blur();
        let accent_override = pref_u32("accent");
        if pref == "custom" {
            let (bg, text, accent) = colors();
            return build(is_dark(bg), bg, text, accent, blur);
        }
        let key = match pref {
            "system" | "" => if system_dark { "dark" } else { "light" },
            k => k,
        };
        let p = PRESETS.iter().find(|p| p.key == key).unwrap_or(&PRESETS[0]);
        build(p.dark, p.bg, p.text, accent_override.unwrap_or(p.accent), blur)
    }

    pub fn pref() -> String {
        crate::db::pref("theme").and_then(|v| v.as_str().map(str::to_string)).unwrap_or_else(|| "dark".into())
    }

    pub fn refresh(cx: &mut App) {
        let dark = !matches!(cx.window_appearance(), gpui::WindowAppearance::Light | gpui::WindowAppearance::VibrantLight);
        cx.set_global(Self::resolve(&Self::pref(), dark));
        cx.refresh_windows();
    }

    pub fn apply(pref: &str, cx: &mut App) {
        let _ = crate::db::set_pref("theme", serde_json::json!(pref));
        Self::refresh(cx);
    }

    pub fn set_accent(accent: Option<u32>, cx: &mut App) {
        let _ = crate::db::set_pref("accent", accent.map(|a| serde_json::json!(format!("{a:06x}"))).unwrap_or(serde_json::Value::Null));
        Self::refresh(cx);
    }

    pub fn get(cx: &App) -> &Self {
        cx.global::<Theme>()
    }
}

#[cfg(test)]
mod tests {
    #[test]
    fn mixes_colors() {
        assert_eq!(super::mix(0x000000, 0xffffff, 0.5), 0x808080);
        assert_eq!(super::mix(0x102030, 0x102030, 0.3), 0x102030);
    }

    #[test]
    fn overlay_accent_stays_visible() {
        use super::{OVERLAY_BLUE, overlay_accent};
        // Graphite, Pitch and Paper are grey: Vouy blue instead.
        for grey in [0xf2f2f2, 0xf5f5f5, 0x111111, 0x808080] {
            assert_eq!(overlay_accent(grey), OVERLAY_BLUE, "{grey:06x}");
        }
        // Coloured accents keep their colour.
        for c in [0x58a6ff, 0x34d399, 0xfb923c, 0xa78bfa, 0xc2591a, 0x2563eb, 0x16804a, 0xd6336c] {
            assert_eq!(overlay_accent(c), c, "{c:06x}");
        }
        // A pale yellow disappears on white.
        assert_eq!(overlay_accent(0xfff7a0), OVERLAY_BLUE);
    }

    #[test]
    fn light_warn_reads_on_light_menus() {
        let t = super::build(false, 0xffffff, 0x111111, 0x111111, false);
        assert_eq!(crate::glide_native::rgb(t.warn), 0x92400e);
    }
}

pub fn sidebar_palette(cx: &App) -> Theme {
    let mut t=*Theme::get(cx);
    if blur() {
        t.muted=t.text.opacity(0.94);
        t.faint=t.text.opacity(0.82);
        t.soft=t.text;
    }
    t
}
