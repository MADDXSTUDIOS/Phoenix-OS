#!/usr/bin/env python3
"""Phoenix OS 1.0.1 features.

    CC_LUA=... python3 tools/emu/test_101.py
"""
import os
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import test_phoenix as T  # noqa: E402
import test_security as S  # noqa: E402

check, text = T.check, T.text


def start_menu(root):
    for i in range(1, 26):
        d = os.path.join(root, "opt", "game%02d" % i)
        os.makedirs(d, exist_ok=True)
        open(d + "/main.lua", "w").write("print('game %d') os.pullEvent('key')\n" % i)
        open(d + "/app.cfg", "w").write('{ name = "Game %02d", group = "Games" }' % i)
    e = S.boot_admin(root)
    e.click(3, e.h, settle=0.5)
    check("Type to search" in text(e), "the Start menu has a search box")
    g = e.find("Games")
    e.click(g[0] + 1, g[1], settle=0.5)
    check("Game 01" in text(e) and "Game 25" not in text(e), "a long flyout shows what fits")
    for _ in range(10):
        e.queue("mouse_scroll", 1, 30, 10)
    e.run(0.3)
    check("Game 25" in text(e), "and scrolls to the rest")
    e.key("left", settle=0.2)
    e.type("game 2")
    e.run(0.3)
    check("Game 20" in text(e) and "Files" not in text(e).split("game 2")[1], "typing searches apps inside groups too")
    e.key("backspace", settle=0.1)
    for _ in range(6):
        e.key("backspace", settle=0.05)
    e.type("users")
    e.run(0.3)
    check("Settings: Users" in text(e), "it finds Settings pages")
    e.key("enter", settle=1.5)
    check("Guest account" in text(e), "and Enter opens the first one")
    return e


def main():
    root = os.path.join(tempfile.mkdtemp(prefix="phoenix-101-"), "c")
    T.install(root)
    start_menu(root)
    print(f"all {T.passed} 1.0.1 checks passed")


if __name__ == "__main__":
    main()
