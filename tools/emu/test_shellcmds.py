#!/usr/bin/env python3
"""Shell commands for settings and accounts (Aaron's request from Muse's 21 Dec testing).

    CC_LUA=... python3 tools/emu/test_shellcmds.py
"""
import os
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import test_phoenix as T  # noqa: E402
import test_security as S  # noqa: E402

check, text = T.check, T.text


def cmd(e, line, settle=0.6):
    e.type(line)
    e.key("enter", settle=settle)


def main():
    root = os.path.join(tempfile.mkdtemp(prefix="phoenix-shellcmds-"), "c")
    T.install(root)
    e = S.boot_admin(root)
    T.menu(e, "Shell")
    e.run(0.5)
    cmd(e, "settings guest on")
    cfg = open(os.path.join(root, "etc", "login.cfg")).read() if os.path.exists(os.path.join(root, "etc", "login.cfg")) else ""
    check("Guest account on" in text(e) and "guest = true" in cfg, "settings guest on turns the guest account on")
    cmd(e, "settings guest off")
    cfg = open(os.path.join(root, "etc", "login.cfg")).read()
    check("guest = true" not in cfg, "and off again")
    cmd(e, "settings wallpaper night")
    conf = open(os.path.join(root, "usr", "aaron", ".config", "phoenix.cfg"), encoding="latin-1").read()
    check("Wallpaper: Night City" in text(e) and '"night"' in conf, "settings wallpaper changes the wallpaper")
    cmd(e, "users add bob")
    e.type("pw2"); e.key("enter", settle=0.3)
    e.type("n"); e.key("enter", settle=0.6)
    check("Added bob." in text(e), "users add makes an account")
    cmd(e, "clear")
    cmd(e, "users")
    check("bob" in text(e) and "aaron" in text(e).lower(), "users lists the accounts")
    cmd(e, "users remove bob")
    e.type("y"); e.key("enter", settle=0.6)
    check("Removed bob." in text(e), "users remove takes it away")
    cmd(e, "settings users", settle=1.5)
    check("Settings" in text(e) and "Guest account" in text(e), "settings users opens Settings at the Users page")
    print(f"all {T.passed} Shell command checks passed")


if __name__ == "__main__":
    main()
