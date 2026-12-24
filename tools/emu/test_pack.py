#!/usr/bin/env python3
"""Packed system files: programs see normal text, and copies come out as normal files.

    CC_LUA=... python3 tools/emu/test_pack.py [shots_dir]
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
    if len(sys.argv) > 1:
        T.SHOTS = sys.argv[1]
        os.makedirs(T.SHOTS, exist_ok=True)
    root = os.path.join(tempfile.mkdtemp(prefix="phoenix-pack-"), "c")
    T.install(root)
    with open(os.path.join(root, "system", "wm.lua"), "rb") as f:
        check(f.read().startswith(T.PACK_MAGIC), "the test computer's files are packed")
    e = Emu(T.LUA, root)
    e.boot()
    e.run(3)
    check("Create the administrator account" in text(e), "Phoenix starts from packed files")
    e.type("Aaron"); e.key("enter"); e.type("pw"); e.key("enter"); e.type("pw")
    e.key("enter", settle=1.5)
    home = os.path.join(root, "usr", "aaron")

    menu(e, "Shell")
    e.run(0.5)
    # copying a packed file out of Phoenix's folders gives a normal file
    e.type("cp /system/wm.lua wm.lua"); e.key("enter", settle=0.5)
    e.type("cp /apps files"); e.key("enter", settle=1)
    with open(os.path.join(home, "wm.lua"), "rb") as f:
        got = f.read()
    check(not got.startswith(T.PACK_MAGIC) and b"function" in got, "cp of a system file gives normal text")
    check(got.decode("latin-1") == T.read_installed(os.path.join(root, "system", "wm.lua")), "exactly the same text")
    with open(os.path.join(home, "files", "files", "main.lua"), "rb") as f:
        check(not f.read().startswith(T.PACK_MAGIC), "copying a whole folder of apps gives normal files too")
    # CraftOS's own programs read them normally
    e.type("edit /system/wm.lua"); e.key("enter", settle=1)
    for _ in range(30):  # (the slimmed file starts with the blank lines where its notes were)
        e.key("down")
    e.run(0.5)
    shot(e, "90_edit_packed_file")
    check("local" in text(e) and "PHX" not in text(e), "edit shows a packed system file as normal code")
    e.key("leftCtrl", settle=0.2); e.key("right", settle=0.1); e.key("enter", settle=0.5)  # Exit
    e.type("clear"); e.key("enter", settle=0.3)
    # the folders Phoenix can't do without can't be deleted or moved, even by an administrator
    for cmd in ("rm /opt", "mv /usr /usr2", "rm /etc"):
        e.type(cmd); e.key("enter", settle=0.4)
    check(text(e).count("Phoenix OS needs this folder") >= 2 and text(e).count("needs this folder") >= 3, "rm and mv refuse /opt, /usr and /etc")
    check(all(os.path.isdir(os.path.join(root, d)) for d in ("opt", "usr", "etc")), "and they're all still there")
    os.makedirs(os.path.join(root, "opt", "junk"))
    e.type("rm /opt/junk"); e.key("enter", settle=0.8)
    # a Shell tool changing /opt asks first (#14); allow it
    allow = e.find("Allow")
    check(allow is not None, "deleting inside /opt from the Shell asks first")
    e.click(allow[0] + 2, allow[1], settle=0.6)
    check(not os.path.exists(os.path.join(root, "opt", "junk")), "what's inside them can still be deleted")
    shot(e, "92_essential_folders")
    print(f"all {T.passed} pack checks passed")


main()
