#!/usr/bin/env python3
"""Files: open windows keep up with changes straight away, and drag and drop moves
files into folders (or copies them to another drive).

    CC_LUA=... python3 tools/emu/test_files_live.py [shots_dir]
"""
import os
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import test_phoenix as T  # noqa: E402
from emu import Emu  # noqa: E402

check, text, shot, menu = T.check, T.text, T.shot, T.menu


def main():
    root = os.path.join(tempfile.mkdtemp(prefix="phoenix-files-"), "c")
    T.install(root)
    docs = os.path.join(root, "usr", "aaron", "documents")
    e = Emu(T.LUA, root, drives=["left"])
    e.boot()
    e.run(3)
    e.type("Aaron"); e.key("enter"); e.type("pw"); e.key("enter"); e.type("pw")
    e.key("enter", settle=1.5)
    with open(os.path.join(docs, "hello.txt"), "w") as f:
        f.write("hi")
    with open(os.path.join(docs, "plan.txt"), "w") as f:
        f.write("plan")
    os.makedirs(os.path.join(docs, "sub"))

    menu(e, "Files")
    e.run(0.5)
    p = e.find("Documents")
    e.double_click(p[0] + 1, p[1], settle=0.5)
    check("hello.txt" in text(e) and "sub" in text(e), "Files shows documents")

    # cut and paste with the right-click menu: the pop-up used to stop it refreshing
    p = e.find("plan.txt")
    e.click(p[0] + 1, p[1], button=2, settle=0.3)
    p = e.find("Cut")
    e.click(p[0] + 1, p[1], settle=0.3)
    # moved by another program (Shell): this window updates by itself, straight away
    menu(e, "Shell")
    e.run(0.5)
    e.type("mv documents/plan.txt documents/sub/plan.txt")
    e.key("enter", settle=0.3)
    e.type("exit")
    e.key("enter", settle=0.4)
    rows = e.screen()
    check(not any("plan.txt" in r for r in rows), "a file moved elsewhere disappears from the open window at once")

    # drag hello.txt onto the sub folder
    p = e.find("hello.txt")
    q = e.find(" sub ")
    e.queue("mouse_click", 1, p[0] + 1, p[1])
    for yy in range(p[1], q[1] - 1, -1 if q[1] < p[1] else 1):
        e.queue("mouse_drag", 1, p[0] + 1, yy)
    e.queue("mouse_drag", 1, q[0] + 2, q[1])
    e.run(0.3)
    check("Move hello.txt to sub" in text(e), "dragging says where it will go")
    shot(e, "80_files_drag")
    e.queue("mouse_up", 1, q[0] + 2, q[1])
    e.run(0.5)
    check(os.path.isfile(os.path.join(docs, "sub", "hello.txt")) and not os.path.exists(os.path.join(docs, "hello.txt")),
          "dropping on a folder moves it there")
    check(text(e).count("hello.txt") == 1 and "hello.txt moved to sub" in text(e), "and the window shows it gone")
    shot(e, "81_files_dropped")

    # Aaron's case: cut in one window, paste onto a floppy in another
    with open(os.path.join(docs, "note.txt"), "w") as f:
        f.write("note")
    e.run(2.5)  # (made outside Phoenix: the 2-second check finds it)
    check("note.txt" in text(e), "a file made outside Phoenix still turns up")
    p = e.find("note.txt")
    e.click(p[0] + 1, p[1], button=2, settle=0.3)
    rows = e.screen()
    y = next(i for i, r in enumerate(rows) if "Cut" in r and i >= 4)  # the menu's Cut
    e.click(rows[y].find("Cut") + 1, y + 1, settle=0.3)
    os.makedirs(os.path.join(root, "disk"), exist_ok=True)
    e.set_disk("left", label="USB", mount="disk", settle=0.5)
    if e.find(" Ignore "):
        p = e.find(" Ignore ")
        e.click(p[0] + 2, p[1], settle=0.3)
    menu(e, "Files")
    e.run(0.5)
    p = e.find("USB")
    e.double_click(p[0] + 1, p[1], settle=0.5)
    check("disk - Files" in text(e), "a second window on the floppy")
    e.click(30, 10, button=2, settle=0.3)
    rows = e.screen()
    y = next(i for i, r in enumerate(rows) if "Paste" in r and i >= 8)  # the menu's Paste, not the command bar's
    e.click(rows[y].find("Paste") + 1, y + 1, settle=0.5)
    check(os.path.isfile(os.path.join(root, "disk", "note.txt")) or "note.txt" in text(e), "pasted onto the floppy")
    # back to the first window straight away: note.txt has already gone from it
    e.queue("key", e.E.key_code("leftCtrl"), False); e.run(0.05)
    e.key("tab", settle=0.1)
    e.queue("key_up", e.E.key_code("leftCtrl")); e.run(0.2)
    check("documents - Files" in text(e) and "note.txt" not in text(e), "the first window has already updated")
    shot(e, "82_files_live")
    # a floppy shows in the side panel (when the window's wide enough for it)
    row = e.screen()[0]
    e.click(row.rfind("+  ") + 1, 1, settle=0.5)  # maximise
    check("USB" in "\n".join(r[:16] for r in e.screen()), "the floppy is in the side panel")
    shot(e, "83_files_side_disk")
    e.set_disk("left", None, settle=0.5)
    check("USB" not in "\n".join(r[:16] for r in e.screen()), "and goes when it's taken out")
    print(f"all {T.passed} live Files checks passed")


main()
