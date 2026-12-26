"""Clear only a recognized chat composer in the front window. Never send global select/delete keys."""
import ctypes as c
import re
import subprocess
import time
from contextlib import ExitStack
from mic_relay import front_bundle_id


class Range(c.Structure):
    _fields_ = [("location", c.c_long), ("length", c.c_long)]


def _draft_size(length, is_blank_line):
    # ProseMirror exposes its empty paragraph as one LF on macOS.
    return 0 if length == 1 and is_blank_line() else length


def clear_draft(dry_run=False):
    return not dry_run and draft_status(clear=True) == "草稿已清空"


def _front_pid(bundle):
    if front_bundle_id() != bundle:
        return None
    asn = subprocess.check_output(["lsappinfo", "front"], text=True, timeout=1).strip()
    info = subprocess.check_output(["lsappinfo", "info", "-only", "pid", asn], text=True, timeout=1)
    if front_bundle_id() != bundle:
        return None
    match = re.search(r"\bpid\s*=\s*(\d+)", info)
    return int(match[1]) if match else None


def antigravity_window():
    """Return the front Antigravity PID and window number without reading window titles."""
    return _front_window("com.google.antigravity")


def _front_window(bundle):
    pid = _front_pid(bundle)
    if not pid:
        return None
    cg = c.CDLL("/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics")
    cf = c.CDLL("/System/Library/Frameworks/CoreFoundation.framework/CoreFoundation")
    ptr = c.c_void_p
    cg.CGWindowListCopyWindowInfo.argtypes = [c.c_uint32, c.c_uint32]
    cg.CGWindowListCopyWindowInfo.restype = ptr
    cf.CFArrayGetCount.argtypes = [ptr]
    cf.CFArrayGetCount.restype = c.c_long
    cf.CFArrayGetValueAtIndex.argtypes = [ptr, c.c_long]
    cf.CFArrayGetValueAtIndex.restype = ptr
    cf.CFDictionaryGetValue.argtypes = [ptr, ptr]
    cf.CFDictionaryGetValue.restype = ptr
    cf.CFNumberGetValue.argtypes = [ptr, c.c_int, ptr]
    cf.CFNumberGetValue.restype = c.c_bool
    cf.CFRelease.argtypes = [ptr]
    def number(row, key):
        value = cf.CFDictionaryGetValue(row, ptr.in_dll(cg, key))
        out = c.c_long()
        if value and cf.CFNumberGetValue(value, 10, c.byref(out)):
            return out.value
    windows = cg.CGWindowListCopyWindowInfo(1 | 16, 0)
    if not windows:
        return None
    try:
        for i in range(cf.CFArrayGetCount(windows)):
            row = cf.CFArrayGetValueAtIndex(windows, i)
            if number(row, "kCGWindowLayer") != 0:
                continue
            if number(row, "kCGWindowOwnerPID") != pid:
                return None
            ident = number(row, "kCGWindowNumber")
            return (pid, ident) if ident else None
    finally:
        cf.CFRelease(windows)


def _inside_antigravity_composer(node, parent, is_card):
    # The Electron app also exposes code, terminal and search editors.
    for _ in range(8):
        node = parent(node)
        if not node:
            break
        if is_card(node):
            return True
    return False


def _window_composer(window, role, children, matches):
    # Walk from the bottom of the front window, where the thread footer lives.
    # Do not follow auxiliary windows, hidden dialogs or unrelated text inputs.
    pending = [window]
    for _ in range(800):
        if not pending:
            break
        node = pending.pop()
        kind = role(node)
        if kind == "AXTextArea":
            if matches(node):
                return node
        elif kind not in ("AXTextField", "AXSearchField", "AXStaticText", "AXButton",
                          "AXMenu", "AXSheet", "AXDialog", "AXToolbar"):
            pending.extend(children(node))
    return None


def _manual_return_allowed(role, has_sheet):
    if has_sheet or role not in ("AXApplication", "AXWindow", "AXWebArea", "AXGroup", ""):
        return False
    try:
        return subprocess.check_output(
            ["/usr/bin/defaults", "read", "local.vibewand.desktop", "AntigravityWindowReturn"],
            stderr=subprocess.DEVNULL, text=True, timeout=1).strip() == "1"
    except (OSError, subprocess.SubprocessError):
        return False


def focus_chatgpt():
    return draft_status(focus_only=True) == "草稿框已聚焦"


class Point(c.Structure):
    _fields_ = [("x", c.c_double), ("y", c.c_double)]


def _click_chat_editor(ax, editor, attr, own, same, valid):
    # Web accessibility focus can stay on ProseMirror while a preview has
    # keyboard focus. Hit-test the actual text surface, never a footer button.
    ptr = c.c_void_p
    pos, size = Point(), Point()
    for key, kind, dest in ((b"AXPosition", 1, pos), (b"AXSize", 2, size)):
        value = attr(editor, key)
        if not value or not ax.AXValueGetValue(value, kind, c.byref(dest)):
            return False
    if not (20 <= size.x <= 10000 and 6 <= size.y <= 10000):
        return False
    ax.AXUIElementCreateSystemWide.restype = ptr
    system = own(ax.AXUIElementCreateSystemWide())
    if not system:
        return False
    ax.AXUIElementCopyElementAtPosition.argtypes = [ptr, c.c_float, c.c_float, c.POINTER(ptr)]
    ax.CGEventCreateMouseEvent.argtypes = [ptr, c.c_uint32, Point, c.c_uint32]
    ax.CGEventCreateMouseEvent.restype = ptr
    ax.CGEventSetIntegerValueField.argtypes = [ptr, c.c_uint32, c.c_int64]
    ax.CGEventPost.argtypes = [c.c_uint32, ptr]
    ax.CGEventCreate.argtypes = [ptr]
    ax.CGEventCreate.restype = ptr
    ax.CGEventGetLocation.argtypes = [ptr]
    ax.CGEventGetLocation.restype = Point
    pt = Point(pos.x + size.x * .65, pos.y + size.y * .5)
    def hits_editor():
        hit = ptr()
        if ax.AXUIElementCopyElementAtPosition(system, pt.x, pt.y, c.byref(hit)):
            return False
        node = own(hit.value)
        for _ in range(6):
            if same(node, editor):
                return True
            if not node:
                break
            node = attr(node, b"AXParent")
        return False
    if not hits_editor():
        return False
    events = [own(ax.CGEventCreateMouseEvent(None, kind, pt, 0)) for kind in (1, 2)]
    if not all(events) or not valid() or not hits_editor():
        return False
    snapshot = own(ax.CGEventCreate(None))
    origin = ax.CGEventGetLocation(snapshot) if snapshot else None
    for event in events:
        ax.CGEventSetIntegerValueField(event, 1, 1)  # kCGMouseEventClickState
    # Electron needs WindowServer to route the mouse down to the web view.
    if not valid() or not hits_editor():
        return False
    ax.CGEventPost(0, events[0])
    time.sleep(.035)
    ax.CGEventPost(0, events[1])
    time.sleep(.09)
    if origin:
        snapshot = own(ax.CGEventCreate(None))
        current = ax.CGEventGetLocation(snapshot) if snapshot else None
        if current and abs(current.x - pt.x) < 2 and abs(current.y - pt.y) < 2:
            move = own(ax.CGEventCreateMouseEvent(None, 5, origin, 0))
            if move:
                ax.CGEventPost(0, move)
    return True


def _opaque_chat_return(pid, initial, validate):
    from mic_relay import Hotkey, PROFILES
    if not initial or initial[0] != pid:
        return False
    try:
        opt = subprocess.check_output(["/usr/bin/defaults", "read", "local.vibewand.desktop",
                                       "ChatGPTWindowReturn"], text=True,
                                      stderr=subprocess.DEVNULL, timeout=1)
    except (OSError, subprocess.SubprocessError):
        return False
    if opt.strip() != "1":
        return False
    keyboard = Hotkey()
    if _front_window(PROFILES["chatgpt"]) != initial or not validate():
        return False
    keyboard.tap("enter")
    return True


def chatgpt_return():
    """Focus this window's composer even when empty. Never replay a Return."""
    return draft_status(target="chatgpt", send=True)


def draft_status(*, clear=False, target="chatgpt", send=False, focus_only=False, expected_window=None):
    from mic_relay import PROFILES
    names = {"chatgpt": "ChatGPT", "gemini": "Gemini", "antigravity": "Antigravity"}
    if target not in names:
        return "不支持清空草稿"
    chat_return = send and target == "chatgpt"
    if send and (clear or focus_only or (not chat_return and (
            target != "antigravity" or not expected_window or antigravity_window() != expected_window))):
        return "请回到原录音窗口"
    name = names[target]
    gemini = target == "gemini"
    pid = _front_pid(PROFILES[target])
    if not pid:
        return "请先切到 " + name
    missing = "请点选草稿输入框"
    with ExitStack() as stack:
        ax = c.CDLL("/System/Library/Frameworks/ApplicationServices.framework/ApplicationServices")
        cf = c.CDLL("/System/Library/Frameworks/CoreFoundation.framework/CoreFoundation")
        proc = c.CDLL("/usr/lib/libproc.dylib")
        ptr = c.c_void_p
        cf.CFRelease.argtypes = [ptr]
        cf.CFStringCreateWithCString.argtypes = [ptr, c.c_char_p, c.c_uint32]
        cf.CFStringCreateWithCString.restype = ptr
        cf.CFEqual.argtypes = [ptr, ptr]
        cf.CFEqual.restype = c.c_bool
        cf.CFNumberGetValue.argtypes = [ptr, c.c_int, ptr]
        cf.CFNumberGetValue.restype = c.c_bool
        ax.AXIsProcessTrusted.restype = c.c_bool
        if not ax.AXIsProcessTrusted():
            return "请开启辅助功能"
        ax.AXUIElementCreateApplication.restype = ptr
        cf.CFArrayGetCount.argtypes = [ptr]
        cf.CFArrayGetCount.restype = c.c_long
        cf.CFArrayGetValueAtIndex.argtypes = [ptr, c.c_long]
        cf.CFArrayGetValueAtIndex.restype = ptr
        cf.CFStringHasPrefix.argtypes = [ptr, ptr]
        cf.CFStringHasPrefix.restype = c.c_bool
        ax.AXUIElementCopyAttributeValue.argtypes = [ptr, ptr, c.POINTER(ptr)]
        ax.AXUIElementSetAttributeValue.argtypes = [ptr, ptr, ptr]
        ax.AXValueGetValue.argtypes = [ptr, c.c_int, ptr]
        ax.AXValueGetValue.restype = c.c_bool
        ax.AXValueCreate.argtypes = [c.c_int, ptr]
        ax.AXValueCreate.restype = ptr

        def own(value):
            if value:
                stack.callback(cf.CFRelease, value)
            return value

        def string(value):
            return own(cf.CFStringCreateWithCString(None, value, 0x08000100))

        def attr(element, key):
            value = ptr()
            if element and ax.AXUIElementCopyAttributeValue(element, string(key), c.byref(value)) == 0:
                return own(value.value)
            return None

        def same(a, b):
            return bool(a and b and cf.CFEqual(a, b))

        def items(array):
            if array:
                for index in range(cf.CFArrayGetCount(array)):
                    yield cf.CFArrayGetValueAtIndex(array, index)

        def is_composer(el):
            if not same(attr(el, b"AXRole"), text_area):
                return False
            if target == "antigravity":
                return _inside_antigravity_composer(
                    el, lambda node: attr(node, b"AXParent"),
                    lambda node: any(same(v, card) for v in items(attr(node, b"AXDOMClassList"))))
            if gemini:
                # Gemini's native composer has no DOM classes. Require its
                # focused, nested scroll views in the standard chat split pane.
                node = el
                for role in gemini_path:
                    node = attr(node, b"AXParent")
                    if not same(attr(node, b"AXRole"), role):
                        return False
                return same(attr(window, b"AXSubrole"), standard_window)
            if not any(same(v, prose) for v in items(attr(el, b"AXDOMClassList"))):
                return False
            parent = attr(el, b"AXParent")
            return any(cf.CFStringHasPrefix(v, body) for v in items(attr(parent, b"AXDOMClassList")))

        cf.CFStringGetCString.argtypes = [ptr, ptr, c.c_long, c.c_uint32]
        cf.CFStringGetCString.restype = c.c_bool

        def role(node):
            value = attr(node, b"AXRole")
            buf = c.create_string_buffer(96)
            if value and cf.CFStringGetCString(value, buf, len(buf), 0x08000100):
                return buf.value.decode("utf-8", "replace")
            return ""

        def find_editor(focus):
            if is_composer(focus):
                return focus
            if target == "antigravity" and (send or focus_only) and window:
                # The dictation panel may return focus to the enclosing web area.
                # Never redirect Enter from another editor, dialog or terminal.
                if role(focus) not in ("AXWebArea", "AXGroup", "AXWindow") or list(items(attr(window, b"AXSheets"))):
                    return None
                return _window_composer(window, role,
                                        lambda node: items(attr(node, b"AXChildren")), is_composer)
            if target != "chatgpt" or not window:
                return None
            # A preview or code viewer can itself expose a text area.
            # Only Return may leave it, never a delete/clear operation.
            if role(focus) == "AXTextArea" and not chat_return:
                return None
            if role(focus) in ("AXTextField", "AXSearchField", "AXComboBox",
                               "AXMenuItem", "AXSheet", "AXDialog"):
                return None
            if list(items(attr(window, b"AXSheets"))):
                return None
            return _window_composer(window, role,
                                    lambda node: items(attr(node, b"AXChildren")), is_composer)

        path = c.create_string_buffer(4096)
        if not proc.proc_pidpath(pid, path, len(path)) or not path.value.endswith(f"/{name}.app/Contents/MacOS/{name}".encode()):
            return missing
        app = own(ax.AXUIElementCreateApplication(pid))
        text_area = string(b"AXTextArea")
        prose, body = string(b"ProseMirror"), string(b"ComposerLayoutBody-")
        window = attr(app, b"AXFocusedWindow")
        focus = attr(app, b"AXFocusedUIElement")
        if gemini:
            gemini_path = [string(v) for v in (b"AXScrollArea", b"AXScrollArea", b"AXGroup", b"AXSplitGroup")]
            standard_window = string(b"AXStandardWindow")
        card = string(b"surface-composer-card")
        def post_return(validate):
            ax.CGEventCreateKeyboardEvent.argtypes = [ptr, c.c_uint16, c.c_bool]
            ax.CGEventCreateKeyboardEvent.restype = ptr
            ax.CGEventSetFlags.argtypes = [ptr, c.c_uint64]
            ax.CGEventPostToPid.argtypes = [c.c_int, ptr]
            keys = [own(ax.CGEventCreateKeyboardEvent(None, 36, down)) for down in (True, False)]
            if not all(keys) or not validate():
                return missing
            for event in keys:
                ax.CGEventSetFlags(event, 0)
            if pid != expected_window[0] or antigravity_window() != expected_window:
                return "请回到原录音窗口"
            ax.CGEventPostToPid(pid, keys[0])
            time.sleep(0.05)
            ax.CGEventPostToPid(pid, keys[1])
            return "已按回车"

        def unobstructed():
            return bool(window and not list(items(attr(window, b"AXSheets")))
                        and not same(attr(window, b"AXModal"), ptr.in_dll(cf, "kCFBooleanTrue"))
                        and not same(attr(window, b"AXSubrole"), string(b"AXDialog")))

        # After a login or app restart Electron can expose a window with
        # neither an editor nor a focused role. Request the accessibility
        # tree on the verified app and retry only discovery, never Return.
        if chat_return and window and not unobstructed():
            return missing
        editor = find_editor(focus)
        if target == "chatgpt" and app and not editor and (not window or not role(focus)
                or role(focus) in ("AXWindow", "AXWebArea", "AXGroup", "AXApplication")):
            original = window
            initial = _front_window(PROFILES[target]) if chat_return and not role(focus) else None
            enabled = ptr.in_dll(cf, "kCFBooleanTrue")
            ax.AXUIElementSetAttributeValue(app, string(b"AXManualAccessibility"), enabled)
            if not role(focus):
                ax.AXUIElementSetAttributeValue(app, string(b"AXEnhancedUserInterface"), enabled)
            for delay in (.05, .10, .18):
                time.sleep(delay)
                if not same(attr(app, b"AXFrontmost"), enabled):
                    return missing
                window = attr(app, b"AXFocusedWindow")
                if not window:
                    continue
                if original and not same(window, original) or not unobstructed():
                    return missing
                original = window
                focus = attr(app, b"AXFocusedUIElement")
                editor = find_editor(focus)
                if editor or role(focus) in ("AXTextField", "AXSearchField", "AXComboBox",
                                             "AXMenuItem", "AXSheet", "AXDialog"):
                    break
            if not editor and initial and not role(focus):
                def opaque():
                    current = attr(app, b"AXFocusedWindow")
                    return (same(attr(app, b"AXFrontmost"), enabled)
                            and ((not current and not original) or
                                 (same(current, original) and same(current, window) and unobstructed()))
                            and not role(attr(app, b"AXFocusedUIElement")))
                if _opaque_chat_return(pid, initial, opaque):
                    print("[chat-return] same-window Return", flush=True)
                    return "已按回车"
        if not editor:
            if chat_return:
                print("[chat-return] no editor, role=" + role(focus), flush=True)
            if send and target == "antigravity" and _manual_return_allowed(role(focus), bool(list(items(attr(window, b"AXSheets"))))):
                def unchanged():
                    current = attr(app, b"AXFocusedUIElement")
                    return (same(current, focus) or not current and not focus) and not list(items(attr(window, b"AXSheets")))
                return post_return(unchanged)
            return missing

        def same_window():
            return ((not chat_return or unobstructed())
                    and same(attr(app, b"AXFrontmost"), ptr.in_dll(cf, "kCFBooleanTrue"))
                    and same(attr(app, b"AXFocusedWindow"), window)
                    and same(attr(editor, b"AXWindow"), window)
                    and is_composer(editor))

        def still_target():
            return same_window() and same(attr(app, b"AXFocusedUIElement"), editor)

        if chat_return and not same(focus, editor):
            def unchanged_focus():
                current = attr(app, b"AXFocusedUIElement")
                return same_window() and (same(current, focus) or not current and not focus)
            clicked = _click_chat_editor(ax, editor, attr, own, same, unchanged_focus)
            print("[chat-return] role=%s click=%s" % (role(focus), clicked), flush=True)
            if not clicked:
                return missing
            for _ in range(8):
                if still_target():
                    focus = editor
                    break
                time.sleep(.025)
            else:
                return missing
        if chat_return:
            # Inline suggestions are not counted as draft text. Preserve the
            # current selection and let ChatGPT handle exactly one normal Return.
            from mic_relay import Hotkey
            keyboard = Hotkey()
            if not still_target():
                return missing
            keyboard.tap("enter")
            return "已按回车"
        if target in ("chatgpt", "antigravity") and not same(focus, editor):
            current = attr(app, b"AXFocusedUIElement")
            if not same_window() or (current or focus) and not same(current, focus):
                return missing
            ax.AXUIElementSetAttributeValue(editor, string(b"AXFocused"), ptr.in_dll(cf, "kCFBooleanTrue"))
            for _ in range(10):
                if same(attr(app, b"AXFocusedUIElement"), editor):
                    break
                time.sleep(0.03)
            else:
                return missing
            focus = editor
        if focus_only:
            return "草稿框已聚焦" if still_target() else missing

        newline = string(b"\n")

        def count():
            value = attr(editor, b"AXNumberOfCharacters")
            size = c.c_long()
            if value and cf.CFNumberGetValue(value, 10, c.byref(size)):
                return size.value if gemini else _draft_size(size.value, lambda: same(attr(editor, b"AXValue"), newline))
            return None

        if not still_target():
            return missing
        size = count()
        if size is None or size < 0:
            return missing
        if not size:
            return "草稿已为空"
        if send:
            return post_return(lambda: still_target() and count() == size)
        if not clear:
            return "草稿框已识别"
        failed = "草稿未清空，请重试"
        if not still_target() or count() != size:
            return missing

        def emptied():
            for _ in range(6):
                time.sleep(0.04)
                if count() == 0:
                    return True
            return False

        # Set just the composer's editable value. Some web views acknowledge
        # AXSelectedText changes without applying them to their document.
        if not ax.AXUIElementSetAttributeValue(editor, string(b"AXValue"), string(b"")) and emptied():
            return "草稿已清空"
        if not same(focus, editor) or not still_target() or count() != size:
            return failed

        # Web editors may require a real editing event. Only post Backspace
        # to the target process after reading back a full selection in the same composer.
        key = string(b"AXSelectedTextRange")
        selection = own(ax.AXValueCreate(4, c.byref(Range(0, size))))
        if not selection or ax.AXUIElementSetAttributeValue(editor, key, selection):
            return failed
        ax.CGEventCreateKeyboardEvent.argtypes = [ptr, c.c_uint16, c.c_bool]
        ax.CGEventCreateKeyboardEvent.restype = ptr
        ax.CGEventSetFlags.argtypes = [ptr, c.c_uint64]
        ax.CGEventPostToPid.argtypes = [c.c_int, ptr]
        events = [own(ax.CGEventCreateKeyboardEvent(None, 51, down)) for down in (True, False)]
        for _ in range(5):
            time.sleep(0.03)
            actual = Range()
            value = attr(editor, b"AXSelectedTextRange")
            if (value and ax.AXValueGetValue(value, 4, c.byref(actual))
                    and actual.location == 0 and actual.length == size):
                if all(events) and still_target() and count() == size:
                    for event in events:
                        ax.CGEventSetFlags(event, 0)
                        ax.CGEventPostToPid(pid, event)
                    if emptied():
                        return "草稿已清空"
                break
        caret = own(ax.AXValueCreate(4, c.byref(Range(size, 0))))
        if caret and count() == size and still_target():
            ax.AXUIElementSetAttributeValue(editor, key, caret)
        return failed
