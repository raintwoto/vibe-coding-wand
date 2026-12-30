//! `vibewandd` — Vibe Coding Wand hardware daemon for Sogou S10 (`TR205`, Rockchip RK3326 aarch64).
//! Uses RustCrypto for pairing and libc for network interface discovery.
//!
//! Select voice or mouse in Settings. Short power press clears the focused ChatGPT draft. Hold for 2.5 s to shut down.
//! While disarmed the tip is ignored and volume keys retain their voice bindings.

mod audio;
mod discovery;
mod pairing;
mod audio_stream;
mod bt_agent;
mod codec;
mod input;
mod json;
mod net_tools;
mod wifi_power;
mod transport;
mod tts;
mod ws;

use std::env;
use std::fs;
use std::process::{Command, Stdio};
use std::sync::atomic::{AtomicBool, AtomicU8, Ordering};
use std::sync::mpsc::{self, Sender};
use std::sync::Arc;
use std::thread;
use std::time::{Duration, Instant};

use audio::PttRecorder;
use audio_stream::AudioStreamHandle;
use bt_agent::BtAgentHandle;
use codec::{base64_decode, base64_encode, ChimeKind};
use input::{KeyEvent, KEY_CAMERA, KEY_POWER, KEY_VOLUMEDOWN, KEY_VOLUMEUP};
use json::{JsonBuilder, JsonValue};
use transport::{HostBridge, TransportEvent};
use tts::{sync_alsa_mixer_best_effort, AudioPlayer, DEFAULT_SPEAKER_VOLUME};
use ws::WsHub;

const SCREEN_IDLE: Duration = Duration::from_secs(30);
const DEEP_IDLE: Duration = Duration::from_secs(300);
const RESUME_GUARD: Duration = Duration::from_millis(1200);
const SLEEP_RETRY: Duration = Duration::from_secs(30);

fn can_suspend() -> bool {
    // Fail awake on an unknown input layout or an unreadable power supply.
    let matches = |file, value| fs::read_to_string(file).is_ok_and(|s| s.trim() == value);
    matches("/sys/class/input/event0/device/name", "rk8xx_pwrkey")
        && matches("/sys/class/input/event3/device/name", "gpio-keys")
        && matches("/sys/class/input/event0/device/device/power/wakeup", "enabled")
        && matches("/sys/class/input/event3/device/device/power/wakeup", "enabled")
        && matches("/sys/class/power_supply/ac/online", "0")
        && matches("/sys/class/power_supply/usb/online", "0")
        && matches("/sys/class/power_supply/battery/status", "Discharging")
}

const PEN_LABEL: &str = "/userdata/vibewand/label.txt";

fn valid_label(text: &str) -> bool {
    text.chars().count() <= 8 && text.chars().all(|c|
        c.is_ascii_alphanumeric() || ('一'..='鿿').contains(&c))
}

fn save_label(path: &std::path::Path, text: &str) -> std::io::Result<()> {
    if !valid_label(text) {
        return Err(std::io::ErrorKind::InvalidInput.into());
    }
    let tmp = path.with_extension("next");
    let file = fs::File::create(&tmp)?;
    use std::io::Write;
    (&file).write_all(text.as_bytes())?;
    file.sync_all()?;
    fs::rename(tmp, path)
}

fn pen_suffix() -> String {
    let mac = fs::read_to_string("/sys/class/net/wlan0/address").unwrap_or_default();
    let digits: String = mac.chars().filter(char::is_ascii_hexdigit).collect();
    if digits.len() == 12 { digits[8..].to_ascii_uppercase() } else { String::new() }
}

const WS_BIND_ADDR: &str = "127.0.0.1:18765";
const SWITCH_STOCK_FLAG: &str = "/tmp/vibewand_switch_stock";
const CMD_STOCK_TRIGGER: &str = "/tmp/vibewand_cmd_stock";
const KEY_BINDINGS_PATH: &str = "/userdata/vibewand/key_bindings.json";
const VOLUME_PATH: &str = "/userdata/vibewand/volume.txt";
const BRIGHTNESS_PATH: &str = "/userdata/vibewand/brightness.txt";
const BT_MAC_RUNTIME_PATH: &str = "/tmp/vibewand_bt.mac";
const BT_MAC_PERSIST_PATH: &str = "/userdata/vibewand/bt_bdaddr";
const BL_POWER_PATH: &str = "/sys/class/backlight/backlight/bl_power";
const BL_BRIGHTNESS_PATH: &str = "/sys/class/backlight/backlight/brightness";
const DEFAULT_BRIGHTNESS_PCT: u8 = 80;
const DEFAULT_BRIGHTNESS: u8 = 204;

fn brightness_pct_to_raw(pct: u8) -> u8 {
    let clamped = pct.clamp(20, 100);
    ((clamped as f32) * 2.55).round().clamp(51.0, 255.0) as u8
}

fn load_brightness_pct_from_disk() -> u8 {
    if let Ok(raw) = fs::read_to_string(BRIGHTNESS_PATH) {
        if let Ok(v) = raw.trim().parse::<i32>() {
            if v > 100 {
                let pct = ((v.clamp(51, 255) as f32) / 2.55).round() as i32;
                return pct.clamp(20, 100) as u8;
            }
            return v.clamp(20, 100) as u8;
        }
    }
    DEFAULT_BRIGHTNESS_PCT
}

fn save_brightness_pct_to_disk(pct: u8) {
    if fs::metadata("/userdata/vibewand").is_ok() {
        let _ = fs::write(BRIGHTNESS_PATH, format!("{}\n", pct.clamp(20, 100)));
    }
}

fn read_wifi_info() -> (String, String) {
    let mut ssid = String::new();
    let mut ip = String::new();

    if let Ok(out) = Command::new("wpa_cli")
        .args(["-i", "wlan0", "status"])
        .stdin(Stdio::null())
        .stderr(Stdio::null())
        .output()
    {
        if let Ok(txt) = String::from_utf8(out.stdout) {
            for line in txt.lines() {
                if let Some(v) = line.strip_prefix("ssid=") {
                    ssid = strip_unsupported_glyphs(v.trim());
                } else if let Some(v) = line.strip_prefix("ip_address=") {
                    let cand = v.trim();
                    if !cand.is_empty() && !cand.starts_with("169.254.") {
                        ip = cand.to_string();
                    }
                }
            }
        }
    }

    if ip.is_empty() {
        if let Ok(out) = Command::new("ifconfig")
            .arg("wlan0")
            .stdin(Stdio::null())
            .stderr(Stdio::null())
            .output()
        {
            if let Ok(txt) = String::from_utf8(out.stdout) {
                for line in txt.lines() {
                    if let Some(pos) = line.find("inet addr:") {
                        let rest = &line[pos + 10..];
                        if let Some(addr) = rest.split_whitespace().next() {
                            if !addr.starts_with("169.254.") {
                                ip = addr.to_string();
                                break;
                            }
                        }
                    }
                }
            }
        }
    }

    if ssid.is_empty() {
        if let Ok(conf) = fs::read_to_string("/userdata/cfg/wpa_supplicant.conf") {
            for line in conf.lines() {
                let t = line.trim();
                if let Some(rest) = t.strip_prefix("ssid=") {
                    ssid = strip_unsupported_glyphs(rest.trim_matches('"'));
                    break;
                }
            }
        }
    }

    (ssid, ip)
}

fn read_bt_enabled() -> bool {
    if let Ok(out) = Command::new("hciconfig")
        .arg("hci0")
        .stdin(Stdio::null())
        .stderr(Stdio::null())
        .output()
    {
        if let Ok(txt) = String::from_utf8(out.stdout) {
            return txt.contains("PSCAN") || txt.contains("ISCAN");
        }
    }
    !read_bt_mac().is_empty()
}

fn trigger_wifi_reconnect_async() {
    thread::spawn(|| {
        let _ = Command::new("/bin/sh")
            .args([
                "-c",
                "mkdir -p /var/run/wpa_supplicant; ifconfig wlan0 up 2>/dev/null || true; \
                 killall -q wpa_supplicant udhcpc 2>/dev/null || true; sleep 0.5; \
                 if [ -f /userdata/cfg/wpa_supplicant.conf ]; then \
                   /usr/sbin/wpa_supplicant -B -D nl80211 -i wlan0 -c /userdata/cfg/wpa_supplicant.conf 2>/dev/null \
                   || wpa_supplicant -B -D nl80211 -i wlan0 -c /userdata/cfg/wpa_supplicant.conf 2>/dev/null || true; \
                   sleep 3; \
                   udhcpc -i wlan0 -b -q 2>/dev/null || dhcpcd wlan0 2>/dev/null || true; \
                 fi",
            ])
            .stdin(Stdio::null())
            .stdout(Stdio::null())
            .stderr(Stdio::null())
            .status();
    });
}

fn set_bt_discoverable_async(enabled: bool) {
    let arg = if enabled { "piscan" } else { "noscan" };
    thread::spawn(move || {
        let _ = Command::new("hciconfig")
            .args(["hci0", arg])
            .stdin(Stdio::null())
            .stdout(Stdio::null())
            .stderr(Stdio::null())
            .status();
    });
}

fn load_volume_from_disk() -> u8 {
    fs::read_to_string(VOLUME_PATH)
        .ok()
        .and_then(|s| s.trim().parse::<i32>().ok())
        .map(|v| v.clamp(0, 100) as u8)
        .unwrap_or(DEFAULT_SPEAKER_VOLUME)
}

fn save_volume_to_disk(volume: u8) {
    if fs::metadata("/userdata/vibewand").is_ok() {
        let _ = fs::write(VOLUME_PATH, format!("{}\n", volume.min(100)));
    }
}

fn read_bt_mac() -> String {
    for path in [BT_MAC_RUNTIME_PATH, BT_MAC_PERSIST_PATH] {
        if let Ok(raw) = fs::read_to_string(path) {
            let trimmed = raw.trim();
            if trimmed.len() >= 11 && trimmed.contains(':') {
                return trimmed.to_ascii_uppercase();
            }
        }
    }
    String::new()
}

/// Strip Emoji and any Unicode glyphs missing from TR205's embedded `notosanssc_bold` / `gilroy_bold` fonts
/// so the HUD never renders crossed boxes (☒).
/// Whitelist: ASCII printable (0x20..=0x7E), CJK Unified (4E00..=9FFF), CJK Punctuation (3000..=303F),
/// Fullwidth/Halfwidth forms (FF00..=FFEF), and middle dot (00B7).
pub fn strip_unsupported_glyphs(input: &str) -> String {
    let mut out = String::with_capacity(input.len());
    let mut last_was_space = true;
    for ch in input.chars() {
        if matches!(ch, '\n' | '\r' | '\t') {
            if !last_was_space {
                out.push(' ');
                last_was_space = true;
            }
            continue;
        }
        let allowed = ('\u{0020}'..='\u{007E}').contains(&ch)
            || ('\u{4E00}'..='\u{9FFF}').contains(&ch)
            || ('\u{3000}'..='\u{303F}').contains(&ch)
            || ('\u{FF00}'..='\u{FFEF}').contains(&ch)
            || ch == '\u{00B7}';
        if allowed {
            if ch == ' ' {
                if !last_was_space {
                    out.push(' ');
                    last_was_space = true;
                }
            } else {
                out.push(ch);
                last_was_space = false;
            }
        }
    }
    out.trim().to_string()
}

fn read_backlight_is_on() -> bool {
    let bl_on = match fs::read_to_string(BL_POWER_PATH) {
        Ok(s) => s.trim() == "0",
        Err(_) => true,
    };
    let br_on = match fs::read_to_string(BL_BRIGHTNESS_PATH) {
        Ok(s) => s.trim() != "0",
        Err(_) => true,
    };
    bl_on && br_on
}

fn set_backlight(on: bool, brightness: u8) {
    if on {
        let level = if brightness == 0 {
            DEFAULT_BRIGHTNESS
        } else {
            brightness
        };
        let _ = fs::write(BL_POWER_PATH, b"0\n");
        let _ = fs::write(BL_BRIGHTNESS_PATH, format!("{}\n", level));
        eprintln!("[backlight] Screen ON (bl_power=0, brightness={})", level);
    } else {
        // RK3326 pwm-backlight requires both brightness=0 and FB_BLANK_POWERDOWN (4)
        let _ = fs::write(BL_BRIGHTNESS_PATH, b"0\n");
        let _ = fs::write(BL_POWER_PATH, b"4\n");
        eprintln!("[backlight] Screen OFF (bl_power=4, brightness=0)");
    }
}

#[derive(Clone, Debug, PartialEq, Eq)]
struct KeyBindings {
    vol_up: String,
    vol_down: String,
    power: String,
}

impl Default for KeyBindings {
    fn default() -> Self {
        Self {
            vol_up: "ptt_code_input".to_string(),
            vol_down: "ptt_agent_chat".to_string(),
            power: String::new(),
        }
    }
}

impl KeyBindings {
    fn load_from_disk() -> Self {
        let mut kb = Self::default();
        if let Ok(raw) = fs::read_to_string(KEY_BINDINGS_PATH) {
            if let Ok(val) = JsonValue::parse(&raw) {
                kb.apply_from_json(&val);
            }
        }
        kb
    }

    fn extract_action(node: &JsonValue) -> Option<String> {
        match node {
            JsonValue::Str(s) => Some(s.trim().to_string()),
            JsonValue::Object(_) => node
                .get_str("action")
                .or_else(|| node.get_str("id"))
                .or_else(|| node.get_str("cmd"))
                .map(|s| s.trim().to_string()),
            _ => None,
        }
    }

    fn lookup_slot(obj: &JsonValue, keys: &[&str]) -> Option<String> {
        for &k in keys {
            if let Some(node) = obj.get(k) {
                if let Some(act) = Self::extract_action(node) {
                    return Some(act);
                }
            }
        }
        None
    }

    fn apply_from_json(&mut self, val: &JsonValue) -> bool {
        let root = val
            .get("bindings")
            .or_else(|| val.get("key_bindings"))
            .unwrap_or(val);
        let target = root.get("default_mode").unwrap_or(root);
        let mut changed = false;

        if let Some(a) = Self::lookup_slot(target, &["vol_up", "volume_up", "key_vol_up"]) {
            if !a.is_empty() {
                self.vol_up = a;
                changed = true;
            }
        }
        if let Some(a) = Self::lookup_slot(target, &["vol_down", "volume_down", "key_vol_down"]) {
            if !a.is_empty() {
                self.vol_down = a;
                changed = true;
            }
        }
        if let Some(a) = Self::lookup_slot(target, &["power", "power_key", "key_power"]) {
            self.power = a;
            changed = true;
        }
        changed
    }

    fn action_for_code(&self, code: u16) -> Option<(&'static str, &str)> {
        match code {
            KEY_VOLUMEUP => Some(("vol_up", self.vol_up.as_str())),
            KEY_VOLUMEDOWN => Some(("vol_down", self.vol_down.as_str())),
            KEY_POWER => Some(("power", self.power.as_str())),
            _ => None,
        }
    }
}

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
enum WandMode {
    CodeInput,
    AgentChat,
}

impl WandMode {
    fn as_str(self) -> &'static str {
        match self {
            WandMode::CodeInput => "code_input",
            WandMode::AgentChat => "agent_chat",
        }
    }

    fn from_str(s: &str) -> Option<Self> {
        match s {
            "code_input" => Some(WandMode::CodeInput),
            "agent_chat" => Some(WandMode::AgentChat),
            _ => None,
        }
    }

    fn toggle(self) -> Self {
        match self {
            WandMode::CodeInput => WandMode::AgentChat,
            WandMode::AgentChat => WandMode::CodeInput,
        }
    }
}

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
enum PttSource {
    Key(u16),
    Touch,
}

#[derive(Clone, Debug)]
struct ApprovalModal {
    id: String,
    tool: String,
    summary: String,
    command: String,
    timeout_sec: u32,
    started_at: Instant,
}

impl ApprovalModal {
    fn remaining_sec(&self) -> u32 {
        let elapsed = self.started_at.elapsed().as_secs() as u32;
        self.timeout_sec.saturating_sub(elapsed)
    }
}

enum AppEvent {
    Transport(TransportEvent),
    Key(KeyEvent),
    TouchWake,
    UiJson(String),
    RmsTick(f32, u64),
    Maintenance,
}

struct DaemonState {
    connected: bool,
    active_session_id: u64,
    transport_kind: String, // "offline" | "usb" | "wifi" | "bt"
    host_peer: String,
    battery: u8,
    charging: bool,
    mode: WandMode,
    agent_status: String, // "idle" | "running" | "listening" | "approval"
    model_name: String,
    quota_pct: i64,
    quota_label: String,
    pen_label: String,
    pen_suffix: String,
    focus_text: String,
    last_text: String,
    queued_text: String,
    conversation_title: String,
    quota_groups_json: String,
    conversations_json: String,
    wifi_ssid: String,
    wifi_ip: String,
    bt_enabled: bool,
    bt_mac: String,
    notify_on_complete: String,
    notify_on_approval: String,
    approval: Option<ApprovalModal>,

    // Optical pen mouse state (KEY_CAMERA = 212)
    mouse_active: bool,

    // Recording / PTT & TTS state
    recorder: Option<PttRecorder>,
    ptt_source: Option<PttSource>,
    mic_streaming: bool,
    draft_phase: DraftPhase,
    send_id: String,
    rms_level: f32,
    rec_ms: u64,
    tts_speaking: bool,

    // Physical key state tracking & customizable G-HUB bindings
    volup_held: bool,
    voldown_held: bool,
    power_down_at: Option<Instant>,
    power_woke_screen: bool,
    mouse_enabled: bool,
    app_locked: bool,
    connection_mode: String,
    dictation_app: String,
    power_long_fired: bool,
    power_hold_stage: u8,
    bindings: KeyBindings,
    volume: u8,
    screen_on: bool,
    last_activity: Instant,
    last_resume: Option<Instant>,
    tip_held: bool,
    brightness_pct: u8,
    screen_brightness: u8,

    // Periodic timers
    last_battery_poll: Instant,
    wifi_power: wifi_power::Power,
    last_net_poll: Instant,
    last_heartbeat: Instant,
    last_approval_sec_broadcast: u32,
}

impl DaemonState {
    fn new() -> Self {
        let (bat, chg) = read_battery_info();
        let (wifi_ssid, wifi_ip) = read_wifi_info();
        let bt_mac = read_bt_mac();
        let bt_enabled = read_bt_enabled();
        let brightness_pct = load_brightness_pct_from_disk();
        let screen_brightness = brightness_pct_to_raw(brightness_pct);
        Self {
            connected: false,
            active_session_id: 0,
            transport_kind: "offline".to_string(),
            host_peer: String::new(),
            battery: bat,
            charging: chg,
            mode: WandMode::CodeInput,
            agent_status: "idle".to_string(),
            model_name: "Antigravity Agent".to_string(),
            quota_pct: 100,
            quota_label: "等待电脑桥接同步".to_string(),
            pen_label: fs::read_to_string(PEN_LABEL).ok().filter(|s| valid_label(s)).unwrap_or_default(),
            pen_suffix: pen_suffix(),
            focus_text: "音量+口述写码 · 音量-连续对话 · 压笔尖当鼠标".to_string(),
            last_text: "小反已就绪，支持局域网 Wi-Fi / USB / 蓝牙三模自动连接".to_string(),
            queued_text: String::new(),
            conversation_title: String::new(),
            quota_groups_json: "[]".to_string(),
            conversations_json: "[]".to_string(),
            wifi_ssid,
            wifi_ip,
            bt_enabled,
            bt_mac,
            notify_on_complete: "off".to_string(),
            notify_on_approval: "tts".to_string(),
            approval: None,
            mouse_active: false,
            recorder: None,
            ptt_source: None,
            mic_streaming: false,
            draft_phase: DraftPhase::Idle,
            send_id: String::new(),
            rms_level: 0.0,
            rec_ms: 0,
            tts_speaking: false,
            volup_held: false,
            voldown_held: false,
            power_down_at: None,
            power_woke_screen: false,
            mouse_enabled: false,
            app_locked: false,
            connection_mode: transport::policy(),
            dictation_app: valid_app(fs::read_to_string(DICTATION_APP).unwrap_or_default().trim())
                .unwrap_or("chatgpt").to_owned(),
            power_long_fired: false,
            power_hold_stage: 0,
            bindings: KeyBindings::load_from_disk(),
            volume: load_volume_from_disk(),
            screen_on: true,
            last_activity: Instant::now(),
            last_resume: None,
            tip_held: false,
            brightness_pct,
            screen_brightness,
            last_battery_poll: Instant::now(),
            wifi_power: wifi_power::Power::new(),
            last_net_poll: Instant::now(),
            last_heartbeat: Instant::now(),
            last_approval_sec_broadcast: 0,
        }
    }

    fn maintenance_interval(&self) -> Duration {
        if self.screen_on || self.power_down_at.is_some() {
            Duration::from_millis(100)
        } else {
            Duration::from_secs(1)
        }
    }

    fn idle_timeout_due(&self, now: Instant) -> bool {
        self.screen_on && self.recorder.is_none() && !self.mouse_active
            && !self.volup_held && !self.voldown_held && self.power_down_at.is_none()
            && now.saturating_duration_since(self.last_activity) >= SCREEN_IDLE
    }

    fn deep_sleep_due(&self, now: Instant) -> bool {
        !self.screen_on && !self.charging && !self.tip_held && !self.mouse_active
            && !self.volup_held && !self.voldown_held && self.power_down_at.is_none()
            && self.ptt_source.is_none() && self.recorder.is_none() && !self.mic_streaming
            && !self.tts_speaking && self.approval.is_none()
            && now.saturating_duration_since(self.last_activity) >= DEEP_IDLE
            && self.last_resume.is_none_or(|t| now.saturating_duration_since(t) >= SLEEP_RETRY)
    }

    fn just_resumed(&self, now: Instant) -> bool {
        self.last_resume.is_some_and(|t| now.saturating_duration_since(t) < RESUME_GUARD)
    }

    fn ensure_screen_on(&mut self) {
        self.last_activity = Instant::now();
        if !self.screen_on || !read_backlight_is_on() {
            set_backlight(true, self.screen_brightness);
            self.screen_on = true;
        }
    }

    fn set_screen_power(&mut self, on: bool) {
        set_backlight(on, self.screen_brightness);
        self.screen_on = on;
    }

    // Button routing follows the selected mode, not tip contact.
    fn mouse_owns_buttons(&self) -> bool {
        self.mouse_enabled
    }

    fn to_hud_snapshot_json(&self) -> String {
        let mut b = JsonBuilder::with_capacity(720);
        b.str("type", "hud_snapshot")
            .str("pen_label", &self.pen_label)
            .str("pen_suffix", &self.pen_suffix)
            .bool("connected", self.connected)
            .str("transport", &self.transport_kind)
            .str("connection_mode",&self.connection_mode)
            .str("host_addr", &self.host_peer)
            .i64("battery", self.battery as i64)
            .bool("charging", self.charging)
            .i64("volume", self.volume as i64)
            .bool("screen_on", self.screen_on)
            .i64("power_hold_stage", self.power_hold_stage as i64)
            .i64("brightness_pct", self.brightness_pct as i64)
            .bool("wifi_asleep", self.wifi_power.asleep)
            .str("wifi_ssid", &strip_unsupported_glyphs(&self.wifi_ssid))
            .str("wifi_ip", &self.wifi_ip)
            .bool("bt_enabled", self.bt_enabled)
            .str("bt_mac", &self.bt_mac)
            .str("notify_on_complete", &self.notify_on_complete)
            .str("notify_on_approval", &self.notify_on_approval)
            .str("mode", self.mode.as_str())
            .bool("mouse_enabled", self.mouse_enabled)
            .str("dictation_app", &self.dictation_app)
            .bool("send_ready", self.draft_phase.accepts_press())
            .bool("send_pending", matches!(self.draft_phase, DraftPhase::Queued | DraftPhase::Sending))
            .bool("app_locked", self.app_locked)
            .bool("mouse_active", self.mouse_active)
            .bool("tts_speaking", self.tts_speaking)
            .str(
                "status",
                if self.approval.is_some() {
                    "approval"
                } else if self.recorder.is_some() {
                    "listening"
                } else {
                    &self.agent_status
                },
            )
            .str("model", &strip_unsupported_glyphs(&self.model_name))
            .i64("quota_pct", self.quota_pct.clamp(0, 100))
            .str("quota_label", &strip_unsupported_glyphs(&self.quota_label))
            .str("focus", &strip_unsupported_glyphs(&self.focus_text))
            .str("last_text", &strip_unsupported_glyphs(&self.last_text))
            .str("queued_text", &strip_unsupported_glyphs(&self.queued_text))
            .str(
                "conversation_title",
                &strip_unsupported_glyphs(&self.conversation_title),
            )
            .raw_json("quota_groups", &self.quota_groups_json)
            .raw_json("conversations", &self.conversations_json)
            .bool("recording", self.recorder.is_some())
            .f32("rms", self.rms_level)
            .u64("rec_ms", self.rec_ms);

        if let Some(ap) = &self.approval {
            let mut ab = JsonBuilder::with_capacity(256);
            ab.str("id", &ap.id)
                .str("tool", &strip_unsupported_glyphs(&ap.tool))
                .str("summary", &strip_unsupported_glyphs(&ap.summary))
                .str("command", &strip_unsupported_glyphs(&ap.command))
                .i64("timeout", ap.timeout_sec as i64)
                .i64("remaining", ap.remaining_sec() as i64);
            b.raw_json("approval", &ab.finish());
        } else {
            b.null("approval");
        }
        b.finish()
    }
}

fn read_battery_info() -> (u8, bool) {
    let mut cap: Option<u8> = None;
    if let Ok(s) = fs::read_to_string("/sys/class/power_supply/battery/capacity") {
        if let Ok(v) = s.trim().parse::<i32>() {
            cap = Some(v.clamp(0, 100) as u8);
        }
    }
    let mut status_charging = false;
    if let Ok(uevent) = fs::read_to_string("/sys/class/power_supply/battery/uevent") {
        for line in uevent.lines() {
            if cap.is_none() {
                if let Some(rest) = line.strip_prefix("POWER_SUPPLY_CAPACITY=") {
                    if let Ok(v) = rest.trim().parse::<i32>() {
                        cap = Some(v.clamp(0, 100) as u8);
                    }
                }
            }
            if let Some(st) = line.strip_prefix("POWER_SUPPLY_STATUS=") {
                if st.trim().eq_ignore_ascii_case("Charging") {
                    status_charging = true;
                }
            }
        }
    }
    let usb_online = fs::read_to_string("/sys/class/power_supply/usb/online")
        .map(|s| s.trim() == "1")
        .unwrap_or(false);
    let ac_online = fs::read_to_string("/sys/class/power_supply/ac/online")
        .map(|s| s.trim() == "1")
        .unwrap_or(false);

    (cap.unwrap_or(100), status_charging || usb_online || ac_online)
}

// Single taps select only when unlocked. A double tap transfers the lock
// or releases it when the already locked tile is tapped again.
fn next_lock(locked: bool, same: bool, double: bool) -> Option<bool> {
    if double { Some(!(locked && same)) }
    else if locked { None }
    else { Some(false) }
}

fn valid_app(name: &str) -> Option<&str> {
    match name {
        "chatgpt" | "gemini" | "antigravity" | "skydive" => Some(name),
        _ => None,
    }
}

const DICTATION_APP: &str = "/userdata/vibewand/dictation_app.txt";
const MOUSE_FLAG: &str = "/tmp/vibewand_mouse_enabled";

fn set_mouse_enabled(path: &str, enabled: bool) -> std::io::Result<()> {
    use std::io::ErrorKind;
    let result = if enabled { fs::create_dir(path) } else { fs::remove_dir(path) };
    match result {
        Err(e) if !enabled && e.kind() == ErrorKind::NotFound => Ok(()),
        Err(e) if enabled && e.kind() == ErrorKind::AlreadyExists && std::path::Path::new(path).is_dir() => Ok(()),
        other => other,
    }
}

fn main() {
    let args: Vec<String> = env::args().collect();
    if args.len() >= 2 {
        match args[1].as_str() {
            "--check-discovery" => {
                let name = args.get(2).map(String::as_str).unwrap_or("");
                match discovery::find(name, !name.is_empty()) {
                    Some(addr) => println!("paired host: {}", addr),
                    None => { eprintln!("No paired host found"); std::process::exit(1); }
                }
                return;
            }
            "--watch-return" => {
                let rc = input::run_stock_return_watcher();
                if rc == 0 {
                    set_backlight(true, DEFAULT_BRIGHTNESS);
                }
                std::process::exit(rc);
            }
            "--tts-test" => {
                let text = if args.len() >= 3 {
                    args[2..].join(" ")
                } else {
                    "你好，我是小反，Vibe Coding 魔棒离线语音已就绪".to_string()
                };
                match tts::tts_test_strict(&text) {
                    Ok(n) => {
                        println!("tts ok: {} bytes wav", n);
                        return;
                    }
                    Err(e) => {
                        eprintln!("tts FAILED: {}", e);
                        std::process::exit(1);
                    }
                }
            }
            "--version" | "-V" => {
                println!("vibewandd {}", env!("CARGO_PKG_VERSION"));
                return;
            }
            _ => {}
        }
    }

    eprintln!("[vibewandd] Starting Vibe Coding Wand daemon...");
    let _ = fs::remove_file(SWITCH_STOCK_FLAG);
    let _ = fs::remove_file(CMD_STOCK_TRIGGER);
    let _ = set_mouse_enabled(MOUSE_FLAG, false);
    let state = DaemonState::new();
    // Always power on LCD backlight at daemon startup using persisted brightness
    set_backlight(true, state.screen_brightness);
    let ws_hub = WsHub::new(state.to_hud_snapshot_json());
    let recording_active = Arc::new(AtomicBool::new(false));
    let volume_arc = Arc::new(AtomicU8::new(state.volume));
    let stream_speaking = Arc::new(AtomicBool::new(false));
    let stream_stop = Arc::new(AtomicBool::new(false));
    let player = AudioPlayer::start(recording_active.clone(), volume_arc.clone());
    let audio_stream = audio_stream::start_audio_stream(
        recording_active.clone(),
        volume_arc,
        stream_speaking.clone(),
        stream_stop.clone(),
    );
    let bt_agent = bt_agent::start_bt_agent(ws_hub.clone(), strip_unsupported_glyphs);
    let bridge = HostBridge::new();

    let (app_tx, app_rx) = mpsc::channel::<AppEvent>();

    // 1. WebSocket Server for Main.qml (:18765)
    {
        let (ui_tx, ui_rx) = mpsc::channel::<String>();
        ws_hub.start_listener(WS_BIND_ADDR, ui_tx);
        let tx = app_tx.clone();
        thread::spawn(move || {
            while let Ok(msg) = ui_rx.recv() {
                let _ = tx.send(AppEvent::UiJson(msg));
            }
        });
    }

    // 2. Host Bridge (USB / Wi-Fi / BT RFCOMM + local UDP mouse relay)
    {
        let (tr_tx, tr_rx) = mpsc::channel::<TransportEvent>();
        bridge.start(tr_tx);
        let tx = app_tx.clone();
        thread::spawn(move || {
            while let Ok(ev) = tr_rx.recv() {
                let _ = tx.send(AppEvent::Transport(ev));
            }
        });
    }

    // 3. Hardware Buttons (/dev/input/event0, event2, event3) + Touch Wake (event1)
    {
        let (k_tx, k_rx) = mpsc::channel::<KeyEvent>();
        input::spawn_evdev_readers(k_tx);
        let tx = app_tx.clone();
        thread::spawn(move || {
            while let Ok(kev) = k_rx.recv() {
                let _ = tx.send(AppEvent::Key(kev));
            }
        });
    }
    {
        let (tw_tx, tw_rx) = mpsc::channel::<()>();
        input::spawn_touch_wake_reader(tw_tx);
        let tx = app_tx.clone();
        thread::spawn(move || {
            while tw_rx.recv().is_ok() {
                let _ = tx.send(AppEvent::TouchWake);
            }
        });
    }

    run_event_loop(
        state,
        app_rx,
        app_tx,
        ws_hub,
        bridge,
        player,
        audio_stream,
        bt_agent,
        recording_active,
        stream_speaking,
        stream_stop,
    );
}

fn run_event_loop(
    mut st: DaemonState,
    rx: mpsc::Receiver<AppEvent>,
    app_tx: Sender<AppEvent>,
    ws_hub: WsHub,
    bridge: HostBridge,
    player: AudioPlayer,
    audio_stream: AudioStreamHandle,
    bt_agent: BtAgentHandle,
    recording_active: Arc<AtomicBool>,
    stream_speaking: Arc<AtomicBool>,
    stream_stop: Arc<AtomicBool>,
) {
    // Input wakes recv_timeout immediately. Keep an absolute deadline so a
    // continuous stream of events cannot starve shutdown or heartbeat checks.
    let mut last_tick = Instant::now();
    loop {
        let wait = st.maintenance_interval().saturating_sub(last_tick.elapsed());
        let ev = if wait.is_zero() {
            AppEvent::Maintenance
        } else {
            match rx.recv_timeout(wait) {
                Ok(ev) => ev,
                Err(mpsc::RecvTimeoutError::Timeout) => AppEvent::Maintenance,
                Err(mpsc::RecvTimeoutError::Disconnected) => break,
            }
        };
        let mut dirty = false;

        match ev {
            AppEvent::Transport(tev) => match tev {
                TransportEvent::Motion(dx, dy) => {
                    if st.mouse_enabled && st.screen_on {
                        let mut msg = JsonBuilder::new();
                        msg.str("type", "motion").i64("dx", dx).i64("dy", dy);
                        ws_hub.broadcast_ephemeral(&msg.finish());
                    }
                }
                TransportEvent::Connected {
                    session_id,
                    transport,
                    peer,
                } => {
                    if st.mic_streaming && st.active_session_id != session_id { cancel_ptt(&mut st); }
                    st.send_id.clear();
                    st.draft_phase = DraftPhase::Idle;
                    st.connected = true;
                    st.active_session_id = session_id;
                    st.transport_kind = transport.clone();
                    st.wifi_power.since = (transport=="bt").then(Instant::now);
                    st.wifi_power.ping = None;
                    st.host_peer = peer;
                    st.last_heartbeat = Instant::now();
                    if st.quota_label == "等待电脑桥接同步" {
                        st.quota_label = format!("已通过 {} 连接主机", transport.to_uppercase());
                    }

                    // Immediately send `hello` NDJSON to Host (with charging & bt_mac)
                    let bt_mac = read_bt_mac();
                    let mut hello = JsonBuilder::new();
                    hello
                        .str("type", "hello")
                        .str("pen_label", &st.pen_label)
                        .str("pen_suffix", &st.pen_suffix)
                        .str("device", "TR205")
                        .str("transport", &transport)
                        .str("connection_mode",&st.connection_mode)
                        .bool("bt_mic",true)
                        .i64("battery", st.battery as i64)
                        .bool("charging", st.charging)
                        .i64("volume", st.volume as i64)
                        .str("mode", st.mode.as_str())
                        .str("bt_mac", &bt_mac);
                    bridge.send_json_line(&hello.finish());
                    dirty = true;
                }
                TransportEvent::Disconnected { session_id } => {
                    if st.active_session_id == session_id {
                        if st.mic_streaming { cancel_ptt(&mut st); }
                        st.send_id.clear();
                        st.draft_phase = DraftPhase::Idle;
                        st.connected = false;
                        st.transport_kind = "offline".to_string();
                        st.wifi_power.since = None;
                        st.wifi_power.ping = None;
                        if st.connection_mode != "bt" && st.wifi_power.asleep {st.wifi_power.wake(0);}
                        st.host_peer.clear();
                        dirty = true;
                    }
                }
                TransportEvent::HostMessage { session_id, line } => {
                    if session_id != st.active_session_id || !st.connected {continue;}
                    if handle_host_json(&mut st, &line, &bridge, &player, &audio_stream) {
                        dirty = true;
                    }
                }
            },

            AppEvent::Key(kev) => {
                st.last_activity = Instant::now();
                let resuming = st.just_resumed(st.last_activity);
                if kev.code == KEY_CAMERA {
                    st.tip_held = kev.pressed;
                }
                if kev.pressed && kev.code == KEY_POWER {
                    st.power_woke_screen = !st.screen_on || resuming;
                }
                // A short wake pulse can be released before evdev resumes.
                if !st.screen_on && (kev.pressed || (resuming && matches!(kev.code, KEY_CAMERA | KEY_POWER))) {
                    st.ensure_screen_on();
                    dirty = true;
                }
                if handle_key_event(
                    &mut st,
                    kev,
                    &app_tx,
                    &ws_hub,
                    &bridge,
                    &recording_active,
                    &stream_stop,
                ) {
                    dirty = true;
                }
            }

            AppEvent::TouchWake => {
                // Keep active swipes and typing awake, but ignore pocket touches.
                if st.screen_on {
                    st.last_activity = Instant::now();
                }
            }

            AppEvent::UiJson(raw) => {
                if !st.screen_on {
                    continue;
                }
                st.last_activity = Instant::now();
                if handle_ui_command(
                    &mut st,
                    &raw,
                    &app_tx,
                    &ws_hub,
                    &bridge,
                    &bt_agent,
                    &player,
                    &recording_active,
                    &stream_stop,
                ) {
                    dirty = true;
                }
            }

            AppEvent::RmsTick(rms, elapsed_ms) => {
                if st.recorder.is_some() {
                    st.rms_level = rms;
                    st.rec_ms = elapsed_ms;
                    let mut msg = JsonBuilder::with_capacity(96);
                    msg.str("type", "rms")
                        .bool("recording", true)
                        .f32("rms", rms)
                        .u64("rec_ms", elapsed_ms);
                    ws_hub.broadcast_ephemeral(&msg.finish());
                }
            }

            AppEvent::Maintenance => {
                let now = Instant::now();
                last_tick = now;
                if st.wifi_power.tick(now,&st.connection_mode,st.mic_streaming || st.recorder.is_some()) {
                    st.wifi_ssid.clear();
                    st.wifi_ip.clear();
                    dirty=true;
                }
                if st.mic_streaming && st.recorder.as_ref().is_some_and(|r| r.finished()) {
                    stop_mic(&mut st, &bridge);
                    dirty = true;
                }

                if st.idle_timeout_due(now) {
                    st.set_screen_power(false);
                    dirty = true;
                }

                // Long-press KEY_POWER (>= 2.5s -> safe shutdown with countdown overlay)
                if let Some(since) = st.power_down_at {
                    if !st.power_long_fired {
                        let held_ms = since.elapsed().as_millis() as u64;
                        if held_ms >= 2500 {
                            st.power_long_fired = true;
                            st.power_hold_stage = 3;
                            st.ensure_screen_on();
                            ws_hub.broadcast_snapshot(st.to_hud_snapshot_json());
                            player.chime(ChimeKind::ConfirmDeny);
                            thread::sleep(Duration::from_millis(220));
                            trigger_safe_poweroff(&mut st, &stream_stop);
                        } else if held_ms >= 800 {
                            let stage = if held_ms >= 1650 { 2 } else { 1 };
                            if stage != st.power_hold_stage {
                                st.power_hold_stage = stage;
                                st.ensure_screen_on();
                                dirty = true;
                            }
                        }
                    }
                }

                // External CLI trigger to switch to Stock Dicpen
                if fs::metadata(CMD_STOCK_TRIGGER).is_ok() {
                    let _ = fs::remove_file(CMD_STOCK_TRIGGER);
                    trigger_switch_to_stock_os(&mut st, &ws_hub, &stream_stop);
                }

                // Sync live TTS / UDP audio stream speaking state for PetAvatar mouth & waveform animation
                let speaking_now = player.speaking_active.load(Ordering::Relaxed)
                    || stream_speaking.load(Ordering::Relaxed);
                if speaking_now != st.tts_speaking {
                    st.tts_speaking = speaking_now;
                    dirty = true;
                }

                // Approval countdown update (1Hz HUD refresh + auto-expire)
                if let Some(ap) = &st.approval {
                    let rem = ap.remaining_sec();
                    if rem == 0 {
                        st.approval = None;
                        dirty = true;
                    } else if rem != st.last_approval_sec_broadcast {
                        st.last_approval_sec_broadcast = rem;
                        dirty = true;
                    }
                }

                // While dark, sample battery at the heartbeat cadence.
                let battery_interval = if st.screen_on { 1 } else { 10 };
                if now.duration_since(st.last_battery_poll) >= Duration::from_secs(battery_interval) {
                    st.last_battery_poll = now;
                    let (bat, chg) = read_battery_info();
                    if bat != st.battery || chg != st.charging {
                        let chg_changed = chg != st.charging;
                        st.battery = bat;
                        st.charging = chg;
                        dirty = true;
                        if chg_changed && st.connected {
                            st.last_heartbeat = now;
                            let bt_mac = read_bt_mac();
                            let mut hb = JsonBuilder::new();
                            hb.str("type", "heartbeat")
                                .i64("battery", st.battery as i64)
                                .bool("charging", st.charging)
                                .i64("volume", st.volume as i64)
                                .str("mode", st.mode.as_str())
                                .str("bt_mac", &bt_mac);
                            bridge.send_json_line(&hb.finish());
                        }
                    }
                }

                if st.deep_sleep_due(now) && can_suspend() {
                    // The write blocks until Linux resumes. Leave the backlight off
                    // for background wakes; the queued physical key turns it on.
                    eprintln!("[sleep] entering mem after {}s idle", st.last_activity.elapsed().as_secs());
                    let result = fs::write("/sys/power/state", b"mem\n");
                    st.last_resume = Some(Instant::now());
                    match result {
                        Ok(()) => {
                            let irq = fs::read_to_string("/sys/power/pm_wakeup_irq").unwrap_or_default();
                            eprintln!("[sleep] resumed, IRQ {}", irq.trim());
                        }
                        Err(err) => eprintln!("[sleep] suspend skipped: {err}"),
                    }
                    continue;
                }

                // Poll Wi-Fi SSID/IP & BT MAC telemetry every 5s
                if !st.wifi_power.asleep && st.screen_on && now.duration_since(st.last_net_poll) >= Duration::from_secs(5) {
                    st.last_net_poll = now;
                    let (ssid, ip) = read_wifi_info();
                    let bt_mac = read_bt_mac();
                    if ssid != st.wifi_ssid || ip != st.wifi_ip || bt_mac != st.bt_mac {
                        st.wifi_ssid = ssid;
                        st.wifi_ip = ip;
                        st.bt_mac = bt_mac;
                        dirty = true;
                    }
                }

                // Send heartbeat every 10s when connected (including charging & live bt_mac)
                if st.connected
                    && now.duration_since(st.last_heartbeat) >= Duration::from_secs(10)
                {
                    st.last_heartbeat = now;
                    let bt_mac = read_bt_mac();
                    let mut hb = JsonBuilder::new();
                    hb.str("type", "heartbeat")
                        .i64("battery", st.battery as i64)
                        .bool("charging", st.charging)
                        .i64("volume", st.volume as i64)
                        .str("mode", st.mode.as_str())
                        .str("bt_mac", &bt_mac);
                    bridge.send_json_line(&hb.finish());
                }
            }
        }

        if dirty {
            ws_hub.broadcast_snapshot(st.to_hud_snapshot_json());
        }
    }
}

#[derive(Debug, PartialEq, Eq)]
enum ApprovalAudio {
    Speak(String),
    Chime,
    Silent,
}

fn normalize_notify_mode(raw: &str, default_val: &str) -> String {
    match raw.trim().to_ascii_lowercase().as_str() {
        "off" | "mute" | "none" => "off".to_string(),
        "chime" | "beep" | "tone" => "chime".to_string(),
        "tts" | "voice" | "speech" => "tts".to_string(),
        _ => default_val.to_string(),
    }
}

/// Decide local pen audio for `approval_request`:
/// - `speak` non-empty -> Speak(text)
/// - else `chime` non-empty -> Chime (no speech)
/// - else if either `speak` or `chime` was explicitly present (e.g. `""`) -> Silent
/// - else (both keys absent) -> fallback Speak("请审批")
fn approval_audio_action(val: &JsonValue) -> ApprovalAudio {
    let speak_field = val.get("speak");
    let chime_field = val.get("chime");

    if let Some(JsonValue::Str(s)) = speak_field {
        if !s.trim().is_empty() {
            return ApprovalAudio::Speak(s.clone());
        }
    }
    if let Some(JsonValue::Str(c)) = chime_field {
        if !c.trim().is_empty() {
            return ApprovalAudio::Chime;
        }
    }
    if speak_field.is_some() || chime_field.is_some() {
        return ApprovalAudio::Silent;
    }
    ApprovalAudio::Speak("请审批".to_string())
}

fn handle_host_json(
    st: &mut DaemonState,
    line: &str,
    bridge: &HostBridge,
    player: &AudioPlayer,
    audio_stream: &AudioStreamHandle,
) -> bool {
    let Ok(val) = JsonValue::parse(line) else {
        eprintln!("[host] Ignored invalid JSON line: {}", line);
        return false;
    };

    let Some(msg_type) = val.get_str("type") else {
        return false;
    };

    match msg_type {
        "bt_ping" => {
            if st.transport_kind=="bt" {st.wifi_power.ping=Some(Instant::now());}
            false
        }
        "antigravity_send_state" => {
            if st.send_id.is_empty() || val.get_str("send_id") != Some(st.send_id.as_str())
                || st.dictation_app != "antigravity" || st.mic_streaming { return false; }
            let ready = val.get_bool("ready").unwrap_or(false);
            let dispatch = st.draft_phase.confirm(ready);
            if !ready { st.send_id.clear(); }
            if dispatch && st.approval.is_none() { send_draft(st, bridge); }
            if let Some(note) = val.get_str("note") { st.focus_text = note.to_string(); }
            true
        }
        "set_pen_label" => {
            let (Some(text), Some(id)) = (val.get_str("label"), val.get_str("request_id")) else {
                return false;
            };
            let ok = save_label(std::path::Path::new(PEN_LABEL), text).is_ok();
            if ok {
                st.pen_label = text.to_string();
                st.ensure_screen_on();
            }
            let mut reply = JsonBuilder::new();
            reply.str("type", "pen_label_saved")
                .str("request_id", id)
                .str("label", &st.pen_label)
                .bool("ok", ok);
            bridge.send_json_line(&reply.finish());
            ok
        }
        "state" => {
            if let Some(status) = val.get_str("status") {
                if !status.is_empty() {
                    st.agent_status = status.to_string();
                }
            }
            if let Some(model) = val.get_str("model") {
                let clean = strip_unsupported_glyphs(model);
                if !clean.is_empty() {
                    st.model_name = clean;
                }
            }
            if let Some(q) = val.get_f64("quota_pct") {
                st.quota_pct = (q.round() as i64).clamp(0, 100);
            }
            if let Some(ql) = val.get_str("quota_label") {
                let clean = strip_unsupported_glyphs(ql);
                if !clean.is_empty() {
                    st.quota_label = clean;
                }
            }
            if let Some(focus) = val.get_str("focus") {
                let clean = strip_unsupported_glyphs(focus);
                if !clean.is_empty() {
                    st.focus_text = clean;
                }
            }
            if let Some(last) = val.get_str("last_text") {
                let clean = strip_unsupported_glyphs(last);
                if !clean.is_empty() {
                    st.last_text = clean;
                }
            }
            if let Some(qt_val) = val.get("queued_text") {
                match qt_val {
                    JsonValue::Str(s) => {
                        st.queued_text = strip_unsupported_glyphs(s);
                    }
                    JsonValue::Null => {
                        st.queued_text.clear();
                    }
                    _ => {}
                }
            }
            if let Some(ct_val) = val.get("conversation_title") {
                match ct_val {
                    JsonValue::Str(s) => {
                        st.conversation_title = strip_unsupported_glyphs(s);
                    }
                    JsonValue::Null => {
                        st.conversation_title.clear();
                    }
                    _ => {}
                }
            }
            if let Some(qg_val @ JsonValue::Array(_)) = val.get("quota_groups") {
                st.quota_groups_json = qg_val.to_sanitized_json(&strip_unsupported_glyphs);
            }
            if let Some(cv_val @ JsonValue::Array(_)) = val.get("conversations") {
                st.conversations_json = cv_val.to_sanitized_json(&strip_unsupported_glyphs);
            }
            if let Some(nc) = val.get_str("notify_on_complete") {
                st.notify_on_complete = normalize_notify_mode(nc, &st.notify_on_complete);
            }
            if let Some(na) = val.get_str("notify_on_approval") {
                st.notify_on_approval = normalize_notify_mode(na, &st.notify_on_approval);
            }
            if let Some(mode_s) = val.get_str("mode") {
                if let Some(m) = WandMode::from_str(mode_s) {
                    st.mode = m;
                }
            }
            if let Some(speak) = val.get_str("speak") {
                if !speak.trim().is_empty() {
                    player.speak(speak, ChimeKind::Info);
                }
            }
            true
        }

        "approval_request" => {
            let id = val.get_str("id").unwrap_or("req-0").to_string();
            let tool = strip_unsupported_glyphs(val.get_str("tool").unwrap_or("Command"));
            let summary = strip_unsupported_glyphs(
                val.get_str("summary").unwrap_or("请求执行敏感操作"),
            );
            let command = strip_unsupported_glyphs(val.get_str("command").unwrap_or(""));
            let timeout_sec = val
                .get_i64("timeout")
                .filter(|&t| t > 0)
                .map(|t| t as u32)
                .unwrap_or(45);

            st.last_approval_sec_broadcast = timeout_sec;
            st.approval = Some(ApprovalModal {
                id,
                tool,
                summary: summary.clone(),
                command,
                timeout_sec,
                started_at: Instant::now(),
            });
            st.ensure_screen_on();

            match approval_audio_action(&val) {
                ApprovalAudio::Speak(text) => player.speak(text, ChimeKind::ApprovalAlert),
                ApprovalAudio::Chime => player.chime(ChimeKind::ApprovalAlert),
                ApprovalAudio::Silent => {}
            }
            true
        }

        "play_chime" => {
            let kind = match val.get_str("kind").unwrap_or("info") {
                "complete" | "done" | "allow" => ChimeKind::ConfirmAllow,
                "approval" | "alert" => ChimeKind::ApprovalAlert,
                "deny" | "error" => ChimeKind::ConfirmDeny,
                _ => ChimeKind::Info,
            };
            player.chime(kind);
            false
        }

        "approval_clear" => {
            let clear_id = val.get_str("id").unwrap_or("");
            let should_clear = match &st.approval {
                Some(ap) => clear_id.is_empty() || ap.id == clear_id,
                None => false,
            };
            if should_clear {
                st.approval = None;
                true
            } else {
                false
            }
        }

        "tts_speak" => {
            if let Some(text) = val.get_str("text") {
                if !text.trim().is_empty() {
                    player.speak(text, ChimeKind::Info);
                }
            }
            false
        }

        "play_wav" => {
            if let Some(b64) = val.get_str("audio_b64") {
                if let Ok(wav_bytes) = base64_decode(b64) {
                    if !wav_bytes.is_empty() {
                        player.play_wav(wav_bytes);
                    }
                }
            }
            false
        }

        "pcm_chunk" => {
            if let Some(b64) = val.get_str("audio_b64") {
                if let Ok(pcm) = base64_decode(b64) {
                    if !pcm.is_empty() {
                        audio_stream.push_pcm(pcm);
                    }
                }
            }
            false
        }

        "set_volume" => {
            if let Some(raw_vol) = val.get_f64("volume") {
                let vol = (raw_vol.round() as i32).clamp(0, 100) as u8;
                st.volume = vol;
                player.set_volume(vol);
                save_volume_to_disk(vol);
                sync_alsa_mixer_best_effort(vol);
                eprintln!("[audio] Speaker volume set to {}%", vol);
                return true;
            }
            false
        }

        "key_bindings" => {
            if st.bindings.apply_from_json(&val) {
                if fs::metadata("/userdata/vibewand").is_ok() {
                    let _ = fs::write(KEY_BINDINGS_PATH, format!("{}\n", line));
                }
                eprintln!(
                    "[bindings] Updated: vol_up={}, vol_down={}, power={}",
                    st.bindings.vol_up, st.bindings.vol_down, st.bindings.power
                );
                st.focus_text = "按键映射方案已同步".to_string();
                return true;
            }
            false
        }

        "ping" => {
            let mut pong = JsonBuilder::new();
            pong.str("type", "pong");
            bridge.send_json_line(&pong.finish());
            false
        }

        _ => false,
    }
}

#[derive(Debug, PartialEq, Clone, Copy)]
enum DraftPhase { Idle, Stopping, Queued, Ready, Sending }

impl DraftPhase {
    fn accepts_press(self) -> bool {
        matches!(self, Self::Stopping | Self::Ready)
    }

    // Remember at most one physical press while the Mac drains audio.
    fn press(&mut self) -> bool {
        if *self == Self::Stopping { *self = Self::Queued; }
        *self == Self::Ready
    }

    fn confirm(&mut self, ready: bool) -> bool {
        let dispatch = ready && *self == Self::Queued;
        *self = if ready { Self::Ready } else { Self::Idle };
        dispatch
    }
}

fn send_draft(st: &mut DaemonState, bridge: &HostBridge) {
    let mut msg = JsonBuilder::new();
    msg.str("type","send_antigravity_draft").str("send_id",&st.send_id);
    if bridge.send_json_line(&msg.finish()) { st.draft_phase = DraftPhase::Sending; }
}

#[derive(Debug, PartialEq)]
enum MicEdge { Start, Stop, Send, Ignore }

fn mic_edge(app: &str, key: u16, pressed: bool, streaming: bool, ready: bool) -> MicEdge {
    use MicEdge::*;
    match (key, pressed, streaming) {
        (KEY_VOLUMEUP, true, false) => Start,
        (KEY_VOLUMEDOWN, true, true) if matches!(app, "skydive" | "antigravity") => Stop,
        (KEY_VOLUMEDOWN, true, false) if app == "antigravity" && ready => Send,
        (KEY_VOLUMEUP, false, true) if !matches!(app, "skydive" | "antigravity") => Stop,
        _ => Ignore,
    }
}

fn handle_key_event(
    st: &mut DaemonState,
    kev: KeyEvent,
    app_tx: &Sender<AppEvent>,
    ws_hub: &WsHub,
    bridge: &HostBridge,
    recording_active: &Arc<AtomicBool>,
    stream_stop: &Arc<AtomicBool>,
) -> bool {
    // 1. Pen-Tip switch (`KEY_CAMERA = 212`): Optical Pen Mouse active indicator!
    if kev.code == KEY_CAMERA {
        if !st.mouse_enabled { return false; }
        if kev.pressed {
            st.ensure_screen_on();
            st.mouse_active = true;
            // Cancel any ongoing physical-key PTT if user pressed pen tip onto desk
            if matches!(st.ptt_source, Some(PttSource::Key(_))) {
                if st.mic_streaming { stop_mic(st, bridge); } else { cancel_ptt(st); }
            }
        } else {
            st.mouse_active = false;
        }
        return true;
    }

    // Track physical volume button hold state & wake screen on volume button press
    if kev.code == KEY_VOLUMEUP {
        if kev.pressed && st.volup_held { return false; }
        st.volup_held = kev.pressed;
        if kev.pressed {
            st.ensure_screen_on();
        }
    } else if kev.code == KEY_VOLUMEDOWN {
        if kev.pressed && st.voldown_held { return false; }
        st.voldown_held = kev.pressed;
        if kev.pressed {
            st.ensure_screen_on();
        }
    }

    // Maintenance owns shutdown. Never clear on a long or wake-only press.
    if kev.code == KEY_POWER {
        if kev.pressed {
            st.power_down_at = Some(Instant::now());
            st.power_long_fired = false;
            st.power_hold_stage = 0;
            st.ensure_screen_on();
            return true;
        }
        let short = st.power_down_at.take()
            .map(|t| t.elapsed() < Duration::from_millis(800)).unwrap_or(false);
        st.power_hold_stage = 0;
        if short && !st.power_long_fired && !st.power_woke_screen {
            st.send_id.clear();
            st.draft_phase = DraftPhase::Idle;
            if st.mic_streaming {
                stop_mic(st, bridge);
            } else if st.recorder.is_some() {
                cancel_ptt(st);
            }
            if st.dictation_app == "chatgpt" {
                bridge.send_json_line(r#"{"type":"clear_chatgpt_draft"}"#);
            } else if st.dictation_app == "gemini" {
                bridge.send_json_line(r#"{"type":"clear_gemini_draft"}"#);
            } else if st.dictation_app == "antigravity" {
                bridge.send_json_line(r#"{"type":"clear_antigravity_draft"}"#);
            }
        }
        st.power_long_fired = false;
        return true;
    } else if st.mouse_owns_buttons() {
        return false;
    }

    // Split recording controls consume both edges, including the release after Stop.
    if matches!(st.dictation_app.as_str(), "skydive" | "antigravity")
        && matches!(kev.code, KEY_VOLUMEUP | KEY_VOLUMEDOWN) {
        return match mic_edge(&st.dictation_app, kev.code, kev.pressed, st.mic_streaming, st.draft_phase.accepts_press()) {
            MicEdge::Start if st.approval.is_none() && !st.voldown_held => {
                st.send_id.clear();
                st.draft_phase = DraftPhase::Idle;
                start_mic(st, PttSource::Key(kev.code), app_tx, bridge, recording_active)
            }
            MicEdge::Stop => {
                if st.dictation_app == "antigravity" {
                    static NEXT_SEND: std::sync::atomic::AtomicU64 = std::sync::atomic::AtomicU64::new(1);
                    st.draft_phase = DraftPhase::Stopping;
                    st.send_id = NEXT_SEND.fetch_add(1, Ordering::Relaxed).to_string();
                }
                stop_mic(st, bridge)
            }
            MicEdge::Send if st.approval.is_none() && !st.volup_held => {
                if st.draft_phase.press() { send_draft(st, bridge); }
                true
            }
            _ => false,
        };
    }

    // Lookup bound action for this key in default_mode
    let Some((key_slot, action_raw)) = st.bindings.action_for_code(kev.code) else {
        return false;
    };
    let action = action_raw.to_string();

    // A running mic must always have a stop edge, including during an approval.
    if st.mic_streaming && st.ptt_source == Some(PttSource::Key(kev.code)) {
        return match mic_edge(&st.dictation_app, KEY_VOLUMEUP, kev.pressed, true, false) {
            MicEdge::Stop => stop_mic(st, bridge),
            _ => false,
        };
    }

    // 3. During Approval Modal, touchscreen handles [批准] / [拒绝] by default (#8),
    //    unless the key is explicitly bound to approve/deny.
    if st.approval.is_some() {
        if kev.pressed {
            match action.as_str() {
                "approve" | "approval_allow" => {
                    submit_approval_decision(st, None, "allow", bridge);
                    return true;
                }
                "deny" | "approval_deny" => {
                    submit_approval_decision(st, None, "deny", bridge);
                    return true;
                }
                _ => {}
            }
        }
        return false;
    }

    // If user holds both Vol+ and Vol- simultaneously, cancel PTT cleanly
    if st.volup_held && st.voldown_held {
        if st.mic_streaming { return stop_mic(st, bridge); }
        if st.recorder.is_some() {
            cancel_ptt(st);
            return true;
        }
        return false;
    }

    // 4. Execute bound action (default: Vol+ => ptt_code_input, Vol- => ptt_agent_chat)
    match action.as_str() {
        "ptt_code_input" | "code_input" | "voice_code" => {
            if kev.pressed {
                if st.mode != WandMode::CodeInput {
                    st.mode = WandMode::CodeInput;
                    send_mode_change(st, bridge);
                }
                start_ptt(
                    st,
                    PttSource::Key(kev.code),
                    app_tx,
                    bridge,
                    recording_active,
                )
            } else if st.ptt_source == Some(PttSource::Key(kev.code)) {
                stop_ptt_and_send(st, bridge)
            } else {
                false
            }
        }

        "ptt_agent_chat" | "agent_chat" | "voice_chat" => {
            if kev.pressed {
                if st.mode != WandMode::AgentChat {
                    st.mode = WandMode::AgentChat;
                    send_mode_change(st, bridge);
                }
                start_ptt(
                    st,
                    PttSource::Key(kev.code),
                    app_tx,
                    bridge,
                    recording_active,
                )
            } else if st.ptt_source == Some(PttSource::Key(kev.code)) {
                stop_ptt_and_send(st, bridge)
            } else {
                false
            }
        }

        "speak_status" | "status_tts" => false,

        "ptt_mic" | "wireless_mic" | "mic" => {
            if mic_edge(&st.dictation_app, KEY_VOLUMEUP, kev.pressed, st.mic_streaming, false) == MicEdge::Start {
                start_mic(st, PttSource::Key(kev.code), app_tx, bridge, recording_active)
            } else { false }
        }

        "toggle_mode" => {
            if kev.pressed && st.recorder.is_none() {
                toggle_wand_mode(st, bridge);
                return true;
            }
            false
        }

        "switch_stock" | "stock_dicpen" => {
            if kev.pressed {
                trigger_switch_to_stock_os(st, ws_hub, stream_stop);
            }
            false
        }

        "" | "none" | "disabled" | "default" | "power" | "mouse_right" => false,

        // Custom host-executed action (e.g. "hotkey:Ctrl+S", "ctrl_z", "enter", "mouse_left", ...)
        custom => {
            if kev.pressed {
                let mut msg = JsonBuilder::with_capacity(128);
                msg.str("type", "key_action")
                    .str("key", key_slot)
                    .str("mode", "default_mode")
                    .str("action", custom);
                if bridge.send_json_line(&msg.finish()) {
                    st.focus_text = format!("已触发按键动作: {}", custom);
                } else {
                    st.focus_text = format!("电脑未连接，无法执行 {}", custom);
                }
                return true;
            }
            false
        }
    }
}

fn handle_ui_command(
    st: &mut DaemonState,
    raw: &str,
    app_tx: &Sender<AppEvent>,
    ws_hub: &WsHub,
    bridge: &HostBridge,
    bt_agent: &BtAgentHandle,
    player: &AudioPlayer,
    recording_active: &Arc<AtomicBool>,
    stream_stop: &Arc<AtomicBool>,
) -> bool {
    let Ok(val) = JsonValue::parse(raw) else {
        return false;
    };
    let Some(action) = val.get_str("action") else {
        return false;
    };

    if matches!(action,"wifi_scan"|"wifi_connect"|"wifi_reconnect") {
        st.wifi_power.wake(60);
    }
    match action {
        "dictation_app" => {
            if st.recorder.is_some() { return false; }
            let Some(name) = val.get_str("app").and_then(valid_app) else { return false; };
            let same = st.dictation_app == name;
            let double = val.get_bool("double_tap").unwrap_or(false);
            let Some(locked) = next_lock(st.app_locked, same, double) else { return false; };
            if !same {
                if fs::write(DICTATION_APP, name).is_err() { return false; }
                st.send_id.clear();
                st.draft_phase = DraftPhase::Idle;
                st.dictation_app = name.to_owned();
            }
            st.app_locked = locked;
            true
        }
        "select_mouse" => {
            if st.app_locked { return false; }
            let Some(enabled) = val.get_bool("enabled") else { return false; };
            if st.recorder.is_some() || st.volup_held || st.voldown_held || st.mouse_active {
                return false;
            }
            match set_mouse_enabled(MOUSE_FLAG, enabled) {
                Ok(()) => {
                    st.send_id.clear();
                    st.draft_phase = DraftPhase::Idle;
                    st.mouse_enabled = enabled;
                    eprintln!("[input] mouse_enabled={}", enabled);
                    true
                }
                Err(e) => {
                    eprintln!("[input] Cannot toggle mouse: {}", e);
                    false
                }
            }
        }
        "toggle_mode" => {
            if st.recorder.is_none() {
                toggle_wand_mode(st, bridge);
                return true;
            }
            false
        }
        "set_mode" => {
            if let Some(m_str) = val.get_str("mode") {
                if let Some(m) = WandMode::from_str(m_str) {
                    if st.mode != m && st.recorder.is_none() {
                        st.mode = m;
                        send_mode_change(st, bridge);
                        return true;
                    }
                }
            }
            false
        }
        "ptt_down" => {
            if st.approval.is_none() {
                if let Some(m_str) = val.get_str("mode") {
                    if let Some(m) = WandMode::from_str(m_str) {
                        if st.mode != m {
                            st.mode = m;
                            send_mode_change(st, bridge);
                        }
                    }
                }
                return start_ptt(
                    st,
                    PttSource::Touch,
                    app_tx,
                    bridge,
                    recording_active,
                );
            }
            false
        }
        "ptt_up" => {
            if st.ptt_source == Some(PttSource::Touch) {
                return stop_ptt_and_send(st, bridge);
            }
            false
        }
        "speak_status" | "pet_tap" => {
            // Silent by design (#93): never announce quota or tutorials on accidental touch
            false
        }
        "send_queued_now" => {
            let mut msg = JsonBuilder::new();
            msg.str("type", "send_queued_now");
            bridge.send_json_line(&msg.finish());
            st.queued_text.clear();
            st.focus_text = "已触发立即插队发送".to_string();
            true
        }
        "delete_queued_msg" => {
            let mut msg = JsonBuilder::new();
            msg.str("type", "delete_queued_msg");
            bridge.send_json_line(&msg.finish());
            st.queued_text.clear();
            st.focus_text = "已删除排队消息".to_string();
            true
        }
        "set_brightness" => {
            if let Some(raw_pct) = val.get_f64("pct") {
                let pct = (raw_pct.round() as i32).clamp(20, 100) as u8;
                st.brightness_pct = pct;
                st.screen_brightness = brightness_pct_to_raw(pct);
                st.set_screen_power(true);
                save_brightness_pct_to_disk(pct);
                return true;
            }
            false
        }
        "set_volume" => {
            if let Some(raw_vol) = val.get_f64("volume") {
                let vol = (raw_vol.round() as i32).clamp(0, 100) as u8;
                st.volume = vol;
                player.set_volume(vol);
                save_volume_to_disk(vol);
                sync_alsa_mixer_best_effort(vol);
                let mut msg = JsonBuilder::new();
                msg.str("type", "volume_change").i64("volume", vol as i64);
                bridge.send_json_line(&msg.finish());
                return true;
            }
            false
        }
        "set_notify_settings" => {
            let mut preview: Option<ChimeKind> = None;
            if let Some(nc) = val.get_str("notify_on_complete") {
                let norm = normalize_notify_mode(nc, &st.notify_on_complete);
                if norm == "chime" && st.notify_on_complete != "chime" {
                    preview = Some(ChimeKind::ConfirmAllow);
                }
                st.notify_on_complete = norm;
            }
            if let Some(na) = val.get_str("notify_on_approval") {
                let norm = normalize_notify_mode(na, &st.notify_on_approval);
                if norm == "chime" && st.notify_on_approval != "chime" {
                    preview = Some(ChimeKind::ApprovalAlert);
                }
                st.notify_on_approval = norm;
            }
            let mut msg = JsonBuilder::new();
            msg.str("type", "notify_settings")
                .str("notify_on_complete", &st.notify_on_complete)
                .str("notify_on_approval", &st.notify_on_approval);
            bridge.send_json_line(&msg.finish());
            if let Some(kind) = preview {
                player.chime(kind);
            }
            true
        }
        "wifi_reconnect" => {
            st.focus_text = "正在重连 Wi-Fi...".to_string();
            trigger_wifi_reconnect_async();
            true
        }
        "wifi_scan" => {
            net_tools::spawn_wifi_scan(ws_hub.clone(), strip_unsupported_glyphs);
            false
        }
        "wifi_connect" => {
            let ssid = val.get_str("ssid").unwrap_or("").to_string();
            let password = val.get_str("password").unwrap_or("").to_string();
            let net_id = val.get_i64("net_id").unwrap_or(-1) as i32;
            if !ssid.is_empty() || net_id >= 0 {
                net_tools::spawn_wifi_connect(
                    ws_hub.clone(),
                    ssid,
                    password,
                    net_id,
                    strip_unsupported_glyphs,
                );
            }
            false
        }
        "connection_mode" => {
            let mode=val.get_str("mode").unwrap_or("");
            if st.mic_streaming || st.recorder.is_some() || !bridge.set_policy(mode) {return false;}
            st.connection_mode=mode.to_string();
            if mode=="wifi" {st.wifi_power.wake(0);}
            if mode!="wifi" && !st.bt_enabled {
                st.bt_enabled=true;
                set_bt_discoverable_async(true);
            }
            let mut msg=JsonBuilder::new();
            msg.str("type","connection_mode").str("mode",mode);
            bridge.send_json_line(&msg.finish());
            true
        }
        "bt_toggle" => {
            let next = val.get_bool("enabled").unwrap_or(!st.bt_enabled);
            if st.mic_streaming {return false;}
            if !next && bridge.set_policy("wifi") {st.connection_mode="wifi".into();}
            if next && bridge.set_policy("auto") {st.connection_mode="auto".into();}
            st.bt_enabled = next;
            set_bt_discoverable_async(next);
            true
        }
        "bt_scan" => {
            net_tools::spawn_bt_scan(ws_hub.clone(), strip_unsupported_glyphs);
            false
        }
        "bt_connect_device" => {
            let mac = val.get_str("mac").unwrap_or("").to_string();
            let name = val.get_str("name").unwrap_or("").to_string();
            if !mac.is_empty() {
                if !bt_agent.pair_device(mac.clone(), name.clone()) {
                    net_tools::spawn_bt_connect(
                        ws_hub.clone(),
                        mac,
                        name,
                        strip_unsupported_glyphs,
                    );
                }
            }
            false
        }
        "switch_conversation" => {
            let id = val.get_str("id").unwrap_or("");
            let title = val.get_str("title").unwrap_or("");
            let mut msg = JsonBuilder::with_capacity(160);
            msg.str("type", "switch_conversation")
                .str("id", id)
                .str("title", title);
            bridge.send_json_line(&msg.finish());
            let clean_title = strip_unsupported_glyphs(title);
            if !clean_title.is_empty() {
                st.conversation_title = clean_title;
            }
            st.focus_text = "正在切换对话...".to_string();
            true
        }
        "refresh_conversations" => {
            let mut msg = JsonBuilder::new();
            msg.str("type", "refresh_conversations");
            bridge.send_json_line(&msg.finish());
            false
        }
        "poweroff" => {
            trigger_safe_poweroff(st, stream_stop);
        }
        "approval_reply" => {
            let decision = val.get_str("decision").unwrap_or("deny");
            let id_opt = val.get_str("id");
            submit_approval_decision(st, id_opt, decision, bridge);
            true
        }
        "switch_stock" => {
            trigger_switch_to_stock_os(st, ws_hub, stream_stop);
        }
        _ => false,
    }
}

fn cancel_ptt(st: &mut DaemonState) {
    st.mic_streaming = false;
    if let Some(rec) = st.recorder.take() {
        let _ = rec.stop();
    }
    st.ptt_source = None;
    st.rms_level = 0.0;
    st.rec_ms = 0;
}

fn start_ptt(
    st: &mut DaemonState,
    source: PttSource,
    app_tx: &Sender<AppEvent>,
    bridge: &HostBridge,
    recording_active: &Arc<AtomicBool>,
) -> bool {
    if st.recorder.is_some() {
        return false;
    }

    let (rms_tx, rms_rx) = mpsc::channel::<(f32, u64)>();
    let tx = app_tx.clone();
    thread::spawn(move || {
        while let Ok((rms, ms)) = rms_rx.recv() {
            if tx.send(AppEvent::RmsTick(rms, ms)).is_err() {
                break;
            }
        }
    });

    match PttRecorder::start(recording_active.clone(), rms_tx, None) {
        Ok(rec) => {
            st.recorder = Some(rec);
            st.ptt_source = Some(source);
            st.rms_level = 0.08;
            st.rec_ms = 0;

            let mut msg = JsonBuilder::new();
            msg.str("type", "ptt_start").str("mode", st.mode.as_str());
            bridge.send_json_line(&msg.finish());
            true
        }
        Err(e) => {
            eprintln!("[audio] Failed to start PTT recording: {}", e);
            st.focus_text = format!("麦克风启动失败: {}", e);
            true
        }
    }
}

/// Host UDP port for wireless mic PCM stream (host-bridge mic_relay).
const MIC_UDP_PORT: u16 = 8770;

fn start_mic(
    st: &mut DaemonState,
    source: PttSource,
    app_tx: &Sender<AppEvent>,
    bridge: &HostBridge,
    recording_active: &Arc<AtomicBool>,
) -> bool {
    if st.recorder.is_some() {
        return false;
    }
    if !matches!(st.transport_kind.as_str(),"wifi"|"bt") {
        st.focus_text = "请先连接蓝牙或 Wi-Fi".to_string();
        return true;
    };

    let (rms_tx, rms_rx) = mpsc::channel::<(f32, u64)>();
    let tx = app_tx.clone();
    thread::spawn(move || {
        while let Ok((rms, ms)) = rms_rx.recv() {
            if tx.send(AppEvent::RmsTick(rms, ms)).is_err() {
                break;
            }
        }
    });

    let socket = if st.transport_kind=="bt" {
        audio::MicLink::Bluetooth(bridge.clone(),st.active_session_id)
    } else { audio::MicLink::Wifi(match bridge.mic_socket(st.active_session_id, MIC_UDP_PORT) {
        Ok(socket) => socket,
        Err(err) => {
            eprintln!("[mic] cannot open wireless mic socket: {err}");
            st.focus_text = "麦克风启动失败，请重连 Wi-Fi".to_string();
            return true;
        }
    }) };
    // Tell the host first so it can arm the virtual mic and press the app's dictation hotkey.
    let mut msg = JsonBuilder::new();
    static NEXT_RECORDING: std::sync::atomic::AtomicU64 = std::sync::atomic::AtomicU64::new(1);
    let recording = NEXT_RECORDING.fetch_add(1, Ordering::Relaxed).to_string();
    let Some(key) = bridge.mic_key(st.active_session_id, &recording) else { return false; };
    msg.str("type", "mic_start").str("app", &st.dictation_app).str("recording_id", &recording);
    if !bridge.send_for(st.active_session_id,&msg.finish()) {
        st.focus_text = "无线话筒连接已断开".to_string();
        return true;
    }

    match PttRecorder::start(recording_active.clone(), rms_tx, Some((socket,key))) {
        Ok(rec) => {
            st.recorder = Some(rec);
            st.ptt_source = Some(source);
            st.mic_streaming = true;
            st.rms_level = 0.08;
            st.rec_ms = 0;
            st.focus_text = if matches!(st.dictation_app.as_str(), "skydive" | "antigravity") {
                "正在收音，按音量−结束"
            } else { "正在收音，松开结束" }.to_string();
            true
        }
        Err(e) => {
            eprintln!("[mic] Failed to start wireless mic: {}", e);
            let mut end = JsonBuilder::new();
            end.str("type", "mic_end");
            bridge.send_json_line(&end.finish());
            st.focus_text = format!("麦克风启动失败: {}", e);
            true
        }
    }
}

fn stop_mic(st: &mut DaemonState, bridge: &HostBridge) -> bool {
    let Some(rec) = st.recorder.take() else {
        st.mic_streaming = false;
        return false;
    };
    let _ = rec.stop(); // audio was already streamed live; drop the local WAV
    st.ptt_source = None;
    st.mic_streaming = false;
    st.rms_level = 0.0;
    st.rec_ms = 0;
    let mut msg = JsonBuilder::new();
    msg.str("type", "mic_end");
    if !st.send_id.is_empty() { msg.str("send_id", &st.send_id); }
    if !bridge.send_json_line(&msg.finish()) {
        st.send_id.clear();
        st.draft_phase = DraftPhase::Idle;
    }
    st.focus_text = "无线话筒已结束".to_string();
    true
}

fn stop_ptt_and_send(st: &mut DaemonState, bridge: &HostBridge) -> bool {
    let Some(rec) = st.recorder.take() else {
        return false;
    };
    st.ptt_source = None;
    st.rms_level = 0.0;
    let recorded_ms = st.rec_ms;
    st.rec_ms = 0;

    match rec.stop() {
        Some(wav_bytes) => {
            let b64 = base64_encode(&wav_bytes);
            let mut msg = JsonBuilder::with_capacity(128 + b64.len());
            msg.str("type", "ptt_audio")
                .str("mode", st.mode.as_str())
                .str("format", "wav_s16le_16k")
                .str("audio_b64", &b64);

            if bridge.send_json_line(&msg.finish()) {
                st.agent_status = "running".to_string();
                let tag = match st.mode {
                    WandMode::CodeInput => "写码听写",
                    WandMode::AgentChat => "Agent对话",
                };
                st.focus_text = format!(
                    "{} {:.1}s 已发送，等待响应...",
                    tag,
                    (recorded_ms.max(200) as f32) / 1000.0
                );
            } else {
                st.focus_text = "电脑尚未连接，语音未能发送".to_string();
            }
        }
        None => {
            st.focus_text = "按住音量+写代码，按住音量-与小反对话".to_string();
        }
    }
    true
}

fn toggle_wand_mode(st: &mut DaemonState, bridge: &HostBridge) {
    st.mode = st.mode.toggle();
    send_mode_change(st, bridge);
}

fn send_mode_change(st: &DaemonState, bridge: &HostBridge) {
    let mut msg = JsonBuilder::new();
    msg.str("type", "mode_change").str("mode", st.mode.as_str());
    bridge.send_json_line(&msg.finish());
}

fn submit_approval_decision(
    st: &mut DaemonState,
    explicit_id: Option<&str>,
    decision: &str,
    bridge: &HostBridge,
) {
    let normalized = if decision == "allow" { "allow" } else { "deny" };
    let id = explicit_id
        .map(|s| s.to_string())
        .or_else(|| st.approval.as_ref().map(|a| a.id.clone()))
        .unwrap_or_default();

    st.approval = None;

    if !id.is_empty() {
        let mut reply = JsonBuilder::new();
        reply
            .str("type", "approval_reply")
            .str("id", &id)
            .str("decision", normalized);
        bridge.send_json_line(&reply.finish());
    }

    if normalized == "allow" {
        st.focus_text = "已在魔棒触控屏批准命令执行".to_string();
    } else {
        st.focus_text = "已在魔棒触控屏拒绝命令执行".to_string();
    }
}

fn trigger_switch_to_stock_os(
    st: &mut DaemonState,
    ws_hub: &WsHub,
    stream_stop: &Arc<AtomicBool>,
) -> ! {
    st.wifi_power.wake(0);
    eprintln!("[vibewandd] Switching to Stock Sogou Dicpen OS...");
    stream_stop.store(true, Ordering::Relaxed);
    cancel_ptt(st);
    set_backlight(true, st.screen_brightness);
    let _ = fs::write(SWITCH_STOCK_FLAG, b"1\n");

    let mut msg = JsonBuilder::new();
    msg.str("type", "switching_stock");
    ws_hub.broadcast_ephemeral(&msg.finish());

    let _ = Command::new("killall").args(["-q", "aplay"]).status();
    let _ = Command::new("killall").arg("qmlscene").status();
    std::process::exit(42);
}

fn trigger_safe_poweroff(st: &mut DaemonState, stream_stop: &Arc<AtomicBool>) -> ! {
    eprintln!("[vibewandd] Safe poweroff requested...");
    stream_stop.store(true, Ordering::Relaxed);
    cancel_ptt(st);
    let _ = Command::new("killall")
        .args(["-q", "penmoused", "qmlscene"])
        .status();
    set_backlight(false, st.screen_brightness);
    let _ = Command::new("sync").status();
    let _ = Command::new("/sbin/poweroff").status();
    thread::sleep(Duration::from_millis(1500));
    let _ = Command::new("/sbin/poweroff").arg("-f").status();
    let _ = Command::new("poweroff").arg("-f").status();
    let _ = Command::new("/sbin/reboot").arg("-p").status();
    std::process::exit(0);
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn test_buttons_follow_mode_not_tip() {
        let mut st = DaemonState::new();
        for enabled in [false, true, false] {
            st.mouse_enabled = enabled;
            for contact in [false, true, false] {
                st.mouse_active = contact;
                assert_eq!(st.mouse_owns_buttons(), enabled);
            }
        }
    }

    #[test]
    fn test_pen_label() {
        let path = std::env::temp_dir().join(format!("wand-{}.txt", std::process::id()));
        for name in ["办公用笔一二三四", "ABCd1234", "小猫A1"] {
            save_label(&path, name).unwrap();
            assert_eq!(fs::read_to_string(&path).unwrap(), name);
        }
        for bad in ["一二三四五六七八九", "a\nb", "🐱", "<b>"] {
            assert!(save_label(&path, bad).is_err());
            assert_eq!(fs::read_to_string(&path).unwrap(), "小猫A1");
        }
        let mut st = DaemonState::new();
        st.pen_label = fs::read_to_string(&path).unwrap();
        let snap = JsonValue::parse(&st.to_hud_snapshot_json()).unwrap();
        assert_eq!(snap.get_str("pen_label"), Some("小猫A1"));
        save_label(&path, "").unwrap();
        assert_eq!(fs::read_to_string(&path).unwrap(), "");
        fs::remove_file(path).unwrap();
    }

    #[test]
    fn test_deep_sleep_idle_guards() {
        let mut st = DaemonState::new();
        st.charging = false;
        let due = st.last_activity + Duration::from_secs(300);
        assert!(!st.deep_sleep_due(due));
        st.screen_on = false;
        assert!(!st.deep_sleep_due(due - Duration::from_millis(1)));
        assert!(st.deep_sleep_due(due));
        for field in ["charging", "tip", "mouse", "up", "down", "mic", "tts"] {
            st.charging = field == "charging";
            st.tip_held = field == "tip";
            st.mouse_active = field == "mouse";
            st.volup_held = field == "up";
            st.voldown_held = field == "down";
            st.mic_streaming = field == "mic";
            st.tts_speaking = field == "tts";
            assert!(!st.deep_sleep_due(due), "{field}");
        }
        st.tts_speaking = false;
        st.power_down_at = Some(due);
        assert!(!st.deep_sleep_due(due));
        st.power_down_at = None;
        st.last_resume = Some(due);
        assert!(st.just_resumed(due));
        assert!(!st.just_resumed(due + Duration::from_secs(2)));
        assert!(!st.deep_sleep_due(due + Duration::from_secs(29)));
        assert!(st.deep_sleep_due(due + Duration::from_secs(30)));
        st.last_activity = due;
        assert!(!st.deep_sleep_due(due + Duration::from_secs(299)));
    }

    #[test]
    fn test_screen_idle_timeout() {
        let mut st = DaemonState::new();
        let t = st.last_activity;
        assert_eq!(st.maintenance_interval(), Duration::from_millis(100));
        assert!(!st.idle_timeout_due(t + Duration::from_millis(29_999)));
        let due = t + Duration::from_secs(30);
        assert!(st.idle_timeout_due(due));
        st.mouse_active = true;
        assert!(!st.idle_timeout_due(due));
        st.mouse_active = false;
        st.volup_held = true;
        assert!(!st.idle_timeout_due(due));
        st.volup_held = false;
        st.last_activity = due;
        assert!(!st.idle_timeout_due(due));
        st.screen_on = false;
        assert!(!st.idle_timeout_due(due + Duration::from_secs(31)));
        assert_eq!(st.maintenance_interval(), Duration::from_secs(1));
        st.power_down_at = Some(due);
        assert_eq!(st.maintenance_interval(), Duration::from_millis(100));
    }

    #[test]
    fn quick_second_minus_queues_once() {
        let mut phase = DraftPhase::Stopping;
        assert!(phase.accepts_press());
        assert!(!phase.press());
        assert!(!phase.accepts_press());
        assert!(!phase.press());
        assert!(phase.confirm(true));
        phase = DraftPhase::Sending;
        assert!(!phase.accepts_press());
        assert!(!phase.confirm(false));
        assert_eq!(phase, DraftPhase::Idle);
    }

    #[test]
    fn stop_alone_never_sends_and_failed_stop_discards_press() {
        let mut phase = DraftPhase::Stopping;
        assert!(!phase.confirm(true));
        assert!(phase.press());
        phase = DraftPhase::Stopping;
        assert!(!phase.press());
        assert!(!phase.confirm(false));
        assert!(!phase.accepts_press());
        assert!(!phase.press());
    }

    #[test]
    fn split_recording_buttons() {
        use MicEdge::*;
        for app in ["skydive", "antigravity"] {
            assert_eq!(mic_edge(app,KEY_VOLUMEUP,true,false,false), Start);
            assert_eq!(mic_edge(app,KEY_VOLUMEUP,false,true,false), Ignore);
            assert_eq!(mic_edge(app,KEY_VOLUMEUP,true,true,false), Ignore);
            assert_eq!(mic_edge(app,KEY_VOLUMEDOWN,true,true,false), Stop);
            assert_eq!(mic_edge(app,KEY_VOLUMEDOWN,false,false,true), Ignore);
            assert_eq!(mic_edge(app,KEY_VOLUMEDOWN,true,false,false), Ignore);
            assert_eq!(mic_edge(app,KEY_VOLUMEDOWN,true,false,true),
                       if app == "antigravity" { Send } else { Ignore });
        }
        for app in ["chatgpt","gemini"] {
            assert_eq!(mic_edge(app,KEY_VOLUMEUP,true,false,false), Start);
            assert_eq!(mic_edge(app,KEY_VOLUMEUP,false,true,false), Stop);
        }
    }

    #[test]
    fn app_lock_transitions() {
        assert_eq!(next_lock(false,false,false), Some(false));
        assert_eq!(next_lock(false,true,true), Some(true));
        assert_eq!(next_lock(true,false,false), None);
        assert_eq!(next_lock(true,false,true), Some(true));
        assert_eq!(next_lock(true,true,true), Some(false));
    }

    #[test]
    fn test_dictation_targets() {
        for key in ["chatgpt", "gemini", "antigravity", "skydive"] {
            assert_eq!(valid_app(key), Some(key));
        }
        assert_eq!(valid_app(""), None);
        assert_eq!(valid_app("other"), None);
    }

    #[test]
    fn test_mouse_flag() {
        let path = std::env::temp_dir().join(format!("wand-mode-{}", std::process::id()));
        let flag = path.to_str().unwrap();
        for enabled in [false, true, true, false, false] {
            set_mouse_enabled(flag, enabled).unwrap();
            assert_eq!(path.is_dir(), enabled);
        }
    }

    #[test]
    fn test_key_bindings_parse_nested_and_flat() {
        let mut kb = KeyBindings::default();
        assert_eq!(kb.vol_up, "ptt_code_input");
        assert_eq!(kb.vol_down, "ptt_agent_chat");
        assert_eq!(kb.power, "");

        let nested = JsonValue::parse(
            r#"{"type":"key_bindings","bindings":{"default_mode":{"vol_up":"hotkey:Ctrl+S","vol_down":{"action":"speak_status","label":"播报"},"power":"hotkey:Enter"}}}"#,
        )
        .unwrap();
        assert!(kb.apply_from_json(&nested));
        assert_eq!(kb.vol_up, "hotkey:Ctrl+S");
        assert_eq!(kb.vol_down, "speak_status");
        assert_eq!(kb.power, "hotkey:Enter");

        let flat = JsonValue::parse(
            r#"{"type":"key_bindings","default_mode":{"volume_up":"ptt_code_input","volume_down":"ptt_agent_chat","power_key":""}}"#,
        )
        .unwrap();
        assert!(kb.apply_from_json(&flat));
        assert_eq!(kb.vol_up, "ptt_code_input");
        assert_eq!(kb.vol_down, "ptt_agent_chat");
        assert_eq!(kb.power, "");
    }

    #[test]
    fn test_strip_unsupported_glyphs() {
        assert_eq!(
            strip_unsupported_glyphs("⚠ 🎙 🖱 ✦ ⚡ ⌨ ✓ ✕ 你好 · Vibe 100% + - >▽<"),
            "你好 · Vibe 100% + - ><"
        );
        assert_eq!(
            strip_unsupported_glyphs("  🚀  正在执行：git push --force\n下一行 "),
            "正在执行：git push --force 下一行"
        );
    }

    #[test]
    fn test_approval_audio_action_modes() {
        let explicit_speak =
            JsonValue::parse(r#"{"type":"approval_request","speak":"请审批","chime":""}"#).unwrap();
        assert_eq!(
            approval_audio_action(&explicit_speak),
            ApprovalAudio::Speak("请审批".to_string())
        );

        let chime_only =
            JsonValue::parse(r#"{"type":"approval_request","speak":"","chime":"approval"}"#)
                .unwrap();
        assert_eq!(approval_audio_action(&chime_only), ApprovalAudio::Chime);

        // Explicit empty speak & chime => silent (host plays play_wav or off mode)
        let silent =
            JsonValue::parse(r#"{"type":"approval_request","speak":"","chime":""}"#).unwrap();
        assert_eq!(approval_audio_action(&silent), ApprovalAudio::Silent);

        let explicit_empty_speak_only =
            JsonValue::parse(r#"{"type":"approval_request","speak":""}"#).unwrap();
        assert_eq!(
            approval_audio_action(&explicit_empty_speak_only),
            ApprovalAudio::Silent
        );

        // Both keys completely absent => fallback "请审批"
        let missing = JsonValue::parse(r#"{"type":"approval_request","id":"a1"}"#).unwrap();
        assert_eq!(
            approval_audio_action(&missing),
            ApprovalAudio::Speak("请审批".to_string())
        );
    }

    #[test]
    fn test_hud_snapshot_exports_clean_queued_text() {
        let mut st = DaemonState::new();
        st.queued_text = "🚀 帮我重构 auth.rs".to_string();
        st.conversation_title = "✨ 搜狗糖猫词典笔识别状态".to_string();
        let snap = JsonValue::parse(&st.to_hud_snapshot_json()).unwrap();
        assert_eq!(snap.get_str("queued_text"), Some("帮我重构 auth.rs"));
        assert_eq!(
            snap.get_str("conversation_title"),
            Some("搜狗糖猫词典笔识别状态")
        );

        st.queued_text.clear();
        st.conversation_title.clear();
        let snap2 = JsonValue::parse(&st.to_hud_snapshot_json()).unwrap();
        assert_eq!(snap2.get_str("queued_text"), Some(""));
        assert_eq!(snap2.get_str("conversation_title"), Some(""));
    }

    #[test]
    fn test_quota_groups_and_conversations_sanitized_json() {
        let mut st = DaemonState::new();
        let qg = JsonValue::parse(
            r#"[{"label":"⚡ Claude Opus 5.5","pct":92,"reset":"18:25"},{"label":"Gemini 4 Neon","pct":45,"reset":"17:47"}]"#,
        )
        .unwrap();
        let cv = JsonValue::parse(
            r#"[{"id":"c1","title":"🚀 魔棒调试","running":true,"active":true}]"#,
        )
        .unwrap();
        st.quota_groups_json = qg.to_sanitized_json(&strip_unsupported_glyphs);
        st.conversations_json = cv.to_sanitized_json(&strip_unsupported_glyphs);

        let snap = JsonValue::parse(&st.to_hud_snapshot_json()).unwrap();
        let qarr = snap.get_array("quota_groups").unwrap();
        assert_eq!(qarr.len(), 2);
        assert_eq!(qarr[0].get_str("label"), Some("Claude Opus 5.5"));
        assert_eq!(qarr[0].get_i64("pct"), Some(92));

        let carr = snap.get_array("conversations").unwrap();
        assert_eq!(carr.len(), 1);
        assert_eq!(carr[0].get_str("title"), Some("魔棒调试"));
        assert_eq!(carr[0].get_bool("running"), Some(true));
        assert_eq!(brightness_pct_to_raw(20), 51);
        assert_eq!(brightness_pct_to_raw(100), 255);
    }

    #[test]
    fn test_hud_snapshot_exports_screen_and_power_hold_state() {
        let mut st = DaemonState::new();
        let snap1 = JsonValue::parse(&st.to_hud_snapshot_json()).unwrap();
        assert_eq!(snap1.get_bool("screen_on"), Some(true));
        assert_eq!(snap1.get_i64("power_hold_stage"), Some(0));

        st.screen_on = false;
        st.power_hold_stage = 2;
        let snap2 = JsonValue::parse(&st.to_hud_snapshot_json()).unwrap();
        assert_eq!(snap2.get_bool("screen_on"), Some(false));
        assert_eq!(snap2.get_i64("power_hold_stage"), Some(2));
    }
}
