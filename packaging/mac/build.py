from pathlib import Path
import json, shutil, hashlib, os, plistlib, sys, tempfile
from runtime import run, build, OMIT

out=Path('dist')
app=out/'VibeWand.app'
contents=app/'Contents'
res=contents/'Resources'
bin=contents/'MacOS'
pen=res/'Pen'
payload=pen/'payload'
bin.mkdir(parents=True, exist_ok=True)
site=res/'runtime/lib/python3.12/site-packages'
if '--runtime' in sys.argv or not (res/'runtime/bin/WandBridge').exists() or any((site/name).exists() for name in OMIT):
    build(res)
unused = res/'runtime/lib/python3.12/config-3.12-darwin'
if unused.exists(): shutil.rmtree(unused)
def copy(src,dst):
    dst.parent.mkdir(parents=True,exist_ok=True)
    shutil.copy2(src,dst)
def digest(f):
    return hashlib.sha256(f.read_bytes()).hexdigest()
def tree(src,dst):
    if dst.exists():shutil.rmtree(dst)
    shutil.copytree(src,dst,ignore=shutil.ignore_patterns('__pycache__','.DS_Store','*.pyc'))

tree(Path('packaging/pen'),pen)
copy(Path('tools/platform-tools/adb'),pen/'adb')
copy(Path('tools/platform-tools/NOTICE.txt'),pen/'NOTICE.txt')
copy(Path('LICENSE'),pen/'LICENSE')
for proj,name in [('pen-daemon','vibewandd'),('pen-mouse','penmoused')]:
    copy(Path(proj)/'target/aarch64-unknown-linux-musl/release'/name,payload/name)
for name in ['Main.qml','PixelKey.qml','assets/pixel-cat.png','assets/pixel-mouse.png','assets/home-grid.png']:
    copy(Path('pen-ui')/name,payload/name)
for name in ['dicpen','bt_sp_init.sh','wifi_setup.sh','vibewand_ctl.sh','config.json']:
    copy(Path('pen-scripts')/name,payload/name)
(payload/'key_bindings.json').write_text(json.dumps({'default_mode':{'vol_up':'ptt_mic','vol_down':'hotkey:enter','power':''}}))
(pen/'device.sha256').write_text(digest(pen/'device.sh')+'  device.sh\n')
(payload/'SHA256SUMS').write_text(''.join(f'{digest(f)}  {f.relative_to(payload)}\n' for f in sorted(payload.rglob('*')) if f.is_file()))
for src in Path('host-bridge').glob('*.py'):
    if not src.name.startswith(('test_', 'self_test','mac_bridge')):
        copy(src,res/src)
tree(Path('host-bridge/static'),res/'host-bridge/static')
legacy_model=res/'host-bridge/models/sensevoice'
if legacy_model.exists(): shutil.rmtree(legacy_model)
for name in ['generate_certs.py','sogou_revival_server.py']:
    src=Path('sogou-revival')/name
    copy(src,res/src)
copy(Path('packaging/mac/start.py'),res/'start.py')
copy(Path('packaging/mac/update.py'),res/'update.py')
copy(Path('LICENSE'),res/'LICENSE')
copy(payload/'assets/pixel-cat.png',res/'cat.png')
with tempfile.TemporaryDirectory() as td:
    env=dict(os.environ,PYTHONHOME=str((res/'runtime').absolute()),VIBEWAND_DATA_DIR=td)
    import subprocess
    subprocess.run([res/'runtime/bin/WandBridge','-B','-s',res/'start.py','--self-test'],env=env,check=True)
if '--prepare' in sys.argv: sys.exit()
meta=dict(CFBundleIdentifier='local.vibewand.desktop', CFBundleName='VibeWand',CFBundleDisplayName='VibeWand',
    CFBundlePackageType='APPL',CFBundleExecutable='VibeWand', CFBundleShortVersionString='1.3.13',CFBundleVersion='45',
    LSMinimumSystemVersion='14.0',CFBundleIconFile='Wand', NSHighResolutionCapable=True,
    NSBluetoothAlwaysUsageDescription='通过蓝牙连接已绑定的词典笔，接收按键和语音。',
    NSMicrophoneUsageDescription='连接词典笔无线麦克风并转发听写音频。', NSLocalNetworkUsageDescription='发现并连接同一 Wi-Fi 上的 TR205 词典笔。',
    NSAppleEventsUsageDescription='响应笔的按键以控制前台听写应用。')
(contents/'Info.plist').write_bytes(plistlib.dumps(meta))
with tempfile.TemporaryDirectory() as td:
    icons=Path(td)/'Wand.iconset'
    icons.mkdir()
    for size in [16,32,128,256,512]:
        for scale in [1,2]:
            value=str(size*scale)
            suffix='@2x' if scale==2 else ''
            run('sips','-z',value,value,res/'cat.png','--out',icons/f'icon_{size}x{size}{suffix}.png')
    import struct
    def chunk(tag,data):
        return tag.encode()+struct.pack(">I",len(data)+8)+data
    entries = [('icp4','16x16'),('icp5','32x32'),('icp6','32x32@2x'),('ic07','128x128'),('ic08','256x256'),('ic09','512x512'),('ic10','512x512@2x')]
    (res/'Wand.icns').write_bytes(chunk('icns',b''.join(chunk(tag,(icons/('icon_'+name+'.png')).read_bytes()) for tag,name in entries)))
run('clang','-arch','arm64','-mmacosx-version-min=14.0','-fobjc-arc','-framework','Foundation','-framework','IOBluetooth','packaging/mac/BluetoothPipe.m','-o',bin/'BluetoothPipe')
run('codesign','--force','--sign','-',bin/'BluetoothPipe')
run('swiftc','-parse-as-library','-target','arm64-apple-macosx14.0','-O','-module-cache-path','/tmp/vibe-swift-cache','packaging/mac/VibeWand.swift','packaging/mac/BridgeRecovery.swift','packaging/mac/BlackHoleInstaller.swift','-o',bin/'VibeWand')
run('codesign','--force','--sign','-',app)
run('codesign','--verify','--strict',app)
