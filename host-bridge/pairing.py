"""One USB-provisioned credential per host. Never advertise the serial or key."""
import hmac
import os
import re
import secrets
import struct
from pathlib import Path


def load():
    base = Path(os.getenv("VIBEWAND_DATA_DIR") or Path.home() / "Library/Application Support/VibeWand")
    try:
        data = (base / ".wand-pair").read_text("ascii").strip()
    except (OSError, UnicodeError):
        return None
    match = re.fullmatch(r"([A-Za-z0-9._-]+):([0-9a-fA-F]{64})", data)
    return (match[1], bytes.fromhex(match[2])) if match else None


def tag(key, data):
    return hmac.digest(key, data, "sha256")


def discovery(data, port):
    if len(data) != 69 or not data.startswith(b"VW13D"):
        return None
    pair = load()
    if not pair or not hmac.compare_digest(tag(pair[1], data[:37]), data[37:]):
        return None
    reply = b"VW13R" + struct.pack(">H", port)
    return reply + tag(pair[1], data + reply)


def challenge(pair, hello):
    if not pair or not hello.startswith(b"VW13P") or len(hello) != 37:
        raise PermissionError("USB pairing required")
    host = secrets.token_bytes(32)
    context = hello[5:] + host
    return host + tag(pair[1], b"host" + context), context


def verify(pair, context, proof):
    if not hmac.compare_digest(tag(pair[1], b"pen" + context), proof) or pair != load():
        raise PermissionError("Pair mismatch")
    return tag(pair[1], b"session" + context)


async def authenticate(pair, reader, writer):
    reply, context = challenge(pair, await reader.readexactly(37))
    writer.write(reply)
    await writer.drain()
    return verify(pair, context, await reader.readexactly(32))


def authenticate_bt(pair, sock):
    def read(size):
        data = bytearray()
        while len(data) < size:
            chunk = sock.recv(size - len(data))
            if not chunk:
                raise ConnectionError("Bluetooth disconnected")
            data.extend(chunk)
        return bytes(data)
    reply, context = challenge(pair, read(37))
    sock.sendall(reply)
    return verify(pair, context, read(32))
