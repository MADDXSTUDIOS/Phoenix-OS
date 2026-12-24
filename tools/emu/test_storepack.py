#!/usr/bin/env python3
"""Ember Store packing: Phoenix Software's own apps are slimmed and packed when they're
installed (and still work); anybody else's are left exactly as they are.

    CC_LUA=... python3 tools/emu/test_storepack.py
"""
import os
import shutil
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import test_phoenix as T  # noqa: E402
from emu import Emu  # noqa: E402

check, text, shot, menu = T.check, T.text, T.shot, T.menu
MUSIC = os.environ.get("PHOENIX_MUSIC", os.path.join(os.path.dirname(T.REPO), "phoenix-music", "phoenixmusic.lua"))
STORE = os.environ.get("EMBER_STORE", os.path.join(os.path.dirname(T.REPO), "emberstorephoenixos"))


def main():
    if len(sys.argv) > 1:
        T.SHOTS = sys.argv[1]
        os.makedirs(T.SHOTS, exist_ok=True)
    tmp = tempfile.mkdtemp(prefix="phoenix-storepack-")
    web = os.path.join(tmp, "web")
    main_dir = os.path.join(web, "MADDXSTUDIOS", "EmberStorePhoenixOS", "main")
    os.makedirs(main_dir)
    cat = open(os.path.join(STORE, "apps.cfg"), encoding="latin-1").read().rstrip()
    third = 'print("third party app") ' * 20
    cat = cat[:cat.rfind("}")] + (
        '    { id = "tp", name = "Third Party", author = "Someone", category = "Games", summary = "x", version = "1.0.0",\n'
        '      files = { ["main.lua"] = "https://raw.githubusercontent.com/someone/tp/main/tp.lua" } },\n}\n')
    open(os.path.join(main_dir, "apps.cfg"), "w", encoding="latin-1").write(cat)
    shutil.copytree(os.path.join(STORE, "apps"), os.path.join(main_dir, "apps"))
    os.makedirs(os.path.join(web, "someone", "tp", "main"))
    open(os.path.join(web, "someone", "tp", "main", "tp.lua"), "w").write(third)
    music = os.path.join(web, "MADDXSTUDIOS", "phoenix-music", "main")
    os.makedirs(music)
    shutil.copy(MUSIC, os.path.join(music, "phoenixmusic.lua"))
    open(os.path.join(music, "version.txt"), "w").write("3.8.2\n")

    root = os.path.join(tmp, "c")
    T.install(root)
    e = Emu(T.LUA, root, http_dir=web, http_prefix="https://raw.githubusercontent.com/", speaker="right")
    e.boot()
    e.run(3)
    e.type("Aaron"); e.key("enter"); e.type("pw"); e.key("enter"); e.type("pw")
    e.key("enter", settle=1.5)
    menu(e, "Shell")
    e.run(0.5)
    with open(os.path.join(root, "usr", "aaron", "inst.lua"), "w") as f:
        f.write("local I = require('installer')\nfor _, a in ipairs(I.catalogue()) do\n"
                "  if a.id == 'phoenix-music' or a.id == 'snake' or a.id == 'tp' then print(a.id, I.installApp(a)) end\nend\n")
    e.type("inst.lua")
    e.key("enter")
    e.run(3)
    # a script (not the Store itself) installing into /opt has to ask first (#14)
    allow = e.find("Allow")
    if allow:
        e.click(allow[0] + 2, allow[1], settle=0.5)
    e.run(8)
    print("\n".join(e.screen()[:8]))

    def raw(rel):
        with open(os.path.join(root, rel), "rb") as f:
            return f.read()
    check(raw("opt/phoenix-music/main.lua").startswith(T.PACK_MAGIC), "Phoenix Music (Official) is packed")
    check(raw("opt/snake/main.lua").startswith(T.PACK_MAGIC), "so is Snake")
    print("Phoenix Music on disk:", len(raw("opt/phoenix-music/main.lua")) // 1024, "KB (was", os.path.getsize(MUSIC) // 1024, "KB)")
    check(raw("opt/tp/main.lua").decode("latin-1") == third, "a third-party app is left exactly as it came")
    e.type("exit"); e.key("enter", settle=0.5)
    T.GROUPED["Phoenix Music"] = "Programs"
    T.GROUPED["Snake"] = "Games"
    menu(e, "Snake")
    e.run(1)
    check("Arrow keys to start" in text(e), "the packed Snake runs")
    shot(e, "96_packed_snake")
    e.key("q")
    menu(e, "Phoenix Music")
    e.run(3)
    check("Playing" in text(e) and "Search" in text(e) and "Queue" in text(e), "the packed Phoenix Music opens and draws")
    shot(e, "96b_packed_music")
    print(f"all {T.passed} store packing checks passed")


main()
