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


class ChatReturn(unittest.IsolatedAsyncioTestCase):
    async def test_route_pen_return(self):
        service = Mock(hud_state={}, push_hud_state_to_wand=AsyncMock())
        async def press(**kw):
            return await HostBridgeService.execute_key_action(
                service, "hotkey:enter", key="vol_down", **kw)
        with patch("server.sys.platform", "darwin"), patch("server.Hotkey") as hk, \
             patch("mic_relay.front_bundle_id", return_value="com.openai.codex") as front, \
             patch.object(draft_control, "draft_status") as draft:
            await press(dry_run=True)
            draft.assert_not_called()
            for result in ("已按回车", "请点选草稿输入框"):
                draft.return_value = result
                self.assertEqual((await press())["ok"], result != "请点选草稿输入框")
                draft.assert_called_with(target="chatgpt", send=True)
            draft.side_effect = OSError()
            self.assertFalse((await press())["ok"])
            front.return_value = ""
            self.assertFalse((await press())["ok"])
            hk.return_value.tap.assert_not_called()
            front.return_value = "com.google.GeminiMacOS"
            await press()
            hk.return_value.tap.assert_called_once_with("enter")

    def test_opaque_chat_return_requires_same_window_and_opt_in(self):
        with patch("mic_relay.Hotkey") as keyboard, patch("draft_control._front_window") as front, \
             patch("draft_control.subprocess.check_output") as opt:
            press = lambda: draft_control._opaque_chat_return(123, (123,77), lambda: True)
            opt.return_value = "0"
            self.assertFalse(press())
            opt.return_value = "1"
            for front.return_value in [None, (456,77), (123,78)]:
                self.assertFalse(press())
            front.return_value = (123,77)
            self.assertFalse(draft_control._opaque_chat_return(123,(123,77),lambda:False))
            keyboard.return_value.tap.assert_not_called()
            self.assertTrue(press())
            keyboard.return_value.tap.assert_called_once_with("enter")

    def test_preview_to_composer(self):
        # Fake CoreFoundation references and AX focus, with no real keyboard events.
        from ctypes import c_void_p, c_long, memmove
        lib = Mock()
        refs = {}
        def ref(value):
            return refs.setdefault(value, len(refs) + 100)
        lib.CFStringCreateWithCString.side_effect = lambda _, value, encoding: ref(value)
        lib.CFStringGetCString.side_effect = lambda val, buf, *_: (setattr(buf, "value", next(
            k for k,v in refs.items() if v == val)) or True)
        lib.CFEqual.side_effect = lambda a,b: a == b
        lib.CFStringHasPrefix.side_effect = lambda a,b: a == b
        lib.AXUIElementCreateApplication.return_value = 1
        def path(_, buf, size):
            buf.value = b"/Applications/ChatGPT.app/Contents/MacOS/ChatGPT"
            return len(buf.value)
        lib.proc_pidpath.side_effect = path
        arrays = {10:[3,4],11:[ref(b"ProseMirror")],12:[ref(b"ComposerLayoutBody-")],13:[9]}
        lib.CFArrayGetCount.side_effect = lambda a: len(arrays[a])
        lib.CFArrayGetValueAtIndex.side_effect = lambda a,i: arrays[a][i]
        attrs = {1:{b"AXFrontmost":99,b"AXFocusedWindow":2,b"AXFocusedUIElement":3},
                 2:{b"AXRole":ref(b"AXWindow"),b"AXChildren":10},
                 3:{b"AXRole":ref(b"AXTextArea")},
                 4:{b"AXRole":ref(b"AXTextArea"),b"AXWindow":2,b"AXParent":5,
                    b"AXDOMClassList":11,b"AXNumberOfCharacters":6},
                 5:{b"AXDOMClassList":12}}
        def read(node, key, dst):
            for name,value in attrs.get(node,{}).items():
                if ref(name)==key:
                    memmove(dst, draft_control.c.byref(c_void_p(value)),8)
                    return 0
            return -1
        def write(node,key,value):
            if node == 1 and key in (ref(b"AXManualAccessibility"),ref(b"AXEnhancedUserInterface")):
                attrs[1][b"AXFocusedUIElement"]=4
                attrs[2][b"AXChildren"]=10
                return 0
            self.assertEqual((node,key,value),(4,ref(b"AXFocused"),99))
            attrs[1][b"AXFocusedUIElement"]=4
            return 0
        lib.AXUIElementCopyAttributeValue.side_effect=read
        lib.AXUIElementSetAttributeValue.side_effect=write
        size = c_long(0)
        lib.CFNumberGetValue.side_effect=lambda a,b,dst: (memmove(dst,draft_control.c.byref(size),8) and True)
        lib.CGEventCreateKeyboardEvent.side_effect=[21,22,23,24]
        class ptr(c_void_p): pass
        ptr.in_dll=Mock(return_value=99)
        with patch.object(draft_control.c,"CDLL",return_value=lib), \
             patch.object(draft_control.c,"c_void_p",ptr), \
             patch.object(draft_control,"_front_pid",return_value=123), \
             patch.object(draft_control, "_front_window", return_value=(123,77)), \
             patch("mic_relay.Hotkey") as keyboard, \
             patch.object(draft_control,"_click_chat_editor",side_effect=lambda *args: not write(4,ref(b"AXFocused"),99)) as click:
            self.assertEqual(draft_control.chatgpt_return(),"已按回车")
            keyboard.return_value.tap.assert_called_once_with("enter")
            self.assertEqual(draft_control.chatgpt_return(),"已按回车")
            click.assert_called_once()
            lib.CFNumberGetValue.assert_not_called()
            self.assertEqual(keyboard.return_value.tap.call_count,2)
            lib.CGEventPostToPid.assert_not_called()
            size.value=5
            attrs[1][b"AXFocusedUIElement"]=3
            attrs[2][b"AXSheets"]=13
            self.assertEqual(draft_control.chatgpt_return(),"请点选草稿输入框")
            del attrs[2][b"AXSheets"]
            attrs[3][b"AXRole"]=ref(b"AXSearchField")
            self.assertEqual(draft_control.chatgpt_return(),"请点选草稿输入框")
            attrs[3][b"AXRole"]=ref(b"AXGroup")
            self.assertEqual(draft_control.chatgpt_return(),"已按回车")
            self.assertEqual([a.args for a in keyboard.return_value.tap.call_args_list],[("enter",)]*3)
            del attrs[1][b"AXFocusedUIElement"]
            del attrs[2][b"AXChildren"]
            self.assertEqual(draft_control.chatgpt_return(),"已按回车")
            self.assertEqual(keyboard.return_value.tap.call_count,4)
            del attrs[1][b"AXFocusedUIElement"]
            del attrs[2][b"AXChildren"]
            def switched(*args):
                attrs[1][b"AXFocusedWindow"]=9
                return 0
            lib.AXUIElementSetAttributeValue.side_effect=switched
            self.assertEqual(draft_control.chatgpt_return(),"请点选草稿输入框")
            self.assertEqual(keyboard.return_value.tap.call_count,4)
            lib.CGEventPostToPid.assert_not_called()

    def test_click_requires_editor_hit_twice(self):
        ax = Mock()
        ax.AXUIElementCreateSystemWide.return_value = 50
        def geometry(value, kind, dst):
            dst._obj.x, dst._obj.y = (100,100) if kind == 1 else (400,40)
            return True
        ax.AXValueGetValue.side_effect = geometry
        def hit(system,x,y,dst):
            dst._obj.value = next(hits)
            return 0
        ax.AXUIElementCopyElementAtPosition.side_effect = hit
        ax.CGEventCreateMouseEvent.side_effect = [1,2,3,4]
        def click():
            return draft_control._click_chat_editor(ax,4,lambda n,k: None if k==b"AXParent" else 1,
                lambda v:v,lambda a,b:a==b,lambda:True)
        hits=iter([4,7])
        self.assertFalse(click())
        ax.CGEventPost.assert_not_called()
        ax.CGEventCreate.return_value = None
        hits=iter([4,4,4])
        self.assertTrue(click())
        self.assertEqual([a.args for a in ax.CGEventPost.call_args_list],[(0,3),(0,4)])
