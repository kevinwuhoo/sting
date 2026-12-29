#!/usr/bin/env python3
"""Draws the app's icon, by day and by night. scripts/make-icon.sh runs it and explains the rest.

It writes Resources/Sting.icon, which is the icon in Apple's format: the sky is a gradient, and the ridges and the sword
are pictures, each with a night version. It also draws the whole icon for the website, into the folder given as argument.
Needs Google Chrome, which renders the drawings.
"""
import json
import math
import subprocess
import sys
import tempfile
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

CHROME = "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
ICON = Path(__file__).parent.parent / "Resources/Sting.icon"

THEMES = {
    "day": dict(
        sky=("#e2456a", "#ff9a5c"), ridges=[("#ff8a4e", "#e8503f"), ("#e84a4c", "#b32a54"), ("#b02c62", "#661a54")], ridge_edge=.8,
        hilt=[(0, "#fff0b0"), (.45, "#ffc34a"), (1, "#e07f14")], dark="#4a0f3a", glow=None, rim="#fff",
        # Silver: hardly see-through and with a cool shade, or the warm sky turns the blade pink.
        tint="#f1f4fb", frost=(.88, .89, .96), shade="#7c8cba", bevel=(.30, .36, .75)),
    "night": dict(
        sky=("#1b0a26", "#5a1c48"), ridges=[("#a03a62", "#642049"), ("#7c2a56", "#42153c"), ("#5a1f4c", "#220a26")], ridge_edge=.45,
        hilt=[(0, "#ffe3b0"), (.45, "#f59a3c"), (1, "#a8480c")], dark="#0e0414", glow="#22a8ff", rim="#eaf8ff",
        tint="#9fdcff", frost=(.62, .66, .90), shade="#2f7fd0", bevel=(.22, .30, .65)),
}

RIDGES = [
    "M-40 480C170 290 310 320 460 440S800 560 1064 310V1064H-40Z",
    "M-40 650C190 505 350 640 560 600S880 500 1064 560V1064H-40Z",
    "M-40 790C240 700 520 800 1064 680V1064H-40Z",
]


def ribbon(curve, width, nodes):
    """A closed path around a curve, `width(0...1)` wide, with round ends."""
    points, start = [], curve[0]
    for i in range(1, len(curve), 3):
        a, b, c = curve[i:i + 3]
        for k in range(60):
            t = k / 60
            u = 1 - t
            points.append(tuple(u**3 * start[j] + 3 * u * u * t * a[j] + 3 * u * t * t * b[j] + t**3 * c[j] for j in (0, 1)))
        start = c
    points.append(start)
    length = [0]
    for a, b in zip(points, points[1:]):
        length.append(length[-1] + math.dist(a, b))
    one, two = [], []
    for k in range(nodes + 1):
        t = k / nodes
        i = min(range(len(points)), key=lambda j: abs(length[j] - t * length[-1]))
        a, b, (x, y) = points[max(0, i - 1)], points[min(len(points) - 1, i + 1)], points[i]
        d, r = math.dist(a, b), width(t) / 2
        nx, ny = -(b[1] - a[1]) / d * r, (b[0] - a[0]) / d * r
        one.append((x + nx, y + ny))
        two.append((x - nx, y - ny))

    def smooth(q):
        out = ""
        for i in range(len(q) - 1):
            a, b, c, e = q[max(0, i - 1)], q[i], q[i + 1], q[min(len(q) - 1, i + 2)]
            out += "C%.0f %.0f %.0f %.0f %.0f %.0f" % (b[0] + (c[0] - a[0]) / 6, b[1] + (c[1] - a[1]) / 6, c[0] - (e[0] - b[0]) / 6, c[1] - (e[1] - b[1]) / 6, *c)
        return out

    two.reverse()
    end, begin = width(1) / 2, width(0) / 2
    return ("M%.0f %.0f" % one[0] + smooth(one) + "A%.0f %.0f 0 0 0 %.0f %.0f" % (end, end, *two[0])
            + smooth(two) + "A%.0f %.0f 0 0 0 %.0f %.0fZ" % (begin, begin, *one[0]))


# The sword. Its nib is at 0, 0 and it points down. docs/art/sword.py puts the same one into the website's scenes.
BLADE = "M0 0C-32 -112 -138 -200 -146 -318C-151 -410 -80 -560 -64 -740H64C80 -560 151 -410 146 -318C138 -200 32 -112 0 0Z"
RIGHT = "M0 0V-740H64C80 -560 151 -410 146 -318C138 -200 32 -112 0 0Z"
LEFT = "M0 0V-740H-64C-80 -560 -151 -410 -146 -318C-138 -200 -32 -112 0 0Z"
GUARD = ribbon([(-168, -668), (-120, -738), (-60, -762), (0, -762), (60, -762), (120, -738), (168, -668)], lambda t: 64, 6)
GRIP = "M-40 -775H40L46 -955H-46Z"
POMMEL = "M-34 -1014H34A33 33 0 0 1 34 -948H-34A33 33 0 0 1 -34 -1014Z"
SLIT = "M-9 -318H9L4 -70H-4Z"
SHINE = "M-140 -700C-104 -746 -55 -772 0 -772C44 -772 84 -757 116 -728M-18 -812L-22 -930M-24 -994H22"
SWORD = "translate(170 814) rotate(45) scale(.94)"
# The ink runs off the right edge.
INK = ribbon([(172, 818), (100, 858), (104, 932), (236, 932), (420, 932), (560, 775), (760, 752), (870, 740), (960, 756), (1220, 820)],
             lambda t: 16 + 96 * (lambda x: x * x * (3 - 2 * x))(min(1, t / .24)), 30)


def gradient(name, stops, x2=0, y2=1, extra=""):
    inner = "".join(f'<stop offset="{s[0]}" stop-color="{s[1]}"' + (f' stop-opacity="{s[2]}"' if len(s) > 2 else "") + "/>" for s in stops)
    return f'<linearGradient id="{name}" x1="0" y1="0" x2="{x2}" y2="{y2}"{extra}>{inner}</linearGradient>'


def blur(name, size, margin):
    return f'<filter id="{name}" x="-{margin}%" y="-{margin}%" width="{100 + 2 * margin}%" height="{100 + 2 * margin}%"><feGaussianBlur stdDeviation="{size}"/></filter>'


def draw(t, part):
    """The "ridges" or the "sword" alone, for Apple's format, or the "whole" icon in its rounded shape."""
    glow, dark, (light, shade, crest) = t["glow"], t["dark"], t["bevel"]
    defs = [
        gradient("sky", [(0, t["sky"][0]), (1, t["sky"][1])]), gradient("hilt", t["hilt"], 1, .3),
        gradient("ink", [(0, "#19e8ff"), (.5, "#18b2ff"), (1, "#2467ff")], 1, 0),
        gradient("body", [(0, t["tint"], t["frost"][0]), (.5, t["tint"], t["frost"][1]), (1, "#fff", t["frost"][2])]),
        gradient("lip", [(0, "#fff", .34), (.3, "#fff", 0)]), gradient("bevel", [(0, t["shade"], shade * 1.25), (1, t["shade"], shade * .8)]),
        f'<linearGradient id="crest" gradientUnits="userSpaceOnUse" x1="0" y1="-740" x2="0" y2="-354"><stop offset=".8" stop-color="#fff" stop-opacity="{crest}"/><stop offset="1" stop-color="#fff" stop-opacity="0"/></linearGradient>',
        blur("shadow", 20, 40), blur("soft", 12, 30), blur("fine", 3, 30), blur("frost", 30, 20),
        '<clipPath id="tile"><rect width="1024" height="1024" rx="230"/></clipPath>',
        f'<clipPath id="in-blade"><path d="{BLADE}"/></clipPath><clipPath id="in-blade-world"><path d="{BLADE}" transform="{SWORD}"/></clipPath>',
        f'<clipPath id="in-ink"><path d="{INK}"/></clipPath><clipPath id="in-hilt"><path d="{GUARD}{GRIP}{POMMEL}"/></clipPath>',
    ]
    ridges = ""
    for i, (path, (top, bottom)) in enumerate(zip(RIDGES, t["ridges"]), 1):
        defs.append(gradient(f"ridge{i}", [(0, top, .62 + i * .05), (1, bottom, min(.95, .86 + i * .03))]))
        ridges += (f'<path d="{path}" fill="{dark}" opacity=".3" transform="translate(0 -12)" filter="url(#shadow)"/><path d="{path}" fill="url(#ridge{i})"/>'
                   f'<path d="{path}" fill="url(#lip)"/><path d="{path}" fill="none" stroke="#fff" stroke-opacity="{t["ridge_edge"]}" stroke-width="5"/>\n')
    world = f'<g id="world"><rect width="1024" height="1024" fill="url(#sky)"/>\n{ridges}</g>'
    sword = f'''<path d="{INK}" fill="{glow or dark}" opacity="{.85 if glow else .5}" transform="translate(0 {0 if glow else 18})" filter="url(#shadow)"/>
<path d="{INK}" fill="url(#ink)" opacity=".92"/><g clip-path="url(#in-ink)"><path d="{INK}" fill="none" stroke="#0a3fc0" stroke-opacity=".38" stroke-width="40" filter="url(#fine)"/><path d="{INK}" fill="#fff" fill-opacity=".2" transform="translate(0 -62)" filter="url(#fine)"/><path d="{INK}" fill="none" stroke="#fff" stroke-width="12" stroke-opacity=".92"/></g>
<g transform="{SWORD}" filter="url(#shadow)" fill="{dark}" stroke="{dark}" stroke-width="34" stroke-linejoin="round" opacity=".7"><path d="{BLADE}{GUARD}{GRIP}{POMMEL}"/></g>
{f'<path transform="{SWORD}" d="{BLADE}" fill="{glow}" stroke="{glow}" stroke-width="46" stroke-linejoin="round" filter="url(#shadow)"/>' if glow else ''}
<!-- What the frosted blade shows of the world behind it: larger, and upside down as thick glass does. -->
<g clip-path="url(#in-blade-world)"><g filter="url(#frost)"><use href="#world" transform="translate(400 560) rotate(-14) scale(1.2 -1.2) translate(-400 -590)"/></g></g>
<g transform="{SWORD}">
<g clip-path="url(#in-blade)"><path d="{BLADE}" fill="url(#body)"/><path d="{LEFT}" fill="#fff" opacity="{light}"/><path d="{RIGHT}" fill="url(#bevel)"/><path d="M-3 -740H3V-354H-3Z" fill="url(#crest)"/>
<path d="{BLADE}" fill="none" stroke="#fff" stroke-width="60" stroke-opacity=".7" filter="url(#soft)"/><path d="{BLADE}" fill="none" stroke="{t['rim']}" stroke-width="24"/></g>
<path d="{BLADE}" fill="none" stroke="{dark}" stroke-opacity=".5" stroke-width="5"/>
<g fill="{dark}"><circle cy="-318" r="36"/><path d="{SLIT}"/></g>
<path d="{GRIP}{POMMEL}{GUARD}" fill="{dark}" stroke="{dark}" stroke-width="10" stroke-linejoin="round" opacity=".55"/><g fill="url(#hilt)"><path d="{GRIP}"/><path d="{POMMEL}"/><path d="{GUARD}"/></g>
<g clip-path="url(#in-hilt)" fill="none"><path d="{GUARD}{GRIP}{POMMEL}" stroke="#8a3a08" stroke-opacity=".495" stroke-width="30" filter="url(#fine)"/><path d="{GUARD}{GRIP}{POMMEL}" stroke="#fff3cf" stroke-width="9" stroke-opacity=".9"/></g>
<path d="{SHINE}" fill="none" stroke="#fff" stroke-opacity=".9" stroke-width="9" stroke-linecap="round"/></g>'''
    if part == "ridges":
        body = ridges
    elif part == "sword":
        defs.append(world)  # drawn only inside the blade
        body = sword
    else:
        edge = '<rect x="3" y="3" width="1018" height="1018" rx="227" fill="none" stroke="#ffc6b8" stroke-opacity=".42" stroke-width="9"/>' if glow else ""
        body = f'<g transform="translate(100 100) scale(.8047)" clip-path="url(#tile)">{world}\n{sword}\n{edge}</g>'
    return f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1024 1024" width="1024" height="1024"><defs>{"".join(defs)}</defs>\n{body}</svg>'


def render(svg, png):
    with tempfile.TemporaryDirectory() as folder:
        page = Path(folder) / "page.html"
        page.with_name("icon.svg").write_text(svg)
        page.write_text('<style>body{margin:0}img{display:block}</style><img src="icon.svg">')
        subprocess.run([CHROME, "--headless", "--disable-gpu", "--hide-scrollbars", "--force-device-scale-factor=1", "--default-background-color=00000000",
                        f"--user-data-dir={folder}/chrome", "--window-size=1024,1024", f"--screenshot={png}", page.as_uri()],
                       stderr=subprocess.DEVNULL, timeout=60, check=True)


def description():
    """icon.json. macOS cuts the rounded shape, lights its edge, and shows the dark version when icons are set to dark."""
    def sky(theme):
        colors = ["srgb:" + ",".join(f"{int(c[i:i + 2], 16) / 255:.5f}" for i in (1, 3, 5)) + ",1.00000" for c in THEMES[theme]["sky"]]
        return {"linear-gradient": colors, "orientation": {"start": {"x": .5, "y": 0}, "stop": {"x": .5, "y": 1}}}

    def group(part):
        # No plain "image-name" beside these: with one, macOS ignores the dark picture.
        images = [{"value": f"{part}-day.png"}, {"appearance": "dark", "value": f"{part}-night.png"}]
        return {"name": part, "layers": [{"name": part, "glass": False, "image-name-specializations": images}],
                "shadow": {"kind": "none", "opacity": 0}, "specular": False, "translucency": {"enabled": False, "value": .5}}

    return {"fill-specializations": [{"value": sky("day")}, {"appearance": "dark", "value": sky("night")}],
            "groups": [group("sword"), group("ridges")], "supported-platforms": {"squares": ["macOS"]}}


if __name__ == "__main__":
    website = Path(sys.argv[1]).resolve()
    (ICON / "Assets").mkdir(parents=True, exist_ok=True)
    (ICON / "icon.json").write_text(json.dumps(description(), indent=2) + "\n")
    jobs = [(draw(theme, part), website / f"{name}.png" if part == "whole" else ICON.resolve() / f"Assets/{part}-{name}.png")
            for name, theme in THEMES.items() for part in ("sword", "ridges", "whole")]
    with ThreadPoolExecutor(3) as pool:
        list(pool.map(lambda job: render(*job), jobs))
