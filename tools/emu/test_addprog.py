#!/usr/bin/env python3
"""Add Program fixes from Muse's 21 Dec testing: old programs get a plain computer's
51x19, quit quietly with error(), get old key codes, pause before closing, take
arguments, and long desktop names are cut short neatly.

    CC_LUA=... python3 tools/emu/test_addprog.py
"""
import os
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import test_phoenix as T  # noqa: E402
import test_security as S  # noqa: E402

check, text = T.check, T.text


def add(root, id, code, **cfg):
    d = os.path.join(root, "opt", id)
    os.makedirs(d, exist_ok=True)
    open(os.path.join(d, "main.lua"), "w").write(code)
    fields = {"name": id.title(), "source": "https://pastebin.com/raw/" + id}
    fields.update(cfg)
    body = ", ".join(f"{k} = {v!r}" if not isinstance(v, bool) else f"{k} = {str(v).lower()}" for k, v in fields.items())
    open(os.path.join(d, "app.cfg"), "w").write("{ " + body.replace("'", '"') + " }")


def launch(e, root, id, settle=1.5):
    open(os.path.join(root, "usr", "aaron", "go.lua"), "w").write(f"phoenix.rescanApps() phoenix.launch('{id}')\n")
    T.menu(e, "Shell")
    e.run(0.5)
    e.type("go.lua")
    e.key("enter")
    e.run(settle)


def main():
    root = os.path.join(tempfile.mkdtemp(prefix="phoenix-addprog-"), "c")
    T.install(root)
    add(root, "sizer", "local w, h = term.getSize() print('SIZE ' .. w .. 'x' .. h) os.pullEvent('key')\n")
    add(root, "quitter", "print('GAME OVER score 42') error()\n")
    add(root, "oldkeys", "while true do local _, k = os.pullEvent('key') print('KEY ' .. k) if k == 200 then print('UP!') break end end\n")
    add(root, "newkeys", "local _, k = os.pullEvent('key') if k == keys.up then print('NEWUP ' .. k) end\n")
    add(root, "argy", "local a, b = ... print('ARGS ' .. tostring(a) .. ' ' .. tostring(b))\n", args="get abc123")
    add(root, "averyveryverylongprogramname", "print('hi')\n", desktop=True)

    # a big screen: exactly a plain computer's 51x19, not grown
    e = S.boot_admin(root, w=102, h=38)
    launch(e, root, "sizer")
    check("SIZE 51x19" in text(e), "an added program gets exactly 51x19 on a big screen")
    e.key("space", settle=0.5)
    # standard screen: as much as there is
    root2 = os.path.join(tempfile.mkdtemp(prefix="phoenix-addprog2-"), "c")
    T.install(root2)
    add(root2, "sizer", "local w, h = term.getSize() print('SIZE ' .. w .. 'x' .. h) os.pullEvent('key')\n")
    e2 = S.boot_admin(root2)
    launch(e2, root2, "sizer")
    check("SIZE 51x17" in text(e2), "on a standard screen it gets the whole screen (" +
          next((l.strip() for l in text(e2).splitlines() if "SIZE" in l), "?") + ")")

    launch(e, root, "quitter")
    check("stopped working" not in text(e), "error() with no message isn't treated as a crash")
    check("GAME OVER score 42" in text(e) and "Press any key" in text(e),
          "it pauses so the last screen (the score) stays readable")
    e.key("space", settle=0.5)

    launch(e, root, "oldkeys")
    e.key("up", settle=0.5)
    check("UP!" in text(e), "an old program comparing with old key numbers gets them (KEY 200)")
    e.key("space", settle=0.5)
    launch(e, root, "newkeys")
    e.key("up", settle=0.5)
    check("NEWUP 265" in text(e), "a program using keys.* still gets today's codes")
    e.key("space", settle=0.5)

    launch(e, root, "argy")
    check("ARGS get abc123" in text(e), "arguments set in Add Program reach the program")
    e.key("space", settle=0.5)

    screen = text(e)
    check("averyveryver" not in screen or ".." in screen, "a long desktop name is cut short with ..")
    print(f"all {T.passed} Add Program checks passed")


if __name__ == "__main__":
    main()
