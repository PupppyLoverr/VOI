//! Minimal WAV reader and writer (PCM 16-bit and IEEE float 32-bit), plus
//! a linear resampler. Pure Rust, no crates.

use std::io::Write;
use std::path::Path;

/// Mono samples in -1..1 and their rate.
#[derive(Clone, Debug, Default, PartialEq)]
pub struct Audio {
    pub rate: u32,
    pub samples: Vec<f32>,
}

/// Encodes mono samples as a 16-bit PCM WAV file in memory.
pub fn encode_pcm16(samples: &[f32], rate: u32) -> Vec<u8> {
    let data_len = (samples.len() * 2) as u32;
    let mut out = Vec::with_capacity(44 + data_len as usize);
    out.extend_from_slice(b"RIFF");
    out.extend_from_slice(&(36 + data_len).to_le_bytes());
    out.extend_from_slice(b"WAVEfmt ");
    out.extend_from_slice(&16u32.to_le_bytes());
    out.extend_from_slice(&1u16.to_le_bytes());
    out.extend_from_slice(&1u16.to_le_bytes());
    out.extend_from_slice(&rate.to_le_bytes());
    out.extend_from_slice(&(rate * 2).to_le_bytes());
    out.extend_from_slice(&2u16.to_le_bytes());
    out.extend_from_slice(&16u16.to_le_bytes());
    out.extend_from_slice(b"data");
    out.extend_from_slice(&data_len.to_le_bytes());
    for &s in samples {
        out.extend_from_slice(&to_i16(s).to_le_bytes());
    }
    out
}

pub fn write_pcm16(path: &Path, samples: &[f32], rate: u32) -> std::io::Result<()> {
    let mut f = std::fs::File::create(path)?;
    f.write_all(&encode_pcm16(samples, rate))
}

pub fn to_i16(s: f32) -> i16 {
    (s.clamp(-1.0, 1.0) * 32767.0).round() as i16
}

/// Decodes a WAV file: PCM 8/16/24/32-bit or float 32-bit, any channel
/// count (mixed down to mono).
pub fn decode(bytes: &[u8]) -> Result<Audio, String> {
    if bytes.len() < 12 || &bytes[0..4] != b"RIFF" || &bytes[8..12] != b"WAVE" {
        return Err("not a WAV file".into());
    }
    let mut pos = 12;
    let mut fmt: Option<(u16, u16, u32, u16)> = None;
    while pos + 8 <= bytes.len() {
        let id = &bytes[pos..pos + 4];
        let len = u32::from_le_bytes(bytes[pos + 4..pos + 8].try_into().unwrap()) as usize;
        let body_start = pos + 8;
        let body_end = body_start.saturating_add(len).min(bytes.len());
        let body = &bytes[body_start..body_end];
        if id == b"fmt " && body.len() >= 16 {
            let mut tag = u16::from_le_bytes([body[0], body[1]]);
            let channels = u16::from_le_bytes([body[2], body[3]]);
            let rate = u32::from_le_bytes(body[4..8].try_into().unwrap());
            let bits = u16::from_le_bytes([body[14], body[15]]);
            // WAVE_FORMAT_EXTENSIBLE: the real tag is the first two bytes of the sub-format GUID.
            if tag == 0xFFFE && body.len() >= 26 {
                tag = u16::from_le_bytes([body[24], body[25]]);
            }
            fmt = Some((tag, channels, rate, bits));
        } else if id == b"data" {
            let (tag, channels, rate, bits) = fmt.ok_or("WAV data before fmt")?;
            let ch = channels.max(1) as usize;
            let width = (bits as usize).div_ceil(8);
            if width == 0 {
                return Err("bad WAV sample width".into());
            }
            let frame = width * ch;
            let frames = body.len() / frame;
            let mut samples = Vec::with_capacity(frames);
            for i in 0..frames {
                let mut acc = 0f32;
                for c in 0..ch {
                    let o = i * frame + c * width;
                    let b = &body[o..o + width];
                    acc += match (tag, bits) {
                        (1, 8) => (b[0] as f32 - 128.0) / 128.0,
                        (1, 16) => i16::from_le_bytes([b[0], b[1]]) as f32 / 32768.0,
                        (1, 24) => {
                            (i32::from_le_bytes([0, b[0], b[1], b[2]]) >> 8) as f32 / 8_388_608.0
                        }
                        (1, 32) => {
                            i32::from_le_bytes([b[0], b[1], b[2], b[3]]) as f32 / 2_147_483_648.0
                        }
                        (3, 32) => f32::from_le_bytes([b[0], b[1], b[2], b[3]]),
                        _ => return Err(format!("unsupported WAV format {tag}/{bits}")),
                    };
                }
                samples.push(acc / ch as f32);
            }
            return Ok(Audio { rate, samples });
        }
        pos = body_start + len + (len & 1);
    }
    Err("WAV has no data chunk".into())
}

pub fn read(path: &Path) -> Result<Audio, String> {
    decode(&std::fs::read(path).map_err(|e| e.to_string())?)
}

/// Linear resampling. Good enough for speech going into a recognizer.
pub fn resample(samples: &[f32], from: u32, to: u32) -> Vec<f32> {
    if from == to || samples.is_empty() || from == 0 || to == 0 {
        return samples.to_vec();
    }
    let n = ((samples.len() as u64 * to as u64) / from as u64) as usize;
    let step = from as f64 / to as f64;
    (0..n)
        .map(|i| {
            let x = i as f64 * step;
            let j = x.floor() as usize;
            let f = (x - j as f64) as f32;
            let a = samples[j.min(samples.len() - 1)];
            let b = samples[(j + 1).min(samples.len() - 1)];
            a + (b - a) * f
        })
        .collect()
}

/// Root mean square of a block, 0..1.
pub fn rms(samples: &[f32]) -> f32 {
    if samples.is_empty() {
        return 0.0;
    }
    (samples.iter().map(|s| s * s).sum::<f32>() / samples.len() as f32).sqrt()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn pcm16_round_trip() {
        let src: Vec<f32> = (0..1600).map(|i| ((i as f32) * 0.05).sin() * 0.5).collect();
        let bytes = encode_pcm16(&src, 16000);
        assert_eq!(bytes.len(), 44 + 3200);
        let back = decode(&bytes).unwrap();
        assert_eq!(back.rate, 16000);
        assert_eq!(back.samples.len(), src.len());
        for (a, b) in src.iter().zip(&back.samples) {
            assert!((a - b).abs() < 1.0 / 16000.0, "{a} vs {b}");
        }
    }

    #[test]
    fn float_stereo_mixes_to_mono() {
        let mut b = Vec::new();
        b.extend_from_slice(b"RIFF\0\0\0\0WAVEfmt ");
        b.extend_from_slice(&16u32.to_le_bytes());
        b.extend_from_slice(&3u16.to_le_bytes());
        b.extend_from_slice(&2u16.to_le_bytes());
        b.extend_from_slice(&24000u32.to_le_bytes());
        b.extend_from_slice(&(24000u32 * 8).to_le_bytes());
        b.extend_from_slice(&8u16.to_le_bytes());
        b.extend_from_slice(&32u16.to_le_bytes());
        // An odd-length chunk the reader must skip, with its pad byte.
        b.extend_from_slice(b"LIST");
        b.extend_from_slice(&3u32.to_le_bytes());
        b.extend_from_slice(&[1, 2, 3, 0]);
        b.extend_from_slice(b"data");
        b.extend_from_slice(&16u32.to_le_bytes());
        for v in [0.5f32, -0.5, 1.0, 0.0] {
            b.extend_from_slice(&v.to_le_bytes());
        }
        let a = decode(&b).unwrap();
        assert_eq!(
            a,
            Audio {
                rate: 24000,
                samples: vec![0.0, 0.5]
            }
        );
    }

    #[test]
    fn rejects_garbage_and_resamples() {
        assert!(decode(b"hello").is_err());
        let s: Vec<f32> = (0..24000).map(|i| i as f32 / 24000.0).collect();
        let r = resample(&s, 24000, 16000);
        assert_eq!(r.len(), 16000);
        assert!((r[8000] - 0.5).abs() < 1e-3);
        assert!(rms(&[]) == 0.0 && (rms(&[0.5, -0.5]) - 0.5).abs() < 1e-6);
    }
}
