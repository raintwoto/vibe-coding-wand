"""Two isolated gateways, no real keyboard, mouse or audio output."""
import asyncio
import contextvars
import json
import secrets
import unittest
from unittest.mock import AsyncMock, Mock, patch

import pairing
from transports import WandTransportGateway
from mic_relay import MicRelay


class PairingTests(unittest.IsolatedAsyncioTestCase):
    async def test_two_hosts(self):
        host = contextvars.ContextVar("host")
        pairs = [(str(i), secrets.token_bytes(32)) for i in range(2)]
        gateways, ports = [], []
        with patch.object(pairing, "load", lambda: pairs[host.get()]):
            for i in range(2):
                host.set(i)
                gw = WandTransportGateway({}, AsyncMock(), AsyncMock())
                gw._running = True
                srv = await asyncio.start_server(gw._handle_tcp_client, "127.0.0.1", 0)
                self.addCleanup(srv.close)
                gateways.append(gw)
                ports.append(srv.sockets[0].getsockname()[1])
                for j, (_, key) in enumerate(pairs):
                    probe = b"VW13D" + secrets.token_bytes(32)
                    probe += pairing.tag(key, probe)
                    reply = pairing.discovery(probe, ports[i])
                    if i == j:
                        self.assertEqual(reply[7:], pairing.tag(key, probe + reply[:7]))
                    else:
                        self.assertIsNone(reply)
                self.assertIsNone(pairing.discovery(b'{"magic":"VIBEWAND_DISCOVER"}', ports[i]))

            async def connect(i, j):
                reader, writer = await asyncio.open_connection("127.0.0.1", ports[i])
                self.addCleanup(writer.close)
                pen = secrets.token_bytes(32)
                writer.write(b"VW13P" + pen)
                reply = await asyncio.wait_for(reader.readexactly(64), 1)
                ctx = pen + reply[:32]
                key = pairs[j][1]
                self.assertEqual(reply[32:] == pairing.tag(key, b"host" + ctx), i == j)
                writer.write(pairing.tag(key, b"pen" + ctx))
                for kind in ["mic_start", "hotkey", "mouse", "clear_chatgpt_draft"]:
                    writer.write(json.dumps(dict(type=kind, pen=j)).encode() + b"\n")
                if i != j:
                    self.assertEqual(await asyncio.wait_for(reader.read(), 1), b"")
                return reader, writer

            a, b = await asyncio.gather(connect(0, 0), connect(1, 1))
            await asyncio.gather(connect(0, 1), connect(1, 0))
            for i, gw in enumerate(gateways):
                self.assertEqual(len(gw.sessions), 1)
                self.assertEqual([c.args[1]["pen"] for c in gw.on_pen_message.await_args_list], [i]*4)
            pairs[0] = ("new", secrets.token_bytes(32))
            a[1].write(b'{"type":"hotkey"}\n')
            self.assertEqual(await asyncio.wait_for(a[0].read(), 1), b"")
            self.assertEqual(gateways[0].on_pen_message.await_count, 4)
            self.assertEqual(await gateways[1].broadcast({"ok": True}), 1)
            self.assertTrue(json.loads(await asyncio.wait_for(b[0].readline(), 1))["ok"])
            b[1].close()
            await b[1].wait_closed()
            await asyncio.sleep(.01)

    def test_mic_rejects_other_pen_and_old_recording_at_same_ip(self):
        relay = MicRelay({}, print)
        relay._active = True
        relay._peer = "127.0.0.1"
        session = secrets.token_bytes(32)
        relay._audio_key = pairing.tag(session, b"mic2")
        data = b"VWM2" + bytes(4) + b"ab"
        packets = [(data + pairing.tag(key, data), (relay._peer, 2345))
                   for key in (secrets.token_bytes(32), pairing.tag(session, b"mic1"))]
        relay._sock = Mock()
        relay._sock.recvfrom.side_effect = packets + [OSError()]
        relay._udp_loop()
        self.assertEqual(relay._packets, 0)
        packet = data + pairing.tag(relay._audio_key, data)
        relay._sock.recvfrom.side_effect = [(packet, (relay._peer, 2345)), OSError()]
        relay._udp_loop()
        self.assertEqual(relay._packets, 1)
        self.assertEqual(relay._buf, b"ab")
