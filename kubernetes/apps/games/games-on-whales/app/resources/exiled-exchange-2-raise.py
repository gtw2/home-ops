#!/usr/bin/env python3
# Keeps Exiled Exchange 2's overlay at the top of the X stacking order.
#
# Sway draws EE2's override-redirect overlay above the fullscreen game, but
# Xwayland sends a click to the topmost X window under the pointer, and Sway
# restacks the game above everything whenever it (de)activates it
# (sway/desktop/xwayland.c, set_activated). EE2 never raises its overlay, so
# without this its panels show but every click lands on the game. While EE2
# is not in use its overlay takes no input, so keeping it on top costs the
# game nothing.
#
# Plain Xlib through ctypes, because the image has python3 and libX11 but no
# xdotool.
import ctypes
import sys
import time

xlib = ctypes.CDLL("libX11.so.6")

SUBSTRUCTURE_NOTIFY_MASK = 1 << 19
CREATE_NOTIFY, DESTROY_NOTIFY, MAP_NOTIFY, CONFIGURE_NOTIFY = 16, 17, 19, 22
OVERLAY_CLASS = b"exiled-exchange-2"


class XAnyEvent(ctypes.Structure):
    # The fields MapNotify, ConfigureNotify, CreateNotify and DestroyNotify
    # share: `window` is the window the event is about.
    _fields_ = [
        ("type", ctypes.c_int),
        ("serial", ctypes.c_ulong),
        ("send_event", ctypes.c_int),
        ("display", ctypes.c_void_p),
        ("event", ctypes.c_ulong),
        ("window", ctypes.c_ulong),
    ]


class XEvent(ctypes.Union):
    _fields_ = [("any", XAnyEvent), ("pad", ctypes.c_long * 24)]


class XClassHint(ctypes.Structure):
    _fields_ = [("res_name", ctypes.c_char_p), ("res_class", ctypes.c_char_p)]


class XWindowAttributes(ctypes.Structure):
    _fields_ = [
        ("x", ctypes.c_int), ("y", ctypes.c_int),
        ("width", ctypes.c_int), ("height", ctypes.c_int),
        ("border_width", ctypes.c_int), ("depth", ctypes.c_int),
        ("visual", ctypes.c_void_p), ("root", ctypes.c_ulong),
        ("class_", ctypes.c_int), ("bit_gravity", ctypes.c_int),
        ("win_gravity", ctypes.c_int), ("backing_store", ctypes.c_int),
        ("backing_planes", ctypes.c_ulong), ("backing_pixel", ctypes.c_ulong),
        ("save_under", ctypes.c_int), ("colormap", ctypes.c_ulong),
        ("map_installed", ctypes.c_int), ("map_state", ctypes.c_int),
        ("all_event_masks", ctypes.c_long), ("your_event_mask", ctypes.c_long),
        ("do_not_propagate_mask", ctypes.c_long),
        ("override_redirect", ctypes.c_int), ("screen", ctypes.c_void_p),
    ]


xlib.XOpenDisplay.restype = ctypes.c_void_p
xlib.XOpenDisplay.argtypes = [ctypes.c_char_p]
xlib.XDefaultRootWindow.restype = ctypes.c_ulong
xlib.XDefaultRootWindow.argtypes = [ctypes.c_void_p]
xlib.XSelectInput.argtypes = [ctypes.c_void_p, ctypes.c_ulong, ctypes.c_long]
xlib.XNextEvent.argtypes = [ctypes.c_void_p, ctypes.POINTER(XEvent)]
xlib.XRaiseWindow.argtypes = [ctypes.c_void_p, ctypes.c_ulong]
xlib.XFlush.argtypes = [ctypes.c_void_p]
xlib.XFree.argtypes = [ctypes.c_void_p]
xlib.XQueryTree.argtypes = [
    ctypes.c_void_p, ctypes.c_ulong,
    ctypes.POINTER(ctypes.c_ulong), ctypes.POINTER(ctypes.c_ulong),
    ctypes.POINTER(ctypes.POINTER(ctypes.c_ulong)), ctypes.POINTER(ctypes.c_uint),
]
xlib.XGetClassHint.argtypes = [ctypes.c_void_p, ctypes.c_ulong, ctypes.POINTER(XClassHint)]
xlib.XGetWindowAttributes.argtypes = [
    ctypes.c_void_p, ctypes.c_ulong, ctypes.POINTER(XWindowAttributes)]

# Windows come and go under us; a BadWindow must not end the process, which
# is what Xlib's default error handler does.
ERROR_HANDLER = ctypes.CFUNCTYPE(ctypes.c_int, ctypes.c_void_p, ctypes.c_void_p)
_ignore_errors = ERROR_HANDLER(lambda _dpy, _err: 0)
xlib.XSetErrorHandler(_ignore_errors)


def find_overlay(dpy, root):
    root_ret, parent = ctypes.c_ulong(), ctypes.c_ulong()
    children, count = ctypes.POINTER(ctypes.c_ulong)(), ctypes.c_uint()
    if not xlib.XQueryTree(dpy, root, ctypes.byref(root_ret), ctypes.byref(parent),
                           ctypes.byref(children), ctypes.byref(count)):
        return None
    found = None
    for i in range(count.value):
        window = children[i]
        hint = XClassHint()
        if not xlib.XGetClassHint(dpy, window, ctypes.byref(hint)):
            continue
        is_ee2 = hint.res_class == OVERLAY_CLASS
        attrs = XWindowAttributes()
        if is_ee2 and xlib.XGetWindowAttributes(dpy, window, ctypes.byref(attrs)) \
                and attrs.override_redirect:
            found = window
    if children:
        xlib.XFree(children)
    return found


def main():
    dpy = None
    while not dpy:
        dpy = xlib.XOpenDisplay(None)
        if not dpy:
            time.sleep(2)
    root = xlib.XDefaultRootWindow(dpy)
    xlib.XSelectInput(dpy, root, SUBSTRUCTURE_NOTIFY_MASK)
    print("exiled-exchange-2-raise: watching the X stack", file=sys.stderr, flush=True)

    overlay = find_overlay(dpy, root)
    event = XEvent()
    while True:
        xlib.XNextEvent(dpy, ctypes.byref(event))
        kind, window = event.any.type, event.any.window
        if kind == DESTROY_NOTIFY and window == overlay:
            overlay = None
            continue
        if kind not in (CREATE_NOTIFY, MAP_NOTIFY, CONFIGURE_NOTIFY) or window == overlay:
            continue
        if overlay is None:
            overlay = find_overlay(dpy, root)
            if overlay is None:
                continue
            print(f"exiled-exchange-2-raise: overlay is {overlay:#x}", file=sys.stderr, flush=True)
        xlib.XRaiseWindow(dpy, overlay)
        xlib.XFlush(dpy)


if __name__ == "__main__":
    main()
