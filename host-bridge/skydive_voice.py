"""Read and press only Skydive's Voice menu item, never Stop Skydive or Dictation."""
import ctypes as c
import time
from contextlib import ExitStack


def _voice_item(pid, action):
    ptr = c.c_void_p
    ax = c.CDLL("/System/Library/Frameworks/ApplicationServices.framework/ApplicationServices")
    cf = c.CDLL("/System/Library/Frameworks/CoreFoundation.framework/CoreFoundation")
    ax.AXUIElementCreateApplication.argtypes = [c.c_int]
    ax.AXUIElementCreateApplication.restype = ptr
    ax.AXUIElementCopyAttributeValue.argtypes = [ptr, ptr, c.POINTER(ptr)]
    ax.AXUIElementPerformAction.argtypes = [ptr, ptr]
    ax.AXUIElementSetMessagingTimeout.argtypes = [ptr, c.c_float]
    cf.CFRelease.argtypes = [ptr]
    cf.CFStringCreateWithCString.argtypes = [ptr,c.c_char_p,c.c_uint32]
    cf.CFStringCreateWithCString.restype = ptr
    cf.CFArrayGetCount.argtypes = [ptr]
    cf.CFArrayGetCount.restype = c.c_long
    cf.CFArrayGetValueAtIndex.argtypes = [ptr,c.c_long]
    cf.CFArrayGetValueAtIndex.restype = ptr
    cf.CFEqual.argtypes = [ptr,ptr]
    cf.CFEqual.restype = c.c_bool
    with ExitStack() as stack:
        def own(p):
            if p:
                stack.callback(cf.CFRelease,p)
            return p
        names = {}
        def name(text):
            if text not in names:
                names[text] = own(cf.CFStringCreateWithCString(None,text.encode(),0x08000100))
            return names[text]
        def attr(node,key):
            value = ptr()
            if node and not ax.AXUIElementCopyAttributeValue(node,name(key),c.byref(value)):
                return own(value.value)
        def children(node):
            array = attr(node,"AXChildren")
            if array:
                for i in range(min(cf.CFArrayGetCount(array),128)):
                    yield cf.CFArrayGetValueAtIndex(array,i)
        def same(value,expected):
            return bool(value and cf.CFEqual(value,expected))
        app = own(ax.AXUIElementCreateApplication(pid))
        if not app:
            return None
        ax.AXUIElementSetMessagingTimeout(app,0.3)
        yes = ptr.in_dll(cf,"kCFBooleanTrue")
        for bar_item in children(attr(app,"AXMenuBar")):
            for menu in children(bar_item):
                if not same(attr(menu,"AXRole"),name("AXMenu")):
                    continue
                for item in children(menu):
                    title = attr(item,"AXTitle")
                    for active,command in [(False,"Start Voice"),(True,"Stop Voice")]:
                        if not same(title,name(command)):
                            continue
                        def press():
                            if not (same(attr(app,"AXFrontmost"),yes)
                                    and same(attr(item,"AXEnabled"),yes)
                                    and same(attr(item,"AXTitle"),name(command))):
                                raise RuntimeError("Skydive 语音菜单状态已改变")
                            return ax.AXUIElementPerformAction(item,name("AXPress"))
                        return action(active,press)
    return None


def set_voice(pid, recording, front_pid, shortcut):
    def perform(active,press):
        if active == recording:
            return "already"
        if front_pid() != pid:
            raise RuntimeError("请先切到 Skydive")
        # Even a timeout can follow a successful action. Never blindly double-toggle.
        press()
        return "pressed"

    result = _voice_item(pid,perform)
    if result is None:
        # Unknown layout or localized title. The fallback rechecks PID before posting.
        shortcut()
        return "shortcut"
    if result == "already":
        return "already"
    for _ in range(18):
        time.sleep(0.1)
        if _voice_item(pid,lambda active,press: active) is recording:
            return "confirmed"
    raise RuntimeError("Skydive 未确认" + ("开始录音" if recording else "停止录音"))
