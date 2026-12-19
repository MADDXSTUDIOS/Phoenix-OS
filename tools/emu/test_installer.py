#!/usr/bin/env python3
"""Programs that are really installers (like Pixel Tank from Pastebin): what they
download stays with the app, and Phoenix offers to use the downloaded program.

    CC_LUA=... python3 tools/emu/test_installer.py [shots_dir]
"""
import os
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import test_phoenix as T  # noqa: E402
from emu import Emu  # noqa: E402

check, text, shot, menu = T.check, T.text, T.shot, T.menu

INSTALLER = '''-- a typical Pastebin installer
local f = fs.open("tank.lua", "w")
f.write("print('Pixel Tank is running!') os.pullEvent('key')")
f.close()
print("Installed! Execute tank.lua to start the game.")
print("Press any key to continue")
os.pullEvent("key")
'''


def main():
    if len(sys.argv) > 1:
        T.SHOTS = sys.argv[1]
        os.makedirs(T.SHOTS, exist_ok=True)
    root = os.path.join(tempfile.mkdtemp(prefix="phoenix-installer-"), "c")
    T.install(root)
    app = os.path.join(root, "opt", "pixeltank")
    os.makedirs(app)
    with open(os.path.join(app, "main.lua"), "w") as f:
        f.write(INSTALLER)
    with open(os.path.join(app, "app.cfg"), "w") as f:
        f.write('{ name = "Pixel Tank", source = "https://pastebin.com/abcd", w = 46, h = 15, desktop = true }\n')
    T.GROUPED["Pixel Tank"] = "Programs"
    e = Emu(T.LUA, root)
    e.boot()
    e.run(3)
    e.type("Aaron"); e.key("enter"); e.type("pw"); e.key("enter"); e.type("pw")
    e.key("enter", settle=1.5)
    home = os.path.join(root, "usr", "aaron")

    menu(e, "Pixel Tank")
    e.run(1)
    check("Execute tank.lua" in text(e), "the installer runs")
    e.key("space", settle=1)
    check(not os.path.exists(os.path.join(home, "tank.lua")), "what it downloads doesn't land in the home folder")
    check(os.path.isfile(os.path.join(home, ".appdata", "pixeltank", "tank.lua")), "it stays with the app")
    check("was an installer?" in text(e) and "Use tank.lua" in text(e), "Phoenix offers to use the program it downloaded")
    shot(e, "94_installer_offer")
    p = e.find("Use tank.lua")
    e.click(p[0] + 2, p[1], settle=0.5)
    check(os.path.isfile(os.path.join(app, "tank.lua")) and os.path.isfile(os.path.join(app, "installer.lua")),
          "yes moves the program into the app's folder and keeps the installer")
    menu(e, "Pixel Tank")
    e.run(1)
    check("Pixel Tank is running!" in text(e), "now the app opens the game")
    shot(e, "94b_installer_adopted")
    e.key("space", settle=1)
    check("was an installer?" not in text(e), "and isn't offered again")
    # right-click it: a Shell inside the app's own private drive
    menu(e, "Pixel Tank")  # open, then right-click its taskbar button
    e.run(1)
    bar = e.screen()[-1]
    bx = len(" Phoenix ") + len(bar[len(" Phoenix "):]) - len(bar[len(" Phoenix "):].lstrip())
    e.click(bx + 1, len(e.screen()), button=2, settle=0.4)
    p = e.find("Open Shell here")
    check(p is not None, "right-clicking an added program offers Open Shell here")
    e.click(p[0] + 2, p[1], settle=0.8)
    e.type("ls"); e.key("enter", settle=0.5)
    check("tank.lua" in text(e) and "installer.lua" in text(e), "that Shell starts in the app's own drive")
    shot(e, "94c_open_shell_here")
    print(f"all {T.passed} installer checks passed")


main()
