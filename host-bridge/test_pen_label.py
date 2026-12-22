import json
import unittest
from unittest.mock import Mock

import httpx
from server import HostBridgeService, create_app
from transports import PenSession


class PenLabels(unittest.IsolatedAsyncioTestCase):
    def setUp(self):
        self.service = object.__new__(HostBridgeService)
        self.gateway = self.service.gateway = Mock()
        self.sent = []

        async def send(raw):
            msg = json.loads(raw)
            self.sent.append(msg)
            await self.service.handle_pen_message(self.pen, dict(
                type="pen_label_saved", request_id=msg["request_id"], label=msg["label"], ok=True))
            return True

        self.pen = PenSession("a", "wifi", "test", send, lambda: None, pen_label="")
        self.gateway.primary_session.return_value = self.pen
        self.gateway.sessions = {"a": self.pen}

    async def test_round_trip(self):
        app = create_app(service=self.service)
        async with httpx.AsyncClient(transport=httpx.ASGITransport(app=app), base_url="http://test") as client:
            for label in ["办公小猫一二三四", "A1工作", "testPen1", ""]:
                result = await client.post("/api/pen-label", json={"session_id":"a", "label":label})
                self.assertEqual(result.json(), {"ok":True, "label":label})
                self.assertEqual(self.pen.pen_label, label)
        self.gateway.broadcast.assert_not_called()

    async def test_refuse_stale_or_invalid(self):
        for text in [None, "🐱", "九个字不应当通过啊", "a\nb", "123456789"]:
            self.assertFalse((await self.service.save_pen_label("a",text))["ok"])
        self.assertFalse((await self.service.save_pen_label("previous","A"))["ok"])
        self.gateway.sessions["b"] = Mock()
        self.assertFalse((await self.service.save_pen_label("a","B"))["ok"])
        self.assertFalse(self.sent)

    async def test_no_success_without_matching_reply(self):
        async def disconnect(raw):
            await self.service.handle_pen_message(self.pen, dict(
                type="pen_label_saved", request_id="stale", label="bad", ok=True))
            return False
        self.pen.send_fn = disconnect
        self.assertFalse((await self.service.save_pen_label("a","B"))["ok"])
        self.assertEqual(self.pen.pen_label, "")
