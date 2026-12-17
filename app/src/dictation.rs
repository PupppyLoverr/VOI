use crate::app::VouyApp;

/// Dictation's voice source: on-device Vouy voice when it is active (Linux
/// and Windows by default once installed), else the platform speech layer.
mod preview {
    pub use crate::preview::VoiceState;

    pub fn local() -> bool {
        crate::voice_local::active()
    }

    /// On-device voice: true once the last words after `voice_stop` are in.
    pub fn voice_finished() -> bool {
        !local() || crate::voice_local::bridge::voice_finished()
    }

    /// Stops and drops words that are not transcribed yet.
    pub fn voice_cancel() {
        if local() { crate::voice_local::bridge::voice_cancel() } else { crate::preview::voice_stop() }
    }

    pub fn voice_state() -> VoiceState {
        if local() { crate::voice_local::bridge::voice_state() } else { crate::preview::voice_state() }
    }

    pub fn voice_stop() {
        if local() { crate::voice_local::bridge::voice_stop() } else { crate::preview::voice_stop() }
    }

    pub fn voice_clear_transcript() {
        if local() { crate::voice_local::bridge::voice_clear_transcript() } else { crate::preview::voice_clear_transcript() }
    }

    pub fn voice_start_in(code: &str) -> bool {
        if local() { crate::voice_local::bridge::voice_start_in(code) } else { crate::preview::voice_start_in(code) }
    }
}
use gpui::Context;
use std::time::{Duration, Instant};

/// Longest wait after stop for on-device voice to transcribe the last words.
const FINAL_WAIT: Duration = Duration::from_secs(2);

#[derive(Default)]
pub struct Dictation {
    pub active: bool,
    pub error: Option<String>,
    pub levels: Vec<u8>,
    generation: u64,
    speech: String,
    pub(crate) rendered: String,
    language: String,
    selection: std::ops::Range<usize>,
    /// Stopped, waiting for on-device voice to transcribe the last words.
    finalizing: bool,
}

impl Dictation {
    /// The words to insert: the final transcript, or the last one seen while
    /// listening when the final one failed or is empty.
    fn final_speech<'a>(&'a self, latest: &'a preview::VoiceState) -> &'a str {
        if latest.has_error || latest.text.trim().is_empty() {
            self.speech.trim()
        } else {
            latest.text.trim()
        }
    }

    fn compose(&self, speech: &str) -> (String, usize) {
        let before = &self.rendered[..self.selection.start];
        let after = &self.rendered[self.selection.end..];
        let mut text = before.to_owned();
        let space = |a: Option<char>, b: Option<char>| {
            matches!((a,b), (Some(x),Some(y)) if x.is_alphanumeric() && y.is_alphanumeric()
                && !matches!(self.language.as_str(), "ja" | "zh" | "zh-TW"))
        };
        if space(before.chars().next_back(), speech.chars().next()) {
            text.push(' ');
        }
        text.push_str(speech);
        let caret = text.len();
        if space(speech.chars().next_back(), after.chars().next()) {
            text.push(' ');
        }
        text.push_str(after);
        (text, caret)
    }
}

impl VouyApp {
    pub fn finish_dictation(&mut self, discard: bool, cx: &mut Context<Self>) {
        if !self.dictation.active {
            return;
        }
        let state = std::mem::take(&mut self.dictation);
        self.dictation.generation = state.generation.wrapping_add(1);
        if discard {
            preview::voice_cancel();
            preview::voice_clear_transcript();
            cx.notify();
            return;
        }
        if preview::local() {
            // On-device voice transcribes an utterance once it ends, so the
            // last words arrive after the stop. Wait for them, then insert.
            preview::voice_stop();
            self.dictation.finalizing = true;
            let generation = self.dictation.generation;
            cx.notify();
            cx.spawn(async move |this, cx| {
                let started = Instant::now();
                while !preview::voice_finished() && started.elapsed() < FINAL_WAIT {
                    cx.background_executor()
                        .timer(Duration::from_millis(30))
                        .await;
                }
                let _ = this.update(cx, |app, cx| {
                    if app.dictation.generation != generation {
                        return;
                    }
                    app.dictation.finalizing = false;
                    let latest = preview::voice_state();
                    if !preview::voice_finished() {
                        // Too slow: drop late words so they cannot show up later.
                        preview::voice_cancel();
                    }
                    preview::voice_clear_transcript();
                    app.insert_dictation(&state, &latest, cx);
                    cx.notify();
                });
            })
            .detach();
            return;
        }
        let latest = preview::voice_state();
        preview::voice_stop();
        preview::voice_clear_transcript();
        self.insert_dictation(&state, &latest, cx);
        cx.notify();
    }

    fn insert_dictation(
        &mut self,
        state: &Dictation,
        latest: &preview::VoiceState,
        cx: &mut Context<Self>,
    ) {
        if self.input.read(cx).text() != state.rendered {
            return;
        }
        let speech = state.final_speech(latest);
        if !speech.is_empty() {
            let (text, caret) = state.compose(speech);
            self.input
                .update(cx, |i, cx| i.set_dictated(text, caret..caret, cx));
        }
    }

    pub fn toggle_dictation(&mut self, language: &str, cx: &mut Context<Self>) {
        if self.dictation.active {
            self.finish_dictation(false, cx);
            return;
        }
        if self.dictation.finalizing {
            // The last session's words are still being transcribed (2 s at most).
            return;
        }
        if self.glide.hud_open || self.glide.voice_live {
            self.dictation.error = Some("Close Glide before starting dictation.".into());
            cx.notify();
            return;
        }
        let input = self.input.read(cx);
        let original = input.text().to_owned();
        let selection = input.selection();
        let generation = self.dictation.generation.wrapping_add(1);
        self.dictation = Dictation {
            active: true,
            language: language.to_owned(),
            generation,
            rendered: original,
            levels: vec![0; 144],
            selection,
            ..Default::default()
        };
        preview::voice_clear_transcript();
        if !preview::voice_start_in(language) {
            self.finish_dictation(false, cx);
            self.dictation.error = Some("On-device dictation is unavailable.".into());
            return;
        }
        cx.notify();
        cx.spawn(async move |this, cx| {
            loop {
                cx.background_executor()
                    .timer(Duration::from_millis(60))
                    .await;
                let keep = this
                    .update(cx, |app, cx| {
                        if !app.dictation.active || app.dictation.generation != generation {
                            return false;
                        }
                        if app.input.read(cx).text() != app.dictation.rendered {
                            app.finish_dictation(false, cx);
                            return false;
                        }
                        let voice = preview::voice_state();
                        if voice.has_error {
                            app.finish_dictation(false, cx);
                            app.dictation.error = Some(voice.text);
                            return false;
                        }
                        let levels = &mut app.dictation.levels;
                        levels.rotate_left(1);
                        if let Some(last) = levels.last_mut() {
                            *last = (voice.level.clamp(0., 1.).sqrt() * 18.) as u8;
                        }
                        if !voice.text.is_empty() {
                            app.dictation.speech = voice.text;
                        }
                        if voice.listening {
                            cx.notify();
                        }
                        true
                    })
                    .unwrap_or(false);
                if !keep {
                    break;
                }
            }
        })
        .detach();
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn voice(text: &str, has_error: bool) -> preview::VoiceState {
        preview::VoiceState {
            text: text.into(),
            has_error,
            ..Default::default()
        }
    }

    #[test]
    fn final_transcript_wins_over_the_last_one_seen() {
        let d = Dictation {
            speech: "send the".into(),
            ..Default::default()
        };
        // The words said just before stop arrive only in the final transcript.
        assert_eq!(d.final_speech(&voice(" send the invoice to Bob ", false)), "send the invoice to Bob");
        assert_eq!(d.final_speech(&voice("", false)), "send the");
        assert_eq!(d.final_speech(&voice("Microphone stopped.", true)), "send the");
    }

    #[test]
    fn compose_inserts_at_the_selection_with_spaces() {
        let d = Dictation {
            rendered: "Hello world".into(),
            selection: 5..5,
            language: "en".into(),
            ..Default::default()
        };
        assert_eq!(d.compose("there"), ("Hello there world".to_string(), 11));
    }
}
