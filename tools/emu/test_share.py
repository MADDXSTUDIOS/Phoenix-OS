#!/usr/bin/env python3
"""File share between two emulated Phoenix computers, linked by pretend modems.

    CC_LUA=... python3 tools/emu/test_share.py [shots_dir]
"""
import os
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import test_phoenix as T  # noqa: E402
from emu import Emu  # noqa: E402

check, text, shot, menu = T.check, T.text, T.shot, T.menu


def pump(a, b, seconds):
    """Run both computers, passing each one's modem messages to the other."""
    steps = max(1, int(seconds / 0.05))
    for _ in range(steps):
        a.run(0.05)
        b.run(0.05)
        for line in a.modem_take("back"):
            b.modem_give("back", line)
        for line in b.modem_take("back"):
            a.modem_give("back", line)


def setup(root, cid, name, label=None, w=51, h=19):
    T.install(root)
    if label:
        pass
    # SHARE_WIRED=1: the two computers are joined by a cable instead of wireless modems
    link = {"wired": {"back": []}} if os.environ.get("SHARE_WIRED") else {"modems": ["back"]}
    e = Emu(T.LUA, root, w=w, h=h, computer_id=cid, **link)
    e.boot()
    e.run(3)
    e.type(name); e.key("enter"); e.type("pw"); e.key("enter"); e.type("pw")
    e.key("enter", settle=1.5)
    check(T.desktop(e), name + "'s computer reaches the desktop")
    return e


def main():
    tmp = tempfile.mkdtemp(prefix="phoenix-share-")
    a = setup(os.path.join(tmp, "a"), 1, "Aaron")
    b = setup(os.path.join(tmp, "b"), 2, "Olivia")
    docs = os.path.join(tmp, "a", "usr", "aaron", "documents")
    with open(os.path.join(docs, "hello.txt"), "w") as f:
        f.write("Hello from computer 1!\n")
    os.makedirs(os.path.join(docs, "plans", "inner"))
    with open(os.path.join(docs, "plans", "base.txt"), "w") as f:
        f.write("base plans")
    with open(os.path.join(docs, "plans", "inner", "deep.txt"), "w") as f:
        f.write("deep")

    # Settings > Sharing on the receiving computer
    menu(b, "Settings")
    p = b.find(" Sharing")
    b.click(p[0] + 1, p[1], settle=0.3)
    check("[x] Receive files" in text(b) and "Modem: attached" in text(b), "Settings > Sharing: receiving on, modem found")
    shot(b, "60_share_settings")
    b.click(b.w - 1, 1, settle=0.3) if False else None

    # send a file from A
    menu(a, "Files")
    a.run(0.5)
    p = a.find("Documents")
    a.double_click(p[0] + 1, p[1], settle=0.5)
    p = a.find("hello.txt")
    check(p, "the file is there to send")
    a.click(p[0] + 1, p[1], button=2, settle=0.3)
    check("Send to computer" in text(a), "right-click has Send to computer...")
    shot(a, "61_share_menu")
    p = a.find("Send to computer")
    a.click(p[0] + 1, p[1], settle=0.05)
    pump(a, b, 2.0)
    check("Send to which computer?" in text(a) and "Computer 2" in text(a), "nearby computers are listed")
    shot(a, "62_share_pick")
    p = a.find(" Send ")
    rows = a.screen()
    y = next(i for i, r in enumerate(rows) if "Cancel" in r)
    a.click(rows[y].find("Send") + 2, y + 1, settle=0.05)
    pump(a, b, 1.0)
    check("Waiting for Computer 2" in text(a), "the sender waits for an answer")
    check("Incoming files" in text(b) and "Computer 1 wants to send" in text(b) and "hello.txt" in text(b), "the other computer is asked")
    shot(b, "63_share_incoming")
    shot(a, "63b_share_waiting")
    p = b.find(" Accept ")
    b.click(p[0] + 2, p[1], settle=0.05)
    pump(a, b, 1.5)
    got = os.path.join(tmp, "b", "usr", "olivia", "downloads", "hello.txt")
    check(os.path.isfile(got) and open(got).read() == "Hello from computer 1!\n", "the file arrives in Downloads")
    check("Files received" in text(b), "and the receiver is told")
    shot(b, "64_share_received")
    check("hello.txt sent to Computer 2" in text(a), "the sender is told it went")
    shot(a, "64b_share_sent")
    p = b.find(" Open Downloads ")
    b.click(p[0] + 2, p[1], settle=0.8)
    check("hello.txt" in text(b) and "downloads - Files" in text(b), "Open Downloads shows it")
    shot(b, "65_share_downloads")

    # the same name again gets (2); a folder keeps its insides
    def send(name):
        p = a.find(name)
        a.click(p[0] + 1, p[1], button=2, settle=0.3)
        p = a.find("Send to computer")
        a.click(p[0] + 1, p[1], settle=0.05)
        pump(a, b, 2.0)
        rows = a.screen()
        y = next(i for i, r in enumerate(rows) if "Cancel" in r)
        a.click(rows[y].find("Send") + 2, y + 1, settle=0.05)
        pump(a, b, 1.0)

    send("hello.txt")
    p = b.find(" Accept ")
    b.click(p[0] + 2, p[1], settle=0.05)
    pump(a, b, 1.5)
    dl = os.path.join(tmp, "b", "usr", "olivia", "downloads")
    check(os.path.isfile(os.path.join(dl, "hello (2).txt")), "a second copy doesn't overwrite the first")
    p = b.find(" OK ")
    if p: b.click(p[0] + 1, p[1], settle=0.2)
    send("plans")
    check("2 files" in text(b), "a folder is offered as its files")
    p = b.find(" Accept ")
    b.click(p[0] + 2, p[1], settle=0.05)
    pump(a, b, 1.5)
    check(open(os.path.join(dl, "plans", "inner", "deep.txt")).read() == "deep", "and arrives with its folders")
    p = b.find(" OK ")
    if p: b.click(p[0] + 1, p[1], settle=0.2)

    # declining
    send("hello.txt")
    p = b.find(" Decline ")
    b.click(p[0] + 2, p[1], settle=0.05)
    pump(a, b, 1.0)
    check("wasn't sent" in text(a) and "declined" in text(a), "declining tells the sender")
    shot(a, "66_share_declined")
    check(not os.path.exists(os.path.join(dl, "hello (3).txt")), "and nothing arrives")
    p = a.find(" OK ")
    a.click(p[0] + 1, p[1], settle=0.2)

    # receiving switched off: listed as not accepting, and refused without asking
    p = b.find("Receive files")
    if not p:
        menu(b, "Settings")
        p = b.find(" Sharing")
        b.click(p[0] + 1, p[1], settle=0.3)
        p = b.find("Receive files")
    b.click(p[0] - 3, p[1], settle=0.3)
    check("[ ] Receive files" in text(b) and "Nobody can send you files" in text(b), "receiving can be switched off")
    send("hello.txt")
    pump(a, b, 0.5)
    check("accepting files" in text(a) and "Incoming files" not in text(b), "then offers are refused without asking")
    print(f"all {T.passed} share checks passed")


main()
