//! ALSA `arecord` 16kHz mono S16_LE PCM streaming recorder with 20Hz RMS updates
//! and strict 2-byte sample boundary alignment.

use std::io::Read;
use std::net::UdpSocket;
use std::process::{Child, Command, Stdio};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::mpsc::Sender;
use std::sync::Arc;
use std::thread::{self, JoinHandle};
use std::time::Instant;

use crate::codec::{compute_rms_level, wrap_wav_s16le_16k};

const MAX_PCM_BYTES: usize = 60 * 32_000; // 60s max safety cap (~1.92 MB)
const MIN_PCM_BYTES: usize = 5_120;       // 160ms min valid utterance

pub enum MicLink {
    Wifi(UdpSocket),
    Bluetooth(crate::transport::HostBridge, u64),
}
impl MicLink {
    fn send(&self, packet:&[u8]) -> std::io::Result<()> {
        match self {
            Self::Wifi(socket)=>socket.send(packet).map(|_|()),
            Self::Bluetooth(bridge,id)=>{
                let line=format!(r#"{{"type":"mic_pcm","data":"{}"}}"#,crate::codec::base64_encode(packet));
                if bridge.send_for(*id,&line) {Ok(())} else {Err(std::io::ErrorKind::NotConnected.into())}
            }
        }
    }
}

pub struct PttRecorder {
    child: Child,
    reader_handle: Option<JoinHandle<Vec<u8>>>,
    recording_active: Arc<AtomicBool>,
}

impl PttRecorder {
    pub fn start(
        recording_active: Arc<AtomicBool>,
        rms_tx: Sender<(f32, u64)>,
        mic_sock: Option<(MicLink, crate::pairing::Key)>,
    ) -> Result<Self, String> {
        let child = Command::new("arecord")
            .args([
                "-q",
                "-D",
                "default",
                "-r",
                "16000",
                "-c",
                "1",
                "-f",
                "S16_LE",
                "-t",
                "raw",
            ])
            .stdin(Stdio::null())
            .stdout(Stdio::piped())
            .stderr(Stdio::inherit())
            .spawn()
            .map_err(|e| format!("spawn arecord failed: {}", e))?;

        Self::start_reader(child, recording_active, rms_tx, mic_sock)
    }

    fn start_reader(
        mut child: Child,
        recording_active: Arc<AtomicBool>,
        rms_tx: Sender<(f32, u64)>,
        mic_sock: Option<(MicLink, crate::pairing::Key)>,
    ) -> Result<Self, String> {
        let mut stdout = child
            .stdout
            .take()
            .ok_or_else(|| "arecord stdout unavailable".to_string())?;

        recording_active.store(true, Ordering::Relaxed);
        let active_flag = recording_active.clone();

        let reader_handle = thread::spawn(move || {
            let started = Instant::now();
            let mut pcm_all = Vec::new();
            let mut window_buf = Vec::with_capacity(1664);
            let mut read_buf = [0u8; 1600]; // 50ms @ 16kHz S16_LE = 1600 bytes
            // Wireless mic mode: stream raw PCM to host over UDP ("VWM2" + u32 LE seq + PCM)
            let mut mic_seq: u32 = 0;
            let mut mic_pkt: Vec<u8> = Vec::with_capacity(8 + 1600);
            let read_len = if mic_sock.is_some() { 640 } else { 1600 }; // 20ms chunks when streaming

            loop {
                match stdout.read(&mut read_buf[..read_len]) {
                    Ok(0) => break,
                    Ok(n) => {
                        if let Some((sock,key)) = mic_sock.as_ref() {
                            mic_pkt.clear();
                            mic_pkt.extend_from_slice(b"VWM2");
                            mic_pkt.extend_from_slice(&mic_seq.to_le_bytes());
                            mic_pkt.extend_from_slice(&read_buf[..n]);
                            mic_pkt.extend(crate::pairing::tag(key, &[&mic_pkt]));
                            if let Err(err) = sock.send(&mic_pkt) {
                                if matches!(sock, MicLink::Bluetooth(..)) { break; }
                                if mic_seq % 50 == 0 {
                                    eprintln!("[mic] UDP send failed: {err}");
                                }
                            }
                            mic_seq = mic_seq.wrapping_add(1);
                        }
                        // Wireless audio has already been sent. Only local PTT needs a WAV.
                        if mic_sock.is_none() {
                            let take = n.min(MAX_PCM_BYTES - pcm_all.len());
                            pcm_all.extend_from_slice(&read_buf[..take]);
                        }
                        window_buf.extend_from_slice(&read_buf[..n]);

                        // Emit RMS every >= 1600 bytes (~50ms = 20 FPS), preserving 2-byte S16_LE alignment
                        if window_buf.len() >= 1600 {
                            let aligned_len = window_buf.len() & !1;
                            let rms = compute_rms_level(&window_buf[..aligned_len]);
                            let elapsed_ms = started.elapsed().as_millis() as u64;
                            let _ = rms_tx.send((rms, elapsed_ms));
                            if aligned_len < window_buf.len() {
                                let leftover = window_buf[aligned_len];
                                window_buf.clear();
                                window_buf.push(leftover);
                            } else {
                                window_buf.clear();
                            }
                        }

                        if !active_flag.load(Ordering::Relaxed) || pcm_all.len() >= MAX_PCM_BYTES {
                            break;
                        }
                    }
                    Err(_) => break,
                }
            }
            pcm_all
        });

        Ok(Self {
            child,
            reader_handle: Some(reader_handle),
            recording_active,
        })
    }

    pub fn finished(&self) -> bool {
        self.reader_handle.as_ref().is_none_or(|h| h.is_finished())
    }

    /// Stop `arecord`, join PCM reader, and return 44-byte WAV if utterance >= 160ms.
    pub fn stop(mut self) -> Option<Vec<u8>> {
        self.recording_active.store(false, Ordering::Relaxed);
        let _ = self.child.kill();
        let _ = self.child.wait();

        let mut pcm = self
            .reader_handle
            .take()
            .and_then(|h| h.join().ok())
            .unwrap_or_default();

        // Ensure strict 2-byte sample alignment
        if pcm.len() & 1 != 0 {
            pcm.pop();
        }

        if pcm.len() < MIN_PCM_BYTES {
            return None;
        }
        Some(wrap_wav_s16le_16k(&pcm))
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn continuous_wireless_reader_past_one_minute() {
        // Feed 75 seconds of synthetic PCM at file speed, without an audio device.
        let rx = UdpSocket::bind("127.0.0.1:0").unwrap();
        let tx = UdpSocket::bind("127.0.0.1:0").unwrap();
        tx.connect(rx.local_addr().unwrap()).unwrap();
        let child = Command::new("dd").args(["if=/dev/zero", "bs=32000", "count=75"])
            .stdout(Stdio::piped()).stderr(Stdio::null()).spawn().unwrap();
        let (rms, ticks) = std::sync::mpsc::channel();
        let mut rec = PttRecorder::start_reader(child, Arc::new(AtomicBool::new(true)),
            rms, Some((MicLink::Wifi(tx), [7;32]))).unwrap();
        let pcm = rec.reader_handle.take().unwrap().join().unwrap();
        assert!(rec.child.wait().unwrap().success());
        assert!(pcm.is_empty());
        assert!(ticks.try_iter().count() > 1000);
    }
}
