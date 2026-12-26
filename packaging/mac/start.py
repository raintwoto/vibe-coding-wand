"""Entry point inside the signed app. Mutable state lives outside the bundle."""
import os
from pathlib import Path
import sys
import json

os.umask(0o077)
root = Path(__file__).resolve().parent
sys.path.insert(0, str(root / 'host-bridge'))
data = Path(os.environ['VIBEWAND_DATA_DIR'])
data.mkdir(parents=True, exist_ok=True)
os.chdir(data)
cfg = data / 'config.json'
if not cfg.exists():
    defaults = {
        "key_bindings": {"default_mode": {"vol_up": "ptt_mic", "vol_down": "hotkey:enter", "power": ""}},
        "mic_targets": {"com.openai.codex": {"name": "ChatGPT", "hotkey": "shift+cmd+d", "stop_hotkey": "esc", "mode": "toggle"}},
        "tts_mode": "host_edgetts", "auto_adb_reverse": False
    }
    cfg.write_text(json.dumps(defaults, indent=2))
import config
os.environ["VIBEWAND_NATIVE_DICTATION_ONLY"] = "1"
# Paths can change when the user moves the .app.
config.DEFAULT_CONFIG['adb_path'] = str(root / 'Pen' / 'adb')
if '--self-test' in sys.argv:
    import main, server, sounddevice, soundfile, ssl, numpy, draft_control
    c = config.ConfigManager()
    import pairing
    assert pairing.load() is None
    assert c.get("key_bindings")["default_mode"]["vol_up"] == "ptt_mic"
    assert c.get("mic_targets")["com.openai.codex"]["stop_hotkey"] == "esc"
    assert server.STATIC_INDEX_PATH.is_file()
    print("VibeWand runtime OK", sys.version, ssl.OPENSSL_VERSION)
else:
    from main import main
    main()
