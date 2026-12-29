#!/usr/bin/env python3
"""Puts the sword and ink from the app's icon into the home page's scenes, dusk.svg and night.svg.

Run it after changing the sword in scripts/icon.py, then run render.mjs to turn the drawings into pictures.
It replaces only the definitions marked "sword-defs" and the group "sword". Everything else in the scenes is drawn by hand.
"""
import math
import re
import sys
from pathlib import Path

here = Path(__file__).parent
sys.path.insert(0, str(here.parent.parent / "scripts"))
sys.dont_write_bytecode = True
from icon import BLADE, GRIP, GUARD, LEFT, POMMEL, RIGHT, SHINE, SLIT, THEMES, gradient  # noqa: E402

NIB = (262, 434)  # where the nib touches the ground; styles.css counts on it
SWORD = f"translate({NIB[0]} {NIB[1]}) rotate(21) scale(.385)"
HILT = GUARD + GRIP + POMMEL
SHADOWS = {"dusk": "#1a0f3a", "night": "#04081f"}


def ink():
    """The swoop of ink: narrow at the nib, and running off behind the trees on the right."""
    nodes = [(261, 431), (212, 444), (206, 482), (290, 484), (420, 487), (500, 436), (640, 430), (770, 424), (860, 450), (1070, 466)]
    points, start = [], nodes[0]
    for i in range(1, len(nodes), 3):
        a, b, c = nodes[i:i + 3]
        for k in range(26):
            t = k / 26
            u = 1 - t
            points.append(tuple(u**3 * start[j] + 3 * u * u * t * a[j] + 3 * u * t * t * b[j] + t**3 * c[j] for j in (0, 1)))
        start = c
    points.append(start)
    one, two = [], []
    for i, (x, y) in enumerate(points):
        a, b = points[max(0, i - 1)], points[min(len(points) - 1, i + 1)]
        s = min(1, i / (len(points) - 1) / .34)
        r = (7 + 45 * s * s * (3 - 2 * s)) / 2 / math.dist(a, b)
        one.append((x - (b[1] - a[1]) * r, y + (b[0] - a[0]) * r))
        two.append((x + (b[1] - a[1]) * r, y - (b[0] - a[0]) * r))
    return "M" + "L".join(f"{x:.1f} {y:.1f}" for x, y in one + two[::-1]) + "Z"


def draw(scene):
    t = THEMES["night" if scene == "night" else "day"]
    dark, glow, (light, shade, crest), path = SHADOWS[scene], t["glow"], t["bevel"], ink()
    blur = lambda name, size: f'<filter id="new-{name}" x="-60%" y="-60%" width="220%" height="220%"><feGaussianBlur stdDeviation="{size}"/></filter>'
    defs = [
        gradient("new-hilt", t["hilt"], 1, .3), gradient("new-ink", [(0, "#19e8ff"), (.45, "#18b2ff"), (1, "#2467ff")], 1, 0),
        gradient("new-body", [(0, t["tint"], t["frost"][0]), (.5, t["tint"], t["frost"][1]), (1, "#ffffff", t["frost"][2])]),
        gradient("new-bevel", [(0, t["shade"], round(shade * 1.25, 3)), (1, t["shade"], round(shade * .8, 3))]),
        f'<linearGradient id="new-crest" gradientUnits="userSpaceOnUse" x1="0" y1="-740" x2="0" y2="-354"><stop offset=".8" stop-color="#fff" stop-opacity="{crest}"/><stop offset="1" stop-color="#fff" stop-opacity="0"/></linearGradient>',
        blur("shadow", 14), blur("fine", 2.5), blur("soft", 12),
        '<filter id="new-frost" filterUnits="userSpaceOnUse" x="100" y="24" width="420" height="440"><feGaussianBlur stdDeviation="9"/></filter>',
        f'<clipPath id="new-blade"><path d="{BLADE}"/></clipPath><clipPath id="new-blade-world"><path d="{BLADE}" transform="{SWORD}"/></clipPath>',
        f'<clipPath id="new-hilt-shape"><path d="{HILT}"/></clipPath><clipPath id="new-ink-shape"><path d="{path}"/></clipPath>',
    ]
    halo = f'''<ellipse cx="{NIB[0]}" cy="{NIB[1]}" rx="90" ry="26" fill="#45d4ff" opacity=".6" filter="url(#new-shadow)"/>
<path transform="{SWORD}" d="{BLADE}" fill="{glow}" stroke="{glow}" stroke-width="60" filter="url(#new-shadow)"/>''' if glow else ""
    return "".join(defs), f'''
<path d="{path}" fill="{glow or dark}" opacity="{.8 if glow else .5}" transform="translate(0 {0 if glow else 9})" filter="url(#new-shadow)"/>
<path d="{path}" fill="url(#new-ink)"/><g clip-path="url(#new-ink-shape)" fill="none"><path d="{path}" stroke="#0a3fc0" stroke-opacity=".38" stroke-width="18" filter="url(#new-fine)"/><path d="{path}" fill="#fff" fill-opacity=".34" transform="translate(0 -28)" filter="url(#new-fine)"/><path d="{path}" stroke="#fff" stroke-width="5" stroke-opacity=".92"/></g>
<path transform="{SWORD}" d="{BLADE}{HILT}" fill="{dark}" stroke="{dark}" stroke-width="30" opacity=".5" filter="url(#new-shadow)"/>
{halo}
<g clip-path="url(#new-blade-world)"><g filter="url(#new-frost)"><use href="#behind" transform="translate(310 304) rotate(-10) scale(.9 -.9) translate(-160 -269)"/></g></g>
<g transform="{SWORD}"><g clip-path="url(#new-blade)"><path d="{BLADE}" fill="url(#new-body)"/><path d="{LEFT}" fill="#fff" opacity="{light}"/><path d="{RIGHT}" fill="url(#new-bevel)"/><path d="M-3 -740H3V-354H-3Z" fill="url(#new-crest)"/>
<path d="{BLADE}" fill="none" stroke="#fff" stroke-width="60" stroke-opacity=".7" filter="url(#new-soft)"/><path d="{BLADE}" fill="none" stroke="#fff" stroke-width="22"/></g>
<g fill="{dark}"><circle cy="-318" r="36"/><path d="{SLIT}"/></g>
<path d="{HILT}" fill="{dark}" stroke="{dark}" stroke-width="10" opacity=".55"/><path d="{GRIP}" fill="url(#new-hilt)"/><path d="{POMMEL}" fill="url(#new-hilt)"/><path d="{GUARD}" fill="url(#new-hilt)"/>
<g clip-path="url(#new-hilt-shape)" fill="none"><path d="{HILT}" stroke="#8a3a08" stroke-opacity=".45" stroke-width="30" filter="url(#new-fine)"/><path d="{HILT}" stroke="#fff3cf" stroke-width="10" stroke-opacity=".9"/></g>
<path d="{SHINE}" fill="none" stroke="#fff" stroke-opacity=".9" stroke-width="10" stroke-linecap="round"/></g>
'''


if __name__ == "__main__":
    for scene in SHADOWS:
        file = here / f"{scene}.svg"
        svg = file.read_text()
        for name, part in zip(("sword-defs", "sword"), draw(scene)):
            svg, found = re.subn(f"(<!-- {name} -->).*?(<!-- /{name} -->)", lambda m: m[1] + part + m[2], svg, flags=re.S)
            if found != 1:
                raise SystemExit(f"{file.name}: expected one part marked {name}, found {found}.")
        file.write_text(svg)
