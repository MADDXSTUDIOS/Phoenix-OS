#!/usr/bin/env python3
"""Rolling back: a packed computer updated to a version from before packing (no
lib/pack.lua) gets every file back as plain text and still starts. Then forward again.

    CC_LUA=... python3 tools/emu/test_rollback.py <commit from before packing>
"""
import os
import re
import subprocess
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import test_phoenix as T  # noqa: E402
from emu import Emu  # noqa: E402

check, text, menu = T.check, T.text, T.menu
# a release build always follows main (only -dev builds can follow another branch)
_VERSION = re.search(r'local VERSION = "([^"]+)"', open(os.path.join(T.REPO, "system", "boot.lua")).read()).group(1)
PREFIX = "https://raw.githubusercontent.com/MADDXSTUDIOS/Phoenix-OS/" + ("dev" if _VERSION.endswith("-dev") else "main") + "/"


def publish(commit, where):
    """The repo as it was at a commit, as GitHub would serve it."""
    os.makedirs(where)
    tar = subprocess.run(["git", "-C", T.REPO, "archive", commit], capture_output=True, check=True).stdout
    subprocess.run(["tar", "-x", "-C", where], input=tar, check=True)


def update(e, label):
    menu(e, "Shell")
    e.run(0.5)
    e.type("update force")
    e.key("enter", settle=1)
    check("Install it and restart?" in text(e), label + ": the shell offers the update")
    boots = e.E.boots or 0
    e.type("y")
    e.key("enter", settle=1)
    e.run(6)
    check((e.E.boots or 0) == boots + 1, label + ": the update installs and restarts")


def sign_in(e):
    e.run(1)
    T.sign_in(e, "aaron", "pw")
    e.run(1.5)


def packed(root, rel):
    with open(os.path.join(root, rel), "rb") as f:
        return f.read().startswith(T.PACK_MAGIC)


def main():
    old = sys.argv[1]
    tmp = tempfile.mkdtemp(prefix="phoenix-rollback-")
    root = os.path.join(tmp, "c")
    T.install(root)  # today's version, packed
    # the installer leaves its file list here; updates compare against it
    with open(os.path.join(T.REPO, "manifest.txt")) as src, open(os.path.join(root, "system", "manifest.txt"), "w") as dst:
        dst.write(src.read())
    os.makedirs(os.path.join(root, "etc"), exist_ok=True)
    with open(os.path.join(root, "etc", "update.cfg"), "w") as f:
        f.write('{ branch = "dev" }')
    check(packed(root, "system/kernel.lua"), "starts out packed")
    # an Official Store app, installed packed
    snake = os.path.join(root, "opt", "snake")
    os.makedirs(snake)
    with open(os.path.join(snake, "app.cfg"), "w") as f:
        f.write('{ name = "Snake", store = "snake", version = "1.0.0", group = "Games" }')
    src = os.path.join(os.path.dirname(T.REPO), "emberstorephoenixos", "apps", "snake", "main.lua")
    packed_snake = subprocess.run(["lua5.2", os.path.join(HERE, "packfile.lua"),
                                   os.path.join(T.REPO, "lib", "pack.lua"), src], capture_output=True, check=True).stdout
    with open(os.path.join(snake, "main.lua"), "wb") as f:
        f.write(packed_snake)
    check(packed(root, "opt/snake/main.lua"), "with a packed Store app")

    # GitHub now serves the old version (a rollback)
    publish(old, os.path.join(tmp, "old"))
    e = Emu(T.LUA, root, http_dir=os.path.join(tmp, "old"), http_prefix=PREFIX)
    e.boot()
    e.run(3)
    e.type("Aaron"); e.key("enter"); e.type("pw"); e.key("enter"); e.type("pw")
    e.key("enter", settle=1.5)
    update(e, "rolling back")
    check(not os.path.exists(os.path.join(root, "lib", "pack.lua")), "the packer is gone")
    stillPacked = [r for r in ("system/kernel.lua", "system/wm.lua", "lib/ui.lua", "apps/files/main.lua",
                               "apps/settings/main.lua", "system/users.lua") if packed(root, r)]
    check(not stillPacked, "every file is plain again " + str(stillPacked))
    check(not packed(root, "opt/snake/main.lua") and open(os.path.join(snake, "main.lua"), encoding="latin-1").read() == open(src, encoding="latin-1").read(),
          "and so are Store apps (the old version can't read packed ones)")
    sign_in(e)
    check("Phoenix" in text(e) and "Files" in text(e), "the old version starts and signs in")
    T.shot(e, "95_rolled_back")

    # and forward again to today's
    e2 = Emu(T.LUA, root, http_dir=T.REPO, http_prefix=PREFIX)
    e2.boot()
    sign_in(e2)
    update(e2, "going forward again")
    sign_in(e2)
    check("Phoenix" in text(e2) and "Files" in text(e2), "today's version starts again")
    print(f"all {T.passed} rollback checks passed")


main()
