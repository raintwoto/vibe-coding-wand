"""Exercise pen requests without accessing a real editor."""
import unittest
from unittest.mock import AsyncMock, Mock, patch

import draft_control
from server import HostBridgeService


class DraftSize(unittest.TestCase):
    def test_empty_paragraph_is_blank(self):
        self.assertEqual(draft_control._draft_size(1, lambda: True), 0)

    def test_single_character_is_preserved(self):
        self.assertEqual(draft_control._draft_size(1, lambda: False), 1)

    def test_only_checks_value_for_one_character(self):
        inspect = Mock()
        for length in (0, 2, 100):
            self.assertEqual(draft_control._draft_size(length, inspect), length)
        inspect.assert_not_called()


class DraftRequests(unittest.IsolatedAsyncioTestCase):
    def setUp(self):
        self.pen = Mock(device="TR205")
        self.service = Mock(dry_run_input=False, hud_state={}, push_hud_state_to_wand=AsyncMock())
        self.service.gateway.primary_session.return_value = self.pen
        self.message = {"type": "clear_chatgpt_draft"}
        self.addCleanup(patch.stopall)
        patch("server.sys.platform", "darwin").start()
        self.pen.session_key = b"x"*32
        self.status = patch.object(draft_control, "draft_status", return_value="草稿已清空").start()

    async def send(self):
        await HostBridgeService.handle_pen_message(self.service, self.pen, self.message)

    async def test_must_be_paired_primary_pen(self):
        self.pen.session_key = b""
        await self.send()
        self.pen.session_key = b"x"*32
        self.service.gateway.primary_session.return_value = Mock()
        await self.send()
        self.status.assert_not_called()

    async def test_dry_run_does_not_edit(self):
        self.message["dry_run_input"] = True
        await self.send()
        self.status.assert_not_called()

    async def test_repeat_results_reach_display(self):
        shown = []
        self.service.push_hud_state_to_wand.side_effect = lambda **kw: shown.append(self.service.hud_state["focus"])
        await self.send()
        await self.send()
        self.assertEqual(shown, ["正在检查输入框", "草稿已清空"] * 2)
        self.status.assert_called_with(clear=True)

    async def test_error_never_reports_success(self):
        self.status.side_effect = OSError()
        await self.send()
        self.assertEqual(self.service.hud_state["focus"], "草稿未清空，请重试")
