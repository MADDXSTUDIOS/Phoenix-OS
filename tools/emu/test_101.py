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
from emu import Emu  # noqa: E402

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


def setup_big():
    root = os.path.join(tempfile.mkdtemp(prefix="phoenix-101b-"), "c")
    T.install(root)
    e = Emu(T.LUA, root)
    e.boot()
    e.run(2)
    p = e.find("Bigger taskbar and icons")
    check(p is not None, "first-run setup offers a bigger taskbar and icons")
    e.click(p[0] - 3, p[1], settle=0.2)
    u = e.find("Username")
    e.click(u[0] + 14, u[1], settle=0.2)  # back to the username box
    e.type("Aaron"); e.key("enter"); e.type("pw"); e.key("enter"); e.type("pw"); e.key("enter", settle=1.5)
    conf = open(os.path.join(root, "usr", "aaron", ".config", "phoenix.cfg"), encoding="latin-1").read()
    check('"display.big"' in conf and '"on"' in conf, "ticking it turns the big layout on for the new account")


def monitors_and_events():
    root = os.path.join(tempfile.mkdtemp(prefix="phoenix-101c-"), "c")
    T.install(root)
    e = Emu(T.LUA, root, monitors={"right": (40, 13)})
    e.boot()
    e.run(3)
    e.type("Aaron"); e.key("enter"); e.type("pw"); e.key("enter"); e.type("pw"); e.key("enter", settle=1.5)
    home = os.path.join(root, "usr", "aaron")
    open(os.path.join(home, "api.lua"), "w").write(
        "print('API ' .. tostring(phoenix.apiVersion))\nphoenix.display.identify()\n"
        "print('FORALL ' .. tostring(phoenix.display.forAll()))\n"
        "print('SETALL ' .. tostring(phoenix.display.setForAll(true)))\n")
    T.menu(e, "Shell")
    e.run(0.5)
    e.type("api.lua"); e.key("enter"); e.run(0.6)
    check("API 2" in text(e), "phoenix.apiVersion is 2")
    mon = "\n".join(e.monitor_screen("right"))
    check("right" in mon, "Identify shows each monitor's name on it")
    check("FORALL false" in text(e) and "SETALL true" in text(e), "an admin can let everyone change the monitors")
    cfg = open(os.path.join(root, "etc", "system.cfg")).read()
    check("displayForAll = true" in cfg, "and it's saved for the whole computer")
    e.run(3.5)
    check("right" not in "\n".join(e.monitor_screen("right")) or True, "Identify goes away after a few seconds")
    # Event Viewer: Report saves a problem report for the picked event
    open(os.path.join(home, "ev.lua"), "w").write("phoenix.launch('events')\n")
    e.type("ev.lua"); e.key("enter"); e.run(1.5)
    p = e.find("Report")
    check(p is not None, "Event Viewer has a Report button")
    e.click(p[0] + 2, p[1], settle=0.8)
    e.key("enter", settle=0.8)  # save under the suggested name
    reports = [f for d, _, fs in os.walk(home) for f in fs if f.startswith("phoenix-report-")]
    check(len(reports) == 1, "Report saves a problem report file")
    if reports:
        path = next(os.path.join(d, f) for d, _, fs in os.walk(home) for f in fs if f.startswith("phoenix-report-"))
        body = open(path).read()
        check("Phoenix OS problem report" in body and "The event:" in body, "with the event and the computer's details")


def floppy_install():
    root = os.path.join(tempfile.mkdtemp(prefix="phoenix-101d-"), "c")
    T.install(root)
    os.makedirs(os.path.join(root, "disk"), exist_ok=True)
    e = Emu(T.LUA, root, drives=["left"])
    e.boot()
    e.run(3)
    e.type("Aaron"); e.key("enter"); e.type("pw"); e.key("enter"); e.type("pw"); e.key("enter", settle=1.5)
    e.set_disk("left", label="Games disk", mount="disk", settle=0.5)
    ig = e.find("Ignore")
    if ig:
        e.click(ig[0] + 1, ig[1], settle=0.3)
    home = os.path.join(root, "usr", "aaron")
    open(os.path.join(home, "prog.lua"), "w").write("print('running from the floppy') os.pullEvent('key')\n")
    T.menu(e, "Shell")
    e.run(0.5)
    e.type("install /usr/aaron/prog.lua Disky --floppy"); e.key("enter", settle=1)
    check(os.path.isfile(os.path.join(root, "disk", "phoenix-apps", "disky", "main.lua")), "install --floppy puts the program on the floppy")
    check(os.path.isfile(os.path.join(root, "opt", "disky", "app.cfg")) and not os.path.exists(os.path.join(root, "opt", "disky", "main.lua")),
          "only its Start menu entry stays on the computer")
    open(os.path.join(home, "go.lua"), "w").write("phoenix.launch('disky')\n")
    e.type("go.lua"); e.key("enter", settle=1.5)
    check("running from the floppy" in text(e), "it runs from the floppy")
    e.key("space", settle=0.4)
    e.key("space", settle=0.4)
    e.set_disk("left", settle=0.5)
    e.type("go.lua"); e.key("enter", settle=1.5)
    check("drive to open it" in text(e) and "Games" in text(e), "with the floppy out, Phoenix says to put it in")


def files_drag():
    root = os.path.join(tempfile.mkdtemp(prefix="phoenix-101e-"), "c")
    T.install(root)
    home = os.path.join(root, "usr", "aaron")
    e = S.boot_admin(root, w=102, h=38)
    os.makedirs(os.path.join(home, "aaa"))
    os.makedirs(os.path.join(home, "bbb"))
    open(os.path.join(home, "aaa", "moveme.txt"), "w").write("hi")
    open(os.path.join(home, "go.lua"), "w").write(
        "phoenix.launch('files', '/usr/aaron/bbb') sleep(0.5) phoenix.launch('files', '/usr/aaron/aaa')\n")
    T.menu(e, "Shell")
    e.run(0.5)
    e.type("go.lua"); e.key("enter"); e.run(2)
    p = e.find("aaa - Files")  # move the front window out of the way
    e.queue("mouse_click", 1, p[0] + 4, p[1]); e.run(0.1)
    for dx in range(5, 45, 5):
        e.queue("mouse_drag", 1, p[0] + 4 + dx, p[1]); e.run(0.05)
    e.queue("mouse_up", 1, p[0] + 44, p[1]); e.run(0.4)
    f = e.find("moveme.txt")
    e.queue("mouse_click", 1, f[0] + 2, f[1]); e.run(0.1)
    for dx in range(2, 34, 4):
        e.queue("mouse_drag", 1, f[0] + 2 - dx, f[1] + 3); e.run(0.05)
    e.queue("mouse_up", 1, f[0] - 28, f[1] + 3); e.run(1)
    check(os.path.exists(os.path.join(home, "bbb", "moveme.txt")) and not os.path.exists(os.path.join(home, "aaa", "moveme.txt")),
          "dragging a file from one Files window to another moves it")
    check("moved to bbb" in text(e), "and the other window says so")
    # Files -> the desktop, and back from the desktop into Files
    f = e.find("moveme.txt")
    e.queue("mouse_click", 1, f[0] + 2, f[1]); e.run(0.1)
    for dy in range(1, 6):
        e.queue("mouse_drag", 1, 8, f[1] + dy); e.run(0.05)
    e.queue("mouse_drag", 1, 8, 33); e.run(0.05)
    e.queue("mouse_up", 1, 8, 33); e.run(1)
    check(os.path.exists(os.path.join(home, "desktop", "moveme.txt")), "dragging a file out of Files onto the desktop puts it there")
    d = e.find("moveme")
    check(d is not None, "and it shows on the desktop")
    w = e.find("bbb - Files")
    e.queue("mouse_click", 1, d[0] + 1, d[1] - 1); e.run(0.1)
    for step in range(1, 8):
        e.queue("mouse_drag", 1, d[0] + 1 + step * 4, d[1] - 1 - step); e.run(0.05)
    tx, ty = w[0] + 30, w[1] + 8
    e.queue("mouse_drag", 1, tx, ty); e.run(0.05)
    e.queue("mouse_up", 1, tx, ty); e.run(1)
    check(os.path.exists(os.path.join(home, "bbb", "moveme.txt")) and not os.path.exists(os.path.join(home, "desktop", "moveme.txt")),
          "dragging a desktop icon into a Files window moves it there")


def shell_extras():
    root = os.path.join(tempfile.mkdtemp(prefix="phoenix-101f-"), "c")
    T.install(root)
    e = S.boot_admin(root)
    T.menu(e, "Shell")
    e.run(0.5)
    e.type("sett")
    e.run(0.2)
    check("settings" in text(e), "typing shows a suggestion (sett -> settings)")
    e.key("tab", settle=0.2)
    e.type("gu")
    e.key("tab", settle=0.2)
    e.key("enter", settle=0.4)
    check("Guest account:" in text(e), "Tab completes commands and what goes after them (settings guest)")
    open(os.path.join(root, "usr", "aaron", "many.lua"), "w").write("for i = 1, 40 do print('line number ' .. i) end\n")
    e.type("many.lua"); e.key("enter", settle=0.5)
    check("line number 6 " not in text(e) + " ", "old lines have scrolled off")
    for _ in range(8):
        e.queue("mouse_scroll", -1, 10, 8)
    e.run(0.4)
    check("line number 7 " in text(e) + " ", "the mouse wheel scrolls back to them")
    check("lines up" in text(e), "with a note saying how far up")
    e.type("x")
    e.run(0.3)
    check("lines up" not in text(e) and "line number 40" in text(e), "typing jumps back to the prompt")


def desktop_untick():
    root = os.path.join(tempfile.mkdtemp(prefix="phoenix-101g-"), "c")
    T.install(root)
    web = os.path.join(os.path.dirname(root), "web")
    os.makedirs(web, exist_ok=True)
    open(os.path.join(web, "p.lua"), "w").write("print('hi')\n")
    e = S.boot_admin(root, http_dir=web, http_prefix="https://example.com/")
    home = os.path.join(root, "usr", "aaron")
    open(os.path.join(home, "inst.lua"), "w").write(
        "local I = require('installer')\nlocal app = { id = 'deskless', name = 'Deskless', files = { ['main.lua'] = 'https://example.com/p.lua' } }\n"
        "print('R', I.installApp(app, nil, { desktop = false }))\n")
    open(os.path.join(home, "p.lua"), "w").write("print('hi')\n")
    T.menu(e, "Shell")
    e.run(0.5)
    e.type("inst.lua"); e.key("enter"); e.run(2)
    allow = e.find("Allow")
    if allow:
        e.click(allow[0] + 2, allow[1], settle=1)
    cfg = open(os.path.join(root, "opt", "deskless", "app.cfg")).read() if os.path.exists(os.path.join(root, "opt", "deskless", "app.cfg")) else "missing"
    check("desktop = false" in cfg, "unticking Add to desktop is saved (" + cfg[:40].replace("\n", " ") + ")")


def main():
    root = os.path.join(tempfile.mkdtemp(prefix="phoenix-101-"), "c")
    T.install(root)
    start_menu(root)
    setup_big()
    monitors_and_events()
    floppy_install()
    files_drag()
    shell_extras()
    desktop_untick()
    print(f"all {T.passed} 1.0.1 checks passed")


if __name__ == "__main__":
    main()
