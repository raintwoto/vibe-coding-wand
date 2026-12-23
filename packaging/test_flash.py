"""Exercise the compiled distribution against a disposable simulated TR205."""
import os, shutil, subprocess, tempfile
from pathlib import Path
with tempfile.TemporaryDirectory() as td:
    root = Path(td)
    kit = root/'USB Kit'
    shutil.copytree('dist/VibeWand.app/Contents/Resources/Pen',kit)
    home = root/'home'
    data = root/'userdata'
    pen = data/'vibewand'
    pen.mkdir(parents=True)
    home.mkdir()
    (pen/'config.json').write_text('user-settings')
    (pen/'Main.qml').write_text('previous')
    (pen/'.wand-pair').write_text('old-pair')
    (kit/'adb').write_text(r'''#!/bin/bash
set -eu
if [ "$1" = devices ]; then
  case "$MODE" in none) exit 0;; multi) echo "other device";; esac
  echo "tr205 device"; exit 0
fi
shift 2
case "$1" in
    get-state) echo device ;;
    push) cp "$2" "$ROOT$3"; if [ "$MODE" = corrupt ] && [ "$2" = payload/Main.qml ]; then echo bad > "$ROOT$3"; fi ;;
    shell)
        case "$2" in
            *WAND_COMPATIBLE*) if [ "$MODE" != wrong ]; then echo WAND_COMPATIBLE; fi ;;
            *boot_id*) if [ -f "$ROOT/boot" ]; then cat "$ROOT/boot"; else echo 22222222-2222-2222-2222-222222222222; fi ;;
            *reboot*) uuidgen > "$ROOT/boot";;
            *WAND_BOOTED*) echo WAND_BOOTED ;;
            "sh /userdata/"*)
                cd "$ROOT/userdata/.wand-stage"
                sed -e "s|^base=/userdata|base=$ROOT/userdata|" -e 's@^    ./vibewandd --version@    test -x vibewandd@' device.sh > simulated.sh
                if [ "$MODE" = writefail ]; then sed -i '' '/^install_files() {/a\
    put "$stage/Main.qml" "$dest/Main.qml"; return 1
' simulated.sh; fi
                sh simulated.sh "${2##* }" ;;
            "mkdir -p "*|"sha256sum "*) /bin/sh -c "$(echo "$2" | sed "s|/userdata|$ROOT/userdata|g")" ;;
            *) exit 3 ;;
        esac ;;
esac
''')
    (kit/'adb').chmod(0o755)
    (kit/'flash.sh').write_text((kit/'flash.sh').read_text().replace('sleep 5','sleep 0').replace('sleep 2','sleep 0'))
    def invoke(action,mode='ok',ok=True):
        r = subprocess.run(['/bin/bash','flash.sh',action,'--confirmed'],cwd=kit,
            env=dict(os.environ,ROOT=td,MODE=mode,HOME=str(home)),capture_output=True,text=True,timeout=20)
        assert (r.returncode == 0) == ok,(action,mode,r.stdout,r.stderr)
        if mode == 'writefail': assert '正在恢复原文件' in r.stdout+r.stderr, (r.stdout,r.stderr)
        if mode == 'corrupt': assert '正在传输' in r.stdout and '正在备份' not in r.stdout
        print(action,mode,'PASS')
    for mode in ['none','multi','wrong','corrupt','writefail']:
        invoke('install',mode,False)
        assert (pen/'Main.qml').read_text()=='previous'
    invoke('install')
    assert (pen/'Main.qml').read_bytes()==(kit/'payload/Main.qml').read_bytes()
    assert (pen/'PixelKey.qml').read_bytes()==(kit/'payload/PixelKey.qml').read_bytes()
    assert (pen/'.wand-pair').read_bytes()==(home/'Library/Application Support/VibeWand/.wand-pair').read_bytes()
    assert (pen/'.wand-host').is_file() and b'.' not in (pen/'.wand-host').read_bytes()
    assert (pen/'config.json').read_text()=='user-settings'
    assert (data/'system/dicpen').exists()
    invoke('restore')
    assert not (pen/'.wand-host').exists()
    assert not (data/'system/dicpen').exists()
    assert (pen/'.wand-pair').read_text()=='old-pair'
    assert (pen/'Main.qml').read_text()=='previous'
    key = home/'Library/Application Support/VibeWand/.wand-pair'
    assert not key.read_bytes()
    invoke('install')
    first = key.read_bytes()
    assert first.startswith(b'tr205:') and len(first.strip())==70
    invoke('install','writefail',False)
    assert key.read_bytes()==first==(pen/'.wand-pair').read_bytes()
    invoke('install')
    assert first!=key.read_bytes()==(pen/'.wand-pair').read_bytes()
    invoke('restore')
    assert key.read_bytes()==first==(pen/'.wand-pair').read_bytes()
    (kit/'payload/Main.qml').write_text("broken")
    invoke('install','bad-manifest',False)
