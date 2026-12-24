#!/usr/bin/env python3
"""Tiny CC:Tweaked computer emulator for testing Phoenix OS outside Minecraft.

It boots the real CC:Tweaked bios.lua and ROM (not included: see README.md in
this folder) on a fake computer, lets a test script type and click, and saves
screenshots as PNG files.

    from emu import Emu
    e = Emu(rom_dir, computer_dir)
    e.boot(); e.run(1)
    e.type("hello"); e.key("enter"); e.click(5, 19)
    e.png("shot.png")
"""
import os
import shutil

from lupa import lua52

HERE = os.path.dirname(os.path.abspath(__file__))

# CC's font has pictures in the low character codes; map the ones we use.
LOW_CHARS = {
    1: "☺", 2: "☻", 3: "♥", 4: "♦", 5: "♣", 6: "♠", 7: "•",
    8: "◘", 11: "♂", 12: "♀", 14: "♫", 15: "☼", 16: "►",
    17: "◄", 18: "↕", 19: "‼", 20: "¶", 21: "§", 22: "▬", 23: "↨",
    24: "↑", 25: "↓", 26: "→", 27: "←", 28: "∟", 29: "↔",
    30: "▲", 31: "▼", 127: "▒",
}


class Emu:
    def __init__(self, lua_dir, root, w=51, h=19, colour=True, computer_id=0, http_dir=None,
                 http_prefix=None, http_map=None, capacity=1000000, http_delay=None, speaker=None, monitors=None, drives=None, printers=None, modems=None, wired=None):
        """lua_dir: CC:Tweaked's data/computercraft/lua folder (holds bios.lua and rom/)."""
        self.w, self.h = w, h
        self.lua_dir = os.path.abspath(lua_dir)
        self.lua = lua52.LuaRuntime(unpack_returned_tuples=True, encoding="latin-1")
        L = self.lua
        os.makedirs(root, exist_ok=True)

        def listdir(p):
            return L.table_from(sorted(os.listdir(p)))

        def remove(p):
            if os.path.isdir(p) and not os.path.islink(p):
                shutil.rmtree(p)
            elif os.path.exists(p):
                os.remove(p)

        def copy(a, b):
            if os.path.isdir(a):
                shutil.copytree(a, b)
            else:
                shutil.copy2(a, b)

        def du(p):
            total = 0
            for base, _dirs, files in os.walk(p):
                for f in files:
                    total += os.path.getsize(os.path.join(base, f))
            return total

        py = L.table_from({
            "listdir": listdir, "isdir": os.path.isdir, "isfile": os.path.isfile,
            "exists": os.path.exists, "getsize": os.path.getsize,
            "mkdirs": lambda p: os.makedirs(p, exist_ok=True), "remove": remove,
            "move": lambda a, b: shutil.move(a, b) and None, "copy": copy,
            "mtime": lambda p: os.path.getmtime(p) * 1000, "du": du,
        })
        cfg = {
            "w": w, "h": h, "colour": colour, "id": computer_id, "capacity": capacity,
            "http_delay": http_delay, "speaker": speaker,
            "root": os.path.abspath(root), "rom": os.path.join(os.path.abspath(lua_dir), "rom"),
            "bios": os.path.join(os.path.abspath(lua_dir), "bios.lua"),
        }
        if monitors:
            cfg["monitors"] = L.table_from({k: L.table_from(list(v)) for k, v in monitors.items()})
        if drives:
            cfg["drives"] = L.table_from({k: True for k in drives})
        if wired:
            cfg["wired"] = L.table_from({k: L.table_from(list(v)) for k, v in wired.items()})
        if modems:
            cfg["modems"] = L.table_from({k: True for k in modems})
        if printers:
            cfg["printers"] = L.table_from({k: L.table_from(v) for k, v in printers.items()})
        custom_map = http_map
        if http_dir:
            def http_map(url):
                if http_prefix and not url.startswith(http_prefix):
                    return None
                rel = url[len(http_prefix or ""):].split("?")[0].lstrip("/")
                path = os.path.join(http_dir, rel)
                if os.path.isdir(path):  # like a web server: a folder means its index.html
                    path = os.path.join(path, "index.html")
                return path if os.path.isfile(path) else None
            cfg["http_map"] = http_map
        if custom_map:
            cfg["http_map"] = custom_map
        with open(os.path.join(HERE, "emu.lua"), encoding="latin-1") as f:
            ctor = L.execute(f.read())
        self.E = ctor(py, L.table_from(cfg))

    # ---- power and time
    def boot(self):
        self.E.boot()
        self._check()

    def run(self, seconds=0.2):
        alive = self.E.run(seconds)
        self._check()
        return alive

    def _check(self):
        if self.E.crash:
            raise RuntimeError("computer crashed: " + str(self.E.crash))

    @property
    def powered(self):
        return bool(self.E.powered)

    # ---- input
    def queue(self, *ev):
        self.E.queue_event(*ev)

    def key(self, name, settle=0.1):
        code = self.E.key_code(name)
        if code is None:
            raise KeyError(name)
        self.queue("key", code, False)
        self.queue("key_up", code)
        self.run(settle)

    def type(self, text, settle=0.1):
        for ch in text:
            self.queue("char", ch)
        self.run(settle)

    def click(self, x, y, button=1, settle=0.1):
        self.queue("mouse_click", button, x, y)
        self.queue("mouse_up", button, x, y)
        self.run(settle)

    def double_click(self, x, y, settle=0.1):
        self.click(x, y, settle=0.05)
        self.click(x, y, settle=settle)

    def drag(self, x1, y1, x2, y2, button=1, settle=0.1):
        self.queue("mouse_click", button, x1, y1)
        steps = max(abs(x2 - x1), abs(y2 - y1), 1)
        for i in range(1, steps + 1):
            self.queue("mouse_drag", button, round(x1 + (x2 - x1) * i / steps), round(y1 + (y2 - y1) * i / steps))
        self.queue("mouse_up", button, x2, y2)
        self.run(settle)

    def eval(self, code):
        return self.E.eval(code)

    # ---- output
    def dump(self):
        text, fg, bg, pal, cx, cy, blink = self.E.dump()
        return text.split("\n"), fg.split("\n"), bg.split("\n"), [int(p, 16) for p in pal.split(",")], int(cx), int(cy), bool(blink)

    def screen(self):
        """Screen text as a list of strings (teletext/control characters shown as '#')."""
        rows = self.dump()[0]
        return ["".join(c if 32 <= ord(c) < 127 else ("#" if ord(c) != 0 else " ") for c in r) for r in rows]

    def find(self, needle):
        """(x, y) of the first place needle appears on screen, or None."""
        for y, row in enumerate(self.dump()[0]):
            x = row.find(needle)
            if x >= 0:
                return x + 1, y + 1
        return None

    def _cc_font(self):
        """Glyph masks from CC:Tweaked's own term_font.png, if it can be found next to the ROM."""
        if hasattr(self, "_font"):
            return self._font
        from PIL import Image
        self._font = None
        lua = self.E and getattr(self, "lua_dir", None)
        for cand in (os.environ.get("CC_FONT"),
                     lua and os.path.join(lua, "..", "..", "..", "assets", "computercraft", "textures", "gui", "term_font.png")):
            if cand and os.path.isfile(cand):
                atlas = Image.open(cand).convert("RGBA")
                glyphs = {}
                for code in range(256):
                    x, y = 1 + (code % 16) * 8, 1 + (code // 16) * 11
                    glyphs[code] = atlas.crop((x, y, x + 6, y + 9)).getchannel("A")
                self._font = glyphs
                break
        return self._font

    # ---- pretend peripherals
    def set_printer(self, side, paper=None, ink=None, take=False, settle=0.1):
        """Refill a printer's paper or ink, or take the pages out of its tray."""
        self.E.setPrinter(side, self.lua.table_from({"paper": paper, "ink": ink, "take": take}))
        self.run(settle)

    def modem_take(self, side):
        """Everything this computer's modem has sent since last time, as text lines."""
        text = self.E.modemTake(side)
        return [l for l in text.split("\n") if l]

    def modem_give(self, side, line, distance=5):
        """Hand a message sent by another emulated computer to this one's modem."""
        self.E.modemGive(side, line, distance)

    def printed(self, side):
        """Every page a printer has printed: a list of (title, text)."""
        pages = self.E.printed(side)
        return [(pages[i]["title"], pages[i]["text"]) for i in range(1, len(pages) + 1)]

    def set_disk(self, side, label=None, mount=None, audio=None, settle=0.3):
        """Put a floppy (label, mount folder) or a music disc (audio title) in a drive; all None empties it."""
        info = None if (label is None and mount is None and audio is None) else \
            self.lua.table_from({"label": label, "mount": mount, "audio": audio})
        self.E.setDisk(side, info)
        self.run(settle)

    def dump_monitor(self, side):
        text, fg, bg, pal, w, h = self.E.dumpMonitor(side)
        return text.split("\n"), fg.split("\n"), bg.split("\n"), [int(p, 16) for p in pal.split(",")], int(w), int(h)

    def monitor_screen(self, side):
        rows = self.dump_monitor(side)[0]
        return ["".join(c if 32 <= ord(c) < 127 else ("#" if ord(c) != 0 else " ") for c in r) for r in rows]

    def touch(self, side, x, y, settle=0.2):
        self.queue("monitor_touch", side, x, y)
        self.run(settle)

    def png_monitor(self, side, path, scale=3):
        text, fg, bg, pal, w, h = self.dump_monitor(side)
        saved = (self.dump, self.w, self.h)
        self.dump = lambda: (text, fg, bg, pal, 0, 0, False)
        self.w, self.h = w, h
        try:
            self.png(path, scale)
        finally:
            self.dump, self.w, self.h = saved

    def png(self, path, scale=3, margin=2):
        """Save the screen as a PNG, drawn with CC's real font when it's available.

        margin: CC pads the screen with a border (in font pixels) filled with the
        background colour of the nearest edge cell, like the in-game computer does."""
        from PIL import Image, ImageDraw, ImageFont
        text, fg, bg, pal, cx, cy, blink = self.dump()
        cw, ch = 6 * scale, 9 * scale
        img = Image.new("RGB", (self.w * cw, self.h * ch))
        d = ImageDraw.Draw(img)
        glyphs = self._cc_font()
        font = None
        for cand in ("/usr/share/fonts/truetype/dejavu/DejaVuSansMono.ttf",
                     "/usr/share/fonts/truetype/dejavu/DejaVuSansMono-Bold.ttf"):
            if os.path.exists(cand):
                font = ImageFont.truetype(cand, int(ch * 0.78))
                break

        def col(c):
            v = pal[int(c, 16)]
            return (v >> 16, (v >> 8) & 255, v & 255)

        for y in range(self.h):
            for x in range(self.w):
                c = ord(text[y][x])
                f, b = col(fg[y][x]), col(bg[y][x])
                x0, y0 = x * cw, y * ch
                d.rectangle([x0, y0, x0 + cw - 1, y0 + ch - 1], fill=b)
                if glyphs and c not in (0, 32):
                    mask = glyphs[c].resize((cw, ch), Image.NEAREST)
                    img.paste(f, (x0, y0), mask)
                elif 128 <= c <= 159:
                    bits = c - 128
                    for i in range(5):
                        if bits & (1 << i):
                            px, py_ = i % 2, i // 2
                            d.rectangle([x0 + px * cw // 2, y0 + py_ * ch // 3,
                                         x0 + (px + 1) * cw // 2 - 1, y0 + (py_ + 1) * ch // 3 - 1], fill=f)
                elif c not in (0, 32):
                    s = LOW_CHARS.get(c) or bytes([c]).decode("latin-1")
                    if font:
                        d.text((x0 + cw / 2, y0 + ch / 2), s, fill=f, font=font, anchor="mm")
        if blink and 1 <= cx <= self.w and 1 <= cy <= self.h:
            d.rectangle([(cx - 1) * cw, cy * ch - scale * 2, cx * cw - 1, cy * ch - scale], fill=(255, 255, 255))
        if margin:
            m = margin * scale
            out = Image.new("RGB", (img.width + 2 * m, img.height + 2 * m))
            od = ImageDraw.Draw(out)
            for y in range(self.h):  # left and right borders take each row's end cells' background
                od.rectangle([0, m + y * ch, m - 1, m + (y + 1) * ch - 1], fill=col(bg[y][0]))
                od.rectangle([out.width - m, m + y * ch, out.width - 1, m + (y + 1) * ch - 1], fill=col(bg[y][-1]))
            for x in range(self.w):  # top and bottom borders take the first and last rows
                od.rectangle([m + x * cw, 0, m + (x + 1) * cw - 1, m - 1], fill=col(bg[0][x]))
                od.rectangle([m + x * cw, out.height - m, m + (x + 1) * cw - 1, out.height - 1], fill=col(bg[-1][x]))
            for cx_, cy_ in ((0, 0), (1, 0), (0, 1), (1, 1)):
                c = col(bg[-1 if cy_ else 0][-1 if cx_ else 0])
                x0, y0 = (out.width - m if cx_ else 0), (out.height - m if cy_ else 0)
                od.rectangle([x0, y0, x0 + m - 1, y0 + m - 1], fill=c)
            out.paste(img, (m, m))
            img = out
        img.save(path)
        return path
