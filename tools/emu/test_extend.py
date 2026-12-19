#!/usr/bin/env python3
"""Extended monitors on both sides: arrows on the title bar and dragging off either edge.

    CC_LUA=... python3 tools/emu/test_extend.py [shots_dir]
"""
import os
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import test_phoenix as T  # noqa: E402
from emu import Emu  # noqa: E402

check, text, shot, menu = T.check, T.text, T.shot, T.menu


def title_row(e, title):
    for i, r in enumerate(e.dump()[0]):
        if (" " + title + " ") in r and ("\x1a" in r or "\x1b" in r):
            return i, r
    return None, None


def main():
    if len(sys.argv) > 1:
        T.SHOTS = sys.argv[1]
        os.makedirs(T.SHOTS, exist_ok=True)
    root = os.path.join(tempfile.mkdtemp(prefix="phoenix-extend-"), "c")
    T.install(root)
    os.makedirs(os.path.join(root, "etc"), exist_ok=True)
    with open(os.path.join(root, "etc", "display.cfg"), "w") as f:
        f.write('{ left = { mode = "extend", pos = "left" }, right = { mode = "extend", pos = "right" } }')
    e = Emu(T.LUA, root, monitors={"left": (40, 13), "right": (40, 13)})
    e.boot()
    e.run(3)
    e.type("Aaron"); e.key("enter"); e.type("pw"); e.key("enter"); e.type("pw")
    e.key("enter", settle=1.5)

    def on_main(title):
        return title in text(e)

    def on_mon(side, title):
        return any(title in r for r in e.monitor_screen(side))

    menu(e, "Shell")
    e.run(0.5)
    y, row = title_row(e, "Shell")
    check(row is not None and "\x1a" in row and "\x1b" in row, "with monitors on both sides, a window gets both arrows")
    shot(e, "93_both_arrows")
    # the left arrow sends it to the left monitor
    e.click(row.index("\x1b") + 1, y + 1, settle=0.5)
    check(not on_main("Shell") and on_mon("left", "Shell"), "the left arrow sends it to the left monitor")
    # back again: its arrow on the monitor points right (towards the main screen)
    mon = e.dump_monitor("left")[0]
    my = next(i for i, r in enumerate(mon) if "Shell" in r)
    check("\x1a" in mon[my] and "\x1b" not in mon[my], "on the left monitor its arrow points back to the right")
    e.touch("left", mon[my].index("\x1a") + 1, my + 1, settle=0.5)
    check(on_main("Shell") and not on_mon("left", "Shell"), "and it comes back")
    # the right arrow
    y, row = title_row(e, "Shell")
    e.click(row.index("\x1a") + 1, y + 1, settle=0.5)
    check(on_mon("right", "Shell") and not on_mon("left", "Shell"), "the right arrow sends it to the right monitor")
    mon = e.dump_monitor("right")[0]
    my = next(i for i, r in enumerate(mon) if "Shell" in r)
    e.touch("right", mon[my].index("\x1b") + 1, my + 1, settle=0.5)
    check(on_main("Shell"), "and back")
    # dragging off the left edge
    y, row = title_row(e, "Shell")
    x0 = row.index("Shell") + 1
    e.queue("mouse_click", 1, x0, y + 1)
    for xx in range(x0, 0, -1):
        e.queue("mouse_drag", 1, xx, y + 1)
    e.run(0.5)
    e.queue("mouse_up", 1, 1, y + 1)
    e.run(0.5)
    check(on_mon("left", "Shell") and not on_main("Shell"), "dragging a window off the left edge carries it to the left monitor")
    print(f"all {T.passed} extend checks passed")


main()
