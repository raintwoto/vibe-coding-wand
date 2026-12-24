# -*- coding: utf-8 -*-
"""
Wireless microphone relay (macOS).

The pen streams raw 16 kHz mono S16_LE PCM over UDP (default :8770) while the
"ptt_mic" key is held. Each packet is b"VWM2" + u32 LE sequence + PCM bytes + per-recording SHA256 HMAC.

On mic_start the relay:
  1. activates the selected application and verifies foreground ownership;
  2. switches the macOS default input device to the virtual device (BlackHole);
  3. starts playing the incoming PCM into that virtual device;
  4. presses the target app's dictation hotkey.

On mic_end it lets buffered audio drain, presses / releases the hotkey to stop
dictation, stops playback and restores the previous default input device.
"""

from __future__ import annotations

import ctypes
import hmac
import ctypes.util
import re
from pathlib import Path
import socket
import struct
import subprocess
import threading
import time
from typing import Any, Callable, Dict, List, Optional, Tuple

import numpy as np
from skydive_voice import set_voice

MAGIC = b"VWM2"
SRC_RATE = 16000
MIN_TOGGLE_AUDIO_BYTES = SRC_RATE * 2 * 180 // 1000
TOGGLE_GAP = 1.2

DEFAULT_MIC_TARGETS: Dict[str, Dict[str, Any]] = {
    "com.anthropic.claudefordesktop": {"name": "Claude", "hotkey": "", "mode": "toggle"},
    "com.openai.codex": {"name": "ChatGPT", "hotkey": "", "mode": "toggle"},
    "skydive": {"name": "Skydive", "hotkey": "cmd+d", "stop_hotkey": "shift+cmd+period", "mode": "toggle"},
    "com.google.antigravity": {"name": "Antigravity", "hotkey": "ctrl+m", "stop_hotkey": "ctrl+m", "mode": "toggle"},
    "com.google.GeminiMacOS": {"name": "Gemini", "hotkey": "cmd+d", "stop_hotkey": "cmd+d", "mode": "toggle"},
}


# ---------------------------------------------------------------------------
# CoreAudio default input switching (ctypes, no extra dependencies)
# ---------------------------------------------------------------------------

def _fourcc(code: str) -> int:
    return int.from_bytes(code.encode("ascii"), "big")


class _PropAddr(ctypes.Structure):
    _fields_ = [("mSelector", ctypes.c_uint32), ("mScope", ctypes.c_uint32), ("mElement", ctypes.c_uint32)]


_K_SYSTEM_OBJECT = 1
_K_DEVICES = _fourcc("dev#")
_K_DEFAULT_INPUT = _fourcc("dIn ")
_K_SCOPE_GLOBAL = _fourcc("glob")
_K_SCOPE_INPUT = _fourcc("inpt")
_K_NAME = _fourcc("lnam")
_K_STREAMS = _fourcc("stm#")


class CoreAudio:
    def __init__(self) -> None:
        self.ca = ctypes.cdll.LoadLibrary("/System/Library/Frameworks/CoreAudio.framework/CoreAudio")
        self.cf = ctypes.cdll.LoadLibrary("/System/Library/Frameworks/CoreFoundation.framework/CoreFoundation")
        p = ctypes.POINTER
        self.ca.AudioObjectGetPropertyDataSize.argtypes = [ctypes.c_uint32, p(_PropAddr), ctypes.c_uint32, ctypes.c_void_p, p(ctypes.c_uint32)]
        self.ca.AudioObjectGetPropertyData.argtypes = [ctypes.c_uint32, p(_PropAddr), ctypes.c_uint32, ctypes.c_void_p, p(ctypes.c_uint32), ctypes.c_void_p]
        self.ca.AudioObjectSetPropertyData.argtypes = [ctypes.c_uint32, p(_PropAddr), ctypes.c_uint32, ctypes.c_void_p, ctypes.c_uint32, ctypes.c_void_p]
        self.cf.CFStringGetCString.argtypes = [ctypes.c_void_p, ctypes.c_char_p, ctypes.c_long, ctypes.c_uint32]
        self.cf.CFStringGetCString.restype = ctypes.c_bool
        self.cf.CFRelease.argtypes = [ctypes.c_void_p]

    def _get_u32(self, obj: int, sel: int, scope: int = _K_SCOPE_GLOBAL) -> Optional[int]:
        addr = _PropAddr(sel, scope, 0)
        val = ctypes.c_uint32(0)
        size = ctypes.c_uint32(4)
        rc = self.ca.AudioObjectGetPropertyData(obj, ctypes.byref(addr), 0, None, ctypes.byref(size), ctypes.byref(val))
        return val.value if rc == 0 else None

    def devices(self) -> List[int]:
        addr = _PropAddr(_K_DEVICES, _K_SCOPE_GLOBAL, 0)
        size = ctypes.c_uint32(0)
        if self.ca.AudioObjectGetPropertyDataSize(_K_SYSTEM_OBJECT, ctypes.byref(addr), 0, None, ctypes.byref(size)) != 0:
            return []
        n = size.value // 4
        arr = (ctypes.c_uint32 * n)()
        if self.ca.AudioObjectGetPropertyData(_K_SYSTEM_OBJECT, ctypes.byref(addr), 0, None, ctypes.byref(size), arr) != 0:
            return []
        return list(arr)

    def name(self, dev: int) -> str:
        addr = _PropAddr(_K_NAME, _K_SCOPE_GLOBAL, 0)
        ref = ctypes.c_void_p(0)
        size = ctypes.c_uint32(ctypes.sizeof(ctypes.c_void_p))
        if self.ca.AudioObjectGetPropertyData(dev, ctypes.byref(addr), 0, None, ctypes.byref(size), ctypes.byref(ref)) != 0 or not ref.value:
            return ""
        buf = ctypes.create_string_buffer(512)
        ok = self.cf.CFStringGetCString(ref, buf, 512, 0x08000100)  # UTF-8
        self.cf.CFRelease(ref)
        return buf.value.decode("utf-8", "replace") if ok else ""

    def has_input(self, dev: int) -> bool:
        addr = _PropAddr(_K_STREAMS, _K_SCOPE_INPUT, 0)
        size = ctypes.c_uint32(0)
        rc = self.ca.AudioObjectGetPropertyDataSize(dev, ctypes.byref(addr), 0, None, ctypes.byref(size))
        return rc == 0 and size.value > 0

    def find_input(self, name_contains: str) -> Optional[int]:
        key = name_contains.lower()
        for d in self.devices():
            if key in self.name(d).lower() and self.has_input(d):
                return d
        return None

    def get_default_input(self) -> Optional[int]:
        return self._get_u32(_K_SYSTEM_OBJECT, _K_DEFAULT_INPUT)

    def set_default_input(self, dev: int) -> bool:
        addr = _PropAddr(_K_DEFAULT_INPUT, _K_SCOPE_GLOBAL, 0)
        val = ctypes.c_uint32(dev)
        return self.ca.AudioObjectSetPropertyData(_K_SYSTEM_OBJECT, ctypes.byref(addr), 0, None, 4, ctypes.byref(val)) == 0


# ---------------------------------------------------------------------------
# Synthetic hotkeys via Quartz CGEvent
# ---------------------------------------------------------------------------

# key name -> (virtual keycode, modifier flag mask if the key itself is a modifier)
_KEYS: Dict[str, Tuple[int, int]] = {
    "caps_lock": (57, 0x00010000), "capslock": (57, 0x00010000),
    "fn": (63, 0x00800000), "globe": (63, 0x00800000),
    "shift": (56, 0x00020000), "right_shift": (60, 0x00020000),
    "ctrl": (59, 0x00040000), "control": (59, 0x00040000), "right_ctrl": (62, 0x00040000),
    "option": (58, 0x00080000), "alt": (58, 0x00080000), "right_option": (61, 0x00080000), "right_alt": (61, 0x00080000),
    "cmd": (55, 0x00100000), "command": (55, 0x00100000), "right_cmd": (54, 0x00100000), "right_command": (54, 0x00100000),
    "space": (49, 0), "return": (36, 0), "enter": (36, 0), "tab": (48, 0), "escape": (53, 0), "esc": (53, 0),
    "f1": (122, 0), "f2": (120, 0), "f3": (99, 0), "f4": (118, 0), "f5": (96, 0), "f6": (97, 0),
    "f7": (98, 0), "f8": (100, 0), "f9": (101, 0), "f10": (109, 0), "f11": (103, 0), "f12": (111, 0),
    "period": (47, 0), ".": (47, 0), "comma": (43, 0), ",": (43, 0), "slash": (44, 0), "/": (44, 0),
    "semicolon": (41, 0), ";": (41, 0), "quote": (39, 0), "'": (39, 0),
}
for _ch, _code in zip("asdfhgzxcvbqweryt123465=97-80]ou[ip", [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 11, 12, 13, 14, 15, 16, 17, 18, 19, 20, 21, 22, 23, 24, 25, 26, 27, 28, 29, 30, 31, 32, 33, 34, 35]):
    _KEYS.setdefault(_ch, (_code, 0))
_KEYS.update({"l": (37, 0), "j": (38, 0), "k": (40, 0), "n": (45, 0), "m": (46, 0)})

_K_EVENT_FLAGS_CHANGED = 12


class Hotkey:
    def __init__(self) -> None:
        self.cg = ctypes.cdll.LoadLibrary("/System/Library/Frameworks/ApplicationServices.framework/ApplicationServices")
        self.cg.CGEventCreateKeyboardEvent.argtypes = [ctypes.c_void_p, ctypes.c_uint16, ctypes.c_bool]
        self.cg.CGEventCreateKeyboardEvent.restype = ctypes.c_void_p
        self.cg.CGEventSetFlags.argtypes = [ctypes.c_void_p, ctypes.c_uint64]
        self.cg.CGEventSetType.argtypes = [ctypes.c_void_p, ctypes.c_uint32]
        self.cg.CGEventPost.argtypes = [ctypes.c_uint32, ctypes.c_void_p]
        self.cg.CGEventPostToPid.argtypes = [ctypes.c_int, ctypes.c_void_p]
        self.cg.CGEventPostToPid.restype = None
        self.cg.CFRelease.argtypes = [ctypes.c_void_p]
        self.cg.AXIsProcessTrusted.restype = ctypes.c_bool

    def trusted(self) -> bool:
        try:
            self.cg.CGPreflightPostEventAccess.restype = ctypes.c_bool
            return bool(self.cg.CGPreflightPostEventAccess())
        except AttributeError:
            return bool(self.cg.AXIsProcessTrusted())
        except Exception:
            return False

    def prompt_accessibility(self) -> None:
        cf = ctypes.CDLL("/System/Library/Frameworks/CoreFoundation.framework/CoreFoundation")
        ptr = ctypes.c_void_p
        key = ptr.in_dll(self.cg, "kAXTrustedCheckOptionPrompt")
        yes = ptr.in_dll(cf, "kCFBooleanTrue")
        cf.CFDictionaryCreate.argtypes = [ptr, ptr, ptr, ctypes.c_long, ptr, ptr]
        cf.CFDictionaryCreate.restype = ptr
        options = cf.CFDictionaryCreate(None, ctypes.byref(key), ctypes.byref(yes), 1, None, None)
        if options:
            try:
                self.cg.AXIsProcessTrustedWithOptions.argtypes = [ptr]
                self.cg.AXIsProcessTrustedWithOptions.restype = ctypes.c_bool
                self.cg.AXIsProcessTrustedWithOptions(options)
                print("[mic] Requested macOS Accessibility prompt", flush=True)
            finally:
                self.cg.CFRelease(options)

    @staticmethod
    def parse(combo: str) -> List[Tuple[int, int]]:
        keys: List[Tuple[int, int]] = []
        for part in [p.strip().lower() for p in combo.replace(" ", "").split("+") if p.strip()]:
            if part not in _KEYS:
                raise ValueError(f"unknown key '{part}' in hotkey '{combo}'")
            keys.append(_KEYS[part])
        if not keys:
            raise ValueError("empty hotkey")
        return keys

    def _post(self, code: int, down: bool, flags: int, as_modifier: bool) -> None:
        ev = self.cg.CGEventCreateKeyboardEvent(None, code, down)
        if not ev:
            return
        if as_modifier:
            self.cg.CGEventSetType(ev, _K_EVENT_FLAGS_CHANGED)
        self.cg.CGEventSetFlags(ev, flags)
        self.cg.CGEventPost(0, ev)  # kCGHIDEventTap
        self.cg.CFRelease(ev)

    def down(self, combo: str) -> None:
        keys = self.parse(combo)
        flags = 0
        for code, mask in keys:
            if mask:
                flags |= mask
                self._post(code, True, flags, True)
            else:
                self._post(code, True, flags, False)

    def up(self, combo: str) -> None:
        keys = self.parse(combo)
        flags = 0
        for code, mask in keys:
            flags |= mask
        for code, mask in reversed(keys):
            if mask:
                flags &= ~mask
                self._post(code, False, flags, True)
            else:
                self._post(code, False, flags, False)

    def tap_skydive(self, combo: str, pid: int) -> None:
        # A floating panel may yield focus between key down and key up.
        # Address both events to the same process, never to the global HID tap.
        keys = self.parse(combo)
        if not pid or keys[-1][1] or any(not mask for _, mask in keys[:-1]):
            raise RuntimeError("Skydive 快捷键无效")
        flags = 0
        for _, mask in keys[:-1]:
            flags |= mask
        events = []
        try:
            for down in (True, False):
                event = self.cg.CGEventCreateKeyboardEvent(None, keys[-1][0], down)
                if not event:
                    raise RuntimeError("无法创建 Skydive 按键")
                events.append(event)
                self.cg.CGEventSetFlags(event, flags)
            if front_skydive_pid() != pid:
                raise RuntimeError("Skydive 已失去焦点，请重试")
            self.cg.CGEventPostToPid(pid, events[0])
            time.sleep(0.05)
            self.cg.CGEventPostToPid(pid, events[1])
        finally:
            for event in events:
                self.cg.CFRelease(event)

    def tap(self, combo: str) -> None:
        # Send the dictation shortcut as a single chord. Standalone flagsChanged
        # events can put the composer into keyboard-focus mode before the shortcut arrives.
        keys = self.parse(combo)
        if (len(keys) == 3 and keys[-1] in (_KEYS["d"], _KEYS["period"])
                and set(keys[:2]) == {_KEYS["shift"], _KEYS["cmd"]}):
            flags = keys[0][1] | keys[1][1]
            self._post(keys[-1][0], True, flags, False)
            self._post(keys[-1][0], False, flags, False)
            return
        self.down(combo)
        time.sleep(0.05)
        self.up(combo)


PROFILES = {"chatgpt": "com.openai.codex", "gemini": "com.google.GeminiMacOS",
            "antigravity": "com.google.antigravity", "skydive": "skydive"}


SKYDIVE = "com.openai.sky.dive"


def front_skydive_pid() -> Optional[int]:
    # Skydive can have only nonstandard floating panels. Do not require
    # a normal layer-zero window or rely on a partial match of the app name.
    try:
        asn = subprocess.check_output(["/usr/bin/lsappinfo", "front"], text=True, timeout=1).strip()
        if not asn:
            return None
        out = subprocess.check_output(["/usr/bin/lsappinfo", "info", "-only", "bundleid",
                                       "-only", "pid", "-only", "executablepath", asn],
                                      text=True, timeout=1)
    except (OSError, subprocess.SubprocessError):
        return None
    if '(in front)' not in out or f'bundleID="{SKYDIVE}"' not in out:
        return None
    if not re.search(r'executable path="[^"]*/Skydive[.]app/Contents/MacOS/Skydive"', out):
        return None
    match = re.search(r'\bpid\s*=\s*([1-9][0-9]*)\b', out)
    return int(match[1]) if match else None


def lock_skydive_focus(expected=None, activate=True) -> int:
    # Retry only activation. A second Cmd+D could toggle the recording off.
    for attempt in range(2):
        pid = front_skydive_pid()
        if pid and expected and pid != expected:
            raise RuntimeError("Skydive 已重启，请检查录音状态")
        if pid:
            time.sleep(0.15)
            if front_skydive_pid() == pid:
                return pid
        if not activate or attempt:
            break
        activate_dictation_app("skydive")
    raise RuntimeError("请先切到 Skydive")


class ActivationError(RuntimeError):
    pass


def activate_dictation_app(app: str) -> str:
    if app not in PROFILES:
        raise RuntimeError("未知听写应用")
    target = SKYDIVE if app == "skydive" else PROFILES[app]
    front = front_bundle_id()
    # Only fall back to Gemini when Launch Services cannot open standalone Antigravity.
    for bundle in ([target, PROFILES["gemini"]] if app == "antigravity" else [target]):
        if front == bundle:
            return bundle
        command = ["/usr/bin/open", "-b", bundle]
        if app == "skydive":
            installed = Path.home() / ".codex/skydive/Skydive.app"
            if (installed / "Contents/MacOS/Skydive").is_file():
                command = ["/usr/bin/open", str(installed)]
        result = subprocess.run(command, capture_output=True, timeout=3)
        if result.returncode:
            continue
        for _ in range(40):
            time.sleep(0.06)
            if front_bundle_id() == bundle:
                time.sleep(0.1)
                if front_bundle_id() == bundle:
                    return bundle
        break
    raise ActivationError("无法激活 " + DEFAULT_MIC_TARGETS[PROFILES[app]]["name"])


def front_bundle_id() -> str:
    try:
        asn = subprocess.run(["lsappinfo", "front"], capture_output=True, text=True, timeout=1.5).stdout.strip()
        out = subprocess.run(["lsappinfo", "info", "-only", "bundleid", asn], capture_output=True, text=True, timeout=1.5).stdout
        if '"' in out:
            return out.split('"')[-2]
    except Exception:
        pass
    return ""


# ---------------------------------------------------------------------------
# Relay
# ---------------------------------------------------------------------------

class MicRelay:
    def __init__(self, config: Dict[str, Any], log: Callable[[str], None]) -> None:
        self.config = config
        self.log = log
        self._lock = threading.Lock()
        self._session = threading.RLock()
        self._retiring = False
        self._activation_errors = ()
        self._audio_ready = threading.Event()
        self._received_bytes = 0
        self._sky_pid = None
        self._toggle_app = ""
        self._toggle_next = {}
        self._peer = ""
        self._triggered = False
        self._timer = None
        self._last_rx = 0.0
        self._peak = 0
        self._played = 0
        self._buf = bytearray()  # 16 kHz mono S16_LE waiting to be played
        self._audio_key = b""
        self._active = False
        self._play_after = 0.0
        self._stream = None
        self._out_rate = 48000
        self._carry = np.empty(0, dtype=np.float32)
        self._out_channels = 2
        self._prev_input: Optional[int] = None
        self._target: Optional[Dict[str, Any]] = None
        self._target_id = ""
        self._last_seq: Optional[int] = None
        self._packets = 0
        self._sock: Optional[socket.socket] = None
        self._ca: Optional[CoreAudio] = None
        self._hk: Optional[Hotkey] = None
        self.last_error = ""

    # ---- config helpers -------------------------------------------------
    def targets(self) -> Dict[str, Dict[str, Any]]:
        merged = {k: dict(v) for k, v in DEFAULT_MIC_TARGETS.items()}
        user = self.config.get("mic_targets") or {}
        if isinstance(user, dict):
            for k, v in user.items():
                if isinstance(v, dict):
                    merged.setdefault(k, {}).update(v)
        return merged

    def retire_if_idle(self) -> bool:
        # Serialize with begin and end (including restoration of the input device).
        if not self._session.acquire(blocking=False):
            return False
        try:
            if self._active:
                return False
            self._retiring = True
            return True
        finally:
            self._session.release()

    def status(self) -> Dict[str, Any]:
        return {
            "active": self._active,
            "activation_failures": sum(t > time.monotonic() - 60 for t in self._activation_errors),
            "target": self._target_id,
            "packets": self._packets,
            "played_ms": self._played // 32,
            "peak": self._peak,
            "triggered": self._triggered,
            "device": str(self.config.get("mic_device", "BlackHole")),
            "accessibility_trusted": self._hk.trusted() if self._hk else None,
            "last_error": self.last_error,
            "targets": self.targets(),
        }

    # ---- lifecycle ------------------------------------------------------
    def start(self) -> None:
        try:
            self._ca = CoreAudio()
            self._hk = Hotkey()
            if any(t.get("hotkey") for t in self.targets().values()) and not self._hk.trusted():
                try:
                    self._hk.prompt_accessibility()
                except Exception as exc:
                    self.log(f"[mic] Accessibility prompt failed: {exc}")
        except Exception as exc:
            self.last_error = f"macOS audio/keyboard APIs unavailable: {exc}"
            self.log(f"[mic] {self.last_error}")
            return
        port = int(self.config.get("mic_udp_port", 8770) or 8770)
        sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        sock.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        sock.bind(("0.0.0.0", port))
        self._sock = sock
        threading.Thread(target=self._udp_loop, name="mic-udp", daemon=True).start()
        self.log(f"[mic] Wireless mic relay listening on UDP :{port}")

    def _udp_loop(self) -> None:
        assert self._sock is not None
        while True:
            try:
                data, addr = self._sock.recvfrom(4096)
            except OSError:
                return
            if len(data) < 42 or data[:4] != MAGIC or not self._active:
                continue
            seq = struct.unpack_from("<I", data, 4)[0]
            pcm = data[8:-32]
            if len(pcm) & 1:
                pcm = pcm[:-1]
            with self._lock:
                if not self._active or addr[0] != self._peer or not pcm:
                    continue
                if not self._audio_key or not hmac.compare_digest(
                    data[-32:], hmac.digest(self._audio_key, data[:-32], "sha256")
                ):
                    continue
                if len(self._buf) > SRC_RATE * 2 * 5:
                    continue
                self._last_rx = time.monotonic()
                self._peak = max(self._peak, int(np.abs(np.frombuffer(pcm, "<i2").astype(np.int32)).max()))
                if self._last_seq is not None and seq <= self._last_seq:
                    continue
                if self._last_seq is not None and seq != self._last_seq + 1:
                    gap = (seq - self._last_seq - 1) & 0xFFFFFFFF
                    if 0 < gap < 25:  # fill short losses with silence to keep timing
                        self._buf.extend(b"\x00" * len(pcm) * gap)
                self._last_seq = seq
                self._buf.extend(pcm)
                self._packets += 1
                # Count real, authenticated PCM only, not inserted gap padding.
                self._received_bytes += len(pcm)
                if self._received_bytes >= MIN_TOGGLE_AUDIO_BYTES and not self._audio_ready.is_set():
                    self._audio_ready.set()

    def _callback(self, outdata, frames, _time_info, _status) -> None:
        ratio = self._out_rate // SRC_RATE
        # CoreAudio may request e.g. 32 frames. Keep the remaining samples
        # from the final 3x expansion instead of accelerating each block.
        need_src = max(0, (frames - self._carry.size + ratio - 1) // ratio)
        chunk = b""
        if time.monotonic() >= self._play_after:
            with self._lock:
                take = min(len(self._buf), need_src * 2)
                chunk = bytes(self._buf[:take])
                del self._buf[:take]
                self._played += take
        src = np.frombuffer(chunk, dtype="<i2").astype(np.float32) / 32768.0 if chunk else np.zeros(0, np.float32)
        up = np.concatenate((self._carry, np.repeat(src, ratio)))
        self._carry = up[frames:].copy()
        up = up[:frames]
        if up.size < frames:
            up = np.concatenate([up, np.zeros(frames - up.size, np.float32)])
        gain = float(self.config.get("mic_gain", 1.0) or 1.0)
        if gain != 1.0:
            up = np.clip(up * gain, -1.0, 1.0)
        outdata[:] = np.repeat(up.reshape(-1, 1), self._out_channels, axis=1)

    def _open_stream(self) -> None:
        import sounddevice as sd

        want = str(self.config.get("mic_device", "BlackHole")).lower()
        idx = None
        for i, d in enumerate(sd.query_devices()):
            if want in d["name"].lower() and d["max_output_channels"] > 0:
                idx = i
                self._out_channels = min(2, int(d["max_output_channels"]))
                break
        if idx is None:
            raise RuntimeError(f"virtual audio device '{want}' not found (is BlackHole installed?)")
        self._out_rate = 48000
        self._stream = sd.OutputStream(
            device=idx, samplerate=self._out_rate, channels=self._out_channels,
            dtype="float32", latency="low", blocksize=480, callback=self._callback,
        )
        self._stream.start()

    def _wait_for_toggle(self):
        if self._toggle_app:
            remaining = self._toggle_next.get(self._toggle_app, 0.0) - time.monotonic()
            if remaining > 0:
                time.sleep(remaining)

    def _tap(self, key):
        self._hk.tap(key)
        if self._toggle_app:
            self._toggle_next[self._toggle_app] = time.monotonic() + TOGGLE_GAP

    def begin(self, peer: str = "127.0.0.1", app: str = "", audio_key: bytes = b"") -> Dict[str, Any]:
        with self._session:
            if self._retiring:
                return {"ok": False, "error": "服务恢复中，请稍后再试"}
            if self._active:
                return {"ok": self._peer == peer, "already": True}
            if not self._ca or not self._hk:
                return {"ok": False, "error": self.last_error or "relay not started"}
            self.last_error = ""
            with self._lock:
                self._buf.clear()
                self._received_bytes = 0
                self._audio_ready.clear()
                self._carry = np.empty(0, dtype=np.float32)
                self._last_seq = None
                self._packets = self._peak = self._played = 0
                self._peer = peer
                self._play_after = float("inf")
                self._last_rx = time.monotonic()
                self._audio_key = audio_key
                self._active = True
            try:
                self._sky_pid = None
                self._toggle_app = app if app in ("gemini", "antigravity", "skydive") else ""
                # The UDP thread is already capturing. An empty or accidental tap
                # must never toggle dictation or change the system input device.
                if self._toggle_app in ("gemini", "antigravity") and audio_key and not self._audio_ready.wait(0.65):
                    self.last_error = "请按住说话" if self._packets else "未收到词典笔音频"
                    self.log(f"[mic] {app} skipped packets={self._packets}")
                    self._close()
                    return {"ok": False, "triggered": False, "error": self.last_error}
                try:
                    self._target_id = activate_dictation_app(app) if app else front_bundle_id()
                except ActivationError:
                    self._activation_errors = (*self._activation_errors[-2:], time.monotonic())
                    raise
                if app:
                    self._activation_errors = ()
                if app == "chatgpt" and self._hk.trusted():
                    from draft_control import focus_chatgpt
                    # Keep dictation available even if the app is still rendering.
                    try:
                        if not focus_chatgpt():
                            self.log("[mic] ChatGPT composer not focused")
                    except Exception as exc:
                        self.log(f"[mic] ChatGPT focus failed: {exc}")
                if app == "antigravity" and self._target_id == PROFILES["antigravity"] and self._hk.trusted():
                    from draft_control import draft_status
                    try:
                        draft_status(target="antigravity", focus_only=True)
                    except Exception as exc:
                        self.log(f"[mic] Antigravity focus failed: {exc}")
                targets = self.targets()
                profile = PROFILES.get(app, self._target_id)
                self._target = targets.get(profile, {})
                key = str(self._target.get("hotkey") or "").strip()
                vdev = self._ca.find_input(str(self.config.get("mic_device", "BlackHole")))
                self._prev_input = self._ca.get_default_input()
                if vdev is None or not self._prev_input:
                    raise RuntimeError("未找到 BlackHole 或默认麦克风")
                self._virtual = vdev
                self._open_stream()
                if self._prev_input != vdev:
                    if not self._ca.set_default_input(vdev):
                        raise RuntimeError("无法切换到 BlackHole")
                    for _ in range(25):
                        time.sleep(0.02)
                        if self._ca.get_default_input() == vdev:
                            break
                    else:
                        raise RuntimeError("BlackHole 切换超时")
                self._wait_for_toggle()
                if not key:
                    self.last_error = "仅转发声音，前台应用未配置快捷键"
                elif not self._hk.trusted():
                    self.last_error = "仅转发声音，请允许无障碍权限"
                elif app == "skydive":
                    self._sky_pid = lock_skydive_focus()
                    pid = self._sky_pid
                    state = set_voice(pid, True, front_skydive_pid, lambda: self._hk.tap_skydive(key,pid))
                    self._triggered = True
                    self._toggle_next["skydive"] = time.monotonic() + TOGGLE_GAP
                    self.log(f"[mic] Skydive start {state} pid={self._sky_pid}")
                elif front_bundle_id() != self._target_id:
                    self.last_error = "前台应用已切换"
                else:
                    if self._target.get("mode") == "hold":
                        self._hk.down(key)
                    else:
                        self._tap(key)
                    self._triggered = True
                self._play_after = time.monotonic() + float(self.config.get("mic_preroll_ms", 500)) / 1000
                self._watch()
                self.log(f"[mic] start {self._target_id} {self.last_error}")
                return {"ok": True, "triggered": self._triggered, "warning": self.last_error}
            except Exception as exc:
                self.last_error = str(exc)
                self._close()
                return {"ok": False, "error": self.last_error}

    def _watch(self) -> None:
        with self._session:
            if not self._active:
                return
            if time.monotonic() - self._last_rx > 4:
                self.last_error = "无线音频超时"
                self.end()
                return
            self._timer = threading.Timer(1, self._watch)
            self._timer.daemon = True
            self._timer.start()

    def end(self, peer: str = "") -> Dict[str, Any]:
        with self._session:
            if not self._active or (peer and peer != self._peer):
                return {"ok": True, "already": True}
            try:
                time.sleep(0.08)  # allow the last UDP packets to overtake TCP mic_end
                deadline = time.monotonic() + 5
                while self._buf and time.monotonic() < deadline:
                    time.sleep(0.02)
                time.sleep(float(self.config.get("mic_tail_ms", 300)) / 1000)
                target = self._target or {}
                if self._triggered and self._hk:
                    self._wait_for_toggle()
                    if self._sky_pid:
                        pid = lock_skydive_focus(self._sky_pid, activate=bool(peer))
                        state = set_voice(pid, False, front_skydive_pid,
                                          lambda: self._hk.tap_skydive(target["stop_hotkey"],pid))
                        self._toggle_next["skydive"] = time.monotonic() + TOGGLE_GAP
                        self.log(f"[mic] Skydive stop {state} pid={pid}")
                    elif target.get("mode") == "hold":
                        self._hk.up(target["hotkey"])
                    elif peer and self._target_id == PROFILES["antigravity"]:
                        # A second physical press stops dictation, unlike an automatic disconnect.
                        activate_dictation_app("antigravity")
                        if front_bundle_id() != self._target_id:
                            raise RuntimeError("请手动停止听写")
                        self._tap(target["stop_hotkey"])
                    elif front_bundle_id() == self._target_id:
                        self._tap(target.get("stop_hotkey") or target["hotkey"])
                    else:
                        self.last_error = "应用已切换，请手动停止听写"
                    time.sleep(0.4)
                if not self._packets:
                    self.last_error = "未收到词典笔音频"
            except Exception as exc:
                self.last_error = str(exc)
            finally:
                self._close()
            self.log(f"[mic] end packets={self._packets} peak={self._peak} {self.last_error}")
            return {"ok": not self.last_error, "packets": self._packets, "error": self.last_error}

    def _close(self) -> None:
        self._active = self._triggered = False
        self._audio_key = b""
        if self._timer:
            self._timer.cancel()
            self._timer = None
        try:
            if self._stream is not None:
                self._stream.close()
        finally:
            self._stream = None
            if self._ca and self._prev_input and self._ca.get_default_input() == getattr(self, "_virtual", None):
                if not self._ca.set_default_input(self._prev_input):
                    self.last_error = "恢复原麦克风失败"
            self._prev_input = None
