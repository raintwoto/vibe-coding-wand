"""Clear only the ChatGPT composer in the front window. Never send global select/delete keys."""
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


def _chatgpt_pid():
    if front_bundle_id() != "com.openai.codex":
        return None
    asn = subprocess.check_output(["lsappinfo", "front"], text=True, timeout=1).strip()
    info = subprocess.check_output(["lsappinfo", "info", "-only", "pid", asn], text=True, timeout=1)
    match = re.search(r"\bpid\s*=\s*(\d+)", info)
    return int(match[1]) if match else None


def draft_status(*, clear=False):
    pid = _chatgpt_pid()
    if not pid:
        return "请先切到 ChatGPT"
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
            if not any(same(v, prose) for v in items(attr(el, b"AXDOMClassList"))):
                return False
            parent = attr(el, b"AXParent")
            return any(cf.CFStringHasPrefix(v, body) for v in items(attr(parent, b"AXDOMClassList")))

        def find_editor(focus):
            if is_composer(focus):
                return focus
            # ChatGPT frequently reports the web view itself after dictation.
            # Never follow a focused search box, dialog or another editor.
            if not same(attr(focus, b"AXRole"), web_area):
                return None
            pending = [focus]
            for _ in range(400):
                if not pending:
                    break
                node = pending.pop()
                if is_composer(node):
                    return node
                pending.extend(items(attr(node, b"AXChildren")))
            return None

        path = c.create_string_buffer(4096)
        if not proc.proc_pidpath(pid, path, len(path)) or not path.value.endswith(b"/ChatGPT.app/Contents/MacOS/ChatGPT"):
            return missing
        app = own(ax.AXUIElementCreateApplication(pid))
        text_area, web_area = string(b"AXTextArea"), string(b"AXWebArea")
        prose, body = string(b"ProseMirror"), string(b"ComposerLayoutBody-")
        window = attr(app, b"AXFocusedWindow")
        focus = attr(app, b"AXFocusedUIElement")
        editor = find_editor(focus)
        if not editor:
            return missing

        def still_target():
            return (same(attr(app, b"AXFrontmost"), ptr.in_dll(cf, "kCFBooleanTrue"))
                    and same(attr(app, b"AXFocusedWindow"), window)
                    and same(attr(app, b"AXFocusedUIElement"), focus)
                    and same(attr(editor, b"AXWindow"), window)
                    and is_composer(editor))

        newline = string(b"\n")

        def count():
            value = attr(editor, b"AXNumberOfCharacters")
            size = c.c_long()
            if value and cf.CFNumberGetValue(value, 10, c.byref(size)):
                return _draft_size(size.value, lambda: same(attr(editor, b"AXValue"), newline))
            return None

        if not still_target():
            return missing
        size = count()
        if size is None or size < 0:
            return missing
        if not size:
            return "草稿已为空"
        if not clear:
            return "草稿框已识别"
        failed = "草稿未清空，请重试"
        if not same(focus, editor):
            ax.AXUIElementSetAttributeValue(editor, string(b"AXFocused"), ptr.in_dll(cf, "kCFBooleanTrue"))
            for _ in range(6):
                time.sleep(0.03)
                if same(attr(app, b"AXFocusedUIElement"), editor):
                    focus = editor
                    break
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
        # to ChatGPT after reading back a full selection in the same composer.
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
