//! Glide's on-screen parts in Vouy's own look: the floating status capsule
//! (the Vouy mark, the live task label and a round Stop button), the quiet
//! command pill pieces, step rows, the confirmation and Ghost cards, and the
//! inline `/`, `@` and `#` popover.
//!
//! Rendering only. The Glide loop in `view_glide.rs` owns the logic.

use std::cell::RefCell;
use std::rc::Rc;
use std::time::Duration;

use gpui::{
    Animation, AnimationExt, AnyElement, App, Bounds, ClickEvent, Context, Entity, Focusable, FontWeight, IntoElement, ParentElement, Pixels,
    Render, SharedString, Styled, Subscription, WeakEntity, Window, WindowBackgroundAppearance, WindowBounds, WindowHandle,
    WindowKind, WindowOptions, actions, div, point, prelude::*, px, size, svg,
};

use crate::app::VouyApp;
use crate::i18n::tr;
use crate::theme::Theme;
use crate::ui::icon;
use crate::view_glide::GlideStep;

/// Live moves the pointer and types; Ghost acts on elements only.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub enum GlideMode {
    #[default]
    Live,
    Ghost,
}

/// Where Glide acts.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub enum GlideSpace {
    #[default]
    Local,
    /// A paired host, by its name.
    Host(String),
}

/// A gated step: what it would do, the element it targets and why it asks.
#[derive(Clone, Debug, Default, PartialEq)]
pub struct GlidePendingConfirm {
    pub step: String,
    pub element: Option<String>,
    pub reason: String,
}

/// View-only state: the popover, the capsule window and a short notice.
#[derive(Default)]
pub struct GlideUi {
    /// Highlighted row in the `/ @ #` popover.
    pub pop_sel: usize,
    /// The token the user closed the popover on with Esc.
    pub pop_dismissed: Option<String>,
    /// The floating status capsule (Linux and Windows).
    pub capsule: Option<WindowHandle<GlideCapsule>>,
    capsule_opening: bool,
    /// The last open failed: no new try until Glide is idle again, so a
    /// window server that refuses the pop-up is not asked in a tight loop.
    capsule_failed: bool,
    /// One line shown above the pill, such as a `/status` answer.
    pub notice: Option<String>,
}

actions!(glide_pill, [PopUp, PopDown, PopAccept, PopClose]);

/// Keys for the pill popover. Bound after the text input's own keys so they
/// win; each handler passes the key on when the popover is closed.
pub fn bind_keys(cx: &mut App) {
    let ctx = Some("GlidePill > TextInput");
    cx.bind_keys([
        gpui::KeyBinding::new("up", PopUp, ctx),
        gpui::KeyBinding::new("down", PopDown, ctx),
        gpui::KeyBinding::new("tab", PopAccept, ctx),
        gpui::KeyBinding::new("enter", PopAccept, ctx),
        gpui::KeyBinding::new("escape", PopClose, ctx),
    ]);
}

fn still(cx: &App) -> bool {
    cx.reduce_motion() || crate::config::reduced_motion_enabled()
}

// ---------------------------------------------------------------- labels

/// `Local · Live`, `Local · Ghost` or `<host> · Live`.
pub fn place_label(mode: GlideMode, space: &GlideSpace) -> String {
    match (space, mode) {
        (GlideSpace::Local, GlideMode::Live) => tr("Local · Live"),
        (GlideSpace::Local, GlideMode::Ghost) => tr("Local · Ghost"),
        (GlideSpace::Host(host), m) => {
            let m = if m == GlideMode::Ghost { tr("Ghost") } else { tr("Live") };
            format!("{host} · {m}")
        }
    }
}

/// The place label as shown now: `Ada · Live` while a Crew teammate holds
/// the Live input lease on this computer, else `place_label`.
pub fn shown_place_label(mode: GlideMode, space: &GlideSpace) -> String {
    if *space == GlideSpace::Local
        && let Some((crate::glide_lease::Owner::Crew(_), name)) = crate::glide_lease::global().live_holder()
    {
        return format!("{name} · {}", tr("Live"));
    }
    place_label(mode, space)
}

/// The place dot: filled for Live, a ring for Ghost (nothing moves on screen).
pub fn place_dot(mode: GlideMode, t: &Theme) -> gpui::Div {
    let d = div().flex_none().size(px(7.)).rounded_full();
    match mode {
        GlideMode::Live => d.bg(t.accent),
        GlideMode::Ghost => d.border_1().border_color(t.muted),
    }
}

/// `<1 ms`, `44 ms` or `1.2 s`.
pub fn fmt_ms(ms: f64) -> String {
    if ms < 1.0 {
        "<1 ms".into()
    } else if ms < 1000.0 {
        format!("{} ms", ms.round() as u64)
    } else {
        format!("{:.1} s", ms / 1000.0)
    }
}

/// Two or three words for the capsule, from the step or the request.
pub fn short_task(text: &str) -> String {
    let words: Vec<&str> = text.split_whitespace().take(4).collect();
    let mut out = words.join(" ");
    if out.chars().count() > 32 {
        out = out.chars().take(31).collect::<String>() + "…";
    }
    sentence_case(&out)
}

/// The text with its first letter upper-cased: `press Save` -> `Press Save`.
pub fn sentence_case(text: &str) -> String {
    let mut c = text.chars();
    match c.next() {
        Some(f) => f.to_uppercase().collect::<String>() + c.as_str(),
        None => String::new(),
    }
}

// ---------------------------------------------------------------- mark

/// The Vouy mark on a soft rounded tile. It floats and breathes gently while
/// Glide works, and holds still with reduced motion.
pub fn glide_mark(id: impl Into<SharedString>, size: f32, t: &Theme, moving: bool) -> AnyElement {
    let id: SharedString = id.into();
    let tile = div()
        .size(px(size))
        .rounded(px(size * 0.32))
        .bg(t.text)
        .border_1()
        .border_color(t.line_strong)
        .shadow_md()
        .flex()
        .items_center()
        .justify_center()
        .child(svg().path("icons/mascot.svg").w(px(size * 0.62)).h(px(size * 0.52)).flex_none().text_color(t.canvas));
    let frame = div().size(px(size + 6.)).flex().items_center().justify_center();
    if !moving {
        return frame.child(tile).into_any_element();
    }
    frame
        .child(tile.with_animation(
            SharedString::from(format!("{id}-float")),
            Animation::new(Duration::from_millis(2400)).repeat().with_easing(gpui::linear),
            move |d, p| {
                let w = (p * std::f32::consts::TAU).sin();
                let grow = size * 0.045;
                d.size(px(size + w * grow)).rounded(px((size + w * grow) * 0.32)).relative().top(px(-w * size * 0.035))
            },
        ))
        .into_any_element()
}

// ---------------------------------------------------------------- waveform

/// Live waveform bars that follow the microphone level.
pub fn waveform(id: impl Into<SharedString>, level: f32, t: &Theme, moving: bool) -> gpui::Div {
    let id: SharedString = id.into();
    let level = level.clamp(0.0, 1.0);
    let bars = 28usize;
    let color = t.text;
    div().flex_1().min_w_0().h(px(22.)).flex().items_center().gap(px(3.)).children((0..bars).map(move |i| {
        // A soft envelope: taller in the middle.
        let x = i as f32 / (bars - 1) as f32;
        let env = 0.35 + 0.65 * (1.0 - (x * 2.0 - 1.0).powi(2));
        let base = 4.0 + 20.0 * level * env;
        let bar = div().w(px(3.)).h(px(base)).rounded_full().bg(color).opacity(0.85);
        if !moving {
            return bar.into_any_element();
        }
        let phase = i as f32 * 0.9 + (i % 3) as f32 * 1.7;
        bar.with_animation(
            SharedString::from(format!("{id}-b{i}")),
            Animation::new(Duration::from_millis(900)).repeat().with_easing(gpui::linear),
            move |d, p| {
                let a = p * std::f32::consts::TAU;
                let w = ((a + phase).sin() * 0.6 + (2.0 * a + phase * 0.5).sin() * 0.4) * 0.5 + 0.5;
                d.h(px(3.0 + (base - 3.0) * (0.15 + 0.85 * w)))
            },
        )
        .into_any_element()
    }))
}

// ---------------------------------------------------------------- step rows

/// One row per step: a status glyph, the step, a tier badge and its time in
/// tabular figures. The last step pulses while `running`.
pub fn step_rows(steps: &[GlideStep], total: Option<String>, running: bool, t: &Theme, moving: bool) -> gpui::Div {
    let mut col = div().w_full().flex().flex_col().gap(px(1.));
    let last = steps.len().saturating_sub(1);
    for (i, step) in steps.iter().enumerate() {
        let live = running && i == last;
        col = col.child(step_row(i, step, live, t, moving));
    }
    if let Some(total) = total {
        col = col.child(
            div()
                .pl(px(24.))
                .pt(px(3.))
                .text_size(px(11.5))
                .line_height(px(16.))
                .text_color(t.muted)
                .child(total),
        );
    }
    col
}

fn status_glyph(i: usize, step: &GlideStep, live: bool, t: &Theme, moving: bool) -> AnyElement {
    let slot = div().flex_none().w(px(14.)).h(px(18.)).flex().items_center().justify_center();
    if live {
        let dot = div().size(px(7.)).rounded_full().bg(t.accent);
        let dot = if moving {
            dot.with_animation(
                SharedString::from(format!("glide-step-pulse-{i}")),
                Animation::new(Duration::from_millis(800)).repeat().with_easing(gpui::linear),
                |d, p| d.opacity(0.45 + 0.55 * ((p * std::f32::consts::TAU).sin() * 0.5 + 0.5)),
            )
            .into_any_element()
        } else {
            dot.into_any_element()
        };
        return slot.child(dot).into_any_element();
    }
    if step.stopped {
        return slot.child(div().size(px(7.)).rounded(px(1.5)).bg(t.muted)).into_any_element();
    }
    if !step.ok {
        return slot.child(icon("alert", 12., t.danger)).into_any_element();
    }
    slot.child(icon("check", 12., t.muted)).into_any_element()
}

fn step_row(i: usize, step: &GlideStep, live: bool, t: &Theme, moving: bool) -> gpui::Div {
    let label_color = if !step.ok && !step.stopped && !live { t.danger } else if live { t.text } else { t.soft };
    let mut meta: Vec<String> = Vec::new();
    if step.via == "input" {
        meta.push(tr("input"));
    } else if step.via == "ghost_input" {
        meta.push(tr("no pointer"));
    }
    if step.stopped {
        meta.push(tr("stopped"));
    } else if !step.ok && !live {
        meta.push(tr("failed"));
    }
    div()
        .w_full()
        .h(px(22.))
        .flex()
        .items_center()
        .gap(px(10.))
        .child(status_glyph(i, step, live, t, moving))
        .child(
            div()
                .flex_1()
                .min_w_0()
                .flex()
                .items_center()
                .gap(px(8.))
                .child(div().min_w_0().truncate().text_size(px(12.5)).text_color(label_color).child(sentence_case(&step.op)))
                .when(!meta.is_empty(), |d| d.child(div().flex_none().text_size(px(11.5)).text_color(t.muted).child(meta.join(" · ")))),
        )
        .when_some(step.tier, |d, tier| d.child(tier_badge(tier, t)))
        .child(
            div()
                .flex_none()
                .min_w(px(52.))
                .flex()
                .justify_end()
                .font_family("Geist Mono")
                .text_size(px(11.5))
                .text_color(t.muted)
                .child(fmt_ms(step.ms)),
        )
}

/// `T0` to `T3`: which tier ran the step.
pub fn tier_badge(tier: u8, t: &Theme) -> gpui::Div {
    div()
        .flex_none()
        .h(px(16.))
        .px(px(5.))
        .rounded(px(4.))
        .bg(t.hover)
        .flex()
        .items_center()
        .font_family("Geist Mono")
        .text_size(px(10.5))
        .text_color(if tier <= 1 { t.soft } else { t.muted })
        .child(format!("T{tier}"))
}

// ---------------------------------------------------------------- cards

/// The same shape and colours as `ui::button`, with an optional key hint.
fn card_button(id: &'static str, label: String, hint: Option<&'static str>, primary: bool, t: &Theme) -> gpui::Stateful<gpui::Div> {
    let t = *t;
    let d = div()
        .id(id)
        .flex_none()
        .h(px(30.))
        .px(px(12.))
        .rounded_full()
        .flex()
        .items_center()
        .justify_center()
        .gap(px(6.))
        .cursor_pointer()
        .text_size(px(13.))
        .font_weight(FontWeight::MEDIUM);
    let d = if primary {
        d.bg(t.accent).text_color(t.on_accent).hover(|s| s.opacity(0.88))
    } else {
        d.bg(t.hover).text_color(t.text).hover(move |s| s.bg(t.selected))
    };
    d.child(label).when_some(hint, |d, h| d.child(div().text_size(px(11.)).opacity(0.6).child(h)))
}

/// The confirmation card for a gated step: what it will do, why it asks,
/// and Confirm or Cancel (or say "confirm").
pub fn confirm_card(
    pending: &GlidePendingConfirm,
    t: &Theme,
    on_confirm: impl Fn(&ClickEvent, &mut Window, &mut App) + 'static,
    on_cancel: impl Fn(&ClickEvent, &mut Window, &mut App) + 'static,
) -> gpui::Div {
    let mut detail: Vec<String> = Vec::new();
    if !pending.reason.trim().is_empty() {
        detail.push(pending.reason.trim().to_string());
    }
    if let Some(el) = pending.element.as_deref().filter(|e| !e.trim().is_empty()) {
        detail.push(el.trim().to_string());
    }
    div()
        .w_full()
        .p(px(14.))
        .rounded(px(12.))
        .bg(t.field)
        .border_1()
        .border_color(t.warn.opacity(0.55))
        .flex()
        .flex_col()
        .gap(px(8.))
        .child(
            div()
                .flex()
                .items_center()
                .gap(px(7.))
                .child(icon("alert", 13., t.warn))
                .child(div().text_size(px(11.5)).font_weight(FontWeight::SEMIBOLD).text_color(t.warn).child(tr("Needs your OK"))),
        )
        .child(div().text_size(px(15.)).line_height(px(21.)).font_weight(FontWeight::SEMIBOLD).text_color(t.text).child(pending.step.clone()))
        .children(detail.into_iter().map(|line| div().text_size(px(12.5)).line_height(px(18.)).text_color(t.muted).child(line)))
        .child(
            div()
                .pt(px(4.))
                .flex()
                .items_center()
                .gap(px(8.))
                .child(div().flex_1().min_w_0().text_size(px(12.)).text_color(t.muted).child(tr("Or say “confirm”.")))
                .child(card_button("glide-confirm-cancel", tr("Cancel"), Some("Esc"), false, t).on_click(on_cancel))
                .child(card_button("glide-confirm-continue", tr("Confirm"), Some("↵"), true, t).on_click(on_confirm)),
        )
}

/// The 1-tap offer after the user takes over twice within 20 seconds.
pub fn ghost_card(
    t: &Theme,
    on_switch: impl Fn(&ClickEvent, &mut Window, &mut App) + 'static,
    on_keep: impl Fn(&ClickEvent, &mut Window, &mut App) + 'static,
) -> gpui::Div {
    div()
        .w_full()
        .p(px(14.))
        .rounded(px(12.))
        .bg(t.field)
        .flex()
        .items_center()
        .gap(px(12.))
        .child(place_dot(GlideMode::Ghost, t).size(px(9.)))
        .child(
            div()
                .flex_1()
                .min_w_0()
                .flex()
                .flex_col()
                .gap(px(2.))
                .child(div().text_size(px(13.5)).font_weight(FontWeight::SEMIBOLD).text_color(t.text).child(tr("You're busy. Continue in Ghost mode?")))
                .child(div().text_size(px(12.)).text_color(t.muted).child(tr("Glide keeps working in the background. Your pointer and keys stay yours."))),
        )
        .child(card_button("glide-ghost-keep", tr("Keep Live"), None, false, t).on_click(on_keep))
        .child(card_button("glide-ghost-switch", tr("Switch to Ghost"), None, true, t).on_click(on_switch))
}

// ---------------------------------------------------------------- capsule

/// What the capsule shows, copied out of the app state.
#[derive(Clone, Debug, PartialEq)]
pub struct CapsuleData {
    pub label: String,
    pub place: String,
    pub mode: GlideMode,
    pub waiting: bool,
    /// `/pause` holds the run.
    pub paused: bool,
}

/// The status capsule body: the floating mark above a pill with the task
/// and a round Stop button. The pill stays the last child: the capsule
/// window takes its input shape from it.
pub fn capsule_body(
    data: &CapsuleData,
    t: &Theme,
    moving: bool,
    on_stop: impl Fn(&ClickEvent, &mut Window, &mut App) + 'static,
) -> gpui::Div {
    let label = if data.waiting {
        tr("Waiting for you")
    } else if data.paused {
        tr("Paused")
    } else if data.label.trim().is_empty() {
        tr("Working")
    } else {
        data.label.clone()
    };
    let stop = div()
        .id("glide-capsule-stop")
        .flex_none()
        .size(px(32.))
        .rounded_full()
        .bg(t.text)
        .flex()
        .items_center()
        .justify_center()
        .cursor_pointer()
        .hover(|s| s.opacity(0.86))
        .child(div().size(px(10.)).rounded(px(2.5)).bg(t.canvas))
        .on_click(on_stop);
    let pill = div()
        .h(px(44.))
        .pl(px(16.))
        .pr(px(6.))
        .rounded_full()
        .bg(t.menu)
        .border_1()
        .border_color(t.line_strong)
        .shadow_lg()
        .flex()
        .items_center()
        .gap(px(10.))
        .child(place_dot(data.mode, t))
        .child(
            div()
                .max_w(px(210.))
                .truncate()
                .text_size(px(14.))
                .font_weight(FontWeight::MEDIUM)
                .text_color(if data.waiting { t.warn } else { t.text })
                .child(label),
        )
        .child(stop);
    div()
        .size_full()
        .flex()
        .flex_col()
        .items_center()
        .justify_start()
        .gap(px(6.))
        .pt(px(4.))
        .child(glide_mark("glide-capsule-mark", CAPSULE_MARK, t, moving && !data.paused && !data.waiting))
        .child(pill)
}

/// The floating Vouy mark above the capsule pill.
pub const CAPSULE_MARK: f32 = 42.;
pub const CAPSULE_W: f32 = 360.;
/// Content (4 top + mark frame 48 + gap 6 + pill 44 = 102) plus room for
/// the pill's large shadow, about 22 px below it.
pub const CAPSULE_H: f32 = 128.;

/// The small always-on-top window that holds the capsule.
pub struct GlideCapsule {
    app: WeakEntity<VouyApp>,
    /// Only the pill takes pointer input; see [`CapsuleShape`].
    shape: Rc<RefCell<CapsuleShape>>,
    _watch: Subscription,
    _visible: Subscription,
}

impl GlideCapsule {
    fn new(app: Entity<VouyApp>, window: &mut Window, cx: &mut Context<Self>) -> Self {
        let watch = cx.observe(&app, |_, _, cx| cx.notify());
        let shape = Rc::new(RefCell::new(CapsuleShape::default()));
        // The first frame is drawn before the window is mapped; set the
        // shape once it is.
        let visible = window.observe_window_visibility({
            let shape = shape.clone();
            move |_, window, _| shape.borrow_mut().sync(window)
        });
        Self { app: app.downgrade(), shape, _watch: watch, _visible: visible }
    }
}

impl Render for GlideCapsule {
    fn render(&mut self, window: &mut Window, cx: &mut Context<Self>) -> impl IntoElement {
        let t = *Theme::get(cx);
        let data = self.app.upgrade().map(|app| capsule_data(&app.read(cx).glide));
        if data.is_none() {
            // The app is gone (its main window closed): no empty, always-on-top
            // window may stay behind.
            window.remove_window();
        }
        let moving = !still(cx);
        let app = self.app.clone();
        // A window of its own, so it sets Vouy's font like the main window.
        let font = gpui::Font { fallbacks: Some(crate::assets::emoji_fallbacks()), ..gpui::font("Geist") };
        let shape = self.shape.clone();
        div().size_full().font(font).children(data.map(|data| {
            capsule_body(&data, &t, moving, move |_, _, cx| {
                if let Some(app) = app.upgrade() {
                    app.update(cx, |app, cx| app.cancel_glide_request(cx));
                }
            })
            // The pill is the body's last child.
            .on_children_prepainted(move |children, window, _| {
                let mut shape = shape.borrow_mut();
                shape.want = children.last().and_then(|pill| device_rect(*pill, window.scale_factor()));
                shape.sync(window);
            })
        }))
    }
}

/// A rectangle in device pixels, relative to the window, as X wants it.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct DeviceRect {
    pub x: i16,
    pub y: i16,
    pub w: u16,
    pub h: u16,
}

/// `bounds` (logical px) in device pixels, rounded outward so all of it is
/// covered. None for an empty rectangle or a bad scale.
pub fn device_rect(bounds: Bounds<Pixels>, scale: f32) -> Option<DeviceRect> {
    if !scale.is_finite() || scale <= 0. {
        return None;
    }
    let x0 = (f32::from(bounds.origin.x) * scale).floor();
    let y0 = (f32::from(bounds.origin.y) * scale).floor();
    let x1 = (f32::from(bounds.origin.x + bounds.size.width) * scale).ceil();
    let y1 = (f32::from(bounds.origin.y + bounds.size.height) * scale).ceil();
    if !(x1 > x0 && y1 > y0) {
        return None;
    }
    let clamp_xy = |v: f32| v.clamp(i16::MIN as f32, i16::MAX as f32) as i16;
    let (x, y) = (clamp_xy(x0), clamp_xy(y0));
    let clamp_wh = |lo: i16, hi: f32| (hi - lo as f32).clamp(0., u16::MAX as f32) as u16;
    Some(DeviceRect { x, y, w: clamp_wh(x, x1), h: clamp_wh(y, y1) })
}

/// The capsule window's input region. Its transparent parts (the mark above
/// the pill, the margins and the shadow) let clicks through, to the user's
/// apps and to Glide's own Live clicks. X11 only; elsewhere a no-op.
#[derive(Default)]
struct CapsuleShape {
    /// The pill, from the last layout.
    want: Option<DeviceRect>,
    /// What was last given to X (or tried).
    applied: Option<DeviceRect>,
}

impl CapsuleShape {
    /// Sets the input shape to `want` once the window is mapped, and again
    /// only when `want` changes.
    fn sync(&mut self, window: &Window) {
        let Some(want) = self.want else { return };
        if self.applied == Some(want) || !window.is_visible() {
            return;
        }
        // Counted as done even when it fails, so no frame retries it.
        self.applied = Some(want);
        #[cfg(target_os = "linux")]
        x11_shape::set_input_rect(window, want);
    }
}

#[cfg(target_os = "linux")]
mod x11_shape {
    //! The X SHAPE extension's input region, through libX11 and libXext
    //! loaded at run time. Nothing happens on Wayland or without the
    //! libraries.

    use std::ffi::{c_char, c_int, c_short, c_ulong, c_ushort, c_void};
    use std::path::Path;
    use std::sync::OnceLock;

    use raw_window_handle::{HasWindowHandle, RawWindowHandle};

    use super::DeviceRect;
    use crate::voice_local::ffi::{open_library, symbol};

    #[repr(C)]
    struct XRectangle {
        x: c_short,
        y: c_short,
        width: c_ushort,
        height: c_ushort,
    }

    type Display = c_void;
    type ErrorHandler = Option<unsafe extern "C" fn(*mut Display, *mut c_void) -> c_int>;

    const SHAPE_SET: c_int = 0;
    const SHAPE_INPUT: c_int = 2;
    const UNSORTED: c_int = 0;

    struct Xlib {
        open_display: unsafe extern "C" fn(*const c_char) -> *mut Display,
        close_display: unsafe extern "C" fn(*mut Display) -> c_int,
        sync: unsafe extern "C" fn(*mut Display, c_int) -> c_int,
        set_error_handler: unsafe extern "C" fn(ErrorHandler) -> ErrorHandler,
        shape_query_extension: unsafe extern "C" fn(*mut Display, *mut c_int, *mut c_int) -> c_int,
        shape_combine_rectangles:
            unsafe extern "C" fn(*mut Display, c_ulong, c_int, c_int, c_int, *const XRectangle, c_int, c_int, c_int),
    }

    fn xlib() -> Option<&'static Xlib> {
        static XLIB: OnceLock<Option<Xlib>> = OnceLock::new();
        XLIB.get_or_init(|| {
            let x11 = open_library(Path::new("libX11.so.6"), false).ok()?;
            let xext = open_library(Path::new("libXext.so.6"), false).ok()?;
            // SAFETY: each symbol is the libX11/libXext function of that name,
            // with the C signature declared above. The libraries stay loaded.
            unsafe {
                Some(Xlib {
                    open_display: std::mem::transmute(symbol(x11, "XOpenDisplay").ok()?),
                    close_display: std::mem::transmute(symbol(x11, "XCloseDisplay").ok()?),
                    sync: std::mem::transmute(symbol(x11, "XSync").ok()?),
                    set_error_handler: std::mem::transmute(symbol(x11, "XSetErrorHandler").ok()?),
                    shape_query_extension: std::mem::transmute(symbol(xext, "XShapeQueryExtension").ok()?),
                    shape_combine_rectangles: std::mem::transmute(symbol(xext, "XShapeCombineRectangles").ok()?),
                })
            }
        })
        .as_ref()
    }

    /// Xlib's default handler exits the process; a failed request here only
    /// means the shape stays as it was.
    unsafe extern "C" fn ignore_error(_: *mut Display, _: *mut c_void) -> c_int {
        0
    }

    /// Limits `window`'s pointer input to `rect`. Does nothing unless the
    /// window is an X11 one and libX11/libXext load.
    pub fn set_input_rect(window: &gpui::Window, rect: DeviceRect) {
        let xid: c_ulong = match HasWindowHandle::window_handle(window).map(|h| h.as_raw()) {
            Ok(RawWindowHandle::Xcb(h)) => c_ulong::from(h.window.get()),
            Ok(RawWindowHandle::Xlib(h)) => h.window,
            _ => return,
        };
        let Some(x) = xlib() else { return };
        let r = XRectangle { x: rect.x, y: rect.y, width: rect.w, height: rect.h };
        // SAFETY: plain Xlib calls on a connection of our own, closed before
        // returning; `r` outlives the call that reads it.
        unsafe {
            let dpy = (x.open_display)(std::ptr::null());
            if dpy.is_null() {
                return;
            }
            let (mut ev, mut err) = (0, 0);
            if (x.shape_query_extension)(dpy, &mut ev, &mut err) != 0 {
                // XSync, not just XFlush, so any error arrives while ours is
                // the handler.
                let prev = (x.set_error_handler)(Some(ignore_error));
                (x.shape_combine_rectangles)(dpy, xid, SHAPE_INPUT, 0, 0, &r, 1, SHAPE_SET, UNSORTED);
                (x.sync)(dpy, 0);
                (x.set_error_handler)(prev);
            }
            (x.close_display)(dpy);
        }
    }
}

pub fn capsule_data(s: &crate::view_glide::GlideState) -> CapsuleData {
    let mode = if s.ghost || s.mode == GlideMode::Ghost { GlideMode::Ghost } else { GlideMode::Live };
    let label = if !s.task_label.trim().is_empty() {
        s.task_label.clone()
    } else {
        s.turns.iter().rev().find(|t| t.user).map(|t| short_task(&t.text)).unwrap_or_default()
    };
    CapsuleData {
        label,
        place: shown_place_label(mode, &s.space),
        mode,
        waiting: s.confirm.is_some() || s.pending_confirm.is_some(),
        paused: s.busy && crate::view_glide::glide_paused(),
    }
}

/// The capsule shows while Glide works or waits for an OK. The macOS build
/// with the Swift layer draws it in the native HUD instead.
fn capsule_wanted(s: &crate::view_glide::GlideState) -> bool {
    !cfg!(vouy_preview) && capsule_supported() && (s.busy || s.confirm.is_some() || s.pending_confirm.is_some())
}

/// On Wayland a pop-up cannot place itself or stay on top (GPUI makes it an
/// ordinary toplevel), so the capsule is left out there.
fn capsule_supported() -> bool {
    !cfg!(target_os = "linux") || std::env::var_os("WAYLAND_DISPLAY").is_none_or(|d| d.is_empty())
}

/// How long a task runs before the capsule window opens.
const CAPSULE_DELAY: Duration = Duration::from_millis(400);

fn open_capsule(app: Entity<VouyApp>, cx: &mut App) -> Option<gpui::Task<anyhow::Result<WindowHandle<GlideCapsule>>>> {
    let display = cx.primary_display()?;
    let db = display.bounds();
    let x = f32::from(db.origin.x) + (f32::from(db.size.width) - CAPSULE_W) / 2.;
    let y = f32::from(db.origin.y) + 12.;
    let bounds = Bounds::new(point(px(x), px(y)), size(px(CAPSULE_W), px(CAPSULE_H)));
    cx.open_window(
        WindowOptions {
            window_bounds: Some(WindowBounds::Windowed(bounds)),
            titlebar: None,
            focus: false,
            show: true,
            kind: WindowKind::PopUp,
            is_movable: false,
            is_resizable: false,
            is_minimizable: false,
            display_id: Some(display.id()),
            window_background: WindowBackgroundAppearance::Transparent,
            app_id: Some("uy.vo.app".into()),
            window_decorations: if cfg!(target_os = "linux") { Some(gpui::WindowDecorations::Client) } else { None },
            ..Default::default()
        },
        move |window, cx| cx.new(|cx| GlideCapsule::new(app, window, cx)),
    )
    .into()
}

/// Keeps the capsule window in step with the Glide state, and closes it
/// when the app is released.
pub fn watch_capsule(cx: &mut Context<VouyApp>) -> Subscription {
    let sync = cx.observe_self(|app, cx| app.sync_glide_capsule(cx));
    let release = cx.on_release(|app, cx| {
        if let Some(handle) = app.glide.ui.capsule.take() {
            cx.defer(move |cx| {
                let _ = handle.update(cx, |_, window, _| window.remove_window());
            });
        }
    });
    Subscription::join(sync, release)
}

/// Whether to start opening the capsule window now.
fn capsule_should_open(want: bool, open: bool, opening: bool, failed: bool) -> bool {
    want && !open && !opening && !failed
}

impl VouyApp {
    pub fn sync_glide_capsule(&mut self, cx: &mut Context<Self>) {
        let want = capsule_wanted(&self.glide);
        let ui = &mut self.glide.ui;
        if !want {
            // The next busy spell tries to open it once more.
            ui.capsule_failed = false;
        }
        if capsule_should_open(want, ui.capsule.is_some(), ui.capsule_opening, ui.capsule_failed) {
            ui.capsule_opening = true;
            let me = cx.entity();
            let weak = me.downgrade();
            // Opening a window holds the UI thread (about 0.5-0.6 s per open
            // under Xvfb), and every step of a task resumes there. A task that
            // ends within CAPSULE_DELAY (a shortcut, a tier 0/1 step) never
            // opens it; a longer one gets it then.
            cx.spawn(async move |this, cx| {
                cx.background_executor().timer(CAPSULE_DELAY).await;
                let still = this.update(cx, |app, cx| {
                    let want = capsule_wanted(&app.glide);
                    if !want {
                        app.glide.ui.capsule_opening = false;
                        // The state may have moved on while waiting.
                        app.sync_glide_capsule(cx);
                    }
                    want
                });
                if !still.unwrap_or(false) {
                    return;
                }
                // Open after this update so the new window can read the app.
                let _ = cx.update(|cx| {
                    cx.defer(move |cx| {
                        let task = open_capsule(me, cx);
                        cx.spawn(async move |cx| {
                            let handle = match task {
                                Some(task) => task.await.ok(),
                                None => None,
                            };
                            let _ = weak.update(cx, |app, cx| {
                                app.glide.ui.capsule_opening = false;
                                app.glide.ui.capsule_failed = handle.is_none();
                                app.glide.ui.capsule = handle;
                                // The state may have moved on while the window
                                // opened. After a failed open nothing is retried
                                // until Glide is idle again.
                                app.sync_glide_capsule(cx);
                            });
                        })
                        .detach();
                    });
                });
            })
            .detach();
        } else if !want
            && let Some(handle) = ui.capsule.take()
        {
            cx.defer(move |cx| {
                let _ = handle.update(cx, |_, window, _| window.remove_window());
            });
        }
    }
}

// ---------------------------------------------------------------- commands

/// Slash commands in the pill.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum PillCommand {
    Ghost,
    Live,
    Stop,
    Pause,
    Resume,
    Status,
    Record,
    Space,
    Voice,
}

impl PillCommand {
    pub const ALL: [PillCommand; 9] = [
        PillCommand::Ghost,
        PillCommand::Live,
        PillCommand::Stop,
        PillCommand::Pause,
        PillCommand::Resume,
        PillCommand::Status,
        PillCommand::Record,
        PillCommand::Space,
        PillCommand::Voice,
    ];

    pub fn name(self) -> &'static str {
        match self {
            PillCommand::Ghost => "ghost",
            PillCommand::Live => "live",
            PillCommand::Stop => "stop",
            PillCommand::Pause => "pause",
            PillCommand::Resume => "resume",
            PillCommand::Status => "status",
            PillCommand::Record => "record",
            PillCommand::Space => "space",
            PillCommand::Voice => "voice",
        }
    }

    pub fn hint(self) -> &'static str {
        match self {
            PillCommand::Ghost => "Run in the background, pointer untouched",
            PillCommand::Live => "Use the pointer and keys",
            PillCommand::Stop => "Stop now (or press Esc twice)",
            PillCommand::Pause => "Pause the task",
            PillCommand::Resume => "Resume the task",
            PillCommand::Status => "Current step, place and time",
            PillCommand::Record => "Record a workflow once",
            PillCommand::Space => "Choose where Glide acts",
            PillCommand::Voice => "Voice on or off",
        }
    }

    pub fn from_name(name: &str) -> Option<Self> {
        Self::ALL.into_iter().find(|c| c.name().eq_ignore_ascii_case(name))
    }
}

/// `/ghost rename the file` -> (Ghost, "rename the file").
pub fn parse_pill_command(text: &str) -> Option<(PillCommand, String)> {
    let rest = text.trim().strip_prefix('/')?;
    let (name, arg) = rest.split_once(char::is_whitespace).unwrap_or((rest, ""));
    Some((PillCommand::from_name(name)?, arg.trim().to_string()))
}

/// True for `/gh` or `/frobnicate now`: a slash and a word that names no
/// command. `/ text` (a space after the slash) and paths such as `/tmp/a.txt`
/// are ordinary text.
pub fn unknown_pill_command(text: &str) -> bool {
    let Some(rest) = text.trim().strip_prefix('/') else { return false };
    let name = rest.split(char::is_whitespace).next().unwrap_or("");
    !name.is_empty()
        && name.chars().all(|c| c.is_alphanumeric() || c == '-' || c == '_')
        && PillCommand::from_name(name).is_none()
        && crate::glide_macro::parse_command(text).is_none()
}

/// Local context for `#`.
pub const CONTEXT_TAGS: [(&str, &str); 5] = [
    ("window", "The focused window's elements"),
    ("clipboard", "Clipboard text"),
    ("screen", "One screenshot, this turn only"),
    ("tab", "The active browser tab"),
    ("file", "A file on this computer"),
];

/// One row in the popover.
#[derive(Clone, Debug, PartialEq)]
pub struct PopItem {
    /// Text inserted, trigger included (`/ghost`, `@Atlas`, `#clipboard`).
    pub insert: String,
    pub hint: String,
}

/// The `/`, `@` or `#` token that ends at the cursor: (trigger, query, start).
pub fn pop_query(text: &str, cursor: usize) -> Option<(char, String, usize)> {
    let cursor = cursor.min(text.len());
    if !text.is_char_boundary(cursor) {
        return None;
    }
    let before = &text[..cursor];
    let start = before.rfind(char::is_whitespace).map(|i| i + before[i..].chars().next().map_or(1, char::len_utf8)).unwrap_or(0);
    let token = &before[start..];
    let trigger = token.chars().next()?;
    if !matches!(trigger, '/' | '@' | '#') {
        return None;
    }
    // Slash commands only lead the line.
    if trigger == '/' && !before[..start].trim().is_empty() {
        return None;
    }
    Some((trigger, token[1..].to_string(), start))
}

/// Popover rows for a trigger, filtered by the query: prefix matches first.
pub fn pop_items(trigger: char, query: &str, teammates: &[String]) -> Vec<PopItem> {
    let all: Vec<PopItem> = match trigger {
        '/' => PillCommand::ALL.iter().map(|c| PopItem { insert: format!("/{}", c.name()), hint: tr(c.hint()) }).collect(),
        '@' => {
            let mut v: Vec<PopItem> = teammates.iter().map(|n| PopItem { insert: format!("@{}", n.replace(' ', "")), hint: tr("Teammate") }).collect();
            if teammates.len() > 1 {
                v.push(PopItem { insert: "@all".into(), hint: tr("Every teammate") });
            }
            v
        }
        '#' => CONTEXT_TAGS.iter().map(|(n, h)| PopItem { insert: format!("#{n}"), hint: tr(h) }).collect(),
        _ => Vec::new(),
    };
    let q = query.to_lowercase();
    let name = |i: &PopItem| i.insert[1..].to_lowercase();
    let mut out: Vec<PopItem> = all.iter().filter(|i| name(i).starts_with(&q)).cloned().collect();
    out.extend(all.iter().filter(|i| !name(i).starts_with(&q) && name(i).contains(&q)).cloned());
    out
}

/// Replaces the token at `start..cursor` with the item and a space.
pub fn insert_item(text: &str, start: usize, cursor: usize, item: &PopItem) -> String {
    let cursor = cursor.min(text.len());
    let tail = text[cursor..].trim_start();
    let mut out = String::with_capacity(text.len() + item.insert.len() + 1);
    out.push_str(&text[..start]);
    out.push_str(&item.insert);
    out.push(' ');
    out.push_str(tail);
    out
}

impl VouyApp {
    fn glide_teammates(&self) -> Vec<String> {
        let mut names: Vec<String> = self.crew.bots.iter().map(|b| b.name.clone()).collect();
        if names.is_empty() {
            names = crate::crew::load_bots().into_iter().map(|b| b.name).collect();
        }
        names
    }

    /// The open popover: its items, the token start and the cursor.
    pub fn glide_popover(&self, cx: &App) -> Option<(Vec<PopItem>, usize, usize)> {
        let input = self.glide.input.read(cx);
        let text = input.text();
        let cursor = input.selection().end;
        let (trigger, query, start) = pop_query(text, cursor)?;
        let token = &text[start..cursor.min(text.len())];
        if self.glide.ui.pop_dismissed.as_deref() == Some(token) {
            return None;
        }
        let teammates = if trigger == '@' { self.glide_teammates() } else { Vec::new() };
        let items = pop_items(trigger, &query, &teammates);
        if items.is_empty() {
            return None;
        }
        Some((items, start, cursor))
    }

    /// After each edit: a closed popover reopens once the token changes, and
    /// the highlight goes back to the first row.
    pub fn glide_input_changed(&mut self, cx: &mut Context<Self>) {
        let input = self.glide.input.read(cx);
        let text = input.text();
        let cursor = input.selection().end.min(text.len());
        let token = pop_query(text, cursor).map(|(_, _, start)| text[start..cursor].to_string());
        if self.glide.ui.pop_dismissed.is_some() && self.glide.ui.pop_dismissed != token {
            self.glide.ui.pop_dismissed = None;
        }
        self.glide.ui.pop_sel = 0;
        cx.notify();
    }

    fn glide_pop_accept(&mut self, cx: &mut Context<Self>) -> bool {
        let Some((items, start, cursor)) = self.glide_popover(cx) else { return false };
        let item = &items[self.glide.ui.pop_sel.min(items.len() - 1)];
        let text = self.glide.input.read(cx).text().to_string();
        let next = insert_item(&text, start, cursor, item);
        self.glide.ui.pop_sel = 0;
        self.glide.input.update(cx, |i, cx| i.set_text(next, cx));
        cx.notify();
        true
    }

    /// Wraps the pill input so the popover keys work while it is open.
    pub fn glide_pill_keys(&self, input: gpui::Div, cx: &mut Context<Self>) -> gpui::Div {
        input
            .key_context("GlidePill")
            .on_action(cx.listener(|this, _: &PopUp, _, cx| match this.glide_popover(cx) {
                Some((items, ..)) => {
                    this.glide.ui.pop_sel = (this.glide.ui.pop_sel + items.len() - 1) % items.len();
                    cx.notify();
                }
                None => cx.propagate(),
            }))
            .on_action(cx.listener(|this, _: &PopDown, _, cx| match this.glide_popover(cx) {
                Some((items, ..)) => {
                    this.glide.ui.pop_sel = (this.glide.ui.pop_sel + 1) % items.len();
                    cx.notify();
                }
                None => cx.propagate(),
            }))
            .on_action(cx.listener(|this, _: &PopAccept, _, cx| {
                if !this.glide_pop_accept(cx) {
                    cx.propagate();
                }
            }))
            .on_action(cx.listener(|this, _: &PopClose, _, cx| match this.glide_popover(cx) {
                Some((_, start, cursor)) => {
                    let text = this.glide.input.read(cx).text().to_string();
                    this.glide.ui.pop_dismissed = Some(text[start..cursor.min(text.len())].to_string());
                    cx.notify();
                }
                None => cx.propagate(),
            }))
    }

    /// The popover above the pill input, or nothing.
    pub fn glide_popover_view(&self, cx: &mut Context<Self>) -> Option<AnyElement> {
        let (items, ..) = self.glide_popover(cx)?;
        let t = *Theme::get(cx);
        let sel = self.glide.ui.pop_sel.min(items.len() - 1);
        let rows: Vec<AnyElement> = items
            .iter()
            .enumerate()
            .take(9)
            .map(|(i, item)| {
                let item_c = item.clone();
                div()
                    .id(SharedString::from(format!("glide-pop-{i}")))
                    .h(px(32.))
                    .px(px(10.))
                    .rounded(px(9.))
                    .flex()
                    .items_center()
                    .gap(px(10.))
                    .cursor_pointer()
                    .when(i == sel, |d| d.bg(t.selected))
                    .hover(move |s| s.bg(if i == sel { t.selected } else { t.hover }))
                    .child(div().flex_none().min_w(px(92.)).font_family("Geist Mono").text_size(px(12.5)).text_color(t.text).child(item.insert.clone()))
                    .child(div().flex_1().min_w_0().truncate().text_size(px(12.)).text_color(t.muted).child(item.hint.clone()))
                    .on_click(cx.listener(move |this, _, window, cx| {
                        if let Some((_, start, cursor)) = this.glide_popover(cx) {
                            let text = this.glide.input.read(cx).text().to_string();
                            let next = insert_item(&text, start, cursor, &item_c);
                            this.glide.ui.pop_sel = 0;
                            this.glide.input.update(cx, |inp, cx| inp.set_text(next, cx));
                            window.focus(&this.glide.input.focus_handle(cx), cx);
                            cx.notify();
                        }
                    }))
                    .into_any_element()
            })
            .collect();
        let list = div()
            .id("glide-pop")
            .w(px(380.))
            .p(px(5.))
            .rounded(px(14.))
            .bg(t.menu)
            .border_1()
            .border_color(t.line_strong)
            .shadow_lg()
            .occlude()
            .flex()
            .flex_col()
            .gap(px(1.))
            .children(rows);
        // Just above the pill, aligned with the input.
        Some(gpui::deferred(div().absolute().left(px(-4.)).bottom(px(46.)).child(list)).priority(1).into_any_element())
    }

    /// Runs a slash command typed in the pill. Returns text to send on as an
    /// ordinary instruction (`/ghost rename the file` sends "rename the file").
    pub fn run_pill_command(&mut self, cmd: PillCommand, arg: String, cx: &mut Context<Self>) -> Option<String> {
        self.glide.ui.notice = None;
        let rest = Some(arg.clone()).filter(|a| !a.trim().is_empty());
        match cmd {
            PillCommand::Ghost | PillCommand::Live => {
                let mode = if cmd == PillCommand::Ghost { GlideMode::Ghost } else { GlideMode::Live };
                self.set_glide_mode(mode, cx);
                rest
            }
            PillCommand::Stop => {
                self.cancel_glide_request(cx);
                None
            }
            PillCommand::Pause | PillCommand::Resume => {
                let pause = cmd == PillCommand::Pause;
                let notice = crate::view_glide::pause_glide(pause, self.glide.busy);
                self.glide.ui.notice = notice;
                cx.notify();
                None
            }
            PillCommand::Voice => {
                let want = match arg.trim().to_lowercase().as_str() {
                    "on" => Some(true),
                    "off" | "mute" => Some(false),
                    _ => None,
                };
                if want.is_none_or(|on| on != self.glide.voice_live) {
                    self.toggle_glide_voice(cx);
                }
                None
            }
            PillCommand::Status => {
                let s = &self.glide;
                let place = shown_place_label(s.mode, &s.space);
                let step = s.steps.last().map(|st| format!(" · {} · {}", st.op, fmt_ms(st.ms))).unwrap_or_default();
                let state = if crate::view_glide::glide_paused() {
                    tr("Paused")
                } else if s.busy {
                    if s.task_label.is_empty() { tr("Working") } else { s.task_label.clone() }
                } else {
                    tr("Idle")
                };
                let models = s.turns.last().filter(|t| !t.user).and_then(|t| t.total_ms.map(|ms| format!(" · {} {}", tr("last"), fmt_ms(ms)))).unwrap_or_default();
                self.glide.ui.notice = Some(format!("{place} · {state}{step}{models}"));
                cx.notify();
                None
            }
            PillCommand::Space => {
                let spaces = crate::glide_space::spaces();
                let want = arg.trim();
                if want.is_empty() {
                    let names: Vec<String> = spaces.iter().map(|sp| sp.name()).collect();
                    self.glide.ui.notice = Some(crate::tf!("Spaces: {list}. Type /space and a name.", list = names.join(", ")));
                } else if self.glide.busy {
                    self.glide.ui.notice = Some(tr("The place changes between tasks. Stop this one first."));
                } else if let Some(space) = spaces.into_iter().find(|sp| sp.name().eq_ignore_ascii_case(want) || sp.id().is_some_and(|id| id.eq_ignore_ascii_case(want))) {
                    self.set_glide_place(space, cx);
                    self.glide.ui.notice = Some(place_label(self.glide.mode, &self.glide.space));
                } else {
                    self.glide.ui.notice = Some(crate::tf!("No space named {name}.", name = want.to_string()));
                }
                cx.notify();
                None
            }
            PillCommand::Record => {
                let typed = if arg.trim().is_empty() { "/record".to_string() } else { format!("/record {}", arg.trim()) };
                self.glide.push_turn_text(true, typed.clone());
                if let Some(command) = crate::glide_macro::parse_command(&typed) {
                    self.run_macro_command(command, cx);
                }
                None
            }
        }
    }
}

// ---------------------------------------------------------------- demo

/// Debug builds only: `VOUY_GLIDE_UI_DEMO=idle|listening|acting|confirm|ghost`
/// opens Glide in that state, for screenshots.
pub fn demo_state(cx: &mut Context<VouyApp>) {
    if !cfg!(debug_assertions) {
        return;
    }
    let Ok(which) = std::env::var("VOUY_GLIDE_UI_DEMO") else { return };
    cx.spawn(async move |this, cx| {
        cx.background_executor().timer(Duration::from_millis(1200)).await;
        let _ = this.update(cx, |app, cx| app.apply_glide_demo(&which, cx));
    })
    .detach();
}

impl VouyApp {
    fn apply_glide_demo(&mut self, which: &str, cx: &mut Context<Self>) {
        self.open_glide(cx);
        let s = &mut self.glide;
        let step = |tier: Option<u8>, op: &str, ms: f64, ok: bool| GlideStep { tier, op: op.into(), ms, via: String::new(), ok, stopped: false };
        match which {
            "listening" => {
                s.listening = true;
                s.voice_live = true;
                s.voice_level = 0.55;
                s.live_transcript = "open the invoice and export it as a PDF".into();
            }
            "acting" => {
                s.busy = true;
                s.task_label = "Exporting invoice".into();
                s.steps = vec![
                    step(None, "Read gtk3-widget-factory · 114 elements", 37.0, true),
                    step(Some(1), "press Export PDF · settled 31 ms", 44.0, true),
                    step(Some(0), "Scroll down", 0.6, true),
                    step(Some(2), "Thinking", 612.0, true),
                    step(Some(1), "set File name", 9.0, true),
                ];
            }
            "confirm" => {
                s.task_label = "Sending email".into();
                // As pending_card builds it for a gated "press Send".
                s.pending_confirm = Some(GlidePendingConfirm {
                    step: "Press Send?".into(),
                    element: None,
                    reason: "\"Send\" sends a message.".into(),
                });
            }
            "ghost" => {
                s.busy = true;
                s.task_label = "Replying to Dana".into();
                s.ghost_suggestion = true;
                s.steps = vec![step(Some(2), "Thinking", 580.0, true), step(Some(1), "press Compose", 11.0, true)];
            }
            "slash" => {
                s.input.update(cx, |i, cx| i.set_text("/s", cx));
            }
            // The place menu open, with each paired host's status.
            "place" => {
                self.menu = Some("glide-place".into());
                self.refresh_place_status(cx);
            }
            // A real run through a saved shortcut: "pick the team" selects
            // Otto, then Andrea, in gtk3-widget-factory without a model.
            "shortcut" => {
                cx.spawn(async move |this, cx| {
                    cx.background_executor()
                        .spawn(async {
                            use crate::glide_macro::{Locator, MacroStep, Recording};
                            let at = |label: &str| Locator { role: "cell".into(), label: label.into(), path: None, rank: 0, of: 1, all: 1 };
                            let steps = vec![
                                MacroStep::Act { at: at("Otto"), action: "select".into(), value: None },
                                MacroStep::Act { at: at("Andrea"), action: "select".into(), value: None },
                            ];
                            if let Some(key) = crate::glide_macro::phrase_key("pick the team") {
                                crate::glide_macro::record(Recording { phrase: "pick the team".into(), key, app: String::new(), steps }, Some("pick the team"));
                            }
                        })
                        .await;
                    // Twice: the first run after launch includes the engine's
                    // start; the second shows the warm path.
                    for _ in 0..2 {
                        let _ = this.update(cx, |app, cx| app.send_glide_text("pick the team".into(), false, cx));
                        for _ in 0..100 {
                            cx.background_executor().timer(Duration::from_millis(100)).await;
                            if !this.update(cx, |app, _| app.glide.busy).unwrap_or(false) {
                                break;
                            }
                        }
                    }
                })
                .detach();
            }
            _ => {}
        }
        // A light theme for this run only (not saved).
        if std::env::var("VOUY_GLIDE_UI_THEME").as_deref() == Ok("light") {
            cx.set_global(crate::theme::build(false, 0xffffff, 0x111111, 0x111111, false));
            cx.refresh_windows();
        }
        cx.notify();
    }
}

#[cfg(test)]
mod tests {
    #[test]
    fn a_failed_capsule_open_is_not_retried_until_idle() {
        // (want, open, opening, failed)
        assert!(super::capsule_should_open(true, false, false, false));
        assert!(!super::capsule_should_open(true, false, false, true));
        assert!(!super::capsule_should_open(true, true, false, false));
        assert!(!super::capsule_should_open(true, false, true, false));
        assert!(!super::capsule_should_open(false, false, false, false));
    }

    use super::*;

    #[test]
    fn place_labels() {
        assert_eq!(place_label(GlideMode::Live, &GlideSpace::Local), "Local · Live");
        assert!(unknown_pill_command("/gh"));
        assert!(unknown_pill_command("/frobnicate the file"));
        assert!(!unknown_pill_command("/ghost"));
        assert!(!unknown_pill_command("/record invoices"));
        assert!(!unknown_pill_command("/ open the file"));
        assert!(!unknown_pill_command("/tmp/report.txt open it"));
        assert!(!unknown_pill_command("open /tmp"));
        assert!(!unknown_pill_command("/"));
        assert_eq!(place_label(GlideMode::Ghost, &GlideSpace::Local), "Local · Ghost");
        assert_eq!(place_label(GlideMode::Live, &GlideSpace::Host("studio".into())), "studio · Live");
    }

    #[test]
    fn finds_the_token_at_the_cursor() {
        assert_eq!(pop_query("/gh", 3), Some(('/', "gh".into(), 0)));
        assert_eq!(pop_query("ask @at", 7), Some(('@', "at".into(), 4)));
        assert_eq!(pop_query("use #cl now", 7), Some(('#', "cl".into(), 4)));
        assert_eq!(pop_query("use #cl now", 11), None);
        // Slash commands only lead the line.
        assert_eq!(pop_query("open /tmp", 9), None);
        assert_eq!(pop_query("plain", 5), None);
        assert_eq!(pop_query("", 0), None);
        // Multibyte text before the token.
        assert_eq!(pop_query("é #w", "é #w".len()), Some(('#', "w".into(), "é ".len())));
    }

    #[test]
    fn filters_prefix_first() {
        let items = pop_items('/', "s", &[]);
        let names: Vec<&str> = items.iter().map(|i| i.insert.as_str()).collect();
        assert_eq!(&names[..3], &["/stop", "/status", "/space"]);
        assert!(names.contains(&"/pause"), "contains-matches follow prefix matches");
        assert_eq!(pop_items('/', "", &[]).len(), PillCommand::ALL.len());
        let mates = pop_items('@', "no", &["Atlas".into(), "Nova".into()]);
        assert_eq!(mates.len(), 1);
        assert_eq!(mates[0].insert, "@Nova");
        assert_eq!(pop_items('@', "", &["Atlas".into(), "Nova".into()]).last().map(|i| i.insert.as_str()), Some("@all"));
        assert!(pop_items('@', "", &[]).is_empty(), "no roster, no popover");
        assert!(pop_items('#', "zzz", &[]).is_empty());
    }

    #[test]
    fn inserts_items() {
        let item = PopItem { insert: "/ghost".into(), hint: String::new() };
        assert_eq!(insert_item("/gh", 0, 3, &item), "/ghost ");
        let item = PopItem { insert: "#clipboard".into(), hint: String::new() };
        assert_eq!(insert_item("paste #cl into notes", 6, 9, &item), "paste #clipboard into notes");
    }

    #[test]
    fn parses_commands() {
        assert_eq!(parse_pill_command("/ghost rename the file"), Some((PillCommand::Ghost, "rename the file".into())));
        assert_eq!(parse_pill_command("  /STOP "), Some((PillCommand::Stop, String::new())));
        assert_eq!(parse_pill_command("/nope"), None);
        assert_eq!(parse_pill_command("open /tmp"), None);
    }

    #[test]
    fn popover_keys_parse() {
        // A bad context predicate panics at startup; build the same bindings here.
        let ctx = Some("GlidePill > TextInput");
        for key in ["up", "down", "tab", "enter", "escape"] {
            let _ = gpui::KeyBinding::new(key, PopUp, ctx);
        }
    }

    #[test]
    fn capsule_window_fits_the_mark_pill_and_shadow() {
        // 4 top + mark frame + 6 gap + 44 pill, then about 22 px of shadow.
        let content = 4. + CAPSULE_MARK + 6. + 6. + 44.;
        assert!((40. ..=44.).contains(&CAPSULE_MARK));
        assert!(CAPSULE_H >= content + 22., "{CAPSULE_H} < {}", content + 22.);
        assert_eq!(sentence_case("model"), "Model");
        assert_eq!(sentence_case(""), "");
    }

    #[test]
    fn capsule_input_rect_rounds_outward_to_device_pixels() {
        let b = |x: f32, y: f32, w: f32, h: f32| Bounds::new(point(px(x), px(y)), size(px(w), px(h)));
        let r = |x, y, w, h| Some(DeviceRect { x, y, w, h });
        // Whole pixels at 1x stay as they are.
        assert_eq!(device_rect(b(40., 58., 280., 44.), 1.), r(40, 58, 280, 44));
        // Fractions grow the rectangle: left/top down, right/bottom up.
        assert_eq!(device_rect(b(10.3, 20.6, 100.2, 44.), 1.), r(10, 20, 101, 45));
        assert_eq!(device_rect(b(40., 58., 280., 44.), 2.), r(80, 116, 560, 88));
        // 1.25x: 33.4..383.4 -> 33..384, 72.5..127.5 -> 72..128.
        assert_eq!(device_rect(b(26.72, 58., 280., 44.), 1.25), r(33, 72, 351, 56));
        assert_eq!(device_rect(b(-0.5, 0., 10., 10.), 1.), r(-1, 0, 11, 10));
        // Nothing to set for an empty pill or a bad scale.
        assert_eq!(device_rect(b(10., 10., 0., 44.), 1.), None);
        assert_eq!(device_rect(b(10., 10., 100., 44.), 0.), None);
        assert_eq!(device_rect(b(10., 10., 100., 44.), f32::NAN), None);
    }

    #[test]
    fn short_task_labels() {
        assert_eq!(short_task("export this invoice as a PDF"), "Export this invoice as");
        assert_eq!(short_task("open calculator"), "Open calculator");
        assert_eq!(short_task(""), "");
        assert_eq!(fmt_ms(0.4), "<1 ms");
        assert_eq!(fmt_ms(44.2), "44 ms");
        assert_eq!(fmt_ms(1260.0), "1.3 s");
    }
}
