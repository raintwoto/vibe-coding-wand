import unittest
import numpy as np
from unittest.mock import Mock, call, patch

from mic_relay import Hotkey, MicRelay


class WirelessMicTest(unittest.TestCase):
    def setUp(self):
        self.front = patch("mic_relay.front_bundle_id", return_value="com.openai.codex").start()
        self.addCleanup(patch.stopall)
        patch("skydive_voice._voice_item",return_value=None).start()
        self.sky_pid = patch("mic_relay.front_skydive_pid", return_value=991).start()
        patch("mic_relay.Path.is_file", return_value=False).start()
        patch("draft_control.draft_status", return_value="草稿框已聚焦").start()
        self.focus = patch("draft_control.focus_chatgpt", return_value=True).start()
        self.launch = patch("mic_relay.subprocess.run", return_value=Mock(returncode=1)).start()
        patch("mic_relay.time.sleep").start()
        self.mic = MicRelay({"mic_targets": {"com.openai.codex": {"hotkey": "shift+cmd+d", "stop_hotkey": "esc"}}}, print)
        self.mic._watch = Mock()
        self.mic._open_stream = Mock()
        self.mic._hk = Mock()
        self.mic._ca = Mock()
        self.device = 1
        self.mic._ca.find_input.return_value = 2
        self.mic._ca.get_default_input.side_effect = lambda: self.device
        self.mic._ca.set_default_input.side_effect = self.set_input

    def set_input(self, device):
        self.device = device
        return True

    def test_dictation_shortcut_has_no_standalone_modifier_events(self):
        hk = Hotkey.__new__(Hotkey)
        hk._post = Mock()
        for combo in ("shift+cmd+d", "command+shift+D"):
            hk._post.reset_mock()
            hk.tap(combo)
            hk.tap("esc")
            self.assertEqual(hk._post.call_args_list, [
                call(2, True, 0x120000, False), call(2, False, 0x120000, False),
                call(53, True, 0, False), call(53, False, 0, False),
            ])

    def test_toggle_once_per_edge(self):
        self.assertEqual([code for code, flag in Hotkey.parse("shift+cmd+d")], [56, 55, 2])
        self.assertTrue(self.mic.begin()["triggered"])
        self.mic.begin()
        self.assertEqual(self.device, 2)
        self.mic._packets = 10
        self.assertTrue(self.mic.end()["ok"])
        self.mic.end()
        self.assertEqual(Hotkey.parse("esc"), [(53, 0)])
        self.assertEqual(self.mic._hk.tap.call_args_list, [call("shift+cmd+d"), call("esc")])
        self.assertEqual(self.device, 1)

    def test_no_permission(self):
        self.mic._hk.trusted.return_value = False
        self.assertFalse(self.mic.begin()["triggered"])
        self.mic.end()
        self.mic._hk.tap.assert_not_called()
        self.assertEqual(self.device, 1)

    def test_focus_changed(self):
        self.mic.begin()
        self.front.return_value = "com.apple.finder"
        self.mic.end()
        self.mic._hk.tap.assert_called_once()
        self.assertEqual(self.device, 1)

    def test_no_overwrite_manual_switch(self):
        self.mic.begin()
        self.device = 3
        self.mic.end()
        self.assertEqual(self.device, 3)

    def test_stream_failure(self):
        self.mic._open_stream.side_effect = RuntimeError("stream failure")
        self.assertFalse(self.mic.begin()["ok"])
        self.assertFalse(self.mic.status()["active"])
        self.assertEqual(self.device, 1)
        self.mic._hk.tap.assert_not_called()

    def test_non_multiple_of_three_frame_counts(self):
        src = np.arange(320, dtype="<i2")
        self.mic._buf.extend(src.tobytes())
        out = np.empty((960, 2), np.float32)
        for chunk in np.split(out, 30):
            self.mic._callback(chunk, len(chunk), None, None)
        for channel in out.T:
            np.testing.assert_array_equal(channel, np.repeat(src, 3) / 32768)

    def test_skydive_shortcuts(self):
        self.front.return_value = "com.openai.sky.dive"
        self.assertTrue(self.mic.begin(app="skydive")["triggered"])
        self.mic._packets = 12
        self.assertTrue(self.mic.end()["ok"])
        self.assertEqual(self.mic._hk.tap_skydive.call_args_list, [call("cmd+d",991), call("shift+cmd+period",991)])
        hk = Hotkey.__new__(Hotkey)
        hk._post = Mock()
        hk.tap("shift+cmd+period")
        self.assertEqual(hk._post.call_args_list, [
            call(47, True, 0x120000, False), call(47, False, 0x120000, False)])
        self.assertEqual(Hotkey.parse("cmd+d"), [(55, 0x100000), (2, 0)])

    def test_skydive_focus_change(self):
        self.front.return_value = "com.openai.sky.dive"
        self.assertTrue(self.mic.begin(app="skydive")["triggered"])
        self.front.return_value = "other.host"
        self.sky_pid.return_value = None
        self.mic._packets = 8
        self.assertFalse(self.mic.end()["ok"])
        self.mic._hk.tap_skydive.assert_called_once_with("cmd+d",991)
        self.assertEqual(self.device, 1)

    def test_skydive_second_press_recovers_focus(self):
        sky = "com.openai.sky.dive"
        self.front.return_value = sky
        self.assertTrue(self.mic.begin(app="skydive")["triggered"])
        self.mic._packets = 8
        self.sky_pid.side_effect = [None,991,991]
        self.front.side_effect = ["com.apple.finder", sky, sky, sky]
        self.launch.return_value.returncode = 0
        self.assertTrue(self.mic.end("127.0.0.1")["ok"])
        self.assertEqual(self.mic._hk.tap_skydive.call_args_list, [call("cmd+d",991), call("shift+cmd+period",991)])

    def test_skydive_relaunch_blocks_stop(self):
        self.front.return_value = "com.openai.sky.dive"
        self.assertTrue(self.mic.begin(app="skydive")["triggered"])
        self.sky_pid.return_value = 992
        self.mic._packets = 9
        self.assertFalse(self.mic.end("127.0.0.1")["ok"])
        self.mic._hk.tap_skydive.assert_called_once_with("cmd+d",991)
        self.mic._hk.tap.assert_not_called()
        self.assertEqual(self.device,1)

    def test_skydive_chords_are_addressed_to_one_process(self):
        hk = Hotkey.__new__(Hotkey)
        hk.cg = Mock()
        hk.cg.CGEventCreateKeyboardEvent.side_effect = [1,2,3,4,5,6]
        hk.tap_skydive("cmd+d",991)
        hk.tap_skydive("shift+cmd+period",991)
        self.sky_pid.return_value = None
        with self.assertRaises(RuntimeError):
            hk.tap_skydive("cmd+d",991)
        self.assertEqual(hk.cg.CGEventPostToPid.call_args_list,[call(991,n) for n in range(1,5)])
        self.assertEqual(hk.cg.CGEventSetFlags.call_args_list[:4],
                         [call(1,0x100000),call(2,0x100000),call(3,0x120000),call(4,0x120000)])
        hk.cg.CGEventPost.assert_not_called()
        self.assertEqual(hk.cg.CFRelease.call_count,6)

    def test_skydive_unstable_focus_never_posts(self):
        self.front.return_value = "com.openai.sky.dive"
        self.sky_pid.side_effect = [991,None,991,None]
        self.assertFalse(self.mic.begin(app="skydive")["ok"])
        self.mic._hk.tap_skydive.assert_not_called()
        self.mic._hk.tap.assert_not_called()
        self.assertEqual(self.device,1)

    def test_antigravity_second_press_recovers_focus(self):
        sky = "com.google.antigravity"
        self.front.return_value = sky
        self.assertTrue(self.mic.begin(app="antigravity")["triggered"])
        self.mic._packets = 8
        self.front.side_effect = ["com.apple.finder", sky, sky, sky]
        self.launch.return_value.returncode = 0
        self.assertTrue(self.mic.end("127.0.0.1")["ok"])
        self.assertEqual(self.mic._hk.tap.call_args_list, [call("ctrl+m"), call("ctrl+m")])

    def test_skydive_no_foreground(self):
        self.front.return_value = ""
        self.assertFalse(self.mic.begin(app="skydive")["ok"])
        self.mic._hk.tap.assert_not_called()

    def test_gemini_no_audio_or_short_press_never_toggles(self):
        self.front.return_value = "com.google.GeminiMacOS"
        for n in (0, 7, 8):
            self._feed_audio(n)
            self.assertFalse(self.mic.begin(app="gemini", audio_key=b"unit")["triggered"])
            self.assertTrue(self.mic.end()["already"])
            self.assertEqual(self.device, 1)
        self.mic._hk.tap.assert_not_called()
        self.mic._open_stream.assert_not_called()

    def test_antigravity_no_audio_or_short_press_never_toggles(self):
        self.front.return_value = "com.google.antigravity"
        for n in (0, 7, 8):
            self._feed_audio(n)
            self.assertFalse(self.mic.begin(app="antigravity", audio_key=b"unit")["triggered"])
            self.assertTrue(self.mic.end()["already"])
            self.assertEqual(self.device, 1)
        self.mic._hk.tap.assert_not_called()
        self.mic._open_stream.assert_not_called()

    def _feed_audio(self, n):
        import hmac, struct
        def receive(timeout):
            frames = []
            for seq in range(n):
                raw = b"VWM2" + struct.pack("<I", seq) + bytes(640)
                frames.append((raw + hmac.digest(b"unit", raw, "sha256"), ("127.0.0.1", 8770)))
            self.mic._sock = Mock()
            self.mic._sock.recvfrom.side_effect = frames + [OSError()]
            self.mic._udp_loop()
            return self.mic._audio_ready.is_set()
        self.mic._audio_ready.wait = receive

    def test_gemini_two_fast_recordings_buffer_audio_and_space_all_taps(self):
        self.front.return_value = "com.google.GeminiMacOS"
        clock = [100.0]
        def advance(seconds):
            clock[0] += seconds
        events = []
        self.mic._hk.tap.side_effect = lambda key: events.append((key,clock[0]))
        with patch("mic_relay.time.monotonic", side_effect=lambda: clock[0]), patch("mic_relay.time.sleep", side_effect=advance):
            for _ in range(2):
                self._feed_audio(9)
                self.assertTrue(self.mic.begin(app="gemini", audio_key=b"unit")["triggered"])
                self.assertEqual(len(self.mic._buf), 9*640)
                self.mic._buf.clear()
                self.assertTrue(self.mic.end()["ok"])
        self.assertEqual([key for key,_ in events], ["cmd+d"]*4)
        for a,b in zip(events,events[1:]):
            self.assertGreaterEqual(b[1]-a[1], 1.1999)

    def test_antigravity_two_fast_recordings_buffer_audio_and_space_all_taps(self):
        self.front.return_value = "com.google.antigravity"
        clock = [100.0]
        def advance(seconds):
            clock[0] += seconds
        events = []
        self.mic._hk.tap.side_effect = lambda key: events.append((key,clock[0]))
        with patch("mic_relay.time.monotonic", side_effect=lambda: clock[0]), patch("mic_relay.time.sleep", side_effect=advance):
            for _ in range(2):
                self._feed_audio(9)
                self.assertTrue(self.mic.begin(app="antigravity", audio_key=b"unit")["triggered"])
                self.assertEqual(len(self.mic._buf), 9*640)
                self.mic._buf.clear()
                self.assertTrue(self.mic.end("127.0.0.1")["ok"])
        self.assertEqual([key for key,_ in events], ["ctrl+m"]*4)
        for a,b in zip(events,events[1:]):
            self.assertGreaterEqual(b[1]-a[1], 1.1999)

    def test_gemini_focus_lost_before_stop(self):
        self.front.return_value = "com.google.GeminiMacOS"
        self.mic.begin(app="gemini")
        self.mic._packets = 30
        self.front.return_value = "com.apple.finder"
        self.assertFalse(self.mic.end()["ok"])
        self.mic._hk.tap.assert_called_once_with("cmd+d")

    def test_gemini_toggle(self):
        self.front.return_value = "com.google.GeminiMacOS"
        self.assertTrue(self.mic.begin(app="gemini")["triggered"])
        self.mic._packets = 12
        self.assertTrue(self.mic.end()["ok"])
        self.assertEqual(self.mic._hk.tap.call_args_list, [call("cmd+d"), call("cmd+d")])
        self.assertEqual(self.device, 1)

    def test_wrong_target_never_gets_shortcut(self):
        self.assertFalse(self.mic.begin(app="gemini")["ok"])
        self.mic.end()
        self.mic._hk.tap.assert_not_called()
        self.mic._open_stream.assert_not_called()

    def test_no_clear_outside_chatgpt(self):
        import draft_control
        with patch.object(draft_control, "front_bundle_id", return_value="com.google.GeminiMacOS"):
            self.assertFalse(draft_control.clear_draft())
        self.assertFalse(draft_control.clear_draft(dry_run=True))

    def test_antigravity_ctrl_m_on_both_edges(self):
        self.front.return_value = "com.google.antigravity"
        self.assertEqual(Hotkey.parse("ctrl+m"), [(59, 0x40000), (46, 0)])
        self.assertTrue(self.mic.begin(app="antigravity")["triggered"])
        self.mic._packets = 12
        self.assertTrue(self.mic.end()["ok"])
        self.assertEqual(self.mic._hk.tap.call_args_list, [call("ctrl+m"), call("ctrl+m")])

    def test_antigravity_inside_gemini_when_standalone_missing(self):
        self.front.return_value = "com.google.GeminiMacOS"
        self.assertTrue(self.mic.begin(app="antigravity")["triggered"])
        self.mic._packets = 10
        self.assertTrue(self.mic.end()["ok"])
        self.assertEqual(self.mic._hk.tap.call_args_list, [call("ctrl+m"), call("ctrl+m")])
        self.assertFalse(self.mic.begin(app="chatgpt")["ok"])

    def test_focus_before_chatgpt_dictation(self):
        events = Mock()
        events.attach_mock(self.focus, "focus")
        events.attach_mock(self.mic._hk.tap, "key")
        self.assertTrue(self.mic.begin(app="chatgpt")["triggered"])
        self.assertEqual(events.mock_calls, [call.focus(), call.key("shift+cmd+d")])

    def test_activate_before_shortcut(self):
        for app, bundle in [("chatgpt","com.openai.codex"), ("gemini","com.google.GeminiMacOS"),
                            ("antigravity","com.google.antigravity"), ("skydive","com.openai.sky.dive")]:
            self.front.side_effect = ["com.apple.finder", bundle, bundle, bundle, bundle]
            self.launch.return_value.returncode = 0
            self.assertTrue(self.mic.begin(app=app)["triggered"])
            self.launch.assert_called_with(["/usr/bin/open", "-b", bundle], capture_output=True, timeout=3)
            self.mic.end()

    def test_activation_failures_expire_and_reset(self):
        with patch("mic_relay.time.monotonic", return_value=10) as now:
            for count in range(1, 4):
                self.assertFalse(self.mic.begin(app="skydive")["ok"])
                self.assertEqual(self.mic.status()["activation_failures"], count)
            now.return_value = 71
            self.assertEqual(self.mic.status()["activation_failures"], 0)
            self.assertFalse(self.mic.begin(app="skydive")["ok"])
            self.assertTrue(self.mic.begin(app="chatgpt")["ok"])
            self.assertEqual(self.mic.status()["activation_failures"], 0)
            self.mic.end()

    def test_recovery_cannot_interrupt_or_replay(self):
        self.assertTrue(self.mic.begin(app="chatgpt")["ok"])
        self.assertFalse(self.mic.retire_if_idle())
        self.mic.end()
        self.assertTrue(self.mic.retire_if_idle())
        self.mic._hk.tap.reset_mock()
        self.assertFalse(self.mic.begin(app="chatgpt")["ok"])
        self.mic._hk.tap.assert_not_called()

    def test_launch_without_focus_never_sends_key(self):
        self.launch.return_value.returncode = 0
        self.assertFalse(self.mic.begin(app="skydive")["ok"])
        self.mic._hk.tap.assert_not_called()

    def test_antigravity_still_requires_accessibility(self):
        self.front.return_value = "com.google.antigravity"
        self.mic._hk.trusted.return_value = False
        self.assertFalse(self.mic.begin(app="antigravity")["triggered"])
        self.mic.end()
        self.mic._hk.tap.assert_not_called()

class SkyVoiceTests(unittest.TestCase):
    def check(self, states, wanted, front=789):
        from skydive_voice import set_voice
        self.press = Mock()
        self.fallback = Mock()
        def menu(pid, visit):
            self.assertEqual(pid,789)
            return visit(states.pop(0),self.press)
        with patch("skydive_voice._voice_item",side_effect=menu),patch("skydive_voice.time.sleep"):
            return set_voice(789,wanted,lambda:front,self.fallback)

    def test_confirm_both_actions(self):
        for wanted in (True,False):
            self.assertEqual(self.check([not wanted,not wanted,wanted],wanted),"confirmed")
            self.press.assert_called_once()
            self.fallback.assert_not_called()

    def test_no_double_toggle(self):
        for wanted in (True,False):
            self.assertEqual(self.check([wanted],wanted),"already")
            self.press.assert_not_called()
            self.fallback.assert_not_called()

    def test_unconfirmed_and_focus_switch(self):
        with self.assertRaises(RuntimeError):
            self.check([True]*19,False)
        self.press.assert_called_once()
        self.fallback.assert_not_called()
        with self.assertRaises(RuntimeError):
            self.check([False],True,123)
        self.press.assert_not_called()
