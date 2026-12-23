"""One-click GitHub release updates. Run with the bundled interpreter."""
import ctypes
import fcntl
import hashlib
import json
import os
from pathlib import Path
import plistlib
import re
import subprocess
import sys
import tempfile
import time

REPO = 'raintwoto/vibe-coding-wand'
ASSET = 'VibeWand-Mac.dmg'
BUNDLE = 'local.vibewand.desktop'
APP = Path(__file__).resolve().parents[2]
SUPPORT = Path.home() / 'Library/Application Support/VibeWand'
SIGNING = SUPPORT / 'LocalSigning'


def require(ok, message):
    if not ok:
        raise RuntimeError(message)


def run(*args, timeout=120):
    return subprocess.check_output(args, text=True, timeout=timeout).strip()


def fetch(url, *args):
    return run('curl', '-qfsSL', '--proto', '=https', '--proto-redir', '=https',
               '--connect-timeout', '15', '--max-time', '600', '--retry', '2',
               '-H', 'User-Agent: VibeWand-Updater', *args, url, timeout=1850)


def version(app):
    meta = plistlib.loads((app / 'Contents/Info.plist').read_bytes())
    require(meta['CFBundleIdentifier'] == BUNDLE and meta['CFBundleExecutable'] == 'VibeWand',
            '安装包应用标识不匹配')
    return meta['CFBundleShortVersionString']


def number(text):
    require(re.fullmatch(r'[0-9]+\.[0-9]+\.[0-9]+', text), '不支持的版本号')
    return tuple(map(int, text.split('.')))


def candidate(release, current):
    tag = release['tag_name']
    require(tag.startswith('v') and release['draft'] is False and release['prerelease'] is False,
            '未找到正式版')
    if number(tag[1:]) <= number(current):
        return None
    asset = next((a for a in release['assets'] if a['name'] == ASSET), None)
    require(asset and re.fullmatch('sha256:[0-9a-f]{64}', asset.get('digest') or ''),
            '缺少 Mac 安装包或校验值')
    return tag, asset['digest']


def verify(app):
    run('codesign', '--verify', '--deep', '--strict', app)


def prepare(root, tag, digest):
    dmg = root / ASSET
    fetch(f'https://github.com/{REPO}/releases/download/{tag}/{ASSET}', '-o', dmg)
    with dmg.open('rb') as stream:
        require('sha256:' + hashlib.file_digest(stream, 'sha256').hexdigest() == digest,
                '安装包校验失败，请重试')
    print('正在验证安装包…', flush=True)
    disk = root / 'disk'
    disk.mkdir()
    staged = root / 'VibeWand.app'
    run('hdiutil', 'attach', '-readonly', '-nobrowse', '-noautoopen', '-mountpoint', disk, dmg)
    try:
        src = disk / staged.name
        require(not src.is_symlink() and version(src) == tag[1:], '安装包版本不符')
        run('ditto', src, staged)
    finally:
        run('hdiutil', 'detach', disk)
    verify(staged)
    return staged


def preserve_signature(staged):
    verify(APP)
    identity = SIGNING / 'identity'
    if not identity.exists():
        require('Signature=adhoc' in subprocess.run(['codesign','-dv',APP], capture_output=True,
                text=True, check=True).stderr, '找不到原签名，已取消更新')
        return
    key = identity.read_text().strip().upper()
    require(re.fullmatch('[A-F0-9]{40}', key), '本机签名身份无效')
    req = f'identifier "{BUNDLE}" and certificate leaf = H"{key.lower()}"'
    run('codesign', '--verify', '-R=' + req, APP)
    print('正在沿用本机签名…', flush=True)
    run('codesign', '--force', '--keychain', Path.home()/'Library/Keychains/login.keychain-db',
        '--timestamp=none', '--sign', key, staged, timeout=300)
    verify(staged)
    require(run('codesign','-d','-r-',staged) == 'designated => ' + req, '更新签名不一致')


def exchange(a, b):
    # Atomic swap on the same filesystem. Neither path disappears.
    swap = ctypes.CDLL(None, use_errno=True).renamex_np
    swap.argtypes = [ctypes.c_char_p, ctypes.c_char_p, ctypes.c_uint]
    if swap(os.fsencode(a), os.fsencode(b), 2) != 0:  # RENAME_SWAP
        raise OSError(ctypes.get_errno(), '无法替换应用')


def replace(app, staged, launch):
    exchange(app, staged)
    try:
        verify(app)
        launch(app)
    except Exception:
        exchange(app, staged)
        raise


def launch(app):
    run('open', '-n', app)


def update():
    current = version(APP)
    release = json.loads(fetch(f'https://api.github.com/repos/{REPO}/releases/latest'))
    found = candidate(release, current)
    if not found:
        print(f'已是最新版本 · {current}')
        return
    tag, digest = found
    require(os.access(APP.parent, os.W_OK) and os.access(APP, os.W_OK),
            '请将应用移到个人「应用程序」文件夹后再更新')
    require(APP.stat().st_dev == SUPPORT.stat().st_dev, '请将应用移到本机应用程序文件夹')
    print(f'正在下载 {tag}，完成后将重启…', flush=True)
    with tempfile.TemporaryDirectory(dir=SUPPORT) as folder:
        staged = prepare(Path(folder), tag, digest)
        preserve_signature(staged)
        parent = os.getppid()
        require(parent > 1, '应用已退出')
        print('READY', flush=True)
        if sys.stdin.readline().strip() != 'install':
            return
        # The GUI exits only after checking for recording and USB operations.
        for _ in range(200):
            if os.getppid() != parent:
                break
            time.sleep(.1)
        else:
            return
        try:
            for _ in range(40):
                if subprocess.call(['lsof','-nP','-iTCP:8765,8766','-sTCP:LISTEN'],
                                   stdout=subprocess.DEVNULL) == 1:
                    break
                time.sleep(.25)
            else:
                raise RuntimeError('服务未退出')
            replace(APP, staged, launch)
        except Exception:
            (SUPPORT/'update-error').write_text('更新失败，已保留原版本。')
            launch(APP)
            raise
        backup = Path(tempfile.mkdtemp(dir=SIGNING, prefix='backup-'))
        staged.rename(backup / APP.name)


if __name__ == '__main__':
    os.umask(0o077)
    os.environ['PATH'] = '/usr/bin:/bin:/usr/sbin:/sbin'
    try:
        SIGNING.mkdir(parents=True, exist_ok=True)
        with (SIGNING/'update.lock').open('a') as lock:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
            update()
    except Exception as exc:
        print(repr(exc), file=sys.stderr)
        if isinstance(exc, RuntimeError):
            print(str(exc))
        elif isinstance(exc, BlockingIOError):
            print('已有更新在进行中')
        elif isinstance(exc, subprocess.CalledProcessError) and exc.cmd[0] == 'curl':
            print('无法访问 GitHub，请稍后重试')
        else:
            print('更新失败，请查看 update.log')
        sys.exit(1)
