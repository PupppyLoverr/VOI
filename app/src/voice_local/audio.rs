//! Microphone capture (16 kHz mono) and speaker playback.
//!
//! Linux: libpulse-simple loaded with dlopen (PulseAudio and PipeWire both
//! serve it); if it is missing, the parecord/arecord and pacat/aplay tools
//! the app already uses. Windows: winmm waveIn/waveOut, declared by hand
//! (compile-checked only). macOS keeps Apple's on-device speech, so there is
//! no capture here.

/// Blocking microphone source.
pub trait Capture: Send {
    /// Fills `out` with 16 kHz mono samples in -1..1. False when the device
    /// is gone.
    fn read(&mut self, out: &mut [f32]) -> bool;
}

/// Speaker sink at a fixed rate.
pub trait Playback: Send {
    /// Queues samples; blocks while the device buffer is full.
    fn write(&mut self, samples: &[f32]) -> bool;
    /// Waits until everything queued has played, or drops it as soon as
    /// `live` turns false.
    fn drain(&mut self, live: &dyn Fn() -> bool);
    /// Drops everything queued right away (barge-in).
    fn stop_now(&mut self);
}

pub const CAPTURE_RATE: u32 = 16_000;

pub fn open_capture() -> Result<Box<dyn Capture>, String> {
    #[cfg(target_os = "linux")]
    {
        match pulse::Simple::open(true, CAPTURE_RATE) {
            Ok(s) => Ok(Box::new(s)),
            Err(_) => tools::ToolCapture::open().map(|c| Box::new(c) as Box<dyn Capture>),
        }
    }
    #[cfg(windows)]
    {
        winmm::WaveIn::open(CAPTURE_RATE).map(|c| Box::new(c) as Box<dyn Capture>)
    }
    #[cfg(not(any(target_os = "linux", windows)))]
    {
        Err("On-device voice capture is not available on this OS.".into())
    }
}

pub fn open_playback(rate: u32) -> Result<Box<dyn Playback>, String> {
    #[cfg(target_os = "linux")]
    {
        match pulse::Simple::open(false, rate) {
            Ok(s) => Ok(Box::new(s)),
            Err(_) => tools::ToolPlayback::open(rate).map(|p| Box::new(p) as Box<dyn Playback>),
        }
    }
    #[cfg(windows)]
    {
        winmm::WaveOut::open(rate).map(|p| Box::new(p) as Box<dyn Playback>)
    }
    #[cfg(not(any(target_os = "linux", windows)))]
    {
        let _ = rate;
        Err("On-device voice playback is not available on this OS.".into())
    }
}

#[cfg(target_os = "linux")]
mod pulse {
    use super::{Capture, Playback};
    use std::ffi::{c_char, c_void};
    use std::path::Path;
    use std::sync::OnceLock;

    #[repr(C)]
    struct SampleSpec {
        format: i32,
        rate: u32,
        channels: u8,
    }

    #[repr(C)]
    struct BufferAttr {
        maxlength: u32,
        tlength: u32,
        prebuf: u32,
        minreq: u32,
        fragsize: u32,
    }

    const SAMPLE_FLOAT32LE: i32 = 5;
    const STREAM_PLAYBACK: i32 = 1;
    const STREAM_RECORD: i32 = 2;

    type NewFn = unsafe extern "C" fn(
        *const c_char,
        *const c_char,
        i32,
        *const c_char,
        *const c_char,
        *const SampleSpec,
        *const c_void,
        *const BufferAttr,
        *mut i32,
    ) -> *mut c_void;
    type ReadFn = unsafe extern "C" fn(*mut c_void, *mut c_void, usize, *mut i32) -> i32;
    type WriteFn = unsafe extern "C" fn(*mut c_void, *const c_void, usize, *mut i32) -> i32;
    type CtlFn = unsafe extern "C" fn(*mut c_void, *mut i32) -> i32;
    type FreeFn = unsafe extern "C" fn(*mut c_void);

    struct Lib {
        new: NewFn,
        read: ReadFn,
        write: WriteFn,
        drain: CtlFn,
        flush: CtlFn,
        free: FreeFn,
    }

    fn lib() -> Result<&'static Lib, String> {
        static LIB: OnceLock<Result<Lib, String>> = OnceLock::new();
        LIB.get_or_init(|| {
            let h =
                crate::voice_local::ffi::open_library(Path::new("libpulse-simple.so.0"), false)?;
            let s = |n: &str| crate::voice_local::ffi::symbol(h, n);
            // SAFETY: each symbol has the signature from pulse/simple.h.
            unsafe {
                Ok(Lib {
                    new: std::mem::transmute::<*mut c_void, NewFn>(s("pa_simple_new")?),
                    read: std::mem::transmute::<*mut c_void, ReadFn>(s("pa_simple_read")?),
                    write: std::mem::transmute::<*mut c_void, WriteFn>(s("pa_simple_write")?),
                    drain: std::mem::transmute::<*mut c_void, CtlFn>(s("pa_simple_drain")?),
                    flush: std::mem::transmute::<*mut c_void, CtlFn>(s("pa_simple_flush")?),
                    free: std::mem::transmute::<*mut c_void, FreeFn>(s("pa_simple_free")?),
                })
            }
        })
        .as_ref()
        .map_err(|e| e.clone())
    }

    pub struct Simple {
        lib: &'static Lib,
        s: *mut c_void,
    }
    // SAFETY: a pa_simple connection is used from one thread at a time.
    unsafe impl Send for Simple {}

    impl Simple {
        pub fn open(record: bool, rate: u32) -> Result<Simple, String> {
            let lib = lib()?;
            let spec = SampleSpec {
                format: SAMPLE_FLOAT32LE,
                rate,
                channels: 1,
            };
            // Small fragments keep capture latency near 32 ms; a ~120 ms
            // playback buffer keeps barge-in quick.
            let attr = if record {
                BufferAttr {
                    maxlength: u32::MAX,
                    tlength: u32::MAX,
                    prebuf: u32::MAX,
                    minreq: u32::MAX,
                    fragsize: 512 * 4,
                }
            } else {
                BufferAttr {
                    maxlength: u32::MAX,
                    tlength: rate * 4 * 12 / 100,
                    prebuf: u32::MAX,
                    minreq: u32::MAX,
                    fragsize: u32::MAX,
                }
            };
            let name = c"Vouy";
            let stream = if record {
                c"Glide microphone"
            } else {
                c"Glide voice"
            };
            let mut err = 0i32;
            // SAFETY: all pointers are valid for the call.
            let s = unsafe {
                (lib.new)(
                    std::ptr::null(),
                    name.as_ptr(),
                    if record {
                        STREAM_RECORD
                    } else {
                        STREAM_PLAYBACK
                    },
                    std::ptr::null(),
                    stream.as_ptr(),
                    &spec,
                    std::ptr::null(),
                    &attr,
                    &mut err,
                )
            };
            if s.is_null() {
                return Err(format!("PulseAudio connection failed ({err})"));
            }
            Ok(Simple { lib, s })
        }
    }

    impl Capture for Simple {
        fn read(&mut self, out: &mut [f32]) -> bool {
            let mut err = 0;
            // SAFETY: out is writable for its full byte length.
            unsafe {
                (self.lib.read)(
                    self.s,
                    out.as_mut_ptr().cast(),
                    std::mem::size_of_val(out),
                    &mut err,
                ) == 0
            }
        }
    }

    impl Playback for Simple {
        fn write(&mut self, samples: &[f32]) -> bool {
            let mut err = 0;
            // SAFETY: samples is readable for its full byte length.
            unsafe {
                (self.lib.write)(
                    self.s,
                    samples.as_ptr().cast(),
                    std::mem::size_of_val(samples),
                    &mut err,
                ) == 0
            }
        }
        fn drain(&mut self, _live: &dyn Fn() -> bool) {
            // Only about 120 ms is buffered here, so waiting it out is fine.
            let mut err = 0;
            // SAFETY: live connection.
            unsafe { (self.lib.drain)(self.s, &mut err) };
        }
        fn stop_now(&mut self) {
            let mut err = 0;
            // SAFETY: live connection.
            unsafe { (self.lib.flush)(self.s, &mut err) };
        }
    }

    impl Drop for Simple {
        fn drop(&mut self) {
            // SAFETY: freed once.
            unsafe { (self.lib.free)(self.s) }
        }
    }
}

#[cfg(all(test, target_os = "linux"))]
pub use tools::{pace_delay as tools_pace_delay, wait_or_kill as tools_wait_or_kill};

#[cfg(target_os = "linux")]
mod tools {
    use super::{CAPTURE_RATE, Capture, Playback};
    use std::io::{Read, Write};
    use std::process::{Child, Command, Stdio};
    use std::time::{Duration, Instant};

    /// How far writes may run ahead of real time. The pipe holds about 1.5 s,
    /// and audio already in it cannot be taken back, so stop would lag.
    const MAX_AHEAD: Duration = Duration::from_millis(200);

    /// How long to wait so that `samples` written since `start` at `rate`
    /// are no more than `MAX_AHEAD` ahead of real time.
    pub fn pace_delay(samples: u64, rate: u32, elapsed: Duration) -> Duration {
        let queued = Duration::from_secs_f64(samples as f64 / rate.max(1) as f64);
        queued.saturating_sub(elapsed).saturating_sub(MAX_AHEAD)
    }

    /// Waits for a player to finish what it was given; kills it as soon as
    /// `live` turns false.
    pub fn wait_or_kill(mut c: Child, live: &dyn Fn() -> bool) {
        drop(c.stdin.take());
        loop {
            match c.try_wait() {
                Ok(Some(_)) | Err(_) => return,
                Ok(None) if !live() => {
                    let _ = c.kill();
                    let _ = c.wait();
                    return;
                }
                Ok(None) => std::thread::sleep(Duration::from_millis(20)),
            }
        }
    }

    /// parecord or arecord writing raw 16-bit samples to a pipe.
    pub struct ToolCapture {
        child: Child,
        buf: Vec<u8>,
    }

    impl ToolCapture {
        pub fn open() -> Result<ToolCapture, String> {
            let rate = CAPTURE_RATE.to_string();
            let child = Command::new("parecord")
                .args([
                    "--format=s16le",
                    &format!("--rate={rate}"),
                    "--channels=1",
                    "--raw",
                    "--latency-msec=30",
                ])
                .stdin(Stdio::null())
                .stdout(Stdio::piped())
                .stderr(Stdio::null())
                .spawn()
                .or_else(|_| {
                    Command::new("arecord")
                        .args(["-q", "-f", "S16_LE", "-r", &rate, "-c", "1", "-t", "raw"])
                        .stdin(Stdio::null())
                        .stdout(Stdio::piped())
                        .stderr(Stdio::null())
                        .spawn()
                })
                .map_err(|_| {
                    "No microphone: install PulseAudio, PipeWire or ALSA tools.".to_string()
                })?;
            Ok(ToolCapture {
                child,
                buf: Vec::new(),
            })
        }
    }

    impl Capture for ToolCapture {
        fn read(&mut self, out: &mut [f32]) -> bool {
            self.buf.resize(out.len() * 2, 0);
            let Some(stdout) = self.child.stdout.as_mut() else {
                return false;
            };
            if stdout.read_exact(&mut self.buf).is_err() {
                return false;
            }
            for (o, b) in out.iter_mut().zip(self.buf.chunks_exact(2)) {
                *o = i16::from_le_bytes([b[0], b[1]]) as f32 / 32768.0;
            }
            true
        }
    }

    impl Drop for ToolCapture {
        fn drop(&mut self) {
            let _ = self.child.kill();
            let _ = self.child.wait();
        }
    }

    /// pacat or aplay reading raw 16-bit samples from a pipe.
    pub struct ToolPlayback {
        rate: u32,
        child: Option<Child>,
        /// When the current player started, and samples written to it.
        started: Instant,
        written: u64,
    }

    impl ToolPlayback {
        pub fn open(rate: u32) -> Result<ToolPlayback, String> {
            let mut p = ToolPlayback {
                rate,
                child: None,
                started: Instant::now(),
                written: 0,
            };
            p.child = Some(p.spawn()?);
            Ok(p)
        }

        fn spawn(&self) -> Result<Child, String> {
            let rate = self.rate.to_string();
            Command::new("pacat")
                .args([
                    "--playback",
                    "--format=s16le",
                    &format!("--rate={rate}"),
                    "--channels=1",
                    "--raw",
                    "--latency-msec=80",
                ])
                .stdin(Stdio::piped())
                .stdout(Stdio::null())
                .stderr(Stdio::null())
                .spawn()
                .or_else(|_| {
                    Command::new("aplay")
                        .args(["-q", "-f", "S16_LE", "-r", &rate, "-c", "1", "-t", "raw"])
                        .stdin(Stdio::piped())
                        .stdout(Stdio::null())
                        .stderr(Stdio::null())
                        .spawn()
                })
                .map_err(|_| {
                    "No speaker output: install PulseAudio, PipeWire or ALSA tools.".to_string()
                })
        }
    }

    impl Playback for ToolPlayback {
        fn write(&mut self, samples: &[f32]) -> bool {
            if self.child.is_none() {
                match self.spawn() {
                    Ok(c) => self.child = Some(c),
                    Err(_) => return false,
                }
                self.written = 0;
            }
            if self.written == 0 {
                self.started = Instant::now();
            }
            let bytes: Vec<u8> = samples
                .iter()
                .flat_map(|&s| crate::voice_local::wav::to_i16(s).to_le_bytes())
                .collect();
            let ok = self
                .child
                .as_mut()
                .and_then(|c| c.stdin.as_mut())
                .is_some_and(|i| i.write_all(&bytes).is_ok());
            self.written += samples.len() as u64;
            // Keep close to real time, so the caller's stop checks between
            // writes still matter.
            std::thread::sleep(pace_delay(
                self.written,
                self.rate,
                self.started.elapsed(),
            ));
            ok
        }
        fn drain(&mut self, live: &dyn Fn() -> bool) {
            if let Some(c) = self.child.take() {
                wait_or_kill(c, live);
            }
        }
        fn stop_now(&mut self) {
            if let Some(mut c) = self.child.take() {
                let _ = c.kill();
                let _ = c.wait();
            }
        }
    }

    impl Drop for ToolPlayback {
        fn drop(&mut self) {
            self.stop_now();
        }
    }
}

/// winmm waveIn/waveOut. Compile-checked only: this machine cannot run it.
#[cfg(windows)]
mod winmm {
    use super::{Capture, Playback};
    use std::ffi::c_void;
    use std::time::Duration;

    #[repr(C, packed)]
    #[derive(Clone, Copy)]
    struct WaveFormatEx {
        format_tag: u16,
        channels: u16,
        samples_per_sec: u32,
        avg_bytes_per_sec: u32,
        block_align: u16,
        bits_per_sample: u16,
        cb_size: u16,
    }

    #[repr(C)]
    struct WaveHdr {
        data: *mut u8,
        buffer_length: u32,
        bytes_recorded: u32,
        user: usize,
        flags: u32,
        loops: u32,
        next: *mut WaveHdr,
        reserved: usize,
    }

    const WAVE_MAPPER: u32 = u32::MAX;
    const CALLBACK_NULL: u32 = 0;
    const WHDR_DONE: u32 = 1;
    const HDR: u32 = std::mem::size_of::<WaveHdr>() as u32;

    #[link(name = "winmm")]
    unsafe extern "system" {
        fn waveInOpen(
            h: *mut *mut c_void,
            dev: u32,
            fmt: *const WaveFormatEx,
            cb: usize,
            inst: usize,
            flags: u32,
        ) -> u32;
        fn waveInPrepareHeader(h: *mut c_void, hdr: *mut WaveHdr, size: u32) -> u32;
        fn waveInUnprepareHeader(h: *mut c_void, hdr: *mut WaveHdr, size: u32) -> u32;
        fn waveInAddBuffer(h: *mut c_void, hdr: *mut WaveHdr, size: u32) -> u32;
        fn waveInStart(h: *mut c_void) -> u32;
        fn waveInReset(h: *mut c_void) -> u32;
        fn waveInClose(h: *mut c_void) -> u32;
        fn waveOutOpen(
            h: *mut *mut c_void,
            dev: u32,
            fmt: *const WaveFormatEx,
            cb: usize,
            inst: usize,
            flags: u32,
        ) -> u32;
        fn waveOutPrepareHeader(h: *mut c_void, hdr: *mut WaveHdr, size: u32) -> u32;
        fn waveOutUnprepareHeader(h: *mut c_void, hdr: *mut WaveHdr, size: u32) -> u32;
        fn waveOutWrite(h: *mut c_void, hdr: *mut WaveHdr, size: u32) -> u32;
        fn waveOutReset(h: *mut c_void) -> u32;
        fn waveOutClose(h: *mut c_void) -> u32;
    }

    fn pcm16(rate: u32) -> WaveFormatEx {
        WaveFormatEx {
            format_tag: 1,
            channels: 1,
            samples_per_sec: rate,
            avg_bytes_per_sec: rate * 2,
            block_align: 2,
            bits_per_sample: 16,
            cb_size: 0,
        }
    }

    /// A header with its own buffer; boxed so its address stays fixed while
    /// the driver holds it.
    struct Block {
        hdr: WaveHdr,
        buf: Vec<u8>,
    }

    impl Block {
        fn new(bytes: usize) -> Box<Block> {
            let mut b = Box::new(Block {
                hdr: WaveHdr {
                    data: std::ptr::null_mut(),
                    buffer_length: bytes as u32,
                    bytes_recorded: 0,
                    user: 0,
                    flags: 0,
                    loops: 0,
                    next: std::ptr::null_mut(),
                    reserved: 0,
                },
                buf: vec![0u8; bytes],
            });
            b.hdr.data = b.buf.as_mut_ptr();
            b
        }
        fn done(&self) -> bool {
            // SAFETY: the driver writes flags from another thread.
            unsafe { std::ptr::read_volatile(&self.hdr.flags) & WHDR_DONE != 0 }
        }
    }

    const IN_BLOCK: usize = 512;
    /// 64 blocks of 32 ms: about 2 s of slack before the driver drops audio.
    const IN_COUNT: usize = 64;

    pub struct WaveIn {
        h: *mut c_void,
        blocks: Vec<Box<Block>>,
        next: usize,
        pending: Vec<f32>,
    }
    // SAFETY: used from one thread at a time.
    unsafe impl Send for WaveIn {}

    impl WaveIn {
        pub fn open(rate: u32) -> Result<WaveIn, String> {
            let fmt = pcm16(rate);
            let mut h = std::ptr::null_mut();
            // SAFETY: valid out pointer and format.
            let r = unsafe { waveInOpen(&mut h, WAVE_MAPPER, &fmt, 0, 0, CALLBACK_NULL) };
            if r != 0 {
                return Err(format!("No microphone (waveInOpen error {r})"));
            }
            let mut w = WaveIn {
                h,
                blocks: (0..IN_COUNT).map(|_| Block::new(IN_BLOCK * 2)).collect(),
                next: 0,
                pending: Vec::new(),
            };
            for b in &mut w.blocks {
                // SAFETY: the block is boxed and outlives the device.
                unsafe {
                    waveInPrepareHeader(w.h, &mut b.hdr, HDR);
                    waveInAddBuffer(w.h, &mut b.hdr, HDR);
                }
            }
            // SAFETY: open device.
            unsafe { waveInStart(w.h) };
            Ok(w)
        }
    }

    impl Capture for WaveIn {
        fn read(&mut self, out: &mut [f32]) -> bool {
            let mut waited = 0u32;
            while self.pending.len() < out.len() {
                let b = &mut self.blocks[self.next];
                if !b.done() {
                    std::thread::sleep(Duration::from_millis(2));
                    waited += 2;
                    if waited > 3000 {
                        return false;
                    }
                    continue;
                }
                let n = (b.hdr.bytes_recorded as usize).min(b.buf.len());
                self.pending.extend(
                    b.buf[..n]
                        .chunks_exact(2)
                        .map(|c| i16::from_le_bytes([c[0], c[1]]) as f32 / 32768.0),
                );
                b.hdr.flags &= !WHDR_DONE;
                b.hdr.bytes_recorded = 0;
                // SAFETY: the header is prepared and owned by us again.
                unsafe { waveInAddBuffer(self.h, &mut b.hdr, HDR) };
                self.next = (self.next + 1) % self.blocks.len();
            }
            out.copy_from_slice(&self.pending[..out.len()]);
            self.pending.drain(..out.len());
            true
        }
    }

    impl Drop for WaveIn {
        fn drop(&mut self) {
            // SAFETY: reset returns every buffer before they are unprepared.
            unsafe {
                waveInReset(self.h);
                for b in &mut self.blocks {
                    waveInUnprepareHeader(self.h, &mut b.hdr, HDR);
                }
                waveInClose(self.h);
            }
        }
    }

    const OUT_MAX_QUEUED: usize = 3;

    pub struct WaveOut {
        h: *mut c_void,
        queued: Vec<Box<Block>>,
    }
    // SAFETY: used from one thread at a time.
    unsafe impl Send for WaveOut {}

    impl WaveOut {
        pub fn open(rate: u32) -> Result<WaveOut, String> {
            let fmt = pcm16(rate);
            let mut h = std::ptr::null_mut();
            // SAFETY: valid out pointer and format.
            let r = unsafe { waveOutOpen(&mut h, WAVE_MAPPER, &fmt, 0, 0, CALLBACK_NULL) };
            if r != 0 {
                return Err(format!("No speaker output (waveOutOpen error {r})"));
            }
            Ok(WaveOut {
                h,
                queued: Vec::new(),
            })
        }

        fn reap(&mut self, wait_for: usize) {
            loop {
                let mut i = 0;
                while i < self.queued.len() {
                    if self.queued[i].done() {
                        let mut b = self.queued.remove(i);
                        // SAFETY: the driver is done with this header.
                        unsafe { waveOutUnprepareHeader(self.h, &mut b.hdr, HDR) };
                    } else {
                        i += 1;
                    }
                }
                if self.queued.len() <= wait_for {
                    return;
                }
                std::thread::sleep(Duration::from_millis(3));
            }
        }
    }

    impl Playback for WaveOut {
        fn write(&mut self, samples: &[f32]) -> bool {
            for chunk in samples.chunks(2400) {
                self.reap(OUT_MAX_QUEUED - 1);
                let mut b = Block::new(chunk.len() * 2);
                for (d, &s) in b.buf.chunks_exact_mut(2).zip(chunk) {
                    d.copy_from_slice(&crate::voice_local::wav::to_i16(s).to_le_bytes());
                }
                // SAFETY: the block is boxed and kept in `queued` until done.
                let r = unsafe {
                    waveOutPrepareHeader(self.h, &mut b.hdr, HDR);
                    waveOutWrite(self.h, &mut b.hdr, HDR)
                };
                if r != 0 {
                    return false;
                }
                self.queued.push(b);
            }
            true
        }
        fn drain(&mut self, live: &dyn Fn() -> bool) {
            while !self.queued.is_empty() {
                if !live() {
                    self.stop_now();
                    return;
                }
                self.reap(self.queued.len() - 1);
            }
        }
        fn stop_now(&mut self) {
            // SAFETY: reset marks every queued header done.
            unsafe { waveOutReset(self.h) };
            self.reap(0);
        }
    }

    impl Drop for WaveOut {
        fn drop(&mut self) {
            self.stop_now();
            // SAFETY: nothing is queued any more.
            unsafe { waveOutClose(self.h) };
        }
    }
}
