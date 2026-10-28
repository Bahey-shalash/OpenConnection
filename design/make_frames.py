#!/usr/bin/env python3
"""Draws the OpenConnection redesign as SVG frames (design/figma/*.svg) for pasting into Figma.

Dark appearance, macOS 26 window chrome, Inter as the stand-in for SF Pro (Figma has Inter built in). The tokens match
DESIGN.md. Run: python3 -I design/make_frames.py
"""
import math, os, sys
from xml.sax.saxutils import escape

OUT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "figma")
F = "Inter"
C = dict(win="#1E1E20", side="#262629", pane="#222225", card="#2C2C30", card2="#333338", sep="#3A3A3F", text="#F2F2F7",
         sub="#A1A1A6", ter="#6E6E73", accent="#0A84FF", green="#30D158", red="#FF453A", orange="#FF9F0A",
         sent="#B98AFF", recv="#66A8FF", ocean="#132744", land="#2E4A3C", land2="#39563F", glass="#2A2D33")

class S:
    def __init__(self, w, h, name):
        self.w, self.h, self.name, self.parts = w, h, name, []
    def add(self, s): self.parts.append(s); return self
    def rect(self, x, y, w, h, fill, r=0, stroke=None, sw=1, op=1, name=None):
        a = f' stroke="{stroke}" stroke-width="{sw}"' if stroke else ""
        n = f' id="{escape(name)}"' if name else ""
        return self.add(f'<rect{n} x="{x}" y="{y}" width="{w}" height="{h}" rx="{r}" fill="{fill}" fill-opacity="{op}"{a}/>')
    def text(self, x, y, s, size=13, weight=400, fill=None, anchor="start", family=F, op=1):
        return self.add(f'<text x="{x}" y="{y}" font-family="{family}" font-size="{size}" font-weight="{weight}" fill="{fill or C["text"]}" '
                        f'fill-opacity="{op}" text-anchor="{anchor}">{escape(s)}</text>')
    def line(self, x1, y1, x2, y2, stroke=None, sw=1, dash=None, op=1):
        d = f' stroke-dasharray="{dash}"' if dash else ""
        return self.add(f'<line x1="{x1}" y1="{y1}" x2="{x2}" y2="{y2}" stroke="{stroke or C["sep"]}" stroke-width="{sw}" stroke-opacity="{op}"{d}/>')
    def circle(self, cx, cy, r, fill, stroke=None, sw=1, op=1):
        a = f' stroke="{stroke}" stroke-width="{sw}"' if stroke else ""
        return self.add(f'<circle cx="{cx}" cy="{cy}" r="{r}" fill="{fill}" fill-opacity="{op}"{a}/>')
    def path(self, d, stroke=None, sw=1, fill="none", op=1, dash=None, cap="round"):
        a = f' stroke="{stroke}" stroke-width="{sw}" stroke-linecap="{cap}" stroke-opacity="{op}"' if stroke else ""
        dd = f' stroke-dasharray="{dash}"' if dash else ""
        return self.add(f'<path d="{d}" fill="{fill}"{a}{dd}/>')
    def group(self, name): return self.add(f'<g id="{escape(name)}">')
    def end(self): return self.add("</g>")
    def save(self):
        os.makedirs(OUT, exist_ok=True)
        body = "\n".join(self.parts)
        svg = f'<svg xmlns="http://www.w3.org/2000/svg" width="{self.w}" height="{self.h}" viewBox="0 0 {self.w} {self.h}">\n{body}\n</svg>\n'
        # ASCII only, with XML character references: the clipboard then carries the symbols intact whatever its encoding.
        svg = svg.encode("ascii", "xmlcharrefreplace").decode("ascii")
        with open(os.path.join(OUT, self.name + ".svg"), "w") as f: f.write(svg)
        return svg

# ---------- shared pieces ----------

def window(s, x, y, w, h, title=None):
    s.rect(x, y, w, h, C["win"], r=14, stroke="#000000", sw=1, name="Window")
    for i, col in enumerate(["#FF5F57", "#FEBC2E", "#28C840"]): s.circle(x + 20 + i * 20, y + 26, 6, col)
    if title: s.text(x + w / 2, y + 31, title, 13, 600, anchor="middle")

def chip(s, x, y, allowed=None):
    """The ✕/✓ verdict chip: the signature control of every row."""
    s.rect(x, y, 44, 20, C["card2"], r=6, stroke=C["sep"])
    if allowed is False: s.rect(x, y, 22, 20, C["red"], r=6)
    if allowed is True: s.rect(x + 22, y, 22, 20, C["green"], r=6)
    s.path(f"M{x+7} {y+6} L{x+15} {y+14} M{x+15} {y+6} L{x+7} {y+14}", stroke="#FFFFFF" if allowed is False else C["sub"], sw=1.8)
    s.path(f"M{x+28} {y+10} L{x+32} {y+14} L{x+38} {y+6}", stroke="#FFFFFF" if allowed is True else C["sub"], sw=1.8)

def spark(s, x, y, values, w=48, h=16):
    s.rect(x, y, w, h, "#FFFFFF", r=3, op=0.06)
    n = len(values); bw = w / n; mid = y + h / 2
    for i, (up, down) in enumerate(values):
        if up: s.rect(round(x + i * bw + 0.5, 1), round(mid - up * (h / 2 - 1), 1), round(bw - 1, 1), round(up * (h / 2 - 1), 1), C["sent"], r=0.5)
        if down: s.rect(round(x + i * bw + 0.5, 1), mid, round(bw - 1, 1), round(down * (h / 2 - 1), 1), C["recv"], r=0.5)

def appicon(s, x, y, size, color, glyph):
    s.rect(x, y, size, size, color, r=size * 0.23)
    s.text(x + size / 2, y + size * 0.68, glyph, size * 0.55, 700, "#FFFFFF", "middle")

def toggle(s, x, y, on=True):
    s.rect(x, y, 38, 22, C["green"] if on else "#48484D", r=11)
    s.circle(x + (27 if on else 11), y + 11, 9, "#FFFFFF")

def capsule(s, x, y, w, label, value, color, arrow):
    s.rect(x, y, w, 32, color, r=9, op=0.8)
    s.text(x + 12, y + 21, arrow + "  " + label, 13, 600, "#FFFFFF")
    s.text(x + w - 12, y + 21, value, 13, 700, "#FFFFFF", "end")

def section_bar(s, x, y, w, title):
    s.rect(x, y, w, 26, "#FFFFFF", r=7, op=0.06)
    s.path(f"M{x+12} {y+10} L{x+16} {y+15} L{x+20} {y+10}", stroke=C["sub"], sw=1.5)
    s.text(x + 28, y + 17, title, 12, 600, C["sub"])

def fact(s, x, y, label, value, w=300):
    s.text(x + 88, y, label + ":", 11, 400, C["sub"], "end")
    s.text(x + 96, y, value, 11, 500, C["text"])

def toolbar(s, x, y, w, title):
    """Global state in the toolbar of every section: filter, mode, profile, Block All, search."""
    s.text(x + 300, y + 31, title, 15, 700)
    tx = x + 470
    s.rect(tx, y + 14, 132, 26, C["card"], r=13, stroke=C["sep"])
    s.circle(tx + 16, y + 27, 5, C["green"]); s.text(tx + 28, y + 31, "Protected", 12, 600)
    toggle(s, tx + 90, y + 16)
    sx = tx + 146
    s.rect(sx, y + 14, 186, 26, C["card"], r=8, stroke=C["sep"])
    for i, (lab, on) in enumerate([("Ask", False), ("Allow", True), ("Block", False)]):
        if on: s.rect(sx + 2 + i * 61, y + 16, 60, 22, "#55555B", r=6)
        s.text(sx + 32 + i * 61, y + 31, lab, 12, 600 if on else 500, C["text"] if on else C["sub"], "middle")
    s.text(sx + 93, y + 54, "for connections no rule covers", 10, 400, C["ter"], "middle")
    px = sx + 200
    s.rect(px, y + 14, 120, 26, C["card"], r=8, stroke=C["sep"]); s.text(px + 12, y + 31, "Profile: Home", 12, 500)
    s.path(f"M{px+104} {y+24} L{px+108} {y+29} L{px+112} {y+24}", stroke=C["sub"], sw=1.5)
    bx = x + w - 330
    s.rect(bx, y + 14, 108, 26, "#3A1E1E", r=8, stroke="#6B2A2A"); s.text(bx + 54, y + 31, "⏻  Block All", 12, 600, C["red"], "middle")
    s.rect(x + w - 206, y + 14, 190, 26, C["card"], r=8, stroke=C["sep"]); s.text(x + w - 184, y + 31, "⌕  Search programs, servers", 12, 400, C["ter"])

def sidebar(s, x, y, h, selected):
    s.rect(x, y, 240, h, C["side"], r=0, name="Sidebar")
    s.line(x + 240, y, x + 240, y + h)
    groups = [("Monitor", [("◉", "Activity", ""), ("⌖", "Destinations", "1 284")]),
              ("Protection", [("☰", "Rules", "128"), ("⊘", "Blocklists", "7 on"), ("◎", "DNS", "Encrypted")]),
              ("Setup", [("◫", "Profiles", "2"), ("●", "Status", "All running")])]
    cy = y + 20
    for title, items in groups:
        s.text(x + 18, cy + 12, title, 11, 700, C["ter"]); cy += 26
        for glyph, name, badge in items:
            if name == selected: s.rect(x + 10, cy - 2, 220, 30, C["accent"], r=7, op=0.9)
            gcol = C["green"] if name == "Status" else ("#FFFFFF" if name == selected else C["accent"])
            s.text(x + 30, cy + 18, glyph, 13, 600, gcol, "middle")
            s.text(x + 46, cy + 18, name, 13, 500)
            if badge: s.text(x + 218, cy + 18, badge, 11, 400, "#FFFFFF" if name == selected else C["ter"], "end")
            cy += 32
        cy += 12
    s.text(x + 18, y + h - 20, "OpenConnection 0.1 · filter, DNS proxy, service running", 10, 400, C["ter"])

# ---------- 1. Activity ----------

def activity():
    W, H = 1440, 900
    s = S(W, H, "01-Activity")
    window(s, 0, 0, W, H)
    toolbar(s, 0, 0, W, "Activity")
    s.line(0, 64, W, 64)
    sidebar(s, 0, 64, H - 64, "Activity")
    # list pane
    lx, lw = 241, 380
    s.rect(lx, 64, lw, H - 64, C["pane"])
    for i, (lab, on) in enumerate([("All", True), ("Allowed", False), ("Denied 3", False), ("Incoming", False)]):
        cx = lx + 14 + [0, 46, 126, 214][i]
        s.rect(cx, 78, [40, 72, 80, 76][i], 24, C["accent"] if on else C["card"], r=12, op=0.9 if on else 1)
        s.text(cx + [20, 36, 40, 38][i], 94, lab, 12, 600 if on else 500, "#FFFFFF" if on else C["sub"], "middle")
    s.text(lx + lw - 14, 94, "Last hour ▾", 12, 500, C["sub"], "end")
    rows = [(0, "VSCodium", "#2F7BD8", "V", "86", [(0, .2), (.3, .5), (.1, .2), (.6, .8), (.2, .3), (0, .1), (.4, .7), (.2, .2), (.1, .5), (.5, .9), (.3, .4), (.2, .6)], True, True),
            (1, "VSCodium via ssh", "#2F7BD8", "V", "12", [(0, 0), (0, 0), (.1, .1), (.3, .2), (0, 0), (0, 0), (.2, .1), (0, 0), (0, 0), (.1, .1), (0, 0), (.2, .3)], True, True),
            (2, "example.edu", None, "◍", "12", [(0, 0), (0, 0), (.1, .1), (.3, .2), (0, 0), (0, 0), (.2, .1), (0, 0), (0, 0), (.1, .1), (0, 0), (.2, .3)], True, False),
            (3, "vcs.example.edu", None, "▤", "12", [(0, 0), (0, 0), (.1, .1), (.3, .2), (0, 0), (0, 0), (.2, .1), (0, 0), (0, 0), (.1, .1), (0, 0), (.2, .3)], True, False),
            (1, "open-vsx.org", None, "◍", "41", [(.1, .3), (.2, .6), (0, .1), (.4, .7), (.1, .2), (0, 0), (.2, .5), (.1, .1), (0, .3), (.3, .6), (.1, .2), (0, .4)], True, False),
            (0, "Safari", "#1E88E5", "S", "312", [(.4, .9), (.6, 1), (.3, .7), (.5, .9), (.7, 1), (.4, .8), (.2, .6), (.5, .9), (.3, .7), (.6, 1), (.4, .8), (.5, .9)], True, False),
            (0, "Brave Browser", "#F2542D", "B", "204", [(.2, .6), (.3, .7), (.5, .8), (.1, .4), (.4, .7), (.2, .5), (.3, .6), (.4, .8), (.2, .4), (.1, .3), (.3, .6), (.2, .5)], True, False),
            (0, "Microsoft AutoUpdate", "#3A7BD5", "M", "9", [(0, 0), (.1, 0), (0, 0), (0, 0), (.1, .1), (0, 0), (0, 0), (0, 0), (.1, 0), (0, 0), (0, 0), (0, 0)], False, False),
            (0, "macOS", "#8E8E93", "", "1 044", [(.1, .2), (.2, .3), (.1, .1), (.2, .2), (.1, .3), (.2, .2), (.1, .1), (.3, .4), (.1, .2), (.2, .3), (.1, .1), (.2, .2)], True, False),
            (0, "Messages", "#34C759", "M", "18", [(0, .1), (.1, .1), (0, 0), (0, .2), (0, 0), (.1, .1), (0, 0), (0, .1), (0, 0), (.1, .1), (0, 0), (0, .1)], True, False)]
    ry = 118
    for depth, name, col, glyph, count, act, allowed, sel in rows:
        if sel: s.rect(lx + 6, ry - 4, lw - 12, 28, C["accent"], r=6, op=0.25)
        ix = lx + 14 + depth * 16
        s.path(f"M{ix} {ry+6} L{ix+4} {ry+10} L{ix} {ry+14}" if depth < 3 and name not in ("open-vsx.org",) else "", stroke=C["sub"], sw=1.4) if depth < 2 or name == "example.edu" else None
        if col: appicon(s, ix + 12, ry, 20, col, glyph)
        else: s.text(ix + 22, ry + 15, glyph, 13, 600, C["recv"], "middle")
        s.text(ix + 40, ry + 15, name, 13 if depth == 0 else 12.5, 600 if depth == 0 else 400)
        s.text(lx + lw - 124, ry + 15, count, 11, 400, C["ter"], "end")
        spark(s, lx + lw - 116, ry + 2, act)
        chip(s, lx + lw - 60, ry, allowed)
        ry += 30
    s.line(lx, H - 30, lx + lw, H - 30)
    s.text(lx + 14, H - 11, "1 284 connections · 6 programs denied today", 11, 400, C["ter"])
    # map
    mx, mw = lx + lw + 1, W - (lx + lw + 1)
    s.rect(mx, 65, mw, H - 65, C["ocean"])
    s.path(f"M{mx+40} 160 C{mx+160} 120 {mx+300} 140 {mx+380} 210 S{mx+520} 300 {mx+470} 420 S{mx+300} 520 {mx+260} 640 S{mx+120} 760 {mx+60} 820 L{mx} 820 L{mx} 180 Z", fill=C["land"])
    s.path(f"M{mx+420} 150 C{mx+520} 110 {mx+640} 120 {mx+700} 170 S{mx+760} 260 {mx+690} 300 S{mx+560} 280 {mx+500} 240 Z", fill=C["land2"])
    s.path(f"M{mx+330} 480 C{mx+420} 450 {mx+520} 470 {mx+560} 560 S{mx+540} 720 {mx+470} 760 S{mx+360} 700 {mx+340} 600 Z", fill=C["land"])
    for yy in (230, 560): s.line(mx, yy, mx + mw, yy, "#FFFFFF", 1, "3 5", 0.25)
    me = (mx + 300, 330)
    places = [((mx + 360, 300), True, True, "Lausanne"), ((mx + 470, 210), False, True, "Frankfurt"), ((mx + 520, 250), False, False, ""),
              ((mx + 600, 190), False, False, "Stockholm"), ((mx + 120, 380), False, False, "Dublin"), ((mx + 250, 470), False, False, "")]
    for (px, py), strong, ok, label in places:
        cxm, cym = (me[0] + px) / 2, min(me[1], py) - 60
        if strong:
            s.path(f"M{me[0]} {me[1]} Q{cxm} {cym} {px} {py}", stroke="#000000", sw=6, op=0.35)
            s.path(f"M{me[0]} {me[1]} Q{cxm} {cym} {px} {py}", stroke=C["green"], sw=3)
        else:
            s.path(f"M{me[0]} {me[1]} Q{cxm} {cym} {px} {py}", stroke="#C8DCFF", sw=1.4, op=0.5)
    s.path(f"M{me[0]} {me[1]} Q{me[0]-200} {me[1]-140} {mx-10} {me[1]-60}", stroke="#C8DCFF", sw=1.4, op=0.5)
    # denied arc: dashed red, so the verdict is not told by colour alone
    s.path(f"M{me[0]} {me[1]} Q{me[0]+180} {me[1]+40} {mx+620} 420", stroke=C["red"], sw=2.5, dash="6 5")
    s.circle(mx + 620, 420, 9, "#DDDDDD", C["red"], 3); s.path(f"M{mx+616} 416 L{mx+624} 424 M{mx+624} 416 L{mx+616} 424", stroke=C["red"], sw=2)
    for (px, py), strong, ok, label in places:
        s.circle(px, py, 13 if strong else 9, C["accent"] if strong else "#6E87A8", op=0.35)
        s.circle(px, py, 9 if strong else 7, "#DDDDDD", "#FFFFFF" if strong else "#6E87A8", 3)
        if label:
            tw = 8 * len(label) + 18
            s.rect(px - tw / 2, py - 36, tw, 22, "#33507A", r=11, stroke="#FFFFFF", sw=0.5)
            s.text(px, py - 21, label, 12, 600, "#FFFFFF", "middle")
    # My Location and the pills hanging below it
    s.circle(me[0], me[1], 19, "#294066", "#FFFFFF", 2.5); s.text(me[0], me[1] + 5, "⌨", 14, 600, "#FFFFFF", "middle")
    s.rect(me[0] + 26, me[1] - 16, 124, 32, "#000000", r=7, op=0.55)
    s.text(me[0] + 36, me[1] - 2, "My Location", 11, 700, "#FFFFFF"); s.text(me[0] + 36, me[1] + 11, "Lausanne · Location Services", 9.5, 400, "#FFFFFF", op=0.8)
    pills = [("Local Network", "253", True), ("Private Relay", "1", False), ("Unknown Location", "4", False)]
    for i, (name, n, active) in enumerate(pills):
        py = me[1] + 90 + i * 52
        s.line(me[0], me[1] + 19, me[0], py - 13, C["green"] if active else "#C8DCFF", 3 if active else 1.4, None, 1 if active else 0.5)
        tw = 9 * len(name) + 46
        s.rect(me[0] - tw / 2, py - 13, tw, 26, "#33507A", r=13, stroke="#FFFFFF", sw=0.6)
        s.text(me[0] - tw / 2 + 14, py + 5, name, 13, 600, "#FFFFFF"); s.text(me[0] + tw / 2 - 14, py + 5, n, 11, 500, "#FFFFFF", "end", op=0.75)
    # zoom buttons, left of the inspector
    zx = W - 372
    s.rect(zx, H - 150, 36, 72, C["glass"], r=18, op=0.9); s.text(zx + 18, H - 123, "+", 18, 400, anchor="middle"); s.text(zx + 18, H - 89, "−", 18, 400, anchor="middle")
    s.text(mx + 16, H - 14, "Maps  Legal", 11, 600, "#FFFFFF", op=0.8)
    s.text(W - 344, H - 14, "IP Geolocation by DB-IP · CC BY 4.0", 10, 400, "#FFFFFF", "end", op=0.7)
    # floating glass inspector
    ix, iy, iw, ih = W - 330, 76, 318, H - 112
    s.rect(ix, iy, iw, ih, C["glass"], r=16, stroke="#FFFFFF", sw=0.5, op=0.92, name="Inspector (Liquid Glass)")
    appicon(s, ix + 16, iy + 16, 38, "#2F7BD8", "V")
    s.text(ix + 64, iy + 33, "VSCodium via ssh", 16, 700); s.text(ix + 64, iy + 50, "12 connections · 2 servers", 12, 400, C["sub"])
    capsule(s, ix + 16, iy + 70, 138, "sent", "48 KB", C["sent"], "↑"); capsule(s, ix + 164, iy + 70, 138, "received", "1.2 MB", C["recv"], "↓")
    yy = iy + 118
    section_bar(s, ix + 12, yy, iw - 24, "Process"); yy += 42
    for lab, val in [("Path", "/Applications/VSCodium.app"), ("Via", "/usr/bin/ssh"), ("Code ID", "com.vscodium · Team C7…"), ("User", "sam")]:
        fact(s, ix + 12, yy, lab, val); yy += 18
    yy += 8; section_bar(s, ix + 12, yy, iw - 24, "Rules"); yy += 42
    s.circle(ix + 30, yy - 4, 4, C["green"]); s.text(ix + 42, yy, "Allow VSCodium via ssh to example.edu", 12, 500); yy += 22
    s.rect(ix + 24, yy - 12, 70, 24, C["card2"], r=6); s.text(ix + 59, yy + 4, "Allow ▾", 12, 600, anchor="middle")
    s.rect(ix + 102, yy - 12, 70, 24, C["card2"], r=6); s.text(ix + 137, yy + 4, "Deny ▾", 12, 600, anchor="middle")
    s.text(ix + 186, yy + 4, "Show Rules", 12, 500, C["accent"]); yy += 30
    section_bar(s, ix + 12, yy, iw - 24, "Code Signature"); yy += 42
    fact(s, ix + 12, yy, "Signed by", "Developer ID Application: VSCodium"); yy += 18
    fact(s, ix + 12, yy, "Check", "VirusTotal ↗  (opens the browser)"); yy += 26
    section_bar(s, ix + 12, yy, iw - 24, "Traffic"); yy += 36
    for i in range(30):
        up, dn = abs(math.sin(i * 0.7)) * 18, abs(math.cos(i * 0.5)) * 22
        s.rect(ix + 20 + i * 9.4, yy + 26 - up, 6, up, C["sent"], r=2); s.rect(ix + 20 + i * 9.4, yy + 28, 6, dn, C["recv"], r=2)
    yy += 66
    section_bar(s, ix + 12, yy, iw - 24, "Geographic Information"); yy += 40
    s.text(ix + 30, yy, "⌖  Lausanne, Switzerland", 12, 500); s.text(ix + iw - 24, yy, "12", 12, 400, C["sub"], "end")
    return s.save()

# ---------- 2. Rules ----------

def rules():
    W, H = 1440, 900
    s = S(W, H, "02-Rules")
    window(s, 0, 0, W, H); toolbar(s, 0, 0, W, "Rules"); s.line(0, 64, W, 64); sidebar(s, 0, 64, H - 64, "Rules")
    x0 = 241
    scopes = ["All 128", "Allow 96", "Deny 24", "Temporary 3", "Unused 11", "To Review 4"]
    cx = x0 + 18
    for i, lab in enumerate(scopes):
        w = 9 * len(lab) + 22
        s.rect(cx, 80, w, 26, C["accent"] if i == 0 else C["card"], r=13, op=0.9 if i == 0 else 1)
        s.text(cx + w / 2, 97, lab, 12, 600 if i == 0 else 500, "#FFFFFF" if i == 0 else C["sub"], "middle"); cx += w + 8
    s.rect(W - 430 - 150, 80, 136, 26, C["accent"], r=7); s.text(W - 430 - 82, 97, "+  New Rule", 12, 600, "#FFFFFF", "middle")
    cols = [("", 30), ("Program", 230), ("Destination", 250), ("Port", 90), ("Profile", 110), ("Last Used", 120)]
    ty = 122; s.rect(x0, ty, W - x0 - 420, 28, C["pane"])
    xx = x0 + 18
    for name, w in cols: s.text(xx, ty + 19, name, 11, 700, C["sub"]); xx += w
    data = [(True, "VSCodium via ssh", "example.edu", "22", "Any", "just now", True),
            (False, "Any program", "Telemetry · Google (blocklist)", "Any", "Any", "2 min ago", False),
            (True, "Safari", "Any server", "Any", "Any", "now", False),
            (False, "Microsoft AutoUpdate", "*.microsoft.com", "443", "Home", "1 h ago", False),
            (True, "macOS (Apple programs)", "Allowed by setting", "Any", "Any", "now", False),
            (True, "Brave Browser", "Any server", "Any", "Any", "now", False),
            (False, "Zoom", "Any server", "Any", "Work off", "yesterday", False),
            (True, "Messages", "Apple push servers", "5223", "Any", "3 min ago", False),
            (True, "git", "github.com", "443", "Any", "1 h ago", False)]
    ry = ty + 30
    for i, (ok, prog, dest, port, prof, used, sel) in enumerate(data):
        if sel: s.rect(x0 + 6, ry, W - x0 - 432, 32, C["accent"], r=6, op=0.25)
        elif i % 2: s.rect(x0, ry, W - x0 - 420, 32, "#FFFFFF", op=0.025)
        xx = x0 + 18
        s.circle(xx + 8, ry + 16, 7, C["green"] if ok else C["red"])
        s.path(f"M{xx+4} {ry+16} L{xx+7} {ry+19} L{xx+12} {ry+13}" if ok else f"M{xx+5} {ry+13} L{xx+11} {ry+19} M{xx+11} {ry+13} L{xx+5} {ry+19}", stroke="#FFFFFF", sw=1.6)
        xx += 30
        for val, (_, w) in zip([prog, dest, port, prof, used], cols[1:]):
            s.text(xx, ry + 21, val, 13 if val == prog else 12.5, 500 if val == prog else 400, C["text"] if val in (prog, dest) else C["sub"]); xx += w
        ry += 32
    # inspector column (no map here, so an ordinary column)
    ix = W - 420
    s.rect(ix, 65, 420, H - 65, C["pane"]); s.line(ix, 65, ix, H)
    s.text(ix + 20, 100, "Allow VSCodium via ssh", 17, 700); s.text(ix + 20, 120, "to example.edu on port 22 · created from an alert", 12, 400, C["sub"])
    yy = 150
    for lab, val in [("Action", "Allow ▾"), ("Program", "VSCodium  ▾"), ("Via", "ssh  ▾"), ("Server", "Domain  example.edu"), ("Port", "22"), ("Protocol", "TCP ▾"), ("Direction", "Outgoing ▾"), ("Lasts", "Always ▾"), ("Profile", "Any ▾")]:
        s.text(ix + 110, yy + 17, lab + ":", 12, 400, C["sub"], "end")
        s.rect(ix + 120, yy, 270, 26, C["card"], r=6, stroke=C["sep"]); s.text(ix + 132, yy + 17, val, 12, 500); yy += 36
    s.text(ix + 20, yy + 18, "Used 12 times · last just now", 12, 400, C["sub"])
    s.rect(ix + 20, yy + 36, 120, 28, C["card2"], r=7); s.text(ix + 80, yy + 55, "Disable", 12, 600, anchor="middle")
    s.rect(ix + 150, yy + 36, 120, 28, "#3A1E1E", r=7); s.text(ix + 210, yy + 55, "Delete…", 12, 600, C["red"], "middle")
    return s.save()

# ---------- 3. Blocklists and DNS blocking ----------

def blocklists():
    W, H = 1440, 900
    s = S(W, H, "03-Blocklists")
    window(s, 0, 0, W, H); toolbar(s, 0, 0, W, "Blocklists"); s.line(0, 64, W, 64); sidebar(s, 0, 64, H - 64, "Blocklists")
    x0, cw = 281, 1120
    s.rect(x0, 86, cw, 120, C["card"], r=14)
    s.text(x0 + 24, 122, "Telemetry and tracker blocking", 20, 700)
    s.text(x0 + 24, 146, "Names on these lists never resolve on this Mac, for every program (like Pi-hole). Their connections are denied too.", 13, 400, C["sub"])
    toggle(s, x0 + cw - 70, 104)
    for i, (val, lab, col) in enumerate([("641", "blocked today", C["red"]), ("8 912", "DNS lookups", C["text"]), ("7 of 8", "lists on", C["text"]), ("2", "profiles with exceptions", C["text"])]):
        s.text(x0 + 24 + i * 200, 186, val, 18, 700, col); s.text(x0 + 24 + i * 200 + 9 * len(val) + 14, 186, lab, 12, 400, C["sub"])
    # lists
    ly = 228; s.text(x0, ly + 14, "Lists", 15, 700)
    s.rect(x0 + cw - 160, ly, 160, 26, C["card"], r=7, stroke=C["sep"]); s.text(x0 + cw - 80, ly + 17, "+  Add Subscription…", 12, 600, C["accent"], "middle")
    lists = [("Analytics SDKs", "Google Analytics, Firebase, Segment, Mixpanel…", "29", True, "Everywhere"),
             ("Crash Reporting", "Sentry, Crashlytics, Bugsnag…", "8", True, "Everywhere"),
             ("Microsoft Telemetry", "Office and Windows diagnostics", "9", True, "Off in Work"),
             ("Google", "Ads and usage reporting", "14", True, "Everywhere"),
             ("Adobe", "Creative Cloud analytics", "7", True, "Everywhere"),
             ("App Telemetry", "Other apps' analytics endpoints", "21", True, "Everywhere"),
             ("Apple Analytics", "May affect some Apple features", "6", False, "Off"),
             ("HaGeZi · Native Trackers (subscription)", "Updated 2 h ago", "1 204", True, "Everywhere")]
    ry = ly + 40
    for name, detail, n, on, where in lists:
        s.rect(x0, ry, 700, 52, C["card"], r=10)
        s.text(x0 + 46, ry + 22, name, 13, 600, C["text"] if on else C["sub"]); s.text(x0 + 46, ry + 40, detail, 11, 400, C["sub"])
        s.text(x0 + 24, ry + 32, "⊘", 15, 600, C["red"] if on else C["ter"], "middle")
        s.text(x0 + 520, ry + 31, n + " entries", 11, 400, C["sub"], "end")
        s.rect(x0 + 532, ry + 14, 100, 24, C["card2"], r=6); s.text(x0 + 582, ry + 30, where, 11, 500, anchor="middle")
        toggle(s, x0 + 646, ry + 15, on); ry += 58
    # top blocked names
    tx = x0 + 724
    s.rect(tx, ly + 40, cw - 724, 52 * 8 + 6 * 7, C["card"], r=12)
    s.text(tx + 20, ly + 68, "Most blocked today", 15, 700)
    top = [("www.google-analytics.com", "212", "Safari, Brave"), ("app-measurement.com", "133", "Messages"), ("mobile.events.data.microsoft.com", "88", "Microsoft AutoUpdate"),
           ("api.segment.io", "61", "Slack"), ("sentry.io", "40", "VSCodium"), ("browser.events.data.msn.com", "33", "Edge"), ("e.crashlytics.com", "21", "Spotify")]
    yy = ly + 100
    for name, n, who in top:
        s.text(tx + 20, yy, "✋", 12, 600, C["red"]); s.text(tx + 42, yy, name, 12.5, 500); s.text(tx + 42, yy + 16, who, 11, 400, C["sub"])
        s.text(tx + cw - 724 - 90, yy, n + "×", 12, 600, C["sub"], "end")
        s.rect(tx + cw - 724 - 78, yy - 15, 58, 22, C["card2"], r=6); s.text(tx + cw - 724 - 49, yy, "Allow", 11, 600, anchor="middle")
        yy += 44
    return s.save()

# ---------- 4. Menu bar panel ----------

def menubar():
    W, H = 420, 760
    s = S(W, H, "04-MenuBar")
    s.rect(0, 0, W, 28, "#1C1C1E")
    s.text(W - 150, 12, "101 KB/s", 10, 700, C["sent"], "end"); s.text(W - 150, 24, "33.7 KB/s", 10, 700, C["recv"], "end")
    for row, (lit, col) in enumerate([(5, C["sent"]), (3, C["recv"])]):
        for i in range(6): s.rect(W - 144 + i * 5, 5 + row * 10, 3.5, 7.5, col if i < lit else "#FFFFFF", r=1, op=1 if i < lit else 0.28)
    s.text(W - 60, 19, "⌕   ◐", 13, 500, "#FFFFFF")
    x, y, w = 30, 40, 360
    s.rect(x, y, w, 700, "#222225", r=16, stroke="#000000", name="Panel")
    s.rect(x + 12, y + 12, 274, 56, C["card"], r=12)
    s.rect(x + 22, y + 22, 36, 36, C["green"], r=9); s.path(f"M{x+31} {y+40} L{x+37} {y+46} L{x+49} {y+33}", stroke="#FFFFFF", sw=3)
    s.text(x + 68, y + 37, "Unknown connections", 11, 400, C["sub"]); s.text(x + 68, y + 54, "Allow", 14, 700)
    s.rect(x + 296, y + 12, 52, 56, C["card"], r=12); s.rect(x + 304, y + 20, 36, 36, C["accent"], r=9); s.text(x + 322, y + 44, "⛨", 17, 600, "#FFFFFF", "middle")
    s.rect(x + 12, y + 78, 164, 50, C["card"], r=12); s.text(x + 24, y + 98, "Profile", 11, 400, C["sub"]); s.text(x + 24, y + 116, "Home", 13, 700)
    s.rect(x + 184, y + 78, 164, 50, C["card"], r=12); s.text(x + 196, y + 98, "Blocking", 11, 400, C["sub"]); s.text(x + 196, y + 116, "641 today", 13, 700, C["red"])
    cy = y + 138
    s.rect(x + 12, cy, w - 24, 300, C["card"], r=12)
    for i in range(30):
        bx = x + 26 + i * 10.6
        s.rect(bx, cy + 14, 7, 130, "#FFFFFF", r=3.5, op=0.06)
        up, dn = (abs(math.sin(i * 0.9)) * 40 + 4) * (0.3 if i % 5 else 1), (abs(math.cos(i * 0.6)) * 30 + 4) * (0.4 if i % 4 else 1.4)
        s.rect(bx, cy + 79 - up, 7, up, C["sent"], r=3.5); s.rect(bx, cy + 79, 7, dn, C["recv"], r=3.5)
    s.rect(x + 22, cy + 18, 66, 20, C["sent"], r=5, op=0.55); s.text(x + 55, cy + 32, "9.8 MB", 11, 700, "#FFFFFF", "middle")
    s.rect(x + 22, cy + 122, 70, 20, C["recv"], r=5, op=0.55); s.text(x + 57, cy + 136, "14.7 MB", 11, 700, "#FFFFFF", "middle")
    s.text(x + 26, cy + 162, "5 minutes ago", 10, 400, C["ter"]); s.text(x + w - 26, cy + 162, "now", 10, 400, C["ter"], "end")
    s.line(x + 24, cy + 172, x + w - 24, cy + 172)
    apps = [("macOS", "#8E8E93", "", "14.9 MB", .9, .2), ("Claude", "#D97757", "C", "3.1 MB", .25, .1), ("Brave Browser", "#F2542D", "B", "2.1 MB", .15, .05), ("VSCodium via codex", "#2F7BD8", "V", "743 KB", .07, .03)]
    ay = cy + 192
    for name, col, g, val, fr, sf in apps:
        appicon(s, x + 24, ay - 13, 20, col, g); s.text(x + 54, ay + 2, name, 13, 500)
        s.text(x + w - 26, ay - 4, val, 11, 500, C["sub"], "end")
        s.rect(x + w - 136, ay + 3, 110, 5, "#FFFFFF", r=2.5, op=0.12); s.rect(x + w - 136, ay + 3, 110 * fr, 5, C["recv"], r=2.5); s.rect(x + w - 136, ay + 3, 110 * sf, 5, C["sent"], r=2.5)
        ay += 28
    ry = cy + 310
    s.rect(x + 12, ry, w - 24, 46, C["card"], r=12)
    s.rect(x + 24, ry + 11, 28, 24, "#48484D", r=12); s.text(x + 38, ry + 28, "0", 13, 700, anchor="middle")
    s.text(x + 62, ry + 28, "Recently Denied", 14, 700); s.text(x + w - 26, ry + 28, "›", 18, 600, C["sub"], "end")
    gy = ry + 56
    tiles = [("Denied / 24 h", "6 programs", None), ("Sent / Received 24 h", "15 GB ↑  53.8 GB ↓", None), ("DNS lookups", "8 912", None), ("Blocked / 24 h", "641", C["red"])]
    for i, (lab, val, col) in enumerate(tiles):
        tx, ty = x + 12 + (i % 2) * 172, gy + (i // 2) * 74
        s.rect(tx, ty, 164, 66, C["card"], r=12); s.text(tx + 12, ty + 22, lab, 11, 400, C["sub"]); s.text(tx + 12, ty + 48, val, 15 if len(val) < 12 else 12, 700, col or C["text"])
    fy = y + 700 - 22
    s.text(x + 18, fy, "OpenConnection 0.1", 12, 600, C["sub"])
    s.text(x + w - 18, fy, "◫   ◉   ☰   ⚙   ⏻", 14, 500, C["sub"], "end")
    return s.save()

# ---------- 5. Connection alert ----------

def alert():
    W, H = 600, 640
    s = S(W, H, "05-Alert")
    x, y, w, h = 20, 20, 560, 600
    s.rect(x, y, w, h, "#2A2A2D", r=18, stroke="#000000", name="Alert window")
    appicon(s, x + 24, y + 28, 56, "#2F7BD8", "V")
    s.text(x + 96, y + 50, "VSCodium wants to connect to", 15, 500, C["sub"])
    s.text(x + 96, y + 74, "vcs.example.edu on port 22 (SSH)", 19, 700)
    s.text(x + 96, y + 96, "through ssh · Lausanne, Switzerland · first time", 12, 400, C["sub"])
    yy = y + 124
    s.rect(x + 24, yy, w - 48, 128, C["card"], r=12)
    s.text(x + 40, yy + 24, "Who is asking", 12, 700, C["sub"])
    chain = [("VSCodium", "/Applications/VSCodium.app", "Developer ID: VSCodium (C7…)", True), ("ssh", "/usr/bin/ssh", "Apple (part of macOS)", True), ("launchd", "/sbin/launchd", "", None)]
    cy = yy + 48
    for i, (name, path, signer, ok) in enumerate(chain[:2]):
        s.text(x + 44 + i * 18, cy, "└ " if i else "", 12, 400, C["ter"])
        s.text(x + 56 + i * 18, cy, name, 13, 600); s.text(x + 130 + i * 18, cy, path, 11, 400, C["sub"])
        s.text(x + w - 40, cy, ("✓ " if ok else "") + signer, 11, 500, C["green"] if ok else C["sub"], "end"); cy += 26
    s.text(x + 40, cy + 6, "Started by launchd · VirusTotal ↗ (opens the browser, nothing is uploaded)", 11, 400, C["accent"])
    yy += 144
    s.text(x + 24, yy + 16, "Rule", 13, 700)
    for i, (lab, val) in enumerate([("For", "VSCodium via ssh ▾"), ("To", "Domain  example.edu ▾"), ("Port", "22 ▾"), ("Lasts", "Always ▾")]):
        rx, ry = x + 24 + (i % 2) * 262, yy + 30 + (i // 2) * 44
        s.text(rx, ry + 17, lab, 12, 400, C["sub"]); s.rect(rx + 44, ry, 206, 28, C["card"], r=7, stroke=C["sep"]); s.text(rx + 56, ry + 19, val, 12, 500)
    yy += 130
    s.rect(x + 24, yy, w - 48, 44, "#1F2A3A", r=10)
    s.text(x + 40, yy + 27, "ⓘ  example.edu is a university. Other programs connected to it 48 times today.", 12, 400, C["recv"])
    by = y + h - 64
    s.text(x + 24, by + 26, "Answer within 0:52, then: Deny", 11, 400, C["ter"])
    s.rect(x + w - 248, by + 6, 104, 32, C["card2"], r=8); s.text(x + w - 196, by + 27, "Deny", 13, 600, anchor="middle")
    s.rect(x + w - 132, by + 6, 108, 32, C["accent"], r=8); s.text(x + w - 78, by + 27, "Allow", 13, 700, "#FFFFFF", "middle")
    return s.save()

# ---------- 6. Settings ----------

def settings():
    W, H = 760, 620
    s = S(W, H, "06-Settings")
    window(s, 0, 0, W, H, "General")
    tabs = [("⚙", "General"), ("◉", "Monitor"), ("🔔", "Alerts"), ("◎", "DNS"), ("⛨", "Security"), ("⋯", "Advanced")]
    for i, (g, name) in enumerate(tabs):
        tx = 110 + i * 92
        if i == 0: s.rect(tx - 34, 48, 76, 54, "#FFFFFF", r=9, op=0.1)
        s.text(tx + 4, 74, g, 18, 500, C["accent"] if i == 0 else C["sub"], "middle"); s.text(tx + 4, 94, name, 11, 500, C["text"] if i == 0 else C["sub"], "middle")
    s.line(0, 112, W, 112)
    groups = [("Protection", [("Allow Apple programs automatically", "Programs signed by Apple connect without asking. Deny rules still apply.", True),
                               ("Allow apps installed before OpenConnection", "Adds an allow rule for each signed app in Applications. Done once.", None),
                               ("Block All Traffic", "Every connection is denied until you turn this off. Loopback still works.", False)]),
              ("Startup", [("Open at login", "Runs in the menu bar. The main window opens only when you ask.", True)]),
              ("Menu bar", [("Show", "Traffic rates with meters  ▾", None)]),
              ("Destinations", [("Record every place contacted", "~/Library/Application Support/OpenConnection/destinations.csv", True)])]
    yy = 132
    for title, rows in groups:
        s.text(40, yy + 14, title, 13, 700); yy += 24
        s.rect(40, yy, W - 80, len(rows) * 58, C["card"], r=10)
        for i, (lab, detail, on) in enumerate(rows):
            ry = yy + i * 58
            if i: s.line(56, ry, W - 56, ry)
            s.text(56, ry + 25, lab, 13, 500); s.text(56, ry + 43, detail, 11, 400, C["sub"])
            if on is not None: toggle(s, W - 100, ry + 18, on)
            elif lab.startswith("Allow apps"): s.rect(W - 160, ry + 16, 104, 26, C["card2"], r=7); s.text(W - 108, ry + 33, "Review…", 12, 600, anchor="middle")
        yy += len(rows) * 58 + 18
    return s.save()

if __name__ == "__main__":
    for make in (activity, rules, blocklists, menubar, alert, settings): make()
    print("\n".join(sorted(os.listdir(OUT))))
