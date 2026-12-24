#!/usr/bin/env python3
"""End-to-end test of Phoenix OS in the emulator.

    CC_LUA=/path/to/CC-Tweaked/.../data/computercraft/lua python3 tools/emu/test_phoenix.py [shots_dir]

Boots a fresh computer, goes through first-run setup, drives the desktop with
fake key presses and clicks, and checks what ends up on screen. Screenshots of
each stage are saved if a folder is given.
"""
import os
import re
import shutil
import sys
import subprocess
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.dirname(os.path.dirname(HERE))
sys.path.insert(0, HERE)
from emu import Emu  # noqa: E402

LUA = os.environ.get("CC_LUA")
SHOTS = sys.argv[1] if len(sys.argv) > 1 else None
if not LUA or not os.path.isfile(os.path.join(LUA, "bios.lua")):
    sys.exit("Set CC_LUA to CC:Tweaked's data/computercraft/lua folder (see tools/emu/README.md)")
if SHOTS:
    os.makedirs(SHOTS, exist_ok=True)

passed = 0
last = None  # the emulator most recently looked at, so a failure can show its screen


def check(cond, what):
    global passed
    if not cond:
        if last:
            print("\n".join(last.screen()))
        raise AssertionError(what)
    passed += 1


def shot(e, name):
    if SHOTS:
        e.png(os.path.join(SHOTS, name + ".png"))


def text(e):
    global last
    last = e
    return "\n".join(e.screen())


def desktop(e):
    """True when the taskbar (and so the desktop) is showing."""
    return text(e).split("\n")[e.h - 1].startswith(" Phoenix ")



PACK_MAGIC = b"\x1bPHX1"


def unpack_bytes(b):
    """lib/pack.lua's unpacker, for tests that read installed files directly."""
    if not b.startswith(PACK_MAGIC):
        return b
    o, i = bytearray(), len(PACK_MAGIC)
    while i < len(b):
        t = b[i]
        if t < 128:
            o += b[i + 1:i + t + 2]
            i += t + 2
        else:
            n, d = t - 128 + 4, b[i + 1] * 256 + b[i + 2]
            for _ in range(n):
                o.append(o[-d])
            i += 3
    return bytes(o)


def read_installed(path):
    with open(path, "rb") as f:
        return unpack_bytes(f.read()).decode("latin-1")

def install(root):
    shutil.rmtree(root, ignore_errors=True)
    os.makedirs(root)
    # a pretend installed program, to check /opt apps land in Programs
    os.makedirs(os.path.join(root, "opt", "clock"))
    with open(os.path.join(root, "opt", "clock", "app.cfg"), "w") as f:
        f.write('{ name = "Clock", w = 20, h = 5 }\n')
    with open(os.path.join(root, "opt", "clock", "main.lua"), "w") as f:
        f.write('print(textutils.formatTime(os.time()))\nos.pullEvent("key")\n')
    for item in ("startup.lua", "system", "lib", "apps"):
        src, dst = os.path.join(REPO, item), os.path.join(root, item)
        if os.path.isdir(src):
            shutil.copytree(src, dst)
        else:
            shutil.copy2(src, dst)
    # installed the way the real installer does it: slimmed, and Phoenix's code packed
    # (PHOENIX_PACK=0 to test with plain files)
    if os.environ.get("PHOENIX_PACK", "1") != "0":
        files = [l.split()[0] for l in open(os.path.join(REPO, "manifest.txt")) if l.strip() and not l.startswith("#")]
        subprocess.run(["lua5.2", os.path.join(HERE, "packroot.lua"), REPO, root],
                       input="\n".join(files), text=True, check=True)
    # Phoenix Software's own apps that moved to the Ember Store (games, Paint): installed
    # here as if from the store, so their tests still run
    store = os.environ.get("EMBER_STORE", os.path.join(os.path.dirname(REPO), "emberstorephoenixos"))
    for app in ("minesweeper", "solitaire", "paint", "calc", "notes"):
        src = os.path.join(store, "apps", app)
        if os.path.isdir(src):
            shutil.copytree(src, os.path.join(root, "opt", app))


GROUPED = {"Shell": "Utilities", "Settings": "Utilities", "Tasks": "Utilities", "Editor": "Programs", "Clock": "Programs",
           "Calculator": "Programs", "Paint": "Programs",
           "Text Viewer": "Programs"}


def taskbutton(e, letter):
    """Where a program's button is on a one-row taskbar (its first letter on its colour), or -1."""
    row = e.screen()[e.h - 1]
    return row.find(" " + letter, 9)


def menu(e, item):
    """Open the Start menu and click an entry by its text (going through its sub-menu if it has one)."""
    e.click(3, e.h)
    if item in GROUPED:
        pos = e.find("  " + GROUPED[item])
        check(pos, "Start menu shows " + GROUPED[item])
        e.click(pos[0] + 3, pos[1])
        # look only in the sub-menu, which pops out to the right of the menu (columns 23+)
        for y, row in enumerate(text(e).split("\n")):
            x = row.find("  " + item, 22)
            if x >= 0:
                e.click(x + 4, y + 1, settle=0.5)
                return
        check(False, "Utilities shows " + item)
    # look only in the menu (the left 22 columns, below the name bar), not at desktop labels
    rows = text(e).split("\n")
    top = next((i for i, r in enumerate(rows) if "(admin)" in r[:22] or r[:22].strip().startswith("\2")), 0)
    for y in range(top + 1, e.h - 1):
        x = rows[y].find("  " + item, 0, 22 + len(item))
        if 0 <= x < 22:
            e.click(x + 3, y + 1, settle=0.5)
            return
    check(False, "Start menu shows " + item)


def sign_in(e, name, password):
    """Sign in from either style of sign-in screen: tap the user's tile, or type the name."""
    t = text(e)
    if "Username" in t:
        e.type(name)
        e.key("enter")
    else:
        check("Restart" in t and name in t, "sign-in screen shows " + name)
        rows = e.screen()
        y = next(i for i, r in enumerate(rows) if (" " + name + " ") in (" " + r + " ") and i < e.h - 2)
        e.click(rows[y].find(name) + 1, y + 1, settle=0.3)
    e.type(password)
    e.key("enter", settle=0.5)


def main():
    tmp = tempfile.mkdtemp(prefix="phoenix-emu-")
    root = os.path.join(tmp, "computer")
    install(root)

    # ---- a standard (non-advanced) computer is refused
    e = Emu(LUA, root, colour=False)
    e.boot()
    e.run(2)
    check("not compatible with Phoenix OS" in text(e), "standard computer gets the not-compatible message")
    check(e.screen()[-1].startswith(">") or any(r.startswith(">") for r in e.screen()), "and is left at CraftOS")
    shot(e, "00_not_compatible")

    # ---- recovery key at start-up
    e = Emu(LUA, root)
    e.boot()
    e.run(0.2)
    check("Press F8 for recovery" in text(e), "boot screen offers recovery")
    shot(e, "01_boot")
    e.key("f8", settle=0.5)
    check("Phoenix OS recovery" in text(e), "F8 drops to CraftOS")
    check("repair" in text(e) and "can break" in text(e), "recovery lists repair and warns about editing system files")
    shot(e, "01b_recovery")
    e.type("ls")
    e.key("enter")
    check("system" in text(e), "CraftOS works after recovery (APIs restored)")

    # ---- first run: create the administrator
    e = Emu(LUA, root)
    e.boot()
    e.run(2)
    check("Create the administrator account" in text(e), "first boot shows setup")
    shot(e, "02_setup")
    e.type("Aaron")
    e.key("enter")
    e.type("hunter2")
    e.key("enter")
    e.type("nope")
    e.key("enter")
    check("passwords don't match" in text(e), "setup rejects mismatched passwords")
    e.type("hunter2")
    e.key("enter", settle=1)
    check(desktop(e), "desktop with taskbar after setup")
    check(os.path.isdir(os.path.join(root, "usr", "aaron", "documents")), "home folder created (name lower-cased)")
    db = open(os.path.join(root, "etc", "users.db")).read()
    check("hunter2" not in db and "hash" in db, "password stored as a hash, not text")
    shot(e, "03_desktop")

    # ---- start menu, apps, windows
    e.click(3, e.h)
    check("aaron (admin)" in text(e) and "Shut down" in text(e), "Start menu opens")
    rows = e.screen()
    top = e.find("aaron (admin)")[1]  # the menu runs from the name row down to the taskbar
    menu_text = "\n".join(r[:22] for r in rows[top - 1:e.h - 1])
    check("Files" in menu_text and "Programs" in menu_text and "Utilities" in menu_text, "Files, Programs and Utilities are in the Start menu")
    check(not any(n in menu_text for n in ("Shell", "Settings", "Tasks", "Editor", "Clock")), "the other apps aren't loose in it")
    shot(e, "04_start_menu")
    pos = e.find("  Programs")
    e.click(pos[0] + 3, pos[1])
    fly = "\n".join(r[22:40] for r in e.screen()[top - 1:e.h - 1])
    check("Editor" in fly and "Clock" in fly, "Programs pops out Editor and the program installed in /opt")
    shot(e, "04a_programs")
    e.click(pos[0] + 3, pos[1])
    pos = e.find("  Utilities")
    e.click(pos[0] + 3, pos[1])
    fly = "\n".join(r[22:40] for r in e.screen()[top - 1:e.h - 1])
    check("Settings" in fly and "Tasks" in fly and "Shell" in fly, "Utilities pops out Settings, Tasks and Shell")
    shot(e, "04b_utilities")
    e.click(pos[0] + 3, pos[1])
    check("Shell" not in "\n".join(r[22:40] for r in e.screen()[top - 1:e.h - 1]), "clicking Utilities again closes the sub-menu")
    e.click(40, 5)
    check("Shut down" not in text(e), "clicking away closes the Start menu")

    e.double_click(5, 3, settle=0.5)
    check("This Computer" in text(e) and "Home" in text(e) and "This computer" in text(e) and " free" in text(e),
          "double-clicking the Files icon opens This Computer: your folders and drives")
    shot(e, "05a_this_computer")
    p = e.find(" Home ")
    e.double_click(p[0] + 2, p[1], settle=0.5)
    check("aaron - Files" in text(e) and "documents" in text(e), "Home opens your home folder")
    shot(e, "05_files")
    with open(os.path.join(root, "usr", "aaron", "saved-elsewhere.txt"), "w") as f:
        f.write("hi")
    e.run(3)
    check("saved-elsewhere.txt" in text(e), "a file saved by something else shows up in the open folder by itself")
    os.remove(os.path.join(root, "usr", "aaron", "saved-elsewhere.txt"))
    e.run(3)
    check("saved-elsewhere.txt" not in text(e), "and disappears when it's deleted")

    menu(e, "Shell")
    check("Phoenix OS Shell" in text(e), "Shell opens from the Start menu")
    e.type("ls /")
    e.key("enter")
    check("system" in text(e) and "startup.lua" in text(e), "CraftOS programs run in the shell (administrator sees /system)")
    e.type("ps")
    e.key("enter")
    check("Files" in text(e) and "Shell" in text(e), "ps lists processes")
    shot(e, "06_two_windows")

    # move the shell window by its title bar
    x, y = e.find(" Shell")
    e.drag(x + 4, y, x + 6, y - 1)
    check(e.find(" Shell") == (x + 2, y - 1), "dragging the title bar moves the window")
    # resize from the bottom-right corner (shell opens 46x14)
    x, y = e.find(" Shell")
    e.drag(x + 45, y + 13, x + 35, y + 10)
    e.type("clear")
    e.key("enter")
    e.type("lua")
    e.key("enter")
    e.type("term.getSize()")
    e.key("enter")
    check("34" in text(e) and "9" in text(e), "resizing changes the size the program sees")
    e.type("_G == getfenv(print), fs == _G.fs")
    e.key("enter")
    e.type("exit()")
    e.key("enter")
    shot(e, "07_moved_resized")

    # maximise by double-clicking the title, restore with the button
    x, y = e.find(" Shell")
    e.double_click(x + 4, y)
    check(e.find(" Shell") == (1, 1), "double-clicking the title maximises")
    shot(e, "08_maximised")
    e.click(e.w - 4, 1)
    check(e.find(" Shell") == (x, y), "the title-bar button restores it")
    # dragging the title bar to the top maximises; dragging a maximised one down restores it
    e.drag(x + 4, y, x + 4, 1, settle=0.3)
    check(e.find(" Shell") == (1, 1), "dragging a window to the top of the screen maximises it")
    e.run(0.6)  # not a double-click
    e.drag(10, 1, 20, 6, settle=0.3)
    nx, ny = e.find(" Shell")
    check(ny == 6 and nx > 1, "dragging a maximised window down puts it back to its normal size, under the pointer")
    e.run(0.6)
    e.drag(nx + 4, ny, x + 4, y, settle=0.3)
    check(e.find(" Shell") == (x, y), "and it moves back as usual")
    e.run(0.6)

    # taskbar: minimise and bring back
    bx = taskbutton(e, "S") + 2
    e.click(bx, e.h)
    check(e.find("lua") is None or "Phoenix OS Shell" not in text(e), "clicking the active taskbar button minimises")
    e.click(bx, e.h)
    check(e.find(" Shell") == (x, y), "clicking it again restores")

    # sandbox: a program can't reach the real globals or write outside its window
    e.type("lua")
    e.key("enter")
    e.type("term.native() == term.current(), phoenix.user()")
    e.key("enter")
    check("true" in text(e), "term.native() is the program's own window")
    e.type("exit()")
    e.key("enter")

    # close with the X
    e.click(x + 34, y, settle=0.3)  # resized to 36 wide, so the X is at +33..+35
    check(taskbutton(e, "S") < 0, "the close button closes the window")

    # ---- settings: change desktop colour, it persists
    menu(e, "Settings")
    check("Desktop colour" in text(e), "Settings opens on Personalise")
    rows = e.screen()
    navs = [r[:15].strip() for r in rows if r[:15].strip()]
    check(text(e).find("Updates") < text(e).find(" About"), "About is the last tab")
    p = e.find(" About")
    e.click(p[0] + 1, p[1], settle=0.3)
    check(re.search(r"Standard \d+\.\d+", text(e)) and "Computer" in text(e), "the About tab shows the version and specs")
    shot(e, "09_settings")
    p = e.find("Personalise")
    e.click(p[0], p[1], settle=0.3)
    p = e.find("Desktop colour")
    e.click(p[0] + 10, p[1] + 2)  # blue swatch (row 2, 4th)
    shot(e, "10_personalise")
    cfg = os.path.join(root, "usr", "aaron", ".config", "phoenix.cfg")
    check(os.path.isfile(cfg) and "desktop.colour" in open(cfg).read(), "desktop colour is saved per user")
    p = e.find(" Users")
    e.click(p[0] + 1, p[1], settle=0.3)
    check("aaron (admin)" in text(e), "Users page lists accounts")
    # add a standard user through the dialogs
    p = e.find(" Add ")
    e.click(p[0] + 1, p[1], settle=0.3)
    e.type("olivia")
    e.key("enter", settle=0.3)
    e.type("pw123")
    e.key("enter", settle=0.3)
    check("administrator?" in text(e), "add-user asks about administrator rights")
    shot(e, "11_add_user")
    e.key("enter", settle=0.5)  # default button: No
    check("olivia" in text(e), "new user appears in the list")

    # ---- task manager
    menu(e, "Tasks")
    e.run(1.2)
    check("Programs (" in text(e) and "Settings" in text(e) and "Background processes" in text(e)
          and "Phoenix OS (system)" in text(e) and "Busy" in text(e), "Tasks groups programs and background processes, with usage")
    shot(e, "12_tasks")

    # ---- Alt+Tab: hold Alt, Tab steps through the windows, letting go switches
    e.queue("key", e.E.key_code("leftAlt"), False); e.run(0.05)
    e.key("tab", settle=0.3)
    check("Switch to" in text(e) and "Let go to switch" in text(e), "Alt+Tab shows the window switcher")
    shot(e, "12b_alt_tab")
    e.queue("key_up", e.E.key_code("leftAlt")); e.run(0.5)
    check("Switch to" not in text(e) and "Tasks" not in text(e).splitlines()[3], "letting go of Alt switches to the last window")
    shot(e, "12c_alt_tab_done")
    # and back again, so the windows are as they were
    e.queue("key", e.E.key_code("leftAlt"), False); e.run(0.05)
    e.key("tab", settle=0.3)
    e.queue("key_up", e.E.key_code("leftAlt")); e.run(0.5)
    # the release of Ctrl gets lost (Minecraft can swallow it): the switcher still goes
    e.queue("key", e.E.key_code("leftCtrl"), False); e.run(0.05)
    e.key("tab", settle=0.3)
    check("Switch to" in text(e), "Ctrl+Tab opens the switcher")
    e.run(2)
    check("Switch to" not in text(e), "with no key release it switches by itself after a moment")
    e.key("tab", settle=0.3)
    check("Switch to" not in text(e), "and a plain Tab afterwards doesn't open it again (Ctrl isn't stuck)")
    # a click anywhere else closes it
    e.queue("key", e.E.key_code("leftCtrl"), False); e.run(0.05)
    e.key("tab", settle=0.3)
    e.click(2, 2, settle=0.3)
    check("Switch to" not in text(e), "a click outside the switcher closes it")
    e.queue("key_up", e.E.key_code("leftCtrl")); e.run(0.3)

    # ---- editor: Phoenix's own, with a File menu and Ctrl shortcuts
    def ctrl(k):
        e.queue("key", e.E.key_code("leftCtrl"), False)
        e.run(0.02)
        e.key(k, settle=0.3)
        e.queue("key_up", e.E.key_code("leftCtrl"))
        e.run(0.05)

    menu(e, "Editor")
    check("Untitled - Editor" in text(e) and "Ln 1, Col 1" in text(e), "Editor opens a new, empty file")
    e.type("Hello from Phoenix OS")
    e.key("enter")
    e.type("second line")
    check("*Untitled" in text(e) and "(unsaved)" in text(e) and "Ln 2, Col 12" in text(e), "typing marks the file unsaved")
    shot(e, "13_editor")
    p = e.find(" File ")
    e.click(p[0] + 2, p[1])
    check("Save as..." in text(e) and "Ctrl+S" in text(e), "the File menu drops down")
    shot(e, "13b_editor_menu")
    e.click(p[0] + 2, p[1])
    ctrl("s")
    check("Untitled.txt" in text(e) and "Documents" in text(e) and " Save " in text(e),
          "Ctrl+S on a new file opens the Save box in Documents")
    shot(e, "13c_save_dialog")
    for _ in range(12):
        e.key("backspace", settle=0.01)
    e.type("hello.txt")
    e.key("enter", settle=0.5)
    saved = os.path.join(root, "usr", "aaron", "documents", "hello.txt")
    check(os.path.isfile(saved) and open(saved).read() == "Hello from Phoenix OS\nsecond line\n", "editor saves into the user's documents")
    check("hello.txt - Editor" in text(e) and "(unsaved)" not in text(e), "and the title shows the file name")
    e.type("!")
    ctrl("n")
    check("Save changes to hello.txt?" in text(e), "starting a new file asks about unsaved changes")
    p = e.find(" Cancel ")
    e.click(p[0] + 1, p[1], settle=0.3)
    check("*hello.txt" in text(e), "cancel keeps the work")
    p = e.find(" Don't save ")
    check(p is None, "and the question has gone")
    ctrl("n")
    p = e.find(" Don't save ")
    e.click(p[0] + 1, p[1], settle=0.3)
    check("Untitled - Editor" in text(e), "Don't save starts a fresh file")
    check(open(saved).read().count("!") == 0, "without saving the change")
    # code mode: a Lua file gets colours, line numbers, indenting help and Run
    ctrl("s")
    for _ in range(14):
        e.key("backspace", settle=0.01)
    e.type("big.lua")
    e.key("enter", settle=0.5)
    e.type("local n = 5 -- five")
    e.key("enter")
    e.type("if n > 1 then")
    e.key("enter")
    e.type('print("big")')
    e.key("enter")
    e.type("end")
    ctrl("s")
    e.run(0.3)
    lua = os.path.join(root, "usr", "aaron", "documents", "big.lua")
    check(open(lua).read() == 'local n = 5 -- five\nif n > 1 then\n    print("big")\nend\n',
          "code mode indents after 'then' and steps back out for 'end'")
    t = text(e)
    check("Lua" in t and " 1 " in t and " 4 " in t, "a .lua file shows line numbers and says Lua")
    rows = e.dump()
    fg = rows[1]
    y = next(i for i, r in enumerate(e.screen()) if "local n = 5" in r)
    x = e.screen()[y].find("local")
    check(fg[y][x] != fg[y][x + 8], "and its code is in colour (keywords differ from names)")
    shot(e, "13d_editor_code")
    e.key("f5", settle=1)
    check("Program finished" in text(e) and "big" in text(e), "F5 runs it in its own window")
    e.key("space", settle=0.5)  # "press any key to close"
    e.click(e.w - 1, 1, settle=0.3)

    # ---- viewer: Files opens text files read-only; File > Edit hands over to the editor
    menu(e, "Files")
    p = e.find(" Documents")
    e.double_click(p[0] + 3, p[1], settle=0.3)
    p = e.find("hello.txt")
    e.double_click(p[0] + 1, p[1], settle=0.5)
    check("hello.txt - Text Viewer" in text(e) and "Hello from Phoenix OS" in text(e) and "Read only" in text(e), "double-clicking a text file opens the Text Viewer")
    e.type("typing does nothing")
    check("typing does nothing" not in text(e), "the viewer is read-only")
    shot(e, "13c_viewer")
    rows = e.screen()
    y = next(i for i, r in enumerate(rows) if "Text Viewer" in r) + 1  # menu bar is the row under the title
    x = rows[y].find(" File ")
    e.click(x + 2, y + 1)
    p = e.find(" Edit ")
    e.click(p[0] + 2, p[1], settle=0.5)
    check("hello.txt - Editor" in text(e) and "Text Viewer" not in text(e), "File > Edit opens it in the Editor and closes the viewer")
    e.click(e.w - 1, 1, settle=0.3)
    # Files: New > Text file makes one and opens it in the editor
    p = e.find(" New ")
    e.click(p[0] + 1, p[1], settle=0.3)
    check("What do you want to make?" in text(e), "Files' New asks folder or text file")
    p = e.find(" Text file ")
    e.click(p[0] + 1, p[1], settle=0.3)
    e.key("enter", settle=0.5)
    check(os.path.isfile(os.path.join(root, "usr", "aaron", "documents", "untitled.txt")) and "untitled.txt - Editor" in text(e), "and the new file opens in the editor")
    e.click(e.w - 1, 1, settle=0.3)
    e.click(40, 17)

    # ---- a crashing program shows an error window and gets logged
    with open(os.path.join(root, "usr", "aaron", "documents", "boom.lua"), "w") as f:
        f.write('print("about to fail")\nerror("kaboom", 0)\n')
    with open(os.path.join(root, "usr", "aaron", "documents", "hello.lua"), "w") as f:
        f.write('print("Hello, " .. phoenix.user())\n')
    menu(e, "Files")
    check(e.find("This Computer - Files"), "Files opens from the Start menu")
    p = e.find(" Home ")
    e.double_click(p[0] + 2, p[1], settle=0.3)
    p = e.find("documents")
    e.double_click(p[0] + 1, p[1], settle=0.3)
    p = e.find("boom.lua")
    check(p, "Files shows the new scripts")
    e.click(p[0], p[1])
    p = e.find(" Open ")
    e.click(p[0] + 1, p[1], settle=0.5)
    check("stopped working" in text(e) and "kaboom" in text(e), "a crash shows an error window")
    shot(e, "14_crash")
    p = e.find(" OK ")
    e.click(p[0] + 1, p[1], settle=0.3)
    check("kaboom" in open(os.path.join(root, "etc", "events.log")).read(), "the crash is in the event log")
    p = e.find("hello.lua")
    e.click(p[0], p[1])
    p = e.find(" Open ")
    e.click(p[0] + 1, p[1], settle=0.5)
    check("Hello, aaron" in text(e) and "Press any key to close" in text(e), "running a script opens it in its own window")
    e.key("space", settle=0.3)

    # ---- Files right-click menu, Recycle Bin, shortcuts, tray (on a fresh boot so the screen is clear)
    main_e = e
    e = Emu(LUA, root)
    e.boot()
    e.run(3)
    sign_in(e, "aaron", "hunter2")
    e.run(1)
    check(desktop(e), "signed in again for the Files tests")
    check("Recycle" in text(e), "the Recycle Bin is on the desktop")
    docs = os.path.join(root, "usr", "aaron", "documents")
    trash_dir = os.path.join(root, "usr", "aaron", ".trash")

    def right(needle, dx=1):
        p = e.find(needle)
        check(p, "can see " + needle)
        e.click(p[0] + dx, p[1], button=2, settle=0.3)

    def pick(label):
        # the lowest match: toolbars carry some of the same words higher up
        rows = text(e).split("\n")
        hits = [(r.find(" " + label + " "), y) for y, r in enumerate(rows) if " " + label + " " in r]
        check(hits, "menu shows " + label)
        x, y = hits[-1]
        e.click(x + 3, y + 1, settle=0.4)

    def titled(r, title):  # a title bar row (games have a full screen button between _ and +)
        return title in r and ("_  +  " in r or "_  #  +  " in r)

    def close(title):
        rows = text(e).split("\n")
        y = next((i for i, r in enumerate(rows) if titled(r, title)), None)
        check(y is not None, "window '" + title + "' is open")
        x = rows[y].rfind("+  ") + 3
        e.click(x + 1, y + 1, settle=0.4)
        check(not any(titled(r, title) for r in text(e).split("\n")), "window '" + title + "' closes")

    menu(e, "Files")
    p = e.find(" Documents")
    e.double_click(p[0] + 3, p[1], settle=0.3)
    right("hello.txt")
    t = text(e)
    check(all(w in t for w in ("Open", "Cut", "Copy", "Rename", "Add to desktop")), "right-clicking a file shows its menu")
    shot(e, "17_files_menu")
    pick("Copy")
    check("Copied hello.txt" in text(e), "Copy says what it copied")
    rows = e.screen()
    ey = next(i for i, r in enumerate(rows) if "untitled.txt" in r) + 3  # an empty row under the files
    e.click(20, ey, button=2, settle=0.3)
    check("New text file" in text(e) and "Paste" in text(e), "right-clicking empty space shows New and Paste")
    shot(e, "18_files_empty_menu")
    pick("Paste")
    check(os.path.isfile(os.path.join(docs, "hello (2).txt")), "Paste makes a copy with a free name")
    check(open(os.path.join(docs, "hello (2).txt")).read() == open(os.path.join(docs, "hello.txt")).read(), "and the copy is the same")
    right("hello (2).txt")
    pick("Delete")
    check(not os.path.exists(os.path.join(docs, "hello (2).txt")), "Delete takes it out of the folder")
    check(os.path.isfile(os.path.join(trash_dir, "hello (2).txt")), "and puts it in the Recycle Bin")
    right("untitled.txt")
    pick("Rename")
    for _ in range(14):
        e.key("backspace", settle=0.01)
    e.type("notes.txt")
    e.key("enter", settle=0.4)
    check(os.path.isfile(os.path.join(docs, "notes.txt")) and not os.path.exists(os.path.join(docs, "untitled.txt")), "Rename from the menu")
    right("hello.txt")
    pick("Add to desktop")
    lnk = os.path.join(root, "usr", "aaron", "desktop", "hello.txt.lnk")
    check(os.path.isfile(lnk), "Add to desktop puts a .lnk on the desktop")
    close("documents - Files")
    check("hello.." in text(e), "the shortcut shows on the desktop (long names cut short with ..)")
    shot(e, "19_desktop_shortcut")
    p = e.find("hello..")
    e.double_click(p[0] + 1, p[1], settle=0.5)
    check("hello.txt - Text Viewer" in text(e), "double-clicking the shortcut opens the file")
    close("hello.txt - Text Viewer")

    # Recycle Bin
    p = e.find("Recycle")
    check(p, "the Recycle Bin icon is still there")
    e.double_click(p[0] + 1, p[1], settle=0.5)
    check("Recycle Bin" in text(e) and "hello (2).txt" in text(e), "the Recycle Bin lists what was deleted")
    shot(e, "20_recycle_bin")
    right("hello (2).txt")
    check("Restore" in text(e) and "Delete for good" in text(e), "right-clicking in the bin offers Restore")
    pick("Restore")
    check(os.path.isfile(os.path.join(docs, "hello (2).txt")), "Restore puts it back where it was")
    check("The Recycle Bin is empty" in text(e), "and the bin is empty again")
    close("Recycle Bin")

    # desktop right-click menus
    p = e.find("hello..")
    e.click(p[0] + 1, p[1], button=2, settle=0.3)
    check("Remove shortcut" in text(e), "right-clicking a shortcut offers to remove it")
    shot(e, "21_desktop_menu")
    pick("Remove shortcut")
    check(not os.path.exists(lnk) and "hello.." not in text(e), "Remove shortcut takes it off the desktop")
    check(os.path.isfile(os.path.join(docs, "hello.txt")), "but leaves the file alone")
    e.click(30, 8, button=2, settle=0.3)
    check("Personalise" in text(e) and "Refresh" in text(e), "right-clicking the desktop shows its menu")
    e.click(30, 3, settle=0.3)
    check("Personalise" not in text(e), "clicking elsewhere closes it")

    # tray and clock
    bar = e.screen()[e.h - 1]
    net_x = bar.rfind("#", 0, bar.rfind("#"))  # network, then speaker, then the clock
    e.click(net_x + 1, e.h, settle=0.3)
    check("Network" in text(e) and "No modem attached" in text(e), "clicking the network icon says there's no modem")
    shot(e, "22a_network")
    p = e.find("Network")
    close_x = e.screen()[p[1] - 1].rfind("#") + 1
    e.click(close_x, p[1], settle=0.3)
    check("No modem attached" not in text(e), "and its box closes")
    clock_x = len(bar.rstrip()) - 2
    e.click(clock_x, e.h, settle=0.3)
    check("Date and time" in text(e) and "In game: Day" in text(e), "clicking the clock shows the date")
    shot(e, "22_clock")
    # volume: the sound icon opens a slider and mute
    p = e.find("Date and time")
    e.click(e.screen()[p[1] - 1].rfind("#") + 1, p[1], settle=0.3)  # close the date box
    bar = e.screen()[e.h - 1]
    sound_x = bar.rfind("#")  # the sound icon is the last one before the clock
    e.click(sound_x + 1, e.h, settle=0.3)
    check("Volume" in text(e) and "100%" in text(e) and "Mute" in text(e), "the sound icon opens the volume panel")
    check("No speaker attached" in text(e), "and says there's no speaker")
    rows = e.screen()
    y = next(i for i, r in enumerate(rows) if "  -" in r and "+" in r)
    x = rows[y].find("  -")
    e.click(x + 3, y + 1, settle=0.2)  # the - button
    e.click(x + 3, y + 1, settle=0.2)
    check("80%" in text(e), "the - button turns it down in steps of 10")
    shot(e, "22b_volume")
    y5 = next(i for i, r in enumerate(e.screen()) if "] Mute" in r)
    e.click(x + 3, y5 + 1, settle=0.2)
    check("Muted" in text(e), "Mute mutes")
    cfg = open(os.path.join(root, "usr", "aaron", ".config", "phoenix.cfg")).read()
    check("sound.volume" in cfg and "80" in cfg and "sound.muted" in cfg, "volume and mute are saved for the user")
    e.click(x + 3, y5 + 1, settle=0.2)  # unmute again
    e.click(30, 5, settle=0.2)  # click away to close it
    check("Volume" not in text(e), "clicking elsewhere closes the panel")
    e = main_e

    # ---- lock and unlock (programs stay open)
    menu(e, "Lock")
    check("Locked" in text(e) and "aaron" in text(e) and "Sign out" in text(e), "Lock shows the lock screen with the user's tile")
    shot(e, "15_locked")
    e.type("wrong")
    e.key("enter", settle=0.5)
    check("password isn't right" in text(e), "wrong password is refused")
    e.type("hunter2")
    e.key("enter", settle=0.5)
    check(desktop(e) and taskbutton(e, "S") > 0, "unlocking returns to the desktop with windows intact")
    # two windows of the same program share one taskbar button, which lists them
    menu(e, "Editor")
    menu(e, "Editor")
    bx = taskbutton(e, "E")
    check(bx > 0 and e.screen()[e.h - 1][bx + 2] == "2", "two Editor windows share one button, showing 2")
    e.click(bx + 2, e.h, settle=0.3)
    check(text(e).count("Untitled - Editor") >= 2 and "New window" in text(e), "tapping it lists the windows to pick from")
    shot(e, "15b_grouped")
    p = e.find("New window")
    e.click(p[0] + 1, p[1] - 1, settle=0.3)
    check("New window" not in text(e), "picking one brings it up")
    e.click(taskbutton(e, "E") + 2, e.h, button=2, settle=0.3)
    check("Close all windows" in text(e) and "Pin to taskbar" in text(e), "right-clicking a program offers Close all windows")
    shot(e, "15c_close_all")
    p = e.find("Close all windows")
    e.click(p[0] + 1, p[1], settle=0.5)
    check(taskbutton(e, "E") < 0, "which closes both, and the button goes")

    # ---- sign out, sign in as the standard user
    menu(e, "Sign out")
    check("aaron" in text(e) and "olivia" in text(e) and "Tap your account" in text(e), "Sign out shows everyone's tiles")
    check("Password" not in text(e), "the password box stays hidden until an account is tapped")
    shot(e, "50_tiles_no_box")
    rows = e.screen()
    y = next(i for i, r in enumerate(rows) if " olivia " in (" " + r + " ") and i < e.h - 2)
    e.click(rows[y].find("olivia") + 1, y + 1, settle=0.3)
    check("Tap your account" not in text(e) and e.dump()[2][e.screen().index(next(r for r in e.screen() if "olivia" in r)) + 2].count("8") > 10, "tapping an account shows its password box")
    shot(e, "51_tiles_box")
    shot(e, "16_sign_in")
    sign_in(e, "olivia", "bad")
    check("password isn't right" in text(e), "bad sign-in is refused")
    sign_in(e, "olivia", "pw123")
    check(desktop(e), "standard user reaches the desktop")
    e.click(3, e.h)
    check("olivia" in text(e) and "(admin)" not in text(e), "Start menu shows a standard user")
    e.click(40, 5)

    menu(e, "Shell")
    e.type("ls /")
    e.key("enter")
    scr = text(e)
    check("system" not in scr and "etc" not in scr and "usr" in scr, "standard user can't see /system or /etc")
    e.type("ls /usr")
    e.key("enter")
    check("aaron" not in "\n".join(e.screen()[-6:]).replace("olivia", ""), "nor other users' home folders")
    e.type("lua")
    e.key("enter")
    e.type("fs.open('/etc/users.db','r')")
    e.key("enter")
    check("Access denied" in text(e), "reading the account database is denied")
    e.type("fs.open('/startup.lua','w')")
    e.key("enter")
    e.type("pcall(fs.delete, '/system')")
    e.key("enter")
    check(text(e).count("Access denied") >= 3, "writing to system files is denied")
    e.type("select(2, phoenix.users.add('evil','x',true))")
    e.key("enter")
    check("Administrator rights needed" in text(e), "standard user can't add accounts")
    e.type("io.open('/tmp/a.txt','w'):write('hi'):close() return fs.exists('/tmp/a.txt')")
    e.key("enter")
    check(any(r.strip("# ") == "true" for r in e.screen()), "but can write to /tmp and their own folder")
    shot(e, "17_standard_user")
    check(os.path.isfile(os.path.join(root, "startup.lua")) and os.path.isdir(os.path.join(root, "system")), "system files untouched")

    # ---- restart from the Start menu comes back to sign-in
    e.type("exit()")
    e.key("enter")
    # User Account Control: an administrator signs off, and this Shell gets admin rights
    e.type("elevate")
    e.key("enter", settle=0.5)
    check("Administrator needed" in text(e) and "Shell needs an" in text(e) and "aaron" in text(e),
          "elevate asks for an administrator, with the only admin filled in")
    shot(e, "17b_uac")
    e.type("wrong")
    e.key("enter", settle=0.3)
    check("isn't right" in text(e), "a wrong password is refused")
    shot(e, "17c_uac_wrong")
    e.type("hunter2")
    e.key("enter", settle=0.5)
    check("now has administrator rights" in text(e), "the right password gives this Shell admin rights")
    e.type("whoami")
    e.key("enter")
    check("olivia (administrator)" in text(e), "whoami shows it")
    shot(e, "17d_uac_done")
    menu(e, "Settings")
    p = e.find(" About")
    e.click(p[0] + 1, p[1], settle=0.3)
    check("Unlock settings" in text(e) and "Licence" in text(e), "Settings offers Unlock settings and the licence to a standard user")
    shot(e, "17e_settings_unlock")
    p = e.find(" Licence ")
    e.click(p[0] + 2, p[1], settle=0.3)
    check("Licence agreement" in text(e) and "PHOENIX OS LICENCE" in text(e), "Licence shows the agreement")
    shot(e, "17f_settings_licence")
    p = e.find(" Close ")
    e.click(p[0] + 2, p[1], settle=0.3)
    p = e.find(" Unlock settings ")
    e.click(p[0] + 2, p[1], settle=0.5)
    e.type("hunter2")
    e.key("enter", settle=0.5)
    check("Rename computer" in text(e), "after an admin signs off, Settings unlocks")
    shot(e, "17g_settings_unlocked")
    close("Settings")
    boots = e.E.boots or 0
    menu(e, "Restart")
    e.run(3)
    check((e.E.boots or 0) == boots + 1 and "Restart" in text(e) and "Shut down" in text(e), "Restart reboots to the sign-in screen")
    sign_in(e, "aaron", "hunter2")
    check(desktop(e), "administrator signs in after reboot")
    shot(e, "18_after_reboot")

    # ---- built-in Calculator, Paint and About
    menu(e, "Calculator")
    check("Calculator" in text(e) and " = " in text(e), "Calculator opens with its buttons")
    e.type("12+30")
    e.key("enter", settle=0.2)
    check("42" in text(e), "typing 12+30 Enter gives 42")
    p = e.find(" 7 ")
    check(p, "Calculator has a 7 button")
    e.click(p[0] + 1, p[1])
    # the times key, not the window's close button (the same character, on the title bar)
    rows = e.dump()[0]
    y = max(i for i, r in enumerate(rows) if " \xd7 " in r)
    e.click(rows[y].find(" \xd7 ") + 2, y + 1)
    p = e.find(" 6 ")
    e.click(p[0] + 1, p[1])
    check(any("7 \xd7" in r for r in e.dump()[0]), "the sum so far shows above the number")
    shot(e, "32_calculator_working")
    p = e.find(" = ")
    e.click(p[0] + 1, p[1], settle=0.2)
    check("42" in text(e), "tapping 7 x 6 = gives 42")
    shot(e, "32_calculator")
    e.type("1/0=")
    check("divide by 0" in text(e), "dividing by zero says so")
    close("Calculator")
    menu(e, "Paint")
    check("Untitled - Paint" in text(e) and "Pen" in text(e) and "Fill" in text(e), "Paint opens with its tools")
    check(e.dump()[2][9][10] == "0", "a new picture is white")
    # the palette is on the toolbar row: find a colour by its background
    def swatch(hexdigit):
        tool = e.find(" Rubber ")
        bgrow = e.dump()[2][tool[1] - 1]
        x = bgrow.rfind(hexdigit)
        return x + 1, tool[1]
    e.click(*swatch("e"))  # red
    e.drag(5, 5, 20, 5)
    e.click(*swatch("b"))  # blue
    p = e.find(" Fill ")
    e.click(p[0] + 1, p[1])
    e.click(10, 10, settle=0.3)
    shot(e, "33_paint")
    # undo the fill with the rubber... simpler: a new picture, then a yellow background
    p = e.find(" File ")
    e.click(p[0] + 1, p[1], settle=0.2)
    p = e.find(" New ")
    e.click(p[0] + 1, p[1], settle=0.3)
    p = e.find(" Don't save ")
    e.click(p[0] + 2, p[1], settle=0.3)
    check(e.dump()[2][9][10] == "0", "New starts white again")
    p = e.find(" Pen ")
    e.click(p[0] + 1, p[1])
    e.click(*swatch("e"))
    e.drag(5, 5, 20, 5)
    e.click(*swatch("b"))
    e.drag(5, 8, 5, 14)
    e.drag(5, 14, 30, 14)
    shot(e, "33a_paint_white")
    p = e.find(" Picture ")
    e.click(p[0] + 1, p[1], settle=0.2)
    p = e.find(" Background colour ")
    e.click(p[0] + 1, p[1], settle=0.2)
    check("Tap a colour for the background" in text(e), "Background colour asks for a colour")
    e.click(*swatch("4"), settle=0.3)
    check(e.dump()[2][9][10] == "4" and "e" in e.dump()[2][4], "the background turns yellow and the drawing stays")
    shot(e, "33b_paint_background")
    # Line and Box: drag from one corner to the other; Ctrl+Z undoes
    p = e.find(" Box ")
    e.click(p[0] + 1, p[1])
    e.click(*swatch("5"))  # lime
    e.drag(25, 4, 40, 10)
    rows = e.dump()[2]
    check(rows[3][24:40].count("5") == 16 and rows[9][24:40].count("5") == 16 and rows[6][24] == "5" and rows[6][30] != "5",
          "Box draws an outline from corner to corner")
    p = e.find(" Line ")
    e.click(p[0] + 1, p[1])
    e.drag(42, 4, 48, 10)
    check(e.dump()[2][6][44] == "5", "Line draws a line")
    shot(e, "33c_paint_shapes")
    ctrl("z")
    e.run(0.3)
    check(e.dump()[2][6][44] != "5" and e.dump()[2][3][30] == "5", "Ctrl+Z undoes the last thing (the line, not the box)")
    p = e.find(" Pen ")
    e.click(p[0] + 1, p[1])
    p = e.find(" File ")
    e.click(p[0] + 1, p[1], settle=0.2)
    p = e.find(" Save ")
    e.click(p[0] + 1, p[1], settle=0.3)
    check("Save picture" in text(e) and "picture" in text(e) and ".nfp" in text(e) and "New folder" in text(e),
          "Save opens the Save box with a name ready")
    shot(e, "49_save_dialog")
    e.type("art")
    e.key("enter", settle=0.5)
    art = os.path.join(root, "usr", "aaron", "documents", "art.nfp")
    check(os.path.isfile(art), "Save writes an .nfp file")
    rows = open(art).read().split("\n")
    check(len(rows) >= 9 and "e" in rows[2] and rows[8].count("4") > 10, "the saved picture has the red line on yellow")
    check("art.nfp - Paint" in text(e), "the title shows the file name")
    p = e.find(" File ")
    e.click(p[0] + 1, p[1], settle=0.2)
    p = e.find(" Open... ")
    e.click(p[0] + 1, p[1], settle=0.3)
    check("Open picture" in text(e) and "art.nfp" in text(e) and "Home" in text(e) and "Computer" in text(e),
          "Open shows the pictures there, with places down the side")
    shot(e, "49_open_dialog")
    rows = e.screen()
    y = next(i for i, r in enumerate(rows) if "art.nfp" in r and i > 2)
    e.double_click(rows[y].find("art.nfp") + 2, y + 1, settle=0.5)
    check("art.nfp - Paint" in text(e) and "Open picture" not in text(e), "double-tapping a picture opens it")
    p = e.find(" File ")
    e.click(p[0] + 1, p[1], settle=0.2)
    p = e.find(" Close ")
    e.click(p[0] + 1, p[1], settle=0.3)
    check("art.nfp - Paint" not in text(e), "File > Close closes Paint")
    menu(e, "Settings")
    p = e.find(" About")
    e.click(p[0] + 1, p[1], settle=0.3)
    check("Phoenix OS" in text(e) and re.search(r"Standard \d+\.\d+", text(e)) and "Licence" in text(e)
          and "Rename computer" in text(e), "About: version, specs, rename and the licence")
    shot(e, "34_about")
    check("Report a problem" in text(e), "About has Report a problem")
    p = e.find(" Security")
    check(p, "administrators get a Security page")
    e.click(p[0] + 1, p[1], settle=0.3)
    check("[x] Recovery at start-up" in text(e), "Security: the recovery switch")
    shot(e, "34b_security")
    p = e.find("Recovery at start-up")
    e.click(p[0] - 3, p[1], settle=0.4)
    check("Turn off recovery?" in text(e), "turning recovery off warns first")
    shot(e, "34c_security_warning")
    rows = e.screen()
    y = next(i for i, r in enumerate(rows) if "Cancel" in r)
    e.click(rows[y].find("Turn off") + 2, y + 1, settle=0.4)
    check("Recovery is off" in text(e), "and it turns off")
    check("recovery = false" in open(os.path.join(root, "etc", "system.cfg")).read(), "saved for start-up")
    p = e.find("Recovery at start-up")
    e.click(p[0] - 3, p[1], settle=0.4)
    check("F8 at start-up opens" in text(e) and "recovery = true" in open(os.path.join(root, "etc", "system.cfg")).read(),
          "and back on again, with no warning")
    p = e.find(" About")
    e.click(p[0] + 1, p[1], settle=0.3)
    # an administrator resets olivia's password: she picks a new one (none) at sign-in
    p = e.find(" Users")
    e.click(p[0] + 1, p[1], settle=0.3)
    p = e.find(" olivia")
    e.click(p[0] + 2, p[1], settle=0.2)
    p = e.find(" Password ")
    e.click(p[0] + 2, p[1], settle=0.3)
    check("Temporary password for olivia" in text(e), "Password with someone else picked asks for a temporary one")
    e.type("tmp1")
    e.key("enter", settle=0.3)
    check("olivia  (password reset)" in text(e), "the list shows the reset")
    shot(e, "35_password_reset")
    close("Settings")
    menu(e, "Sign out")
    rows = e.screen()
    y = next(i for i, r in enumerate(rows) if " olivia " in (" " + r + " ") and i < e.h - 2)
    e.click(rows[y].find("olivia") + 1, y + 1, settle=0.3)
    e.key("enter", settle=0.8)  # nothing typed: someone who doesn't know the temporary password
    check("Choose a new password" not in text(e) and not desktop(e), "a reset account can't be claimed without the temporary password")
    e.type("tmp1")
    e.key("enter", settle=0.3)
    check("Choose a new password" in text(e) and "temporary password" in text(e), "with it, she chooses a new password")
    shot(e, "36_new_password")
    e.key("enter")
    e.key("enter", settle=0.8)  # blank twice: no password
    check(desktop(e), "a blank new password signs her in")
    menu(e, "Lock")
    check("Unlock" in text(e) and "Password" not in text(e), "with no password, the lock screen just has Unlock")
    shot(e, "37_lock_no_password")
    p = e.find(" Unlock ")
    e.click(p[0] + 2, p[1], settle=0.3)
    check(desktop(e), "Unlock goes straight back")
    menu(e, "Sign out")
    rows = e.screen()
    y = next(i for i, r in enumerate(rows) if " olivia " in (" " + r + " ") and i < e.h - 2)
    e.click(rows[y].find("olivia") + 1, y + 1, settle=0.8)
    check(desktop(e), "an account with no password signs in with a tap")
    menu(e, "Sign out")
    sign_in(e, "aaron", "hunter2")
    menu(e, "Shut down")
    e.run(1)
    check(not e.powered, "Shut down turns the computer off")

    # ---- the one-line installer, on a blank computer, served from this repo
    blank = os.path.join(tmp, "blank")
    os.makedirs(blank)
    e = Emu(LUA, blank, http_dir=REPO, http_prefix="https://raw.githubusercontent.com/MADDXSTUDIOS/Phoenix-OS/main/")
    e.boot()
    e.run(1)
    e.type("wget run https://raw.githubusercontent.com/MADDXSTUDIOS/Phoenix-OS/main/install.lua")
    e.key("enter", settle=1)
    check("Install Phoenix OS" in text(e) and "Cancel" in text(e), "installer asks before installing")
    shot(e, "19_installer_confirm")
    e.key("enter", settle=0.5)
    check("Licence agreement" in text(e) and "I agree" in text(e) and "Decline" in text(e), "installer shows the licence")
    shot(e, "19a_installer_licence")
    p = e.find("\x1f")
    e.click(p[0], p[1], settle=0.2)
    check("2. ACCEPTANCE" in text(e) or "3. LICENCE" in text(e) or "4. RESTRICTIONS" in text(e), "the arrow pages through it")
    shot(e, "19a2_installer_licence_scrolled")
    p = e.find(" I agree ")
    e.click(p[0] + 2, p[1], settle=0.5)
    check(" files" in text(e) and "%" in text(e), "installer shows a progress bar with a file count")
    check("Phoenix OS" in text(e) and "installed" in text(e), "installer downloads everything")
    shot(e, "19_installer")
    e.run(5)
    check("Create the administrator account" in text(e), "and restarts into first-run setup")
    check("agreed" in open(os.path.join(blank, "etc", "eula.cfg")).read(), "agreeing to the licence is recorded")
    # the installer packs Phoenix's own code, and leaves what does the unpacking plain
    def raw(rel):
        with open(os.path.join(blank, rel), "rb") as f:
            return f.read()
    check(raw("system/kernel.lua").startswith(PACK_MAGIC) and raw("apps/files/main.lua").startswith(PACK_MAGIC),
          "the installer packs Phoenix's code")
    check(not raw("system/boot.lua").startswith(PACK_MAGIC) and not raw("lib/pack.lua").startswith(PACK_MAGIC)
          and not raw("startup.lua").startswith(PACK_MAGIC), "but not boot.lua, the packer or startup.lua")
    slim = subprocess.run(["lua5.2", os.path.join(HERE, "slim.lua"), REPO, os.path.join(REPO, "system", "wm.lua")],
                          capture_output=True, check=True).stdout.decode("latin-1")
    check(read_installed(os.path.join(blank, "system", "wm.lua")) == slim, "and a packed file unpacks to exactly the slimmed code")
    # recovery: `repair` runs the installer again from GitHub
    e = Emu(LUA, blank, http_dir=REPO, http_prefix="https://raw.githubusercontent.com/MADDXSTUDIOS/Phoenix-OS/main/")
    e.boot()
    e.run(0.2)
    e.key("f8", settle=0.5)
    e.type("repair")
    e.key("enter", settle=1)
    check("Reinstall Phoenix OS" in text(e), "repair in recovery opens the installer")
    shot(e, "19c_recovery_repair")

    # ---- updating: publish a "newer" build and update from the shell
    remote = os.path.join(tmp, "remote")
    shutil.copytree(REPO, remote, ignore=shutil.ignore_patterns(".git", "tools", "shots"))
    os.makedirs(os.path.join(remote, "apps", "hello"))
    with open(os.path.join(remote, "apps", "hello", "app.cfg"), "w") as f:
        f.write('{ name = "Hello", order = 99 }\n')
    with open(os.path.join(remote, "apps", "hello", "main.lua"), "w") as f:
        f.write('print("hi")\n')
    manifest = open(os.path.join(REPO, "manifest.txt")).read()
    manifest = manifest.replace("# build = ", "# build = new") + "apps/hello/app.cfg\napps/hello/main.lua\n"
    # (every file needs its fingerprint in the list, or the updater refuses it)
    import hashlib
    for rel in ("apps/hello/app.cfg", "apps/hello/main.lua"):
        data = open(os.path.join(remote, rel), "rb").read()
        manifest = "# hash %s %s\n" % (rel, hashlib.sha256(data).hexdigest()[:16]) + manifest
    # a higher version number than what's installed (the emulator has no GitHub API to look
    # builds up exactly, so the background check goes by version numbers)
    oldversion = re.search(r"# version = (\S+)", manifest).group(1)
    manifest = manifest.replace("# version = " + oldversion, "# version = 9.9.0-dev")
    with open(os.path.join(remote, "manifest.txt"), "w") as f:
        f.write(manifest)
    # pretend the installed version had a file that's since been removed
    os.makedirs(os.path.join(blank, "apps", "old"))
    with open(os.path.join(blank, "apps", "old", "main.lua"), "w") as f:
        f.write("-- old\n")
    with open(os.path.join(blank, "system", "manifest.txt"), "a") as f:
        f.write("apps/old/main.lua\n")

    # follow the dev branch, like a development build installed with `install.lua dev`
    # (the background check has to look at dev too, not main)
    with open(os.path.join(blank, "etc", "update.cfg"), "w") as f:
        f.write('{ branch = "dev" }')
    # (a release build always follows main, whatever update.cfg says)
    upbranch = "dev" if oldversion.endswith("-dev") else "main"
    e = Emu(LUA, blank, http_dir=remote, http_prefix="https://raw.githubusercontent.com/MADDXSTUDIOS/Phoenix-OS/" + upbranch + "/")
    e.boot()
    e.run(2)
    e.type("admin")
    e.key("enter")
    e.type("pw")
    e.key("enter")
    e.type("pw")
    e.key("enter", settle=1)
    check("Update available" not in text(e), "no update notification straight away")
    e.run(7)
    check("Update available" in text(e) and "ready to" in text(e), "update notification appears after an admin signs in")
    shot(e, "20_update_notification")
    p = e.find(" Later ")
    e.click(p[0] + 1, p[1], settle=0.3)
    check("Update available" not in text(e), "Later closes the notification")
    # sign out and back in: it asks again, and Update goes to Settings ready to install
    menu(e, "Sign out")
    sign_in(e, "admin", "pw")
    e.run(7)
    check("Update available" in text(e), "the notification comes back at the next sign-in")
    p = e.find(" Update   Later ")  # the button row, not the "Update available" title
    e.click(p[0] + 2, p[1], settle=1)
    check("downloaded and installed" in text(e) and "need to restart" in text(e), "Update opens Settings and warns it will restart")
    check("2 of " in text(e) and "files have" in text(e), "and says only the 2 changed files will download")
    shot(e, "21_update_from_notification")
    p = e.find(" Cancel ")
    e.click(p[0] + 1, p[1], settle=0.3)
    check("An update is available" in text(e), "cancelling leaves Settings on the Updates page")
    # install from Settings, then choose Later: files are updated but nothing restarts
    boots = e.E.boots or 0
    p = e.find(" Check   Update ")
    e.click(p[0] + 10, p[1], settle=0.5)
    check("need to restart" in text(e), "the Update button warns before installing")
    e.key("enter", settle=1)  # Update
    check("Restart required" in text(e) and "Restart now" in text(e), "after installing it asks to restart")
    shot(e, "21b_restart_required")
    p = e.find(" Later ")
    e.click(p[0] + 1, p[1], settle=0.5)
    check("Restart to finish updating" in text(e) and (e.E.boots or 0) == boots, "Later doesn't restart")
    check("# build = new" in open(os.path.join(blank, "system", "manifest.txt")).read(), "but the update is installed")
    menu(e, "Shell")
    e.type("update force")
    e.key("enter", settle=1)
    check("Available:" in text(e) and "Install it and restart?" in text(e), "shell update finds the new build")
    shot(e, "22_update_shell")
    e.type("y")
    e.key("enter", settle=1)
    check("Updated. Restarting" in text(e), "update downloads and installs")
    boots = e.E.boots or 0
    e.run(4)
    check((e.E.boots or 0) == boots + 1 and "Shut down" in text(e) and not desktop(e), "and restarts")
    check(os.path.isfile(os.path.join(blank, "apps", "hello", "main.lua")), "new files arrive")
    check(not os.path.exists(os.path.join(blank, "apps", "old", "main.lua")), "files dropped from the OS are removed")
    check("# build = new" in open(os.path.join(blank, "system", "manifest.txt")).read(), "installed build is recorded")
    check(os.path.isfile(os.path.join(blank, "etc", "users.db")), "accounts survive the update")
    sign_in(e, "admin", "pw")
    e.run(7)  # the first background check runs 5 seconds after signing in
    menu(e, "Settings")
    p = e.find("Updates")
    e.click(p[0], p[1], settle=0.3)
    check("[x] Check automatically" in text(e) and "Checked now: Up to date" in text(e), "automatic update check is on by default, and shows how the last one went")
    p = e.find(" Check   Update ")  # the button, not the tick-box
    e.click(p[0] + 2, p[1], settle=1)
    check("up to date" in text(e), "Settings says it's up to date after updating")
    shot(e, "23_update_settings")
    # a new version is pushed while still signed in: it turns up within 10 minutes
    with open(os.path.join(remote, "manifest.txt"), "w") as f:
        f.write(manifest.replace("# build = new", "# build = newer").replace("# version = 9.9.0-dev", "# version = 9.9.1-dev"))
    e.run(130)
    check("Update available" in text(e), "an update pushed mid-session is offered at the next 2-minute check")
    p = e.find(" Later ")
    e.click(p[0] + 2, p[1], settle=0.3)
    e.run(260)
    check("Update available" not in text(e), "after Later, the same update isn't offered again every 2 minutes")
    # GitHub's cached file list lagging behind (an older version than installed): not offered
    with open(os.path.join(remote, "manifest.txt"), "w") as f:
        f.write(manifest.replace("# build = new", "# build = stale").replace("# version = 9.9.0-dev", "# version = 0.0.1-dev"))
    e.run(130)
    check("Update available" not in text(e), "an older version from a stale cache isn't offered")
    with open(os.path.join(remote, "manifest.txt"), "w") as f:
        f.write(manifest.replace("# build = new", "# build = newer").replace("# version = 9.9.0-dev", "# version = 9.9.1-dev"))

    # ---- updates only download changed files; Repair puts edited system files back
    edited = os.path.join(blank, "apps", "files", "app.cfg")
    original = open(edited, encoding="latin-1").read()
    with open(edited, "a") as f:
        f.write("-- edited by hand\n")
    menu(e, "Shell")
    e.type("update repair")
    e.key("enter", settle=1)
    check("Repair downloads every Phoenix OS file" in text(e) and "Repair and restart?" in text(e), "update repair explains itself")
    shot(e, "23b_update_repair")
    boots = e.E.boots or 0
    e.type("y")
    e.key("enter", settle=3)
    e.run(4)
    check((e.E.boots or 0) == boots + 1, "repair restarts")
    check(open(edited, encoding="latin-1").read() == original, "repair puts the edited file back")
    with open(os.path.join(blank, "system", "kernel.lua"), "rb") as f:
        check(f.read().startswith(PACK_MAGIC), "repair packs Phoenix's code")
    installed_kernel = read_installed(os.path.join(blank, "system", "kernel.lua"))
    source_kernel = open(os.path.join(REPO, "system", "kernel.lua"), encoding="latin-1").read()
    check("-- " not in installed_kernel.split("\n")[0] and len(installed_kernel) < len(source_kernel) * 0.85
          and installed_kernel.count("\n") == source_kernel.count("\n"),
          "installed Lua is slimmed (no comments or indents, same line numbers)")
    sign_in(e, "admin", "pw")
    # a download that doesn't match its fingerprint is refused, and nothing changes
    with open(os.path.join(remote, "apps", "files", "main.lua"), "a") as f:
        f.write("-- corrupted on the way\n")
    before = open(os.path.join(blank, "apps", "files", "main.lua"), encoding="latin-1").read()
    menu(e, "Shell")
    e.type("update repair")
    e.key("enter", settle=1)
    e.type("y")
    e.key("enter", settle=3)
    check("didn't download" in text(e) and "Nothing was changed" in text(e), "a corrupted download is caught")
    check(open(os.path.join(blank, "apps", "files", "main.lua"), encoding="latin-1").read() == before, "and nothing was written")
    shot(e, "23c_bad_download")

    # ---- boot guard: an admin's script has to ask before changing system files
    hijack = os.path.join(blank, "usr", "admin", "hijack.lua")
    with open(hijack, "w") as f:
        f.write('local f, err = fs.open("/startup.lua", "w")\n'
                'if f then f.write("print(\'pwned\')") f.close() print("wrote it") else print("no: " .. tostring(err)) end\n'
                'print(pcall(fs.delete, "/system/kernel.lua"))\n')
    before = open(os.path.join(blank, "startup.lua")).read()
    menu(e, "Shell")
    # Phoenix OS's own files are locked, even for administrators
    e.type("hijack")
    e.key("enter", settle=0.5)
    check("Phoenix OS files" in text(e) and "wants to change" not in text(e), "Phoenix OS files are locked, even for an administrator")
    check(open(os.path.join(blank, "startup.lua")).read() == before and os.path.isfile(os.path.join(blank, "system", "kernel.lua")),
          "nothing was changed or deleted")
    shot(e, "24a_locked")
    e.type("help"); e.key("enter", settle=0.3)
    check("seal" not in text(e), "the unlock command isn't listed in help")
    e.type("seal off"); e.key("enter", settle=0.3)
    e.type("wrong"); e.key("enter", settle=0.3)
    check("isn't admin's password" in text(e) and "Sealed." in (e.type("seal") or e.key("enter", settle=0.3) or text(e)),
          "unlocking needs the administrator's password")
    e.type("seal off"); e.key("enter", settle=0.3)
    e.type("pw"); e.key("enter", settle=0.3)
    check("Unsealed until restart" in text(e), "with it, they're open until restart")
    e.type("clear"); e.key("enter", settle=0.3)
    e.type("hijack")
    e.key("enter", settle=0.5)
    check("Phoenix Security" in text(e) and "hijack.lua (in Shell)" in text(e) and "/startup.lua" in text(e),
          "writing /startup.lua asks first")
    shot(e, "24_boot_guard")
    p = e.find(" Block ")
    e.click(p[0] + 2, p[1], settle=0.5)
    check("Blocked by Phoenix" in text(e), "Block stops the write and the program is told why")
    check(open(os.path.join(blank, "startup.lua")).read() == before, "/startup.lua is untouched")
    check(os.path.isfile(os.path.join(blank, "system", "kernel.lua")), "after Block, the same program can't delete system files")
    check("wants to change" not in text(e), "and it isn't asked about again")
    shot(e, "24b_boot_guard_blocked")
    with open(hijack, "w") as f:
        f.write('local f = fs.open("/startup.lua", "w") f.write("print(\'pwned\')") f.close() print("wrote it")\n')
    e.type("hijack")
    e.key("enter", settle=0.5)
    p = e.find(" Allow ")
    check(p, "the next run asks again")
    e.click(p[0] + 2, p[1], settle=0.5)
    check("wrote it" in text(e) and "pwned" in open(os.path.join(blank, "startup.lua")).read(), "Allow lets it through")
    with open(os.path.join(blank, "startup.lua"), "w") as f:
        f.write(before)
    e.type("seal on"); e.key("enter", settle=0.3)
    e.type("hijack"); e.key("enter", settle=0.5)
    check("wrote it" not in text(e).split("seal on")[-1] and open(os.path.join(blank, "startup.lua")).read() == before, "'seal on' locks them again")

    # ---- big screen mode (102x38, the Workstation's size), pins, Add Program
    paste = os.path.join(tmp, "pastebin")
    os.makedirs(os.path.join(paste, "raw"))
    with open(os.path.join(paste, "raw", "abc123"), "w") as f:
        f.write('print("Hi from a paste")\nos.pullEvent("key")\n')
    with open(os.path.join(paste, "raw", "notlua"), "w") as f:
        f.write("<html>Not found</html>")
    big = os.path.join(tmp, "big")
    install(big)
    e = Emu(LUA, big, w=102, h=38, http_dir=paste, http_prefix="https://pastebin.com/")
    e.boot()
    e.run(3)
    e.type("Aaron"); e.key("enter"); e.type("hunter2"); e.key("enter"); e.type("hunter2")
    e.key("enter", settle=1.5)
    rows = e.screen()
    check(rows[-2].startswith("  Phoenix  ") and rows[-3].startswith("           "), "big screen: three-row taskbar with Phoenix on the middle row")
    check(e.find("Recycle Bin"), "big screen: medium icons with full names")
    shot(e, "24_big_desktop")
    check(not e.find("Shell") and not e.find("Tasks") and not e.find("Settings"), "Shell, Tasks and Settings aren't on the desktop")
    # right-click Shell in Start > Utilities: pin it, and add it to the desktop
    e.click(3, e.h - 1, settle=0.3)
    p = e.find("  Utilities")
    e.click(p[0] + 3, p[1], settle=0.3)
    p = e.find("  Shell")
    e.click(p[0] + 3, p[1], button=2, settle=0.3)
    check("Add to desktop" in text(e), "right-clicking a program offers Add to desktop")
    p = e.find("Pin to taskbar")
    e.click(p[0] + 1, p[1], settle=0.3)
    check("shell" in open(os.path.join(big, "usr", "aaron", ".config", "phoenix.cfg")).read(), "pinning is saved for the user")
    bar = e.screen()[-2]
    x = bar.find(">_")
    check(x > 0, "the pinned Shell shows on the taskbar")
    e.click(x + 1, e.h - 1, settle=0.8)
    check("Phoenix OS Shell" in text(e), "clicking the pin opens Shell")
    # put Shell on the desktop from the Start menu, then drag it to another spot
    e.click(3, e.h - 1, settle=0.3)
    p = e.find("  Utilities")
    e.click(p[0] + 3, p[1], settle=0.3)
    p = e.find("  Shell")
    e.click(p[0] + 3, p[1], button=2, settle=0.3)
    p = e.find("Add to desktop")
    e.click(p[0] + 1, p[1], settle=0.3)
    rows = e.screen()
    y = next(i for i, r in enumerate(rows) if r.startswith("Shell") or " Shell " in r[:15])
    shell_icon = (rows[y].find("Shell") + 2, y + 1)
    check(shell_icon[0] < 16, "Add to desktop puts Shell's icon on the desktop")
    # close the Shell window first so the desktop is clear to drag on
    rows = e.screen()
    wy = next(i for i, r in enumerate(rows) if "Shell" in r and "_  +  " in r)
    e.click(rows[wy].find("_  +  ", rows[wy].find("Shell")) + 7, wy + 1, settle=0.5)
    e.queue("mouse_click", 1, shell_icon[0], shell_icon[1] - 2)
    e.run(0.1)
    for step in range(1, 9):
        e.queue("mouse_drag", 1, shell_icon[0] + step * 4, shell_icon[1] - 2)
        e.run(0.05)
    e.queue("mouse_up", 1, shell_icon[0] + 32, shell_icon[1] - 2)
    e.run(0.5)
    rows = e.screen()
    y2 = next(i for i, r in enumerate(rows) if "Shell" in r)
    check(rows[y2].find("Shell") > 25, "dragging an icon moves it across the desktop")
    check("desktop.layout" in open(os.path.join(big, "usr", "aaron", ".config", "phoenix.cfg"), encoding="latin-1").read(), "and where it went is saved")
    shot(e, "25b_dragged")
    e.click(x + 1, e.h - 1, settle=0.8)  # Shell again, from its pin
    shot(e, "25_big_pins")
    # install from a Pastebin code in the Shell
    e.type("install notlua Broken")
    e.key("enter", settle=0.8)
    check("isn't a Lua program" in text(e), "a paste that isn't Lua is refused")
    e.type("install abc123 Hello Paste")
    e.key("enter", settle=0.8)
    check("Installed Hello Paste" in text(e), "install from a Pastebin code")
    check(os.path.isfile(os.path.join(big, "opt", "hello-paste", "main.lua")), "it goes in /opt")
    GROUPED["Hello Paste"] = "Programs"
    menu(e, "Hello Paste")  # fails if it isn't under Programs
    e.run(0.5)
    check("Hi from a paste" in text(e), "the installed program runs from Start > Programs")
    e.key("space", settle=0.3)
    if "Press any key" in text(e):  # added programs pause before closing, like Files' Run
        e.key("space", settle=0.3)
    e.type("uninstall Hello Paste")
    e.key("enter", settle=0.5)
    check(not os.path.exists(os.path.join(big, "opt", "hello-paste")), "uninstall removes it")
    # Add Program window
    GROUPED["Add Program"] = "Utilities"
    menu(e, "Add Program")
    e.run(0.5)
    check("Pastebin code, link or a file" in text(e) and "Browse" in text(e), "Add Program opens, with Browse for a file")
    e.type("abc123")
    e.key("tab")
    e.type("Windowed")
    check("Letter" in text(e), "Add Program starts on the letter tile icon")
    p = e.find("Letter")
    rows = e.screen()
    gx = rows[p[1] - 1].rfind(">", 0, p[0])  # the > arrow before the name
    e.click(gx + 1, p[1], settle=0.2)
    e.click(gx + 1, p[1], settle=0.2)
    check("Game" in text(e), "the arrows step through the icons")
    p = e.find("Type: Program")
    check(p, "Add Program asks whether it's a program or a game")
    e.click(p[0] + 2, p[1], settle=0.3)
    check("Type: Game" in text(e) and "Windowed" in text(e), "it switches to Game, keeping what was typed")
    shot(e, "26_add_program")
    p = e.find("Windowed")
    e.click(p[0] + 2, p[1], settle=0.2)
    e.key("enter", settle=0.8)
    cfg = os.path.join(big, "opt", "windowed", "app.cfg")
    check(os.path.isfile(os.path.join(big, "opt", "windowed", "main.lua")) and "Installed." in text(e), "Add Program installs from the window")
    game = re.search(r'id = "game".*?icon = (\{.*?\}), iconBig', open(os.path.join(REPO, "lib", "icons.lua"), encoding="latin-1").read())
    check("iconBig" in open(cfg, encoding="latin-1").read(), "with the chosen icon saved")
    check('group = "Games"' in open(cfg, encoding="latin-1").read() and "Start > Games" in text(e), "a game goes under Games in the Start menu")
    # Change icon from the Start menu (close Add Program first: its list says Windowed too)
    rows = e.screen()
    wy = next(i for i, r in enumerate(rows) if "Add Program" in r and "_  +  " in r)
    e.click(rows[wy].find("_  +  ", rows[wy].find("Add Program")) + 7, wy + 1, settle=0.5)
    GROUPED["Windowed"] = "Games"
    e.click(3, e.h - 1, settle=0.3)
    p = e.find("  Games")
    e.click(p[0] + 3, p[1], settle=0.3)
    p = e.find("  Windowed")
    e.click(p[0] + 3, p[1], button=2, settle=0.3)
    p = e.find("Change icon")
    check(p, "installed programs have Change icon on right-click")
    before = open(cfg, encoding="latin-1").read()
    e.click(p[0] + 1, p[1], settle=0.8)
    check("Tap an icon for Windowed" in text(e), "Change icon opens the icon picker")
    shot(e, "26b_change_icon")
    p = e.find("Clock")
    e.click(p[0] + 1, p[1] - 1, settle=0.8)
    check(open(cfg, encoding="latin-1").read() != before, "tapping an icon changes it")
    # wallpaper picker
    menu(e, "Settings")
    p = e.find("Personalise")
    e.click(p[0] + 1, p[1], settle=0.3)
    check("Wallpaper" in text(e) and "Phoenix OS" in text(e), "Personalise has the wallpaper picker, on the logo by default")
    rows = e.screen()
    y = next(i for i, r in enumerate(rows) if "Phoenix OS " in r and ">" in r)
    x = rows[y].find(">", rows[y].find("Phoenix OS"))
    e.click(x + 1, y + 1, settle=0.5)
    check('"sunset"' in open(os.path.join(big, "usr", "aaron", ".config", "phoenix.cfg")).read(), "the arrow picks the next wallpaper")
    check("Sunset" in text(e), "and shows its name")
    shot(e, "27_wallpaper")

    # ---- system volume scales what programs play on a speaker
    loud = os.path.join(tmp, "loud")
    install(loud)
    e = Emu(LUA, loud, speaker="left")
    e.boot()
    e.run(3)
    e.type("Aaron"); e.key("enter"); e.type("hunter2"); e.key("enter"); e.type("hunter2")
    e.key("enter", settle=1.5)
    check(e.screen()[e.h - 1].count("#") >= 2, "a speaker lights up the sound icon")
    os.makedirs(os.path.join(loud, "usr", "aaron", ".config"), exist_ok=True)
    with open(os.path.join(loud, "usr", "aaron", ".config", "phoenix.cfg"), "w") as f:
        f.write('{ ["sound.volume"] = 50 }')
    menu(e, "Sign out")
    sign_in(e, "aaron", "hunter2")
    e.run(1)
    with open(os.path.join(loud, "usr", "aaron", "documents", "beep.lua"), "w") as f:
        f.write('local s = peripheral.find("speaker")\n'
                's.playNote("harp", 2, 12)\n'
                'peripheral.call("left", "playSound", "minecraft:block.note_block.bell")\n'
                'peripheral.wrap("left").playAudio({ 0, 0, 0 }, 3)\n'
                'print("played")\n')
    menu(e, "Shell")
    e.type("documents/beep.lua")
    e.key("enter", settle=0.8)
    vols = [(snd["method"], snd["volume"]) for snd in e.E.sounds.values()]
    # the slider is on a curve: 50% plays at a quarter of the power (sounds about half as loud)
    check(("playNote", 0.5) in vols, "a note at volume 2 plays at 0.5 with the system on 50%")
    check(("playSound", 0.25) in vols, "a sound with no volume given plays at a quarter")
    check(("playAudio", 0.75) in vols, "music at volume 3 plays at 0.75")
    with open(os.path.join(loud, "usr", "aaron", ".config", "phoenix.cfg"), "w") as f:
        f.write('{ ["sound.volume"] = 50, ["sound.muted"] = true }')
    menu(e, "Sign out")
    sign_in(e, "aaron", "hunter2")
    e.run(1)
    before = len(e.E.sounds)
    menu(e, "Shell")
    e.type("documents/beep.lua")
    e.key("enter", settle=0.8)
    after = [snd["volume"] for i, snd in e.E.sounds.items() if i > before]
    check(after and all(v == 0 for v in after), "muted: everything plays at 0")

    # ---- Ember Store: browse, install, update, remove (downloads served from a folder)
    web = os.path.join(tmp, "web")
    store_repo = os.environ.get("EMBER_STORE", os.path.join(os.path.dirname(REPO), "emberstorephoenixos"))
    os.makedirs(os.path.join(web, "MADDXSTUDIOS", "EmberStorePhoenixOS", "main"))
    shutil.copy(os.path.join(store_repo, "apps.cfg"), os.path.join(web, "MADDXSTUDIOS", "EmberStorePhoenixOS", "main"))
    # a pretend Shell tool, served from the same place
    cfg_path = os.path.join(web, "MADDXSTUDIOS", "EmberStorePhoenixOS", "main", "apps.cfg")
    cat = open(cfg_path, encoding="latin-1").read().rstrip()
    cat = cat[:cat.rfind("}")] + (
        '    { id = "greeter", kind = "tool", command = "greet", name = "Greeter", author = "Test", category = "Tools",\n'
        '      summary = "Says hello", usage = { "greet <name>" }, version = "1.0.0",\n'
        '      files = { ["main.lua"] = "https://raw.githubusercontent.com/MADDXSTUDIOS/greeter/main/greet.lua" } },\n}\n')
    open(cfg_path, "w", encoding="latin-1").write(cat)
    os.makedirs(os.path.join(web, "MADDXSTUDIOS", "greeter", "main"))
    with open(os.path.join(web, "MADDXSTUDIOS", "greeter", "main", "greet.lua"), "w") as f:
        f.write('local name = ... or "nobody"\nprint("Hello, " .. name .. "!")\n')
    music = os.path.join(web, "MADDXSTUDIOS", "phoenix-music", "main")
    os.makedirs(music)
    with open(os.path.join(music, "phoenixmusic.lua"), "w") as f:
        f.write('print("Phoenix Music (pretend)")\nos.pullEvent("key")\n')
    with open(os.path.join(music, "version.txt"), "w") as f:
        f.write("3.8.2\nnotes\n")
    shop = os.path.join(tmp, "shop")
    install(shop)
    e = Emu(LUA, shop, http_dir=web, http_prefix="https://raw.githubusercontent.com/")
    e.boot()
    e.run(3)
    e.type("Aaron"); e.key("enter"); e.type("hunter2"); e.key("enter"); e.type("hunter2")
    e.key("enter", settle=1.5)
    check("Store" in text(e), "Ember Store is on the desktop")
    menu(e, "Ember Store")
    e.run(1)
    check("Phoenix Music" in text(e) and " Install " in text(e), "the store lists Phoenix Music")
    check("Official" in text(e), "Phoenix Software's apps have the Official badge")
    for _ in range(6):  # scroll down to the third-party apps
        if "Unverified" in text(e): break
        e.key("pageDown", settle=0.3)
    check("Unverified" in text(e), "other people's apps are marked Unverified")
    shot(e, "28c_store_unverified")
    def side(label):  # a section in the Store's sidebar (not a badge on a card)
        rows = e.screen()
        for y, r in enumerate(rows):
            i = r[:13].find(label)
            if i >= 0: return (i + 1, y + 1)
    p = side("Official")
    check(p, "the store's sidebar has an Official section")
    e.click(p[0] + 1, p[1], settle=0.4)
    check("Made by Phoenix Software" in text(e) and "Phoenix Music" in text(e) and "Unverified" not in text(e),
          "Official lists Phoenix Software's own apps")
    shot(e, "28d_store_official")
    p = side("Verified")
    e.click(p[0] + 1, p[1], settle=0.4)
    check("CCDoom" in text(e) and "No verified apps yet" not in text(e), "Verified lists the apps that have been checked")
    shot(e, "28e_store_verified")
    p = e.find("CCDoom")
    e.click(p[0] + 1, p[1], settle=0.5)
    check("Verified" in text(e), "a verified app's page says so")
    shot(e, "28f_store_verified_page")
    for _ in range(6): e.key("pageDown", settle=0.1)
    e.run(0.3)
    shot(e, "28g_store_verified_page_more")
    e.key("backspace", settle=0.4)
    p = side("Explore")
    e.click(p[0] + 1, p[1], settle=0.4)
    for _ in range(7): e.key("pageUp", settle=0.1)
    e.run(0.3)
    shot(e, "28_store")
    p = e.find("Phoenix Music")
    e.click(p[0] + 1, p[1], settle=0.5)
    check("Phoenix Software" in text(e), "an app's page shows who made it")
    shot(e, "28a_store_page")
    e.key("pageDown", settle=0.2); e.key("pageDown", settle=0.3)
    check("Version" in text(e) and "3.8.2" in text(e) and "Needs:" in text(e), "and, further down, its version and what it needs")
    shot(e, "28a2_store_page_details")
    e.key("pageUp", settle=0.2); e.key("pageUp", settle=0.3)
    p = e.find(" Install ")
    e.click(p[0] + 2, p[1], settle=0.5)
    check("Phoenix Music licence" in text(e) and "I agree" in text(e), "installing shows the app's licence first")
    check("APP LICENCE" in text(e) and "PHOENIX OS LICENCE" not in text(e), "a Store app gets the app licence, not the Phoenix OS one")
    shot(e, "28b_store_licence")
    p = e.find(" I agree ")
    e.click(p[0] + 2, p[1], settle=0.8)
    # 1.0.1: the install box (this computer or a floppy, desktop or not)
    check("Install Phoenix Music" in text(e) and "This computer" in text(e) and "Add to desktop" in text(e),
          "then the install box asks where it goes")
    shot(e, "28c_store_install_box")
    p = e.find(" Install ", )
    rows = e.screen()
    hit = None
    for y in range(len(rows) - 1, -1, -1):  # the box's Install button is the lowest one
        x = rows[y].find("  Install  ")
        if x >= 0:
            hit = (x + 4, y + 1)
            break
    e.click(hit[0], hit[1], settle=1.5)
    cfg = os.path.join(shop, "opt", "phoenix-music", "app.cfg")
    check(os.path.isfile(os.path.join(shop, "opt", "phoenix-music", "main.lua")) and "3.8.2" in open(cfg, encoding="latin-1").read(), "Install puts it in /opt with its version")
    check("Open" in text(e) and "Remove" in text(e), "the page now offers Open and Remove")
    shot(e, "29_store_installed")
    p = e.find(" Open ")
    e.click(p[0] + 2, p[1], settle=1)
    check("Phoenix Music (pretend)" in text(e), "Open runs it")
    e.key("space", settle=0.5)
    # a new version comes out
    with open(os.path.join(music, "version.txt"), "w") as f:
        f.write("3.9.0\nnotes\n")
    e.run(130)
    check("App updates available" in text(e) and "Phoenix Music has an" in text(e),
          "a new version of a Store app pops up a notification")
    shot(e, "29b_store_update_popup")
    p = e.find(" Later ")
    e.click(p[0] + 2, p[1], settle=0.3)
    e.run(130)
    check("App updates available" not in text(e), "and after Later it isn't offered again every 2 minutes")
    p = e.find("Installed")
    e.click(p[0] + 1, p[1], settle=0.3)
    check("Phoenix Music" in text(e), "the Installed tab lists it")
    # reopen the store so it checks again
    e.click(e.w - 1, 1, settle=0.5)  # the store opens maximised: its close button
    menu(e, "Ember Store")
    e.run(1)
    check("Updates 1" in text(e), "the Updates tab shows a new version is out")
    p = e.find("Updates 1")
    e.click(p[0] + 1, p[1], settle=0.3)
    p = e.find(" Update ")
    check(p, "and offers Update")
    shot(e, "30_store_update")
    e.click(p[0] + 2, p[1], settle=1.5)
    check("3.9.0" in open(cfg, encoding="latin-1").read(), "Update installs the new version")
    check("Everything is up to date" in text(e), "and the Updates tab empties")
    p = e.find("Installed")
    e.click(p[0] + 1, p[1], settle=0.3)
    p = e.find("Phoenix Music")
    e.click(p[0] + 1, p[1], settle=0.5)
    p = e.find(" Remove ")
    e.click(p[0] + 2, p[1], settle=0.5)
    rows = e.screen()  # the confirmation's button, on the row with Cancel
    y = next(i for i, r in enumerate(rows) if "Cancel" in r)
    e.click(rows[y].find("Remove") + 2, y + 1, settle=0.8)
    check(not os.path.exists(os.path.join(shop, "opt", "phoenix-music")), "Remove uninstalls it")
    # Shell tools: installed as a command for Shell, not an app
    p = e.find("Commands")
    check(p, "the store has a Shell tools section (Commands)")
    e.click(p[0] + 2, p[1], settle=0.5)
    p = e.find("Greeter")
    e.click(p[0] + 1, p[1], settle=0.5)
    check("open Shell and type" in text(e) and "greet <name>" in text(e), "a Shell tool's page says how to use it")
    p = e.find(" Install ")
    e.click(p[0] + 2, p[1], settle=1.5)
    check("Open Shell" in text(e), "once installed, it offers to open Shell")
    shot(e, "30c_store_shell_tool")
    p = e.find(" Open Shell ")
    e.click(p[0] + 2, p[1], settle=1)
    e.type("greet Aaron")
    e.key("enter", settle=0.8)
    check("Hello, Aaron!" in text(e), "the tool runs as a Shell command")
    e.type("tools")
    e.key("enter", settle=0.5)
    check("greet <name>" in text(e) and "Says hello" in text(e), "'tools' lists installed Shell tools")
    shot(e, "30d_shell_tools")
    gcfg = open(os.path.join(shop, "opt", "greeter", "app.cfg"), encoding="latin-1").read()
    check("tool = true" in gcfg and 'command = "greet"' in gcfg, "it's installed as a tool (so it stays out of the Start menu)")
    e.type("exit")
    e.key("enter", settle=0.5)
    # a broken list on GitHub: the store shows the last one that worked, and says so
    live = os.path.join(web, "MADDXSTUDIOS", "EmberStorePhoenixOS", "main", "apps.cfg")
    good = open(live, "rb").read()
    with open(live, "wb") as f:
        f.write(good[:len(good) // 2])
    e.click(e.w - 1, 1, settle=0.5)
    menu(e, "Ember Store")
    e.run(1)
    check("Phoenix Music" in text(e) and "showing the saved one" in text(e), "a broken store list falls back to the last good one")
    shot(e, "30b_store_saved_list")
    with open(live, "wb") as f:
        f.write(good)
    e.click(e.w - 1, 1, settle=0.5)
    # sign-in style: switch to the username box in Settings > Users
    menu(e, "Settings")
    p = e.find("Users")
    e.click(p[0], p[1], settle=0.3)
    p = e.find("User tiles")
    check(p, "Settings > Users has the sign-in screen style")
    e.click(p[0] + 1, p[1], settle=0.3)
    check("Username box" in text(e), "and it switches to the username box")
    menu(e, "Sign out")
    check("Username" in text(e) and "Password" in text(e) and "Tap your account" not in text(e), "the sign-in screen then asks for a username")
    shot(e, "31_sign_in_text")
    sign_in(e, "aaron", "hunter2")
    check(desktop(e), "and signing in that way works")

    # guest account: switch it on, sign in with no password, everything wiped at sign-out
    menu(e, "Settings")
    p = e.find("Users")
    e.click(p[0], p[1], settle=0.3)
    p = e.find("User tiles") or e.find("Username box")
    e.click(p[0] + 1, p[1], settle=0.3)  # back to tiles
    p = e.find("Guest account")
    e.click(p[0] - 2, p[1], settle=0.3)
    check("guest = true" in open(os.path.join(shop, "etc", "login.cfg")).read(), "the guest account switch is saved")
    menu(e, "Sign out")
    check("Guest" in text(e), "a Guest tile shows on the sign-in screen")
    shot(e, "32_guest_tile")
    p = e.find("Guest")
    e.click(p[0] + 1, p[1], settle=1)
    check(desktop(e) and "Guest account" in text(e) and "deleted when you sign out" in text(e), "Guest signs in with no password and gets told it's temporary")
    shot(e, "33_guest_popup")
    p = e.find(" OK ")
    e.click(p[0] + 1, p[1], settle=0.3)
    with open(os.path.join(shop, "usr", "guest", "documents", "note.txt"), "w") as f:
        f.write("guest was here")
    menu(e, "Ember Store")
    e.run(1)
    p = e.find(" Install ")
    e.click(p[0] + 2, p[1], settle=0.5)
    check("Administrator needed" in text(e) and "I agree" not in text(e), "a guest installing gets the administrator box (before any licence)")
    shot(e, "31b_guest_uac")
    p = e.find(" No ")
    e.click(p[0] + 2, p[1], settle=0.5)
    check("Only administrators" in text(e), "and No means it isn't installed")
    menu(e, "Sign out")
    check(not os.path.exists(os.path.join(shop, "usr", "guest")), "signing out wipes everything the guest did")
    # what's new: after an update with new notes, each user sees them once
    wn = os.path.join(shop, "system", "whatsnew.txt")
    notes = open(wn).read()
    with open(wn, "w") as f:
        # (the installed notes only cover the newest version: add a few older ones to test with)
        notes = notes + "\n## 0.4.0\n- Older notes.\n\n## 0.3.2\n- Already seen.\n"
        f.write(notes.replace("# id = ", "# id = test-") )
    # pretend aaron last saw the 0.3.2 notes: he gets every version since, and nothing older
    acfg = os.path.join(shop, "usr", "aaron", ".config", "phoenix.cfg")
    data = open(acfg).read()
    data = re.sub(r'(\[ ?"whatsnew\.seen" ?\] = )"[^"]*"', r'\1"0.3.2"', data)
    with open(acfg, "w") as f:
        f.write(data)
    sign_in(e, "aaron", "hunter2")
    e.run(1.5)
    vers = re.findall(r"(?m)^## (\S+)", notes)
    check("New since 0.3.2" in text(e) and ("Phoenix OS " + vers[0]) in text(e),
          "after an update, What's new shows each version since the last one seen, newest first")
    check("Phoenix OS 0.3.2" not in text(e), "and not the ones already seen")
    shot(e, "34_whats_new")
    p = e.find(" OK ")
    e.click(p[0] + 1, p[1], settle=0.3)
    menu(e, "Sign out")
    sign_in(e, "aaron", "hunter2")
    e.run(1.5)
    check("What's new" not in text(e), "and not again for the same notes")

    # ======== 0.4.0: security, drives, monitors (a monitor on the right, a disk drive on the left)
    sec = os.path.join(tmp, "sec")
    install(sec)
    os.makedirs(os.path.join(sec, "disk"))
    with open(os.path.join(sec, "disk", "startup.lua"), "w") as f:
        f.write('print("HIJACKED") while true do os.pullEventRaw() end\n')

    def boot(**kw):
        x = Emu(LUA, sec, monitors={"right": (40, 13)}, drives=["left"], **kw)
        x.boot()
        return x

    e = boot()
    e.run(2)
    e.type("aaron"); e.key("enter"); e.type("hunter2"); e.key("enter"); e.type("hunter2")
    e.key("enter", settle=1.5)
    check(desktop(e), "0.4 computer set up")
    check("allow_disk_startup" in open(os.path.join(sec, ".settings")).read(), "Phoenix turns off running startup files from floppies")
    menu(e, "Shut down")
    e.run(1)

    # a floppy with its own startup file is ignored: Phoenix still starts
    e = boot()
    e.set_disk("left", label="Evil disk", mount="disk", settle=0)
    e.run(3)
    check("HIJACKED" not in text(e) and "Shut down" in text(e), "a floppy's startup file can't take over the computer")
    e.set_disk("left")

    # recovery needs an administrator; wrong answers start Phoenix instead
    e = boot()
    e.run(0.2)
    e.key("f8", settle=0.5)
    check("An administrator has to sign in" in text(e), "recovery asks for an administrator first")
    shot(e, "40_recovery_signin")
    for _ in range(3):
        e.type("aaron"); e.key("enter"); e.type("wrong"); e.key("enter", settle=0.3)
    check("isn't an administrator" in text(e) or "Too many tries" in text(e), "wrong passwords are refused")
    e.run(3)
    check("Shut down" in text(e) and "Phoenix OS recovery: you are in CraftOS" not in text(e), "and Phoenix starts normally instead of recovery")
    # lockout carried over: wrong 3 times there + 2 more here = locked
    for _ in range(2):
        sign_in(e, "aaron", "nope")
    check("Too many tries" in text(e), "after 5 wrong passwords the account is locked for a while")
    shot(e, "41_lockout")
    sign_in(e, "aaron", "hunter2")
    check(not desktop(e), "even the right password waits until the lockout ends")
    e.run(31)
    sign_in(e, "aaron", "hunter2")
    check(desktop(e), "after the wait the right password works")
    e = boot()
    e.run(0.2)
    e.key("f8", settle=0.5)
    e.type("aaron"); e.key("enter"); e.type("hunter2"); e.key("enter", settle=0.5)
    check("Phoenix OS recovery: you are in CraftOS" in text(e), "an administrator gets into recovery")

    # wipe, from recovery: an administrator again, keep files or not, WIPE typed out
    wdir = os.path.join(tmp, "wipe")
    shutil.copytree(sec, wdir)
    os.makedirs(os.path.join(wdir, "usr", "aaron", "documents"), exist_ok=True)
    with open(os.path.join(wdir, "usr", "aaron", "documents", "keep.txt"), "w") as f:
        f.write("mine")
    with open(os.path.join(wdir, "etc", "update.cfg"), "w") as f:
        f.write('{ branch = "dev" }\n')
    w = Emu(LUA, wdir)
    w.boot()
    w.run(0.2)
    w.key("f8", settle=0.5)
    w.type("aaron"); w.key("enter"); w.type("hunter2"); w.key("enter", settle=0.5)
    check("wipe" in text(w) and "start again from setup" in text(w), "recovery lists wipe")
    shot(w, "40b_recovery_wipe_listed")
    w.type("wipe"); w.key("enter", settle=0.5)
    check("An administrator has to sign in to wipe" in text(w), "wipe asks for an administrator again, even in recovery")
    w.type("aaron"); w.key("enter"); w.type("wrong"); w.key("enter", settle=0.3)
    check("isn't an administrator" in text(w), "a wrong password is refused")
    w.type("aaron"); w.key("enter"); w.type("hunter2"); w.key("enter", settle=0.3)
    check("Start again" in text(w) and "Remove Phoenix OS" in text(w), "then it asks: start again, or remove Phoenix OS")
    w.type("1"); w.key("enter", settle=0.3)
    check("Keep everyone's files" in text(w), "then whether to keep everyone's files")
    w.type("y"); w.key("enter", settle=0.3)
    check("can't be undone" in text(w) and "Type WIPE" in text(w), "and wants WIPE typed out")
    shot(w, "40c_recovery_wipe_confirm")
    w.type("wipe"); w.key("enter", settle=0.5)
    check("Nothing was wiped" in text(w) and os.path.exists(os.path.join(wdir, "etc", "users.db")), "anything but WIPE cancels")
    w.type("wipe"); w.key("enter", settle=0.5)
    w.type("aaron"); w.key("enter"); w.type("hunter2"); w.key("enter", settle=0.3)
    w.type("1"); w.key("enter", settle=0.3)
    w.type("y"); w.key("enter", settle=0.3)
    w.type("WIPE"); w.key("enter", settle=0.5)
    w.run(4)
    check(not os.path.exists(os.path.join(wdir, "etc", "users.db")) and not os.listdir(os.path.join(wdir, "opt")),
          "WIPE deletes the accounts, settings and Store apps")
    check(os.path.exists(os.path.join(wdir, "usr", "aaron", "documents", "keep.txt")), "and keeps everyone's files when asked to")
    check("dev" in open(os.path.join(wdir, "etc", "update.cfg")).read(), "the update branch is kept")
    check(os.path.exists(os.path.join(wdir, "system", "boot.lua")), "Phoenix OS itself stays")
    check("Create the administrator account" in text(w), "and restarts into first-run setup")
    shot(w, "40d_after_wipe")

    # wipe from the desktop Shell: an administrator's password again, and files go too
    w.type("bob"); w.key("enter"); w.type("pw"); w.key("enter"); w.type("pw"); w.key("enter", settle=1.5)
    check(desktop(w), "setup after a wipe works")
    menu(w, "Shell")
    w.type("wipe"); w.key("enter", settle=0.3)
    w.type("1"); w.key("enter", settle=0.2)
    w.type("n"); w.key("enter", settle=0.2)
    check("files will be deleted as well" in text(w), "the Shell's wipe warns that files go too")
    w.type("WIPE"); w.key("enter", settle=0.2)
    w.type("nope"); w.key("enter", settle=0.5)
    check("isn't bob's password" in text(w) and "Nothing was wiped" in text(w), "it needs the administrator's password again")
    shot(w, "40e_shell_wipe_refused")
    w.type("wipe"); w.key("enter", settle=0.3)
    w.type("1"); w.key("enter", settle=0.2)
    w.type("n"); w.key("enter", settle=0.2)
    w.type("WIPE"); w.key("enter", settle=0.2)
    w.type("pw"); w.key("enter", settle=1)
    w.run(4)
    check(not os.path.exists(os.path.join(wdir, "usr", "aaron")) and not os.path.exists(os.path.join(wdir, "usr", "bob")) and not os.path.exists(os.path.join(wdir, "etc", "users.db")),
          "the right password wipes everything, files included")
    check("Create the administrator account" in text(w), "and restarts into first-run setup")

    # removing Phoenix OS completely, from the Shell: back to plain CraftOS
    w.type("bob"); w.key("enter"); w.type("pw"); w.key("enter"); w.type("pw"); w.key("enter", settle=1.5)
    menu(w, "Shell")
    w.type("wipe"); w.key("enter", settle=0.3)
    w.type("2"); w.key("enter", settle=0.2)
    w.type("y"); w.key("enter", settle=0.2)
    check("Phoenix OS itself is removed" in text(w), "removing says Phoenix OS goes too")
    w.type("WIPE"); w.key("enter", settle=0.2)
    w.type("pw"); w.key("enter", settle=1)
    w.run(4)
    check(not any(os.path.exists(os.path.join(wdir, p)) for p in ("system", "lib", "apps", "startup.lua", "etc")),
          "Remove Phoenix OS takes all of it off the computer")
    check(os.path.isdir(os.path.join(wdir, "usr", "bob")), "keeping files when asked")
    check(any(r.startswith(">") for r in w.screen()) and "CraftOS" in text(w), "and the computer starts plain CraftOS")
    shot(w, "40f_removed")

    # programs: can't recolour the screen, and ask before shutting down
    e = boot()
    e.run(2)
    sign_in(e, "aaron", "hunter2")
    blue = e.dump()[3][11]
    menu(e, "Shell")
    e.type("lua")
    e.key("enter")
    e.type("term.setPaletteColour(colours.blue, 0xFF0000)")
    e.key("enter", settle=0.3)
    check(e.dump()[3][11] == blue, "a program changing colours doesn't change them for the whole screen")
    e.type("os.shutdown()")
    e.key("enter", settle=0.5)
    check("wants to shut" in text(e) and e.powered, "a program shutting down the computer has to ask")
    shot(e, "42_power_ask")
    e.key("enter", settle=0.5)  # Cancel has the keyboard
    check(e.powered and "wants to shut" not in text(e), "Cancel keeps the computer on")
    e.type("exit()")
    e.key("enter")
    close("Shell") if False else None
    rows = e.screen()
    y = next(i for i, r in enumerate(rows) if " Shell" in r and "_  +  " in r)
    e.click(rows[y].find("_  +  ") + 7, y + 1, settle=0.3)

    # disks: a popup when one goes in, This Computer lists it, Eject takes it out
    os.makedirs(os.path.join(sec, "disk", "songs"), exist_ok=True)
    os.remove(os.path.join(sec, "disk", "startup.lua"))
    e.set_disk("left", label="Music Mix", mount="disk", settle=0.5)
    check("Disk inserted" in text(e) and "Music Mix" in text(e), "putting a floppy in pops up a notification")
    shot(e, "43_disk_popup")
    p = e.find(" Open ")
    e.click(p[0] + 2, p[1], settle=0.5)
    check("disk - Files" in text(e) and "songs" in text(e), "Open shows what's on the disk")
    p = e.find("\x18")
    e.click(p[0], p[1], settle=0.3)  # up to the top of the computer
    e.click(p[0], p[1], settle=0.3)  # and up to This Computer
    check("This Computer" in text(e) and "Music Mix (left)" in text(e), "This Computer lists the floppy by its name and drive")
    shot(e, "44_this_computer_disk")
    p = e.find("Music Mix")
    e.click(p[0] + 1, p[1], settle=0.2)
    p = e.find(" Eject ")
    e.click(p[0] + 2, p[1], settle=0.5)
    check("Music Mix" not in text(e) and "Empty drive (left)" in text(e), "Eject takes the disk out")
    e.set_disk("left", audio="C418 - cat", settle=0.5)
    check("Music disc inserted" in text(e) and "C418 - cat" in text(e), "a music disc pops up too")
    p = e.find(" Play ")
    rows = e.screen()
    y = max(i for i, r in enumerate(rows) if " Play " in r)
    e.click(rows[y].find(" Play ") + 2, y + 1, settle=0.3)
    check(e.E.playing == "C418 - cat", "Play plays it")
    close("This Computer - Files")

    # monitors: Settings > Display, Mirror, Extend
    menu(e, "Settings")
    p = e.find(" Display")
    e.click(p[0] + 2, p[1], settle=0.3)
    check("right" in text(e) and "Off" in text(e) and "Use: Off" in text(e), "Settings > Display lists the monitor")
    p = e.find(" Use: Off ")
    e.click(p[0] + 2, p[1], settle=0.5)
    mon = "\n".join(e.monitor_screen("right"))
    check("Use: Mirror" in text(e) and "Display" in mon and " Phoenix " in mon, "Mirror shows the main screen on the monitor")
    check("Best fit: 6x3" in text(e), "Mirror says which monitor size fits best")
    if SHOTS:
        e.png_monitor("right", os.path.join(SHOTS, "45_monitor_mirror.png"))
    shot(e, "45_display_mirror")
    # tapping the monitor's copy of the Start button opens the Start menu
    mrows = e.monitor_screen("right")
    my = next(i for i, r in enumerate(mrows) if " Phoenix " in r and i > 10)
    e.touch("right", mrows[my].find(" Phoenix ") + 3, my + 1, settle=0.3)
    check("Sign out" in text(e), "tapping the mirrored Start button opens the Start menu")
    e.click(30, 5, settle=0.2)
    mb = e.dump_monitor("right")[2]
    check(not any("f" in r for r in mb[:1] + mb[-1:]), "the border round a mirrored screen is the desktop colour, not black")
    p = e.find(" Use: Mirror ")
    e.click(p[0] + 2, p[1], settle=0.5)
    check("Use: Extend" in text(e) and "Side: Right" in text(e), "Extend makes it a second desktop")
    close("Settings")
    menu(e, "Calculator")
    rows = e.dump()[0]
    y = next(i for i, r in enumerate(rows) if "Calculator" in r)
    x = rows[y].find("\x1a")
    check(x >= 0, "with a monitor to extend onto, title bars get an arrow button")
    e.click(x + 1, y + 1, settle=0.5)
    mon = "\n".join(e.monitor_screen("right"))
    check("Calculator" in mon and "Calculator" not in text(e).split("\n")[0:15][0], "the arrow sends the window to the monitor")
    mrows = e.dump_monitor("right")[0]
    my = next(i for i, r in enumerate(mrows) if " 7 " in r)
    e.touch("right", mrows[my].find(" 7 ") + 2, my + 1, settle=0.3)
    check(" 7" in "\n".join(e.monitor_screen("right")), "tapping the monitor works the app")
    if SHOTS:
        e.png_monitor("right", os.path.join(SHOTS, "46_monitor_extend.png"))
    shot(e, "46_main_while_extended")
    mrows = e.dump_monitor("right")[0]
    my = next(i for i, r in enumerate(mrows) if "Calculator" in r)
    e.touch("right", mrows[my].find("\x1b") + 1, my + 1, settle=0.5)
    check("Calculator" in text(e) and "Calculator" not in "\n".join(e.monitor_screen("right")), "the arrow on the monitor brings it back")
    # or from the taskbar: right-click > Move to this screen
    rows = e.dump()[0]
    y = next(i for i, r in enumerate(rows) if "Calculator" in r)
    e.click(rows[y].find("\x1a") + 1, y + 1, settle=0.5)
    check("Calculator" in "\n".join(e.monitor_screen("right")), "(sent back out to the monitor)")
    x = T_button = taskbutton(e, "C")
    e.click(x + 2, e.h, button=2, settle=0.3)
    p = e.find("Move to this screen")
    check(p, "the taskbar menu offers Move to this screen for a window on a monitor")
    e.click(p[0] + 1, p[1], settle=0.5)
    check("Calculator" not in "\n".join(e.monitor_screen("right")), "and it brings the window back")
    close("Calculator")
    menu(e, "Settings")
    p = e.find(" Display")
    e.click(p[0] + 2, p[1], settle=0.3)
    p = e.find(" Use: Extend ")
    e.click(p[0] + 2, p[1], settle=1)
    check("Use: Off" in text(e), "after Extend comes Off (One app is gone)")
    close("Settings")

    # ---- 0.4.3: Devices, Event Viewer, Minesweeper, Solitaire, Sticky Notes
    GROUPED.update({"Minesweeper": "Games", "Solitaire": "Games", "Sticky Notes": "Programs", "Event Viewer": "Utilities"})
    e.set_disk("left", label="Backups", mount="disk", settle=0.5)
    if e.find(" Ignore "):
        p = e.find(" Ignore ")
        e.click(p[0] + 2, p[1], settle=0.3)
    menu(e, "Settings")
    p = e.find(" Devices")
    e.click(p[0] + 2, p[1], settle=0.3)
    check("left" in text(e) and "drive" in text(e) and "right" in text(e) and "monitor" in text(e),
          "Settings > Devices lists what's attached")
    p = e.find(" left ")
    e.click(p[0] + 2, p[1], settle=0.3)
    check("Floppy: Backups" in text(e), "picking one shows live details")
    shot(e, "52_devices")
    close("Settings")

    menu(e, "Event Viewer")
    check("Event Viewer" in text(e) and "Warnings" in text(e) and "events" in text(e), "Event Viewer opens for an administrator")
    p = e.find(" Warnings ")
    e.click(p[0] + 2, p[1], settle=0.3)
    check("Failed sign-in" in text(e) or "Failed" in text(e), "Warnings shows the failed sign-ins from earlier")
    shot(e, "53_event_viewer")
    p = e.find(" Save ")
    e.click(p[0] + 2, p[1], settle=0.3)
    check("Save event log" in text(e) and "events-" in text(e), "Save opens the Save box with a name ready")
    shot(e, "53b_event_save")
    e.key("enter", settle=0.5)
    saved = [os.path.join(b, f) for b, _d, fs_ in os.walk(os.path.join(sec, "usr", "aaron")) for f in fs_ if f.startswith("events-")]
    check(len(saved) == 1 and "signed in" in open(saved[0]).read(), "and saves the whole log as a text file")
    close("Event Viewer")

    menu(e, "Minesweeper")
    check("Dig" in text(e) and "New" in text(e) and "Easy" in text(e), "Minesweeper opens")
    # games get a full screen button: the taskbar goes, the title bar stays
    rows = e.dump()[0]
    ty = next(i for i, r in enumerate(rows) if "Minesweeper" in r)
    fx = rows[ty].find("\x18")
    check(fx >= 0, "a game's title bar has a full screen button")
    e.click(fx + 1, ty + 1, settle=0.5)
    check(not desktop(e) and "Minesweeper" in text(e).split("\n")[0], "full screen hides the taskbar and keeps the title bar on top")
    shot(e, "53b_game_fullscreen")
    rows = e.dump()[0]
    fx = rows[0].find("\x19")
    check(fx >= 0, "with a button to come out of it")
    e.click(fx + 1, 1, settle=0.5)
    check(desktop(e), "and the taskbar comes back")
    rows = e.dump()[2]
    by = next(i for i, r in enumerate(rows) if "55dd55dd" in r or "dd55dd55" in r)
    bx = min(x for x in (rows[by].find("55dd55dd"), rows[by].find("dd55dd55")) if x >= 0)
    e.click(bx + 9, by + 5, settle=0.3)
    after = e.dump()[2]
    check(any("0" in r[bx:bx + 18] for r in after[by:by + 9]), "tapping a square digs (and opens the empty area round it)")
    p = e.find(" Dig ")
    e.click(p[0] + 1, p[1], settle=0.2)
    check(" Flag " in text(e), "the Dig button switches to Flag for touch screens")
    shot(e, "54_minesweeper")
    close("Minesweeper")

    menu(e, "Solitaire")
    check("New game" in text(e) and "0 moves" in text(e), "Solitaire deals a game")
    shot(e, "55_solitaire_start")
    rows = e.dump()[0]
    y = next(i for i, r in enumerate(rows) if "\x7f\x7f\x7f\x7f" in r)
    x = rows[y].find("\x7f\x7f\x7f\x7f")
    e.click(x + 2, y + 1, settle=0.3)
    check("1 moves" in text(e), "tapping the deck turns a card over")
    shot(e, "55_solitaire")

    menu(e, "Sticky Notes")
    check(any("111111111111" in r for r in e.dump()[2]) and "Sticky note" not in text(e),
          "Sticky Notes opens a new note with no frame or title bar")
    e.type("Buy more redstone")
    e.run(3)
    note = os.path.join(sec, "usr", "aaron", ".notes", "note-1.txt")
    check(os.path.isfile(note) and open(note).read() == "Buy more redstone", "the note saves itself as you type")
    shot(e, "56_sticky_note")
    menu(e, "Sign out")
    sign_in(e, "aaron", "hunter2")
    e.run(2)
    check("Buy more redstone" in text(e), "notes come back when you sign in")
    check("Buy more" not in text(e).split("\n")[-1], "notes stay off the taskbar")
    rows = e.dump()[2]
    ny = next(i for i, r in enumerate(rows) if "111111111111" in r)
    nx = rows[ny].find("111111111111")
    e.drag(nx + 8, ny + 1, nx + 2, ny + 3)
    rows2 = e.dump()[2]
    check(rows2[ny + 2][nx - 6:nx + 6].count("1") >= 6, "dragging the note's top strip moves it")
    shot(e, "56b_note_moved")
    gx, gy = nx - 6 + 23, ny + 2 + 8 # the bottom-right corner (0-based)
    check(e.dump()[1][gy][gx] == "1", "the note has a resize corner")
    e.drag(gx + 1, gy + 1, gx + 7, gy + 3)
    e.run(1)
    rows3 = e.dump()[2]
    check(rows3[ny + 2].count("1") >= 30, "dragging the corner makes the note bigger")
    size = os.path.join(sec, "usr", "aaron", ".notes", "note-1.size")
    check(os.path.isfile(size) and open(size).read() == "30 11", "and it remembers the size")
    shot(e, "56c_note_resized")
    menu(e, "Sign out")
    sign_in(e, "aaron", "hunter2")
    e.run(2)
    check(any(r.count("1") >= 30 and "111111111111111111111111111111" in r for r in e.dump()[2][:-1]),
          "the note comes back at that size")
    # closing a note with its x puts it away: it doesn't come back at sign-in, but
    # opening Sticky Notes from the Start menu brings it back
    rows = e.dump()[2]
    ny = next(i for i, r in enumerate(rows) if "1" * 30 in r)
    st = rows[ny].find("1" * 30)
    en = st
    while en < len(rows[ny]) and rows[ny][en] == "1":
        en += 1
    e.click(en - 1, ny + 1, settle=0.5)  # the x at the right end of the orange strip
    check("Buy more redstone" not in text(e), "the note's x closes it")
    check(os.path.isfile(note), "and keeps what was written")
    menu(e, "Sign out")
    sign_in(e, "aaron", "hunter2")
    e.run(2)
    check("Buy more redstone" not in text(e), "a closed note stays closed after signing in again")
    menu(e, "Sticky Notes")
    e.run(1)
    check("Buy more redstone" in text(e), "Sticky Notes from the Start menu brings it back")
    menu(e, "Sign out")
    sign_in(e, "aaron", "hunter2")
    e.run(2)
    check("Buy more redstone" in text(e), "and then it's open at sign-in again")

    # ---- announcements: a message on GitHub shows once to each user, as plain text
    ann_web = os.path.join(tmp, "annweb")
    os.makedirs(ann_web)
    def announce(body):
        with open(os.path.join(ann_web, "announcement.txt"), "w") as f:
            f.write(body)
    ann = os.path.join(tmp, "ann")
    install(ann)
    e = Emu(LUA, ann, http_dir=ann_web, http_prefix="https://raw.githubusercontent.com/MADDXSTUDIOS/Phoenix-OS/main/")
    e.boot()
    e.run(2)
    e.type("aaron"); e.key("enter"); e.type("pw"); e.key("enter"); e.type("pw"); e.key("enter", settle=1)
    e.run(10)
    check(desktop(e) and "Merry" not in text(e), "no announcement file, no popup")
    announce("# id = xmas-2026\n# title = Merry Christmas!\n# until = 2999-01-01\n"
             "Merry Christmas from Phoenix Software!\n\nHave a good one.\n")
    e.run(310)
    check("Merry Christmas!" in text(e) and "Merry Christmas from Phoenix" in text(e), "a new announcement pops up within 5 minutes")
    shot(e, "48_announcement")
    p = e.find(" OK ")
    e.click(p[0] + 2, p[1], settle=0.3)
    check("Merry Christmas!" not in text(e), "OK closes it")
    # the notification centre keeps it: the bell turns orange, and opens the list
    bar_fg = e.dump()[1][e.h - 1]
    bar = e.screen()[e.h - 1]
    net_x = bar.rfind("#", 0, bar.rfind("#"))
    bell_x = bar.rfind("#", 0, net_x)
    check(bar_fg[bell_x] == "1", "the notification bell lights up orange after a message")
    e.click(bell_x + 1, e.h, settle=0.5)
    check("Notifications" in text(e) and "Merry Christmas!" in text(e) and "Clear all" in text(e),
          "the bell opens the notification centre with what popped up")
    shot(e, "48b_notifications")
    check(e.dump()[1][e.h - 1][bell_x] != "1", "and the bell goes back to grey")
    p = e.find(" Close ")
    e.click(p[0] + 2, p[1], settle=0.3)
    menu(e, "Sign out")
    sign_in(e, "aaron", "pw")
    e.run(12)
    check("Merry Christmas!" not in text(e), "and it isn't shown again to the same person")
    announce("# id = ny-2027\n# title = Happy New Year\n# editions = enterprise\nOnly for Enterprise.\n")
    e.run(310)
    check("Happy New Year" not in text(e), "a message for another edition isn't shown")
    announce("# id = expired\n# title = Old news\n# until = 2000-01-01\nToo late.\n")
    e.run(310)
    check("Old news" not in text(e), "an expired message isn't shown")

    # nearly full: a warning, with a way to see what's using the space
    filler = os.path.join(ann, "usr", "aaron", "documents", "big.bin")
    os.makedirs(os.path.dirname(filler), exist_ok=True)
    cap, used_now = 1000000, sum(os.path.getsize(os.path.join(b, f)) for b, _d, fs_ in os.walk(ann) for f in fs_)
    with open(filler, "wb") as f:
        f.write(b"x" * max(0, cap - used_now - 60000))
    e.run(70)
    check("Running out of space" in text(e), "a nearly full disk warns you")
    shot(e, "49_low_space")
    p = e.find(" Storage ")
    e.click(p[0] + 2, p[1], settle=1)
    t = text(e)
    check("Storage" in t and "used of" in t and "Your files" in t and "Phoenix OS" in t, "and opens Settings > Storage")
    row = next(r for r in e.screen() if "Your files" in r)
    check(re.search(r"Your files\s+\d+K", row) is not None, "with how much each thing takes up")
    shot(e, "49b_storage")
    os.remove(filler)

    # printing: Editor > Print, the Print box, the queue waiting for paper, the Shell's print
    prn = os.path.join(tmp, "print")
    install(prn)
    pdocs = os.path.join(prn, "usr", "aaron", "documents")
    os.makedirs(pdocs)
    body = "\n".join(f"Line {i}: the quick brown fox jumps over the lazy dog" for i in range(1, 16))
    with open(os.path.join(pdocs, "report.txt"), "w") as f:
        f.write("Weekly report\n\n" + body + "\n")
    e = Emu(LUA, prn, printers={"top": {"paper": 3, "ink": 64, "out": 13}})
    e.boot()
    e.run(2)
    e.type("aaron"); e.key("enter"); e.type("pw"); e.key("enter"); e.type("pw"); e.key("enter", settle=1.5)
    menu(e, "Shell")
    e.type("open editor /usr/aaron/documents/report.txt"); e.key("enter", settle=1)
    e.queue("key", e.E.key_code("leftCtrl"), False); e.run(0.02)
    e.key("p", settle=0.5)
    e.queue("key_up", e.E.key_code("leftCtrl")); e.run(0.3)
    t = text(e)
    check("Print: report.txt" in t and "Printer (top)" in t and "Paper 3" in t and "3 pages" in t, "Ctrl+P in Editor opens the Print box")
    shot(e, "50_print_box")
    p = e.find(" + ")
    e.click(p[0] + 1, p[1], settle=0.2)
    check("3 pages x 2 = 6 sheets" in text(e) and "Not enough paper" in text(e), "copies, and a warning when there isn't enough paper")
    e.key("enter", settle=0.3)
    e.run(3)
    check(len(e.printed("top")) == 3 and "Out of paper" in text(e), "it prints what it can, then says it's out of paper")
    rows = e.screen()
    check(e.dump()[1][e.h - 1].count("1") >= 1, "the printer icon by the clock turns orange")
    shot(e, "51_print_paused")
    p = e.find(" Print queue ")
    e.click(p[0] + 2, p[1], settle=1)
    check("report.txt" in text(e) and "Out of paper" in text(e) and "3/6" in text(e), "the print queue shows the job and why it's stuck")
    shot(e, "52_print_queue")
    e.set_printer("top", paper=10)
    e.run(4)
    pages = e.printed("top")
    check(len(pages) == 6 and "Printed" in text(e), "adding paper finishes the job by itself")
    check(pages[0][0] == "report.txt 1/3" and pages[0][1].startswith("Weekly report\n\nLine 1: the quick brown") and pages[3][0] == "report.txt 1/3",
          "pages are titled and wrapped to the page, both copies")
    check(all(len(l) <= 25 for _t, x in pages for l in x.split("\n")), "nothing runs off the page")
    p = e.find(" OK ")
    if p:
        e.click(p[0] + 1, p[1], settle=0.2)
    menu(e, "Shell")
    e.type("print documents/report.txt"); e.key("enter", settle=0.5)
    check("Printing report.txt on Printer (top): 3" in text(e), "the Shell's print command prints a file")
    e.run(3)
    check(len(e.printed("top")) == 9, "and it comes out")
    e2 = Emu(LUA, prn)
    e2.boot()
    e2.run(2)
    sign_in(e2, "aaron", "pw")
    menu(e2, "Shell")
    e2.type("open editor /usr/aaron/documents/report.txt"); e2.key("enter", settle=1)
    e2.queue("key", e2.E.key_code("leftCtrl"), False); e2.run(0.02)
    e2.key("p", settle=0.5)
    e2.queue("key_up", e2.E.key_code("leftCtrl")); e2.run(0.3)
    check("No printer is connected" in text(e2), "with no printer, Print says so")

    # Lua files: opening one runs it; View code shows it in the Text Viewer, in colour,
    # with Edit and Run buttons
    with open(os.path.join(pdocs, "hello.lua"), "w") as f:
        f.write('-- says hello\nlocal name = "Phoenix"\nprint("Hello from " .. name)\n')
    menu(e2, "Shell")
    e2.type("lua"); e2.key("enter")
    e2.type('phoenix.open("/usr/aaron/documents/hello.lua")'); e2.key("enter", settle=1)
    check("Hello from Phoenix" in text(e2), "opening a Lua file runs it")
    shot(e2, "53_lua_runs")
    e2.key("enter", settle=0.5)  # closes the finished program's window
    e2.type('phoenix.open("/usr/aaron/documents/hello.lua", "view")'); e2.key("enter", settle=1)
    t = text(e2)
    check("hello.lua - Text Viewer" in t and " 1 -- says hello" in t, "View code shows it in the Text Viewer with line numbers")
    rows = e2.screen()
    y = next(i for i, r in enumerate(rows) if "-- says hello" in r)
    x = rows[y].find("local") if "local" in rows[y] else None
    y2 = next(i for i, r in enumerate(rows) if 'local name' in r)
    check(e2.dump()[1][y2][rows[y2].find("local")] == "b", "in colour (keywords blue)")
    check(" Edit " in rows[next(i for i, r in enumerate(rows) if "Text Viewer" in r) + 1] or "Edit" in t and "Run" in t, "with Edit and Run buttons")
    shot(e2, "54_viewer_code")

    # Store apps written for plain CraftOS: files read by a relative name come from the
    # app's own folder, and what a standard user's copy writes there goes to their home
    old = os.path.join(tmp, "oldapp")
    install(old)
    app = os.path.join(old, "opt", "oldgame")
    os.makedirs(os.path.join(app, "models"))
    with open(os.path.join(app, "models", "wall"), "w") as f:
        f.write("WALLDATA")
    with open(os.path.join(app, "app.cfg"), "w") as f:
        f.write('{ name = "Old Game", group = false, w = 45, h = 12 }\n')
    with open(os.path.join(app, "main.lua"), "w") as f:
        f.write('local path = "/" .. fs.getDir(shell.getRunningProgram())\n'
                'local f = fs.open("models/wall", "r")\n'
                'print("model: " .. (f and f.readAll() or "MISSING")) if f then f.close() end\n'
                'if not fs.exists(path .. "/settings") then\n'
                '  local w, err = fs.open(path .. "/settings", "w")\n'
                '  if not w then print("write failed: " .. tostring(err)) else w.write("saved by " .. phoenix.user()) w.close() end\n'
                'end\n'
                'local r = fs.open(path .. "/settings", "r")\n'
                'print("settings: " .. (r and r.readAll() or "MISSING")) if r then r.close() end\n'
                'os.pullEvent("key")\n')
    e = Emu(LUA, old)
    e.boot()
    e.run(2)
    e.type("aaron"); e.key("enter"); e.type("pw"); e.key("enter"); e.type("pw"); e.key("enter", settle=1.5)
    menu(e, "Shell")
    e.type("lua"); e.key("enter")
    e.type('phoenix.users.add("bob", "pw", false)'); e.key("enter", settle=0.3)
    e.type("exit()"); e.key("enter"); e.type("exit"); e.key("enter", settle=0.3)
    menu(e, "Sign out")
    sign_in(e, "bob", "pw")
    e.run(1)
    menu(e, "Old Game")
    e.run(1)
    check("model: WALLDATA" in text(e), "an old-style app finds its own files by a relative name")
    check("settings: saved by bob" in text(e) and not os.path.exists(os.path.join(app, "settings")),
          "and a standard user's settings go to their own copy, not into /opt")
    check(os.path.exists(os.path.join(old, "usr", "bob", ".appdata", "oldgame", "settings")), "kept in their home folder")
    # the same when it's run from the Shell (as Shell tools are)
    e.key("enter", settle=0.3)
    os.remove(os.path.join(old, "usr", "bob", ".appdata", "oldgame", "settings"))
    menu(e, "Shell")
    e.type("/opt/oldgame/main.lua"); e.key("enter", settle=0.8)
    check("model: WALLDATA" in text(e) and "settings: saved by bob" in text(e), "and the same from the Shell")
    e.key("enter", settle=0.3)

    # each app gets its own top of the drive: written the way CC Minecraft and Musicify are
    app2 = os.path.join(old, "opt", "rootgame")
    os.makedirs(app2)
    with open(os.path.join(app2, "app.cfg"), "w") as f:
        f.write('{ name = "Root Game", group = false, w = 45, h = 14 }\n')
    with open(os.path.join(app2, "blittle"), "w") as f:
        f.write('function hello() return "api ok" end\n')
    with open(os.path.join(app2, "helper.lua"), "w") as f:
        f.write('return { name = "helper ok" }\n')
    with open(os.path.join(app2, "logo.nfp"), "w") as f:
        f.write("e0\n0e\n")
    with open(os.path.join(app2, "main.lua"), "w") as f:
        f.write('local path = "/" .. shell.dir()\n'
                'os.loadAPI(path .. "/blittle")\n'
                'print(blittle.hello(), require("helper").name)\n'
                'print("logo " .. #paintutils.loadImage("logo.nfp"))\n'
                'if not fs.exists("worlds") then fs.makeDir("worlds") end\n'
                'local w = fs.open("worlds/w1.txt", "a") w.write(phoenix.user() .. ";") w.close()\n'
                'local r = fs.open("worlds/w1.txt", "r") print("world " .. r.readAll()) r.close()\n'
                'print("list " .. table.concat(fs.list("worlds"), ","))\n'
                'local l = fs.open("/lib/semver.lua", "w") l.write("return { v = \'lib ok\' }") l.close()\n'
                'print(require("semver").v)\n'
                'local s = fs.open("/startup.lua", "w") print("startup " .. tostring(s ~= nil)) if s then s.write("x") s.close() end\n'
                'os.pullEvent("key")\n')
    real_startup = open(os.path.join(old, "startup.lua")).read()
    for who in ("bob", "aaron"):
        e = Emu(LUA, old)  # apps are found at start-up
        e.boot()
        e.run(2)
        sign_in(e, who, "pw")
        e.run(1)
        menu(e, "Root Game")
        e.run(1.5)
        t = text(e)
        check("api ok" in t and "helper ok" in t and "logo " in t, f"an app finds its own APIs, modules and pictures at 'the top of the drive' ({who})")
        check(f"world {who};" in t and "list w1.txt" in t, f"saves to 'the top of the drive' work, separately for each person ({who})")
        check("lib ok" in t and "startup true" in t, f"it can install its own libraries in '/lib' ({who})")
        e.key("enter", settle=0.3)
    check(open(os.path.join(old, "startup.lua")).read() == real_startup and not os.path.exists(os.path.join(old, "lib", "semver.lua"))
          and not os.path.exists(os.path.join(old, "worlds")), "but the real top of the drive is untouched")
    check(os.path.exists(os.path.join(old, "usr", "bob", ".appdata", "rootgame", "worlds", "w1.txt"))
          and os.path.exists(os.path.join(old, "usr", "aaron", ".appdata", "rootgame", "lib", "semver.lua")), "everything it saved is in each person's own folder")
    shot(e, "55_root_game")

    # now playing in the sound panel: a music app says what's on, the panel's buttons control it
    fm = os.path.join(old, "opt", "fakemusic")
    os.makedirs(fm)
    with open(os.path.join(fm, "app.cfg"), "w") as f:
        f.write('{ name = "Fake Music", group = false, w = 30, h = 8 }\n')
    with open(os.path.join(fm, "main.lua"), "w") as f:
        f.write('local playing = true\n'
                'local function tell() phoenix.media.set({ title = "Never Gonna Stop", artist = "Test Band", playing = playing }) end\n'
                'tell()\n'
                'while true do\n'
                '  local ev, a = os.pullEvent()\n'
                '  if ev == "phoenix_media" then\n'
                '    if a == "toggle" then playing = not playing end\n'
                '    print("got " .. a) tell()\n'
                '  end\n'
                'end\n')
    e = Emu(LUA, old)
    e.boot()
    e.run(2)
    sign_in(e, "aaron", "pw")
    bar = e.screen()[e.h - 1]
    sound_x = bar.rfind("#")
    e.click(sound_x + 1, e.h, settle=0.3)
    check("Never Gonna Stop" not in text(e), "with nothing playing, the sound panel is just volume")
    e.click(2, 2, settle=0.3)
    menu(e, "Fake Music")
    e.run(0.5)
    bar = e.screen()[e.h - 1]
    e.click(bar.rfind("#") + 1, e.h, settle=0.3)
    check("Never Gonna Stop" in text(e) and "Test Band" in text(e), "while something plays, the sound panel shows it")
    shot(e, "56_now_playing")
    rows = e.screen()
    y = next(i for i, r in enumerate(rows) if "Test Band" in r) + 1
    vy = next(i for i, r in enumerate(rows) if " Volume" in r)
    x0 = rows[vy].find(" Volume")
    e.click(x0 + 1 + 13, y + 1, settle=0.5)  # the middle of the 26-wide panel: play/pause
    e.click(2, 2, settle=0.3)
    check("got toggle" in text(e), "its play/pause button reaches the app")

    log = open(os.path.join(root, "etc", "events.log")).read()
    check("aaron signed in" in log and "Failed sign-in" in log and "Shutting down" in log, "event log records sign-ins and power")
    # as CC counts it on the installed computer: every file and folder takes at least 500 bytes
    fresh = os.path.join(tempfile.mkdtemp(prefix="phoenix-size-"), "c")
    install(fresh)
    used = max(500, os.path.getsize(os.path.join(fresh, "startup.lua")))
    for item in ("system", "lib", "apps"):
        for base, _dirs, files in os.walk(os.path.join(fresh, item)):
            used += 500 + sum(max(500, os.path.getsize(os.path.join(base, f))) for f in files)
    print(f"all {passed} checks passed; Phoenix OS takes {used / 1024:.0f} KB of the computer's 976 KB once installed")
    shutil.rmtree(tmp, ignore_errors=True)


if __name__ == "__main__":
    main()
