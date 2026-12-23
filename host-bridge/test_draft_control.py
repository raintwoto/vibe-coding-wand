"""Exercise pen requests without accessing a real editor."""
import unittest
from unittest.mock import AsyncMock, Mock, patch

import draft_control
from server import HostBridgeService


class DraftSize(unittest.TestCase):
    def test_manual_return_requires_opt_in_and_opaque_focus(self):
        with patch("draft_control.subprocess.check_output", return_value="0") as setting:
            self.assertFalse(draft_control._manual_return_allowed("AXApplication", False))
            setting.return_value = "1"
            self.assertTrue(draft_control._manual_return_allowed("AXApplication", False))
            self.assertFalse(draft_control._manual_return_allowed("AXApplication", True))
            for role in ("AXTextArea", "AXButton", "AXTextField", "AXMenuItem"):
                self.assertFalse(draft_control._manual_return_allowed(role, False))

    def test_opaque_window_return_rechecks_before_keydown(self):
        def path(pid, buf, size):
            buf.value = b"/Applications/Antigravity.app/Contents/MacOS/Antigravity"
            return len(buf.value)
        lib = Mock()
        lib.proc_pidpath.side_effect = path
        lib.AXUIElementCopyAttributeValue.return_value = -25208
        lib.CGEventCreateKeyboardEvent.side_effect = [1,2,3,4]
        with patch.object(draft_control.c, "CDLL", return_value=lib), \
             patch.object(draft_control, "_front_pid", return_value=123), \
             patch.object(draft_control, "_manual_return_allowed", return_value=True), \
             patch.object(draft_control, "antigravity_window") as window:
            expected = (123,77)
            window.side_effect = [expected,(123,78),expected,expected]
            send = lambda: draft_control.draft_status(target="antigravity", send=True, expected_window=expected)
            self.assertEqual(send(), "请回到原录音窗口")
            lib.CGEventPostToPid.assert_not_called()
            self.assertEqual(send(), "已按回车")
            self.assertEqual([a.args for a in lib.CGEventPostToPid.call_args_list], [(123,3),(123,4)])
            self.assertEqual([a.args for a in lib.CGEventCreateKeyboardEvent.call_args_list][-2:],
                             [(None,36,True),(None,36,False)])

    def test_reject_wrong_window_before_accessing_editor(self):
        with patch.object(draft_control, "antigravity_window", return_value=(123,77)):
            for expected in [None, (123,78), (321,77)]:
                self.assertEqual(draft_control.draft_status(
                    target="antigravity", send=True, expected_window=expected), "请回到原录音窗口")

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
        self.pen.recording_window = (123, 77)
        self.pen.send_id = ""
        self.pen.send_fn = AsyncMock(return_value=True)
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
        self.status.assert_called_once_with(target="antigravity", send=True, expected_window=(123, 77))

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

    async def test_retry_empty_draft_requires_new_press(self):
        self.pen.send_id = "92"
        self.pen.antigravity_ready = True
        self.message = {"type":"send_antigravity_draft","send_id":"91"}
        await self.send()
        self.status.assert_not_called()
        self.message["send_id"] = "92"
        self.status.side_effect = ["草稿已为空","已按回车"]
        await self.send()
        self.assertTrue(self.pen.antigravity_ready)
        self.assertEqual(self.status.call_count,1)
        await self.send()
        await self.send()
        self.assertEqual(self.status.call_count,2)
        self.assertFalse(self.pen.antigravity_ready)
        self.assertEqual(self.pen.send_fn.await_count,2)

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
