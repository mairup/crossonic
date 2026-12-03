#!/usr/bin/env python3
"""Drives the native GTK folder chooser for the Linux local-folder integration test.

The app opens `file_selector`'s folder dialog (a GTK FileChooser in SELECT_FOLDER
mode) when the first-run card's "Choose folder" is tapped. Under Xvfb with no
window manager the app window arrives unmapped and carries no WM_NAME, so windows
are identified by geometry: the app is the large top-level, the folder dialog is a
mid-sized top-level that appears after it. The dialog gets X input focus, Ctrl+L
opens the location entry, the target folder is typed, Return navigates/selects, and
the confirm button in the bottom-right action area accepts it.

Every step is logged so a failure is explainable from the driver log.
"""
import os
import sys
import time

from Xlib import X, XK, display

DISPLAY = os.environ["DISPLAY"]
TARGET = os.environ["CROSSONIC_TEST_MUSIC_DIR"]
LOG = os.environ.get("CROSSONIC_TEST_DRIVER_LOG", "/tmp/crossonic_runs/local_folder_driver.log")


def log(msg):
    line = f"{time.strftime('%H:%M:%S')} {msg}"
    print(line, flush=True)
    try:
        with open(LOG, "a") as f:
            f.write(line + "\n")
    except Exception:
        pass


# punctuation needs its keysym NAME: string_to_keysym(' ') and ('/') are 0,
# which silently drops the character and mangles the typed path
SPECIAL = {
    " ": "space",
    ".": "period",
    "/": "slash",
    "-": "minus",
    "_": "underscore",
    ":": "colon",
    ",": "comma",
    "?": "question",
    "!": "exclam",
    "(": "parenleft",
    ")": "parenright",
    "'": "apostrophe",
    "&": "ampersand",
    "+": "plus",
    "=": "equal",
    "@": "at",
    "#": "numbersign",
    "~": "asciitilde",
}


def keysym_for(ch):
    name = SPECIAL.get(ch)
    if name is not None:
        return XK.string_to_keysym(name)
    ks = XK.string_to_keysym(ch)
    if ks == 0:
        ks = XK.string_to_keysym(ch.lower())
    return ks


def key(ch):
    ks = keysym_for(ch)
    kc = d.keysym_to_keycode(ks)
    if kc == 0:
        log(f"no keycode for {ch!r}")
        return
    # '_', '?', ':' … share a keycode with an unshifted key: only the shifted
    # level produces the wanted character, so check the keyboard map
    shift = d.keysym_to_keycode(XK.string_to_keysym("Shift_L"))
    need_shift = ch.isupper()
    try:
        if d.keycode_to_keysym(kc, 0) != ks and d.keycode_to_keysym(kc, 1) == ks:
            need_shift = True
    except Exception:
        pass
    if need_shift:
        d.xtest_fake_input(X.KeyPress, detail=shift)
        d.xtest_fake_input(X.KeyPress, detail=kc)
        d.xtest_fake_input(X.KeyRelease, detail=kc)
        d.xtest_fake_input(X.KeyRelease, detail=shift)
    else:
        d.xtest_fake_input(X.KeyPress, detail=kc)
        d.xtest_fake_input(X.KeyRelease, detail=kc)
    d.flush()


def chord(keys):
    kcs = []
    for part in keys.split("+"):
        kc = d.keysym_to_keycode(XK.string_to_keysym(part))
        if kc == 0:
            log(f"no keycode for {part!r}")
            return
        kcs.append(kc)
    for kc in kcs:
        d.xtest_fake_input(X.KeyPress, detail=kc)
    for kc in reversed(kcs):
        d.xtest_fake_input(X.KeyRelease, detail=kc)
    d.flush()


d = display.Display(DISPLAY)
root = d.screen().root


def toplevels():
    try:
        return root.query_tree().children
    except Exception:
        return []


def geom(w):
    try:
        g = w.get_geometry()
        return g.width, g.height
    except Exception:
        return 0, 0


def find_app():
    for w in toplevels():
        width, height = geom(w)
        if width >= 1000 and height >= 600:
            return w
    return None


def find_dialog(app_id):
    for w in toplevels():
        if w.id == app_id:
            continue
        width, height = geom(w)
        if 300 <= width <= 1200 and height >= 200:
            return w
    return None


def map_and_focus(w, label):
    try:
        w.map()
        d.flush()
    except Exception as e:
        log(f"{label}: map failed {e}")
    try:
        d.set_input_focus(w, X.RevertToParent, X.CurrentTime)
        d.flush()
    except Exception as e:
        log(f"{label}: focus failed {e}")


def click(x, y):
    d.xtest_fake_input(X.MotionNotify, detail=0, time=X.CurrentTime, root=root, x=x, y=y)
    d.xtest_fake_input(X.ButtonPress, detail=1, time=X.CurrentTime, root=root, x=x, y=y)
    d.xtest_fake_input(X.ButtonRelease, detail=1, time=X.CurrentTime, root=root, x=x, y=y)
    d.flush()


# 1. app window: a cold bundle build can take minutes, so the deadline covers it.
app_win = None
deadline = time.time() + 900
last_beat = 0.0
while time.time() < deadline:
    app_win = find_app()
    if app_win is not None:
        break
    if time.time() - last_beat > 20:
        last_beat = time.time()
        log(f"waiting for app window; toplevels={[(w.id, geom(w)) for w in toplevels()]}")
    time.sleep(0.3)
if app_win is None:
    log("FATAL app window never appeared")
    sys.exit(2)
log(f"app window {app_win.id} geom={geom(app_win)}")
map_and_focus(app_win, "app")
app_id = app_win.id

# 2. folder dialog: it opens after the test taps the card's button.
dlg = None
deadline = time.time() + 300
last_beat = 0.0
while time.time() < deadline:
    dlg = find_dialog(app_id)
    if dlg is not None:
        break
    if time.time() - last_beat > 20:
        last_beat = time.time()
        log(f"waiting for folder dialog; toplevels={[(w.id, geom(w)) for w in toplevels()]}")
    time.sleep(0.3)
if dlg is None:
    log("FATAL folder dialog never appeared")
    sys.exit(3)
log(f"folder dialog {dlg.id} geom={geom(dlg)}")
map_and_focus(dlg, "dialog")
time.sleep(2.0)  # let the chooser settle before any keystroke

# 3. Ctrl+L opens the location entry; type the folder and accept it. In a
# SELECT_FOLDER chooser Return on a directory path selects it and closes the
# dialog; if it navigates instead, the confirm button below finishes the job.
chord("Control_L+l")
time.sleep(0.5)
for ch in TARGET:
    key(ch)
    time.sleep(0.05)
time.sleep(0.5)
log(f"typed folder {TARGET!r}")
chord("Return")
time.sleep(2.0)

if find_dialog(app_id) is None:
    log("dialog closed after Return — folder accepted")
    sys.exit(0)

# the location entry leaves focus in the list, so click the confirm button in
# the bottom-right action area (the folder chooser's is Choose/Select)
g = dlg.get_geometry()
click(g.x + g.width - 74, g.y + g.height - 26)
time.sleep(2)
if find_dialog(app_id) is not None:
    log("confirm click did not close the dialog; sending Return")
    chord("Return")
    time.sleep(1)
    if find_dialog(app_id) is not None:
        log("FATAL dialog still open after Return")
        sys.exit(4)
    log("dialog closed after Return")
else:
    log("confirm clicked — dialog closed")
