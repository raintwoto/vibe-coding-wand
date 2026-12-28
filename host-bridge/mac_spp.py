"""Paired macOS Bluetooth SPP ports. Control stays ordered; PCM bypasses slow UI actions."""
import asyncio
import glob
import json
import os
import select
import subprocess
from pathlib import Path
import termios
import time
import tty
import uuid

import pairing


class Serial:
    def __init__(self, path):
        self.child = None
        self.first = True
        if isinstance(path, tuple):
            self.child = subprocess.Popen(path, stdin=subprocess.PIPE, stdout=subprocess.PIPE, bufsize=0)
            self.fd = self.child.stdout.fileno()
            self.out = self.child.stdin.fileno()
            os.set_blocking(self.out, False)
            return
        self.fd = os.open(path, os.O_RDWR | os.O_NONBLOCK | os.O_NOCTTY)
        try:
            self.out = self.fd
            tty.setraw(self.fd, termios.TCSANOW)
        except BaseException:
            os.close(self.fd)
            raise

    def recv(self, count):
        timeout = 13 if self.first and self.child else 3
        self.first = False
        if not select.select([self.fd], [], [], timeout)[0]:
            raise TimeoutError("SPP handshake")
        return os.read(self.fd, count)

    def sendall(self, raw):
        data = memoryview(raw)
        deadline = time.monotonic() + 2
        while data:
            if not select.select([], [self.out], [], max(0, deadline-time.monotonic()))[1]:
                raise TimeoutError("SPP write")
            n = os.write(self.out, data)
            if not n:
                raise ConnectionError("SPP write")
            data = data[n:]

    def read(self):
        if not select.select([self.fd], [], [], .35)[0]:
            return None
        return os.read(self.fd, 65536)

    def close(self):
        if not self.child:
            os.close(self.fd)
            return
        self.child.stdin.close()
        self.child.stdout.close()
        if self.child.poll() is None:
            self.child.terminate()
            try:
                self.child.wait(timeout=1)
            except subprocess.TimeoutExpired:
                self.child.kill()
                self.child.wait()


async def connect(g, path, pair):
    from transports import PenSession
    port = await asyncio.to_thread(Serial, path)
    sid = "bt-" + uuid.uuid4().hex[:12]
    worker = None
    stopped = False
    lock = asyncio.Lock()
    def close():
        nonlocal stopped
        stopped = True

    async def send(raw):
        async with lock:
            if stopped or pair != pairing.load():
                return False
            try:
                await asyncio.to_thread(port.sendall, raw)
                return True
            except OSError:
                close()
                return False

    try:
        key = await asyncio.to_thread(pairing.authenticate_bt, pair, port)
        sess = PenSession(session_id=sid, transport="bt", peer="bt://" + sid + ":1",
                          send_fn=send, close_fn=close, session_key=key)
        pending = asyncio.Queue(256)

        async def controls():
            while True:
                msg = await pending.get()
                if g.primary_session() is not sess or stopped:
                    return
                await g.on_pen_message(sess, msg)

        # Don't displace a working TCP session until the pen confirms takeover.
        buf = bytearray()
        seen = last_ping = time.monotonic()
        while g._running and not stopped:
            if worker and (worker.done() or g.primary_session() is not sess):
                break
            chunk = await asyncio.to_thread(port.read)
            now = time.monotonic()
            if chunk == b'' or now-seen > (23 if worker else 4):
                break
            if now-last_ping >= 4:
                if not await send(b'{"type":"bt_ping"}\n'):
                    break
                last_ping = now
            if not chunk:
                continue
            if pair != pairing.load():
                break
            buf.extend(chunk)
            if len(buf) > 262144:
                raise ConnectionError("SPP frame too large")
            while b'\n' in buf and not stopped:
                line, _, buf = buf.partition(b'\n')
                if not line.strip():
                    continue
                msg = json.loads(line)
                if not isinstance(msg, dict):
                    continue
                kind = msg.get("type")
                if not worker:
                    if kind != 'hello':
                        continue
                    if msg.get('bt_mic') is not True:
                        g.bt_status = "pen_update_required"
                        return
                    for old in list(g.sessions.values()):
                        g.sessions.pop(old.session_id, None)
                        old.close_fn()
                    g.sessions[sid] = sess
                    g.bt_status = "connected"
                    g.bt_last_error = ""
                    g._log("Paired pen connected via Bluetooth SPP")
                    worker = asyncio.create_task(controls())
                    await g.on_session_change()
                seen = now
                sess.last_seen = time.time()
                if kind == "mic_pcm":
                    # mic.begin waits for audio in a worker thread. Do not
                    # queue its input behind the call that is waiting for it.
                    await g.on_pen_message(sess, msg)
                else:
                    pending.put_nowait(msg)
                    await asyncio.sleep(0)
    finally:
        close()
        if worker:
            worker.cancel()
            await asyncio.gather(worker, return_exceptions=True)
        if g.sessions.pop(sid, None):
            g.bt_status = "disconnected"
            await g.on_session_change()
        async with lock:
            await asyncio.to_thread(port.close)


async def reconnect(g):
    index = 0
    while g._running:
        pair = pairing.load()
        paths = sorted(glob.glob("/dev/cu.VibeCodingWand-TR205*"))
        from transports import normalize_bt_mac
        primary = g.primary_session()
        addr = normalize_bt_mac((primary.bt_mac if primary else "") or g.config.get("bt_mac", ""))
        helper = Path(__file__).resolve().parents[2] / "MacOS/BluetoothPipe"
        if addr and helper.is_file():
            paths.append((str(helper),addr))
        if not paths or not pair:
            g.bt_status = "awaiting_pairing"
        elif primary and (primary.transport != "wifi" or getattr(primary, "policy", "") != "auto"):
            g.bt_status = "standby"
        elif not g.mic_busy():
            g.bt_status = "connecting"
            try:
                await connect(g, paths[index % len(paths)], pair)
            except Exception as exc:
                g.bt_status = "retrying"
                g.bt_last_error = str(exc)[:120]
            index += 1
        await asyncio.sleep(6 if g.sessions else 2)
