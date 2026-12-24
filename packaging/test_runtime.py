"""Start a private copy with no hardware actions and isolated test ports."""
import json, os, tempfile, subprocess, time, urllib.request
from pathlib import Path
res=Path('dist/VibeWand.app/Contents/Resources').resolve()
with tempfile.TemporaryDirectory() as td:
    work=Path(td)
    (work/'config.json').write_text(json.dumps(dict(mic_enabled=False,bt_enabled=False,auto_adb_reverse=False,mouse_enabled=False,sogou_revival_enabled=False,tcp_host='127.0.0.1',udp_host='127.0.0.1',mouse_udp_host='127.0.0.1')))
    env=dict(PATH='/usr/bin:/bin:/usr/sbin:/sbin',HOME=td,PYTHONHOME=str(res/'runtime'),VIBEWAND_DATA_DIR=td,PYTHONDONTWRITEBYTECODE='1',PYTHONNOUSERSITE='1')
    env["VIBEWAND_OWNER_PID"]=str(os.getpid())
    for action in ("request", "owner_exit"):
        proc=subprocess.Popen([res/'runtime/bin/WandBridge','-B','-s','-u',res/'start.py','--dry-run-input','--http-port','28765','--tcp-port','28766','--udp-port','28767','--mouse-port','28768'],cwd=td,env=env,stdin=subprocess.PIPE)
        try:
            for i in range(50):
                assert proc.poll() is None
                try:
                    with urllib.request.urlopen('http://127.0.0.1:28765/api/status',timeout=1) as r:
                        state=json.load(r)
                        assert state.get('ok') and 'wand_online' in state
                    print('Standalone status endpoint OK')
                    break
                except OSError:
                    time.sleep(.2)
            else: raise RuntimeError('service timeout')
            if action == "owner_exit":
                proc.stdin.close()
            else:
                proc.stdin.write(b"\x01")
                proc.stdin.flush()
            assert proc.wait(timeout=10) == 0, action
            print("Graceful idle exit OK:",action)
        finally:
            if proc.poll() is None:proc.terminate()
            proc.wait(timeout=10)
