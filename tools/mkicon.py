#!/usr/bin/env python3
"""Turn pixel art into a Phoenix OS desktop icon.

8x6 pixels makes a normal icon (4x2 characters); 12x9 makes a big-screen icon
(6x3 characters, saved as iconBig). Each character cell is 2 pixels wide and 3
tall, and can only hold two colours (that's how CC's teletext block characters
work). Colours are CC hex digits (0 white ... f black); '_' means "show the
desktop through here".

    python3 tools/mkicon.py < art.txt      # rows of pixel art, all the same width
"""
import sys


def convert(rows):
    h, w = len(rows), len(rows[0])
    assert all(len(r) == w for r in rows) and w % 2 == 0 and h % 3 == 0, "width must be a multiple of 2, height of 3"
    out = []
    for cy in range(h // 3):
        text, fg, bg = "", "", ""
        for cx in range(w // 2):
            px = [rows[cy * 3 + y][cx * 2 + x] for y in range(3) for x in range(2)]
            colours = sorted(set(px))
            assert len(colours) <= 2, f"cell {cx},{cy} has more than two colours: {colours}"
            b = px[5]
            f = next((c for c in colours if c != b), b)
            code = 128 + sum(1 << i for i in range(5) if px[i] != b)
            text += "\\%d" % code
            fg += f
            bg += b
        out.append('{ "%s", "%s", "%s" }' % (text, fg, bg))
    key = "iconBig" if w > 8 else "icon"
    return key + " = { " + ", ".join(out) + " },"


if __name__ == "__main__":
    print(convert([line.rstrip("\n") for line in sys.stdin if line.strip()]))
