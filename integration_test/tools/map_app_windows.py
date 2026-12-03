#!/usr/bin/env python3
"""Maps the app's top-level windows on a bare Xvfb display.

A Flutter GTK app on a display without a window manager keeps its window
unmapped, and the integration-test binding then never gets a rendered surface.
This helper runs beside the test for a minute, mapping (and raising) every
top-level window that is at least 1000x600 — the app's shell window.
"""
import sys
import time

from Xlib import X, display

WIDTH = 1000
HEIGHT = 600
SECONDS = 90


def main() -> int:
    display_name = sys.argv[1] if len(sys.argv) > 1 else None
    d = display.Display(display_name)
    root = d.screen().root
    deadline = time.time() + SECONDS
    mapped = 0
    while time.time() < deadline:
        try:
            for window in root.query_tree().children:
                try:
                    geometry = window.get_geometry()
                    if geometry.width < WIDTH or geometry.height < HEIGHT:
                        continue
                    attrs = window.get_attributes()
                    if attrs.map_state == X.IsViewable and mapped > 0:
                        continue
                    window.map()
                    window.configure(
                        width=geometry.width, height=geometry.height,
                        x=0, y=0,
                    )
                    window.set_input_focus(X.RevertToParent, X.CurrentTime)
                    d.sync()
                    mapped += 1
                    print(f"mapped window {window.id} "
                          f"{geometry.width}x{geometry.height}", flush=True)
                except Exception:
                    continue
        except Exception:
            pass
        time.sleep(0.5)
    print(f"mapped {mapped} window(s)", flush=True)
    return 0


if __name__ == "__main__":
    sys.exit(main())
