"""Exercise pen requests without accessing a real editor."""
import unittest
from unittest.mock import AsyncMock, Mock, patch

import draft_control
from server import HostBridgeService


class DraftSize(unittest.TestCase):
    def test_chatgpt_finds_editor_from_window(self):
        roles = {"window":"AXWindow", "main":"AXWebArea", "chat":"AXTextArea",
                 "search":"AXTextField", "dialog":"AXSheet", "other":"AXTextArea"}
        tree = {"window":["main","search","dialog"], "main":["chat","other"], "dialog":["fake"]}
        find = lambda: draft_control._window_composer("window", roles.get,
                lambda n: tree.get(n, []), lambda n: n=="chat")
        self.assertEqual(find(), "chat")
        tree["main"] = ["other"]
        self.assertIsNone(find())

    def test_gemini_never_clears_chatgpt(self):
        with patch.object(draft_control, "front_bundle_id", return_value="com.openai.codex"):
            self.assertEqual(draft_control.draft_status(clear=True, target="gemini"), "请先切到 Gemini")

    def test_antigravity_rejects_other_apps(self):
        with patch.object(draft_control, "front_bundle_id", return_value="com.google.GeminiMacOS"):
            self.assertEqual(draft_control.draft_status(clear=True, target="antigravity"), "请先切到 Antigravity")

    def test_antigravity_requires_composer_ancestor(self):
        parents = {"input":1, 1:2, 2:3, 3:4, 4:"card", "code":"monaco", "search":"toolbar"}
        for node in ("input", "code", "search"):
            self.assertEqual(draft_control._inside_antigravity_composer(
                node, parents.get, lambda p: p == "card"), node == "input")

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

    async def test_gemini_selected_only_on_paired_request(self):
        self.message = {"type": "clear_gemini_draft"}
        await self.send()
        self.status.assert_called_once_with(clear=True, target="gemini")
        self.pen.session_key = b""
        await self.send()
        self.status.assert_called_once()

    async def test_antigravity_selected_only_on_paired_request(self):
        self.message = {"type": "clear_antigravity_draft"}
        await self.send()
        self.status.assert_called_once_with(clear=True, target="antigravity")
        self.pen.session_key = b""
        await self.send()
        self.status.assert_called_once()

    async def test_send_only_once_after_stop(self):
        self.message = {"type": "send_antigravity_draft"}
        self.pen.antigravity_ready = False
        await self.send()
        self.status.assert_not_called()
        self.pen.antigravity_ready = True
        await self.send()
        await self.send()
        self.status.assert_called_once_with(target="antigravity", send=True)

    async def test_stop_arms_only_antigravity_without_sending(self):
        self.pen.peer = "127.0.0.1:1234"
        self.message = {"type": "mic_end"}
        self.service.broadcast_console = AsyncMock()
        self.service.mic.end.return_value = {"ok":True,"packets":10}
        for bundle in ["com.openai.sky.dive", "com.google.antigravity"]:
            self.service.mic.status.return_value = {"target":bundle}
            await self.send()
            self.assertEqual(self.pen.antigravity_ready, bundle == "com.google.antigravity")
        self.status.assert_not_called()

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
        self.status.assert_called_with(clear=True, target="chatgpt")

    async def test_error_never_reports_success(self):
        self.status.side_effect = OSError()
        await self.send()
        self.assertEqual(self.service.hud_state["focus"], "草稿未清空，请重试")
