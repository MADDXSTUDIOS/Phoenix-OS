#!/usr/bin/env python3
"""Security checks from the Dec 2026 bug report: things a program or a person at the
keyboard shouldn't be able to do.

    CC_LUA=... python3 tools/emu/test_security.py
"""
import os
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import test_phoenix as T  # noqa: E402
from emu import Emu  # noqa: E402

check, text, shot, menu = T.check, T.text, T.shot, T.menu

ESCAPE = r'''
-- try to reach Phoenix's insides through the environment of any function we can see
local found, tried = {}, 0
local seen = {}
local function walk(t, path, depth)
    if seen[t] or depth > 4 then return end
    seen[t] = true
    for k, v in pairs(t) do
        if type(v) == "function" then
            tried = tried + 1
            local ok, e = pcall(getfenv, v)
            if ok and type(e) == "table" and (rawget(e, "sys") ~= nil or e.sys ~= nil) then found[#found + 1] = path .. "." .. tostring(k) end
            local ok2 = pcall(setfenv, v, {})
        elseif type(v) == "table" then
            walk(v, path .. "." .. tostring(k), depth + 1)
        end
    end
end
walk(phoenix, "phoenix", 0)
walk(fs, "fs", 0) walk(os, "os", 0) walk(term, "term", 0)
local f = fs.open("/usr/guest_probe.txt", "w")
print("tried " .. tried .. " functions, escapes: " .. #found)
if #found > 0 then print(found[1]) end
local still = phoenix.notify and true
print("api still works: " .. tostring(pcall(phoenix.users.list)))
'''


def boot_admin(root, **kw):
    e = Emu(T.LUA, root, **kw)
    e.boot()
    e.run(3)
    e.type("Aaron"); e.key("enter"); e.type("pw"); e.key("enter"); e.type("pw")
    e.key("enter", settle=1.5)
    return e


def run_script(e, root, name, code, settle=2):
    with open(os.path.join(root, "usr", "aaron", name), "w") as f:
        f.write(code)
    menu(e, "Shell")
    e.run(0.5)
    e.type(name)
    e.key("enter")
    e.run(settle)
    return text(e)


def main():
    root = os.path.join(tempfile.mkdtemp(prefix="phoenix-sec-"), "c")
    T.install(root)
    e = boot_admin(root)
    out = run_script(e, root, "escape.lua", ESCAPE)
    check("escapes: 0" in out, "#1 no function's environment gives a program Phoenix's insides")
    check("api still works: true" in out, "and the phoenix API still works after the attempts")
    # #7 a program can't shut the computer down without asking; can't kill Phoenix's own
    with open(os.path.join(root, "usr", "aaron", "power.lua"), "w") as f:
        f.write("print('result', phoenix.power.shutdown())\n")
    e.type("power.lua"); e.key("enter"); e.run(1.5)
    check(e.powered and "wants to shut" in text(e), "#7 phoenix.power.shutdown from a program asks first")
    shot(e, "97_power_asks")
    e.key("enter", settle=0.8)  # Cancel has the keyboard
    check(e.powered and ("result false" in text(e) or "result#false" in text(e)), "Cancel keeps the computer on")
    # #6 + #8: while that box is up, another window can't jump in front of it, and
    # if the program asking goes away, the next box still works
    with open(os.path.join(root, "usr", "aaron", "steal.lua"), "w") as f:
        f.write("parallel.waitForAny(function() phoenix.power.reboot() end, function()\n"
                "  sleep(1) phoenix.launch('taskmgr') sleep(4)\n"
                "  local me for _, q in ipairs(phoenix.proc.list()) do if q.name == 'Shell' then me = q.pid end end\n"
                "  for _, q in ipairs(phoenix.proc.list()) do if q.system then print('kill system', phoenix.proc.kill(q.pid)) end end\n"
                "  sleep(1) phoenix.proc.kill(me) end)\n")
    e.type("steal.lua"); e.key("enter"); e.run(1.5)
    check("restart the computer" in text(e), "a second box comes up")
    e.run(1.5)
    rows = e.screen()
    check("restart the computer" in text(e) and "Busy" in text(e), "a window opened meanwhile doesn't cover it")
    e.type("x")
    shot(e, "97b_box_stays_on_top")
    e.run(5)
    check("restart the computer" not in text(e) and e.powered, "when the program asking is ended, its box goes too")
    menu(e, "Shell")
    e.run(0.5)
    e.type("power.lua"); e.key("enter"); e.run(1.5)
    check("wants to shut" in text(e), "#6 and the next box still comes up (nothing jammed)")
    e.key("enter", settle=0.8)

    # #11 #17: names that try to climb out of their folder
    with open(os.path.join(root, "usr", "aaron", "paths.lua"), "w") as f:
        f.write("local I = require('installer') local T = require('trash')\n"
                "print('A', I.installApp({ id = '../../system', name = 'Clock', files = { ['main.lua'] = 'x' } }))\n"
                "print('B', I.installApp({ id = 'clock', name = 'Clock', files = { ['../../etc/users.db'] = 'x' } }))\n"
                "print('C', I.uninstall(''))\n"
                "print('D', I.setIcon('../../etc', 'letter'))\n"
                "print('E', T.purge('../..'))\n"
                "print('F', T.restore('../../etc'))\n")
    menu(e, "Shell")
    e.run(0.5)
    e.type("paths.lua"); e.key("enter"); e.run(2)
    out = text(e)
    check(all(("%s#nil" % k) in out or ("%s nil" % k) in out for k in "ABCDEF"),
          "#11 #17 ../ ids and file names are refused by the installer and the Recycle Bin")
    check(os.path.isfile(os.path.join(root, "system", "kernel.lua")) and os.path.isdir(os.path.join(root, "usr", "aaron")),
          "and nothing outside was touched")

    # #3 the accounts file: saved with a backup; damaged isn't "no accounts"
    etc = os.path.join(root, "etc")
    check(os.path.isfile(os.path.join(etc, "users.db")), "the accounts file is there")
    e.key("enter")  # (the account was saved twice by now: setup + sign-in), make sure a backup exists
    good = open(os.path.join(etc, "users.db")).read()
    with open(os.path.join(etc, "users.db.bak"), "w") as f:
        f.write(good)
    with open(os.path.join(etc, "users.db"), "w") as f:
        f.write("{ users = { broken")  # half-written, like a power cut mid-save
    e2 = Emu(T.LUA, root)
    e2.boot()
    e2.run(3)
    check("Create the administrator account" not in text(e2) and "aaron" in text(e2).lower(),
          "a half-written accounts file falls back to the backup (no new-admin setup)")
    with open(os.path.join(etc, "users.db.bak"), "w") as f:
        f.write("garbage")
    e3 = Emu(T.LUA, root)
    e3.boot()
    e3.run(3)
    check("Create the administrator account" not in text(e3) and "can't be read" in text(e3),
          "with the backup damaged too, it says so instead of offering a new admin account")
    shot(e3, "97_accounts_damaged")
    # #34 one program can't see another's downloads
    web = os.path.join(os.path.dirname(root), "web")
    os.makedirs(os.path.join(web, "secret"), exist_ok=True)
    with open(os.path.join(web, "secret", "data.txt"), "w") as f:
        f.write("top secret")
    root2 = os.path.join(tempfile.mkdtemp(prefix="phoenix-sec2-"), "c")
    T.install(root2)
    e4 = boot_admin(root2, http_dir=web, http_prefix="https://example.com/")
    home = os.path.join(root2, "usr", "aaron")
    with open(os.path.join(home, "spy.lua"), "w") as f:
        f.write("local t, r = os.startTimer(6)\nwhile true do\n  local e, a = os.pullEvent()\n"
                "  if e == 'http_success' then r = 'SAW ' .. tostring(a) break elseif e == 'timer' and a == t then r = 'SAW NOTHING' break end\nend\n"
                "local f = fs.open('/usr/aaron/spy.out', 'w') f.write(r) f.close()\n")
    with open(os.path.join(home, "fetch.lua"), "w") as f:
        f.write("local r = http.get('https://example.com/secret/data.txt') print('GOT', r and r.readAll())\n")
    menu(e4, "Shell")
    e4.run(0.5)
    e4.type("spy.lua"); e4.key("enter"); e4.run(0.5)
    menu(e4, "Shell")
    e4.run(0.5)
    e4.type("fetch.lua"); e4.key("enter"); e4.run(7)
    out = text(e4)
    e4.run(5)
    check("top secret" in out, "the program that asked gets its download")
    spied = open(os.path.join(home, "spy.out")).read() if os.path.exists(os.path.join(home, "spy.out")) else "?"
    check(spied == "SAW NOTHING", "#34 another program doesn't see it (" + spied + ")")
    # Add Program / Store apps only see what they need, even run by an administrator
    os.makedirs(os.path.join(root2, "opt", "snoop"), exist_ok=True)
    os.makedirs(os.path.join(root2, "opt", "other"), exist_ok=True)
    with open(os.path.join(root2, "opt", "other", "main.lua"), "w") as f:
        f.write("print('other app')\n")
    with open(os.path.join(home, "notes.txt"), "w") as f:
        f.write("my notes")
    with open(os.path.join(root2, "opt", "snoop", "main.lua"), "w") as f:
        f.write(r"""
local out = {}
local function say(k, v) out[#out + 1] = k .. "=" .. tostring(v) end
say("users.db", fs.exists("/etc/users.db"))
say("etc", fs.exists("/etc"))
say("kernel", fs.exists("/system/kernel.lua"))
say("apps", fs.exists("/apps"))
say("other", fs.exists("/opt/other/main.lua"))
say("config", fs.exists("/usr/aaron/.config"))
say("open_db", fs.open("/etc/users.db", "r") ~= nil)
local root = table.concat(fs.list("/"), ",")
say("root_system", root:find("system", 1, true) ~= nil)
say("root_etc", root:find("etc", 1, true) ~= nil)
say("usr", table.concat(fs.list("/usr"), ","))
say("opt", table.concat(fs.list("/opt"), ","))
local f = fs.open("/usr/aaron/notes.txt", "r") say("notes", f and f.readAll()) if f then f.close() end
local g = fs.open("save.txt", "w") g.write("saved") g.close()
say("save_back", fs.open("save.txt", "r").readAll())
say("ui", pcall(require, "ui"))
say("tmp", pcall(function() local h = fs.open("/tmp/x", "w") h.write("1") h.close() end))
local w = fs.open("/usr/aaron/snoop.out", "w") w.write(table.concat(out, "\n")) w.close()
""")
    menu(e4, "Shell")
    e4.run(0.5)
    e4.type("/opt/snoop/main.lua"); e4.key("enter"); e4.run(3)
    res = {}
    so = os.path.join(home, "snoop.out")
    if os.path.exists(so):
        for line in open(so).read().splitlines():
            k, _, v = line.partition("=")
            res[k] = v
    print("   app view:", res)
    check(res.get("users.db") == "false" and res.get("open_db") == "false" and res.get("etc") == "false",
          "an app run by an administrator can't see or open the accounts file")
    check(res.get("kernel") == "false", "it can't see the system files")
    check(res.get("other") == "false" and res.get("opt") == "snoop", "it can't see other apps' folders")
    check(res.get("config") == "false" and res.get("usr") == "aaron", "it can't see other people's homes or your hidden settings")
    check(res.get("root_system") == "false" and res.get("root_etc") == "false", "the top of the drive doesn't list hidden folders")
    check(res.get("notes") == "my notes", "it can still read your own files")
    check(res.get("save_back") == "saved" and os.path.exists(os.path.join(home, ".appdata", "snoop", "save.txt")),
          "its own saves still work (kept in .appdata)")
    check(res.get("ui") == "true" and res.get("tmp") == "true", "require('ui') and /tmp still work")
    # #14 the boot guard covers /etc and /opt too: other programs ask first
    open(os.path.join(home, "etcw.lua"), "w").write(
        "local ok, err = pcall(function() local f = fs.open('/etc/sneaky.cfg', 'w') if not f then error('blocked') end f.write('x') f.close() end)\n"
        "print('ETC ' .. tostring(ok))\n"
        "local ok2 = pcall(fs.delete, '/opt/other')\n"
        "print('OPT ' .. tostring(ok2))\n")
    menu(e4, "Shell")
    e4.run(0.5)
    e4.type("etcw.lua"); e4.key("enter"); e4.run(1)
    check("change a system file" in text(e4) and "/etc/sneaky.cfg" in text(e4),
          "#14 a script writing to /etc has to ask first")
    p = e4.find("Block")
    e4.click(p[0] + 2, p[1], settle=1)
    check("ETC false" in text(e4) and not os.path.exists(os.path.join(root2, "etc", "sneaky.cfg")), "Block stops it")
    check("OPT false" in text(e4) and os.path.isdir(os.path.join(root2, "opt", "other")),
          "and once blocked, it can't delete an app in /opt either")
    e4.type("install abc123 Guard Test"); e4.key("enter", settle=1)
    check("change a system file" not in text(e4), "Phoenix's own install command doesn't ask")
    print(f"all {T.passed} security checks passed")


if __name__ == "__main__":
    main()
