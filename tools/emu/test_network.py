#!/usr/bin/env python3
"""Peripherals on a wired modem network (monitor_0, printer_3, drive_1...) work like
ones on the computer's sides.

    CC_LUA=... python3 tools/emu/test_network.py [shots_dir]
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
    root = os.path.join(tempfile.mkdtemp(prefix="phoenix-net-"), "c")
    T.install(root)
    e = Emu(T.LUA, root, monitors={"monitor_4": (60, 20)}, drives=["drive_2"],
            printers={"printer_7": {"paper": 10, "ink": 10, "out": 13}}, speaker="speaker_1",
            wired={"back": ["monitor_4", "drive_2", "printer_7", "speaker_1"]})
    e.boot()
    e.run(3)
    e.type("Aaron"); e.key("enter"); e.type("pw"); e.key("enter"); e.type("pw")
    e.key("enter", settle=1.5)
    check(T.desktop(e), "reaches the desktop")

    # Settings > Devices lists everything on the network by its name
    menu(e, "Settings")
    p = e.find(" Devices")
    e.click(p[0] + 1, p[1], settle=0.3)
    t = text(e)
    check("monitor_4" in t and "printer_7" in t and "drive_2" in t, "Devices lists networked peripherals by name")
    shot(e, "70_net_devices")
    # give the monitor a proper name
    p = e.find(" monitor_4")
    e.click(p[0] + 2, p[1], settle=0.3)
    p = e.find(" Rename ")
    check(p, "Devices has Rename")
    e.click(p[0] + 2, p[1], settle=0.3)
    check("Rename monitor_4" in text(e), "it asks for a name")
    e.type("Lounge wall")
    e.key("enter", settle=0.5)
    check("Lounge wall" in text(e) and "monitor_4" in text(e), "the list shows the name, the details the real one")
    shot(e, "70b_net_renamed")
    check('"Lounge wall"' in open(os.path.join(root, "etc", "devices.cfg")).read(), "saved for the whole computer")

    # a networked monitor can mirror or extend
    p = e.find(" Display")
    e.click(p[0] + 1, p[1], settle=0.3)
    check("Lounge wall" in text(e), "Display uses the device's name")
    p = e.find(" Use: Off ")
    e.click(p[0] + 2, p[1], settle=0.5)
    mon = "\n".join(e.monitor_screen("monitor_4"))
    check("Use: Mirror" in text(e) and "Display" in mon, "a networked monitor mirrors the screen")
    shot(e, "71_net_mirror")
    mrows = e.monitor_screen("monitor_4")
    my = next(i for i, r in enumerate(mrows) if " Phoenix " in r)
    e.touch("monitor_4", mrows[my].find(" Phoenix ") + 3, my + 1, settle=0.3)
    check("Sign out" in text(e), "and taps on it work")
    e.click(30, 5, settle=0.2)
    p = e.find(" Use: Mirror ")
    e.click(p[0] + 2, p[1], settle=0.5)
    check("Use: Extend" in text(e), "it can extend the desktop too")
    e.click(e.w - 1, 1, settle=0.3) if False else None

    # a networked disk drive shows in Files
    e.set_disk("drive_2", label="Backups", mount="disk", settle=0.5)
    if e.find(" Ignore "):
        p = e.find(" Ignore ")
        e.click(p[0] + 2, p[1], settle=0.3)
    menu(e, "Files")
    e.run(0.5)
    check("Backups" in text(e), "a floppy in a networked drive shows in Files")
    shot(e, "72_net_drive")

    # a networked printer prints, and a networked speaker plays at the system volume
    with open(os.path.join(root, "usr", "aaron", "documents", "note.txt"), "w") as f:
        f.write("Printed over the network")
    menu(e, "Shell")
    e.run(0.5)
    e.type("print documents/note.txt")
    e.key("enter", settle=2)
    pages = e.printed("printer_7")
    check(pages and "Printed over the network" in pages[0][1], "a networked printer prints")
    with open(os.path.join(root, "usr", "aaron", "documents", "beep.lua"), "w") as f:
        f.write('peripheral.find("speaker").playNote("harp", 2, 12)\n')
    e.type("documents/beep.lua")
    e.key("enter", settle=0.8)
    sounds = [snd["method"] for snd in e.E.sounds.values()]
    check("playNote" in sounds, "a networked speaker plays (through the system volume)")
    # switching off leaves the monitors dark, not showing the last picture
    mb = e.dump_monitor("monitor_4")[2]
    check(any(c != "f" for r in mb for c in r), "(the monitor is showing Phoenix)")
    menu(e, "Shut down")
    e.run(1)
    mb = e.dump_monitor("monitor_4")[2]
    check(not e.powered and all(c == "f" for r in mb for c in r), "shutting down blanks the monitors")
    print(f"all {T.passed} network checks passed")


main()
