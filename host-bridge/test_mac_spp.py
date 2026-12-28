"""Exercise the macOS serial path with a pseudo terminal and synthetic audio."""
import asyncio
import base64
import json
import os
import pty
import secrets
import select
import unittest
from unittest.mock import AsyncMock, patch
import mac_spp
import pairing
from server import HostBridgeService
from transports import WandTransportGateway
from mic_relay import MicRelay


class MacSPP(unittest.IsolatedAsyncioTestCase):
    async def test_audio_during_start_and_return_to_wifi(self):
        master, slave = pty.openpty()
        self.addCleanup(os.close, master)
        self.addCleanup(os.close, slave)
        pair = ('example', secrets.token_bytes(32))
        mic = MicRelay({}, lambda msg: None)
        ended = asyncio.Event()
        events = []

        async def handle(sess, msg):
            if msg['type'] == 'mic_pcm':
                await HostBridgeService.handle_pen_message(self, sess, msg)
                return
            events.append(msg['type'])
            if msg['type'] == 'mic_start':
                mic._peer = sess.peer.rsplit(':', 1)[0]
                mic._audio_key = pairing.tag(sess.session_key, b'mic1')
                mic._active = True
                await asyncio.to_thread(mic._audio_ready.wait, .6)
                events.append('ready' if mic._audio_ready.is_set() else 'timeout')
            elif msg['type'] == 'mic_end':
                ended.set()

        self.mic = mic
        self.gateway = g = WandTransportGateway({}, handle, AsyncMock())
        g._running = True
        def pen():
            nonce = secrets.token_bytes(32)
            os.write(master, b'VW13P'+nonce)
            reply = b''
            while len(reply)<64:
                assert select.select([master],[],[],2)[0]
                reply += os.read(master,64-len(reply))
            context = nonce + reply[:32]
            assert pairing.tag(pair[1],b'host'+context) == reply[32:]
            key = pairing.tag(pairing.tag(pair[1], b'session'+context), b'mic1')
            os.write(master, pairing.tag(pair[1],b'pen'+context))
            os.write(master, b'{"type":"hello","transport":"bt","bt_mic":true}\n{"type":"mic_start"}\n')
            for i in range(30):
                data = b'VWM2'+i.to_bytes(4,'little')+bytes(640)
                data += pairing.tag(key, data)
                frame=json.dumps(dict(type='mic_pcm',data=base64.b64encode(data).decode())).encode()+b'\n'
                os.write(master,frame[:80])
                os.write(master,frame[80:])
            os.write(master,b'{"type":"key_action"}\n{"type":"mic_end"}\n')

        with patch.object(pairing,'load',return_value=pair):
            conn=asyncio.create_task(mac_spp.connect(g,os.ttyname(slave),pair))
            await asyncio.sleep(.1)
            await asyncio.to_thread(pen)
            await asyncio.wait_for(ended.wait(), 2)
            self.assertEqual(mic._packets,30)
            self.assertEqual(events,['hello','mic_start','ready','key_action','mic_end'])
            self.assertTrue(g.has_bt_session())
            g.primary_session().close_fn()
            await asyncio.wait_for(conn,2)
            self.assertFalse(g.sessions)
