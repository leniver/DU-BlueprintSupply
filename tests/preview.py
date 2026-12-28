"""Draws the screen's render script to PNG files, offline, to check its look before a test in game.

    .venv/Scripts/python tests/preview.py <output folder> [Game/data/lua folder] [ClientHud fonts folder]

Runs src/screen/render.lua in Lua 5.3 (lupa) with sample data and the render API recorded, then draws the calls with
Pillow and the game's Play fonts. Shapes go layer by layer, and within a layer by shape type like DU (boxes, rounded
boxes, circles, images, lines, text). Item icons come from the game client when found, else a grey square.
"""
import pathlib
import sys

from lupa import lua53
from PIL import Image, ImageDraw, ImageFont

ROOT = pathlib.Path(__file__).resolve().parent.parent
OUT = pathlib.Path(sys.argv[1] if len(sys.argv) > 1 else ROOT / "out" / "preview")
LUA_DIR = pathlib.Path(sys.argv[2] if len(sys.argv) > 2 else r"E:/ProgramData/Dual Universe MyDU/Game/data/lua")
FONT_DIR = pathlib.Path(sys.argv[3] if len(sys.argv) > 3 else r"D:/Development/MyDU-ClientHud/public/gui/common/fonts")
GAME_DATA = LUA_DIR.parent
WIDTH, HEIGHT = 1024, 613
FONT_FILES = {"Play": "Play-Regular.ttf", "Play-Bold": "Play-Bold.ttf"}
SHAPE_ORDER = {"box": 1, "boxRounded": 2, "circle": 3, "image": 4, "line": 5, "text": 7}

# The blueprint of the in-game test (2026-12-19), in several states
# name, needed, in final, overall, production, its detail, transfer, its detail, icon, in storage
ROWS = [
    ["Matte dark gray plastic", 8166, 490, 3, 3, "Refiner 01 +2", 2, "Transfer Unit l [4717]", "", 180],
    ["Matte beige plastic (cold)", 10983, 3240, 3, 3, "Refiner 02", 4, "", "", 795],
    ["Matte white plastic", 3296, 1619, 13, 14, "", 13, "Transfer Unit l [4718]", "", 0],
    ["Matte gray plastic", 17137, 0, 10, 10, "Refiner 04", 4, "", "", -1],
    ["Luminescent Cold Glass", 1026, 360, 3, 3, "Glass Furnace [4740]", 2, "Transfer Unit l [4719]", "", 40],
    ["Matte light beige marble (cold)", 5458, 1260, 6, 6, "retry in 4 min", 4, "", "", 0],
    ["Space Core Unit XL", 1, 0, 5, 0, "", 5, "", "", 0],
    ["Dark Gray Iron Panel", 2340, 0, 7, 7, "", 4, "", "", 0],
    ["Glossy dark gray plastic", 457, 0, 4, 4, "", 4, "", "", -1],
    ["Glossy light gray plastic", 1980, -1, 4, 4, "", 4, "", "", -1],
    ["Matte blue plastic (cold)", 103, -1, 4, 4, "", 4, "", "", -1],
    ["Matte dark yellow plastic (cold)", 21233, -1, 4, 4, "", 4, "", "", -1],
    ["Matte light beige plastic(cold)", 14197, -1, 4, 4, "", 4, "", "", -1],
    ["Matte light gray concrete", 17715, -1, 4, 4, "", 4, "", "", -1],
    ["Matte light gray plastic", 15836, -1, 4, 4, "", 4, "", "", -1],
    ["Glossy white plastic", 4, 4, 1, 0, "", 0, "", "", 12],
    ["Glossy yellow plastic", 864, 870, 1, 0, "", 0, "", "", 0],
    ["Luminescent White Glass", 915, 920, 1, 0, "", 0, "", "", 0],
    ["Textile Cotton Dark Gray", 3, 10, 1, 0, "", 0, "", "", 5],
]
ICON_ROWS = [
    ["Matte dark gray plastic", 551, 120, 2, 0, "", 2, "Transfer Unit l [4717]",
     "@env/voxel/hc/plastic-matt-hc/icons/env_plastic-matt-hc_icon_gray-dark.png", 300],
    ["Matte beige plastic (cold)", 1064, 540, 3, 3, "Refiner 02", 13, "Transfer Unit l [4718]",
     "@env/voxel/hc/plastic-matt-hc/icons/env_plastic-matt-hc_icon_beige-cold.png", 0],
    ["Matte light beige marble (cold)", 4383, 0, 6, 6, "retry in 3 min", 4, "",
     "@env/voxel/hc/marble-matt-hc/icons/env_marble-matt-hc_icon_beige-cold-light.png", 0],
    ["Space Core Unit XL", 1, 1, 1, 0, "", 0, "",
     "@elements/core-units/core-unit-space_001_xl/icons/env_core-unit-space_001_xl_icon.png", 0],
]
SAMPLES = {
    "list": {"p": "", "d": 4, "n": 19, "u": [3, 20, 2, 5, 1], "r": ROWS, "c": ["Order 2", "Voxels"]},
    "icons": {"p": "", "d": 1, "n": 4, "u": [1, 20, 1, 5, 0], "r": ICON_ROWS, "c": ["Order 2", "Voxels"]},
    "pages": {"p": "", "d": 8, "n": 38, "u": [3, 20, 2, 5, 0], "r": ROWS + ROWS, "c": ["Order 2", "Voxels"]},
    # The in-game master of 2026-12-28 with its satellite, and a unit left out: the widest header
    "satellites": {"p": "", "d": 40, "n": 102, "u": [6, 10, 12, 16, 1], "r": ROWS, "c": ["Order 2", "Voxels"],
                   "sat": [1, 4, 0]},
    "problem": {"p": "Blueprint JSON, line 12: unexpected \"h\" (paste only the JSON copied from a blueprint)",
                "d": 0, "n": 0, "u": [0, 0, 0, 0, 0], "r": [], "c": ["", ""]},
}


def encode(data: dict) -> str:
    """The board's screen text, as Supply:screenText writes it (tab-separated lines, "BS1" first)."""
    def field(value):
        return str(value).replace("\t", " ").replace("\n", " ").replace("\r", " ")

    first = ["BS1", data["d"], data["n"], *data["u"], data["c"][0], data["c"][1], data["p"], data.get("l", ""),
             *data.get("sat", [0, 0, 0])]
    lines = ["\t".join(field(value) for value in first)]
    lines += ["\t".join(field(value) for value in row) for row in data["r"]]
    return "\n".join(lines)


def record(script: str, data: dict, time: float):
    lua = lua53.LuaRuntime(unpack_returned_tuples=True)
    lua.execute("package.path = ... .. ';' .. package.path", f"{LUA_DIR.as_posix()}/?.lua")
    calls, fonts, layers = [], {}, [0]
    state = {"fill": None, "align": (0, 3), "background": (0, 0, 0)}

    def font_of(index):
        name, size = fonts[index]
        return ImageFont.truetype(str(FONT_DIR / FONT_FILES[name]), max(1, int(size)))

    def load_font(name, size):
        fonts[len(fonts) + 1] = (name, size)
        return len(fonts)

    def create_layer():
        layers[0] += 1
        return layers[0]

    def next_fill(layer, r, g, b, a):
        state["fill"] = (r, g, b, a)

    def take_fill(default=(1, 1, 1, 1)):
        colour = state["fill"] or default
        state["fill"] = None
        return colour

    def add(kind, layer, *args):
        entry = {"kind": kind, "layer": layer, "args": args, "fill": take_fill(), "order": len(calls)}
        if kind == "text":
            entry["align"] = state["align"]
            state["align"] = (0, 3)
        calls.append(entry)

    def set_align(layer, h, v):
        state["align"] = (h, v)

    def text_bounds(font, value):
        box = font_of(font).getbbox(str(value))
        return box[2] - box[0], box[3] - box[1]

    api = {
        "getResolution": lambda: (WIDTH, HEIGHT),
        "createLayer": create_layer,
        "loadFont": load_font,
        "getTextBounds": text_bounds,
        "loadImage": lambda path: str(path),
        "getTime": lambda: time,
        "getCursor": lambda: (-1, -1),
        "getCursorDown": lambda: False,
        "getCursorPressed": lambda: False,
        "getCursorReleased": lambda: False,
        "getInput": lambda: "MSG 1 1/1 " + encode(data),
        "setOutput": lambda value: None,
        "requestAnimationFrame": lambda frames: None,
        "setBackgroundColor": lambda r, g, b: state.update(background=(r, g, b)),
        "setDefaultFillColor": lambda *args: None,
        "setNextFillColor": next_fill,
        "setNextTextAlign": set_align,
        "addBox": lambda layer, x, y, w, h: add("box", layer, x, y, w, h),
        "addBoxRounded": lambda layer, x, y, w, h, r: add("boxRounded", layer, x, y, w, h, r),
        "addCircle": lambda layer, x, y, r: add("circle", layer, x, y, r),
        "addImage": lambda layer, image, x, y, w, h: add("image", layer, image, x, y, w, h),
        "addLine": lambda layer, x1, y1, x2, y2: add("line", layer, x1, y1, x2, y2),
        "addText": lambda layer, font, value, x, y: add("text", layer, font, value, x, y),
        "AlignH_Left": 0, "AlignH_Center": 1, "AlignH_Right": 2, "AlignV_Middle": 3, "Shape_Text": 7,
    }
    for name, value in api.items():
        lua.globals()[name] = value
    lua.execute(script)
    return calls, state["background"], font_of


def draw(calls, background, font_of, path):
    scale = 2  # supersampling for smooth rounded shapes
    image = Image.new("RGB", (WIDTH * scale, HEIGHT * scale), tuple(int(c * 255) for c in background))
    canvas = Image.new("RGBA", image.size, (0, 0, 0, 0))

    def colour(fill):
        return tuple(int(max(0, min(1, c)) * 255) for c in fill)

    for call in sorted(calls, key=lambda c: (c["layer"], SHAPE_ORDER[c["kind"]], c["order"])):
        layer = Image.new("RGBA", image.size, (0, 0, 0, 0))
        pen = ImageDraw.Draw(layer)
        kind, args, fill = call["kind"], call["args"], colour(call["fill"])
        if kind == "box":
            x, y, w, h = (v * scale for v in args)
            pen.rectangle([x, y, x + max(w, 1) - 1, y + max(h, 1) - 1], fill=fill)
        elif kind == "boxRounded":
            x, y, w, h, r = (v * scale for v in args)
            pen.rounded_rectangle([x, y, x + w, y + h], radius=min(r, h / 2, w / 2), fill=fill)
        elif kind == "circle":
            x, y, r = (v * scale for v in args)
            pen.ellipse([x - r, y - r, x + r, y + r], fill=fill)
        elif kind == "image":
            source, x, y, w, h = args
            icon = GAME_DATA / source
            box = [int(x * scale), int(y * scale), int((x + w) * scale), int((y + h) * scale)]
            if icon.exists():
                picture = Image.open(icon).convert("RGBA").resize((box[2] - box[0], box[3] - box[1]))
                layer.alpha_composite(picture, (box[0], box[1]))
            else:
                pen.rectangle(box, fill=(90, 100, 110, 255))
        elif kind == "text":
            font, value, x, y = args
            name_font = font_of(font)
            big = ImageFont.truetype(name_font.path, int(name_font.size * scale))
            anchor = {0: "lm", 1: "mm", 2: "rm"}[call["align"][0]]
            pen.text((x * scale, y * scale), str(value), font=big, fill=fill, anchor=anchor)
        canvas = Image.alpha_composite(canvas, layer)
    image = Image.alpha_composite(image.convert("RGBA"), canvas).resize((WIDTH, HEIGHT), Image.LANCZOS)
    image.convert("RGB").save(path)


def main():
    OUT.mkdir(parents=True, exist_ok=True)
    script = (ROOT / "src" / "screen" / "render.lua").read_text(encoding="utf-8")
    for name, data in SAMPLES.items():
        calls, background, font_of = record(script, data, 0)
        path = OUT / f"screen-{name}.png"
        draw(calls, background, font_of, path)
        print(path)


if __name__ == "__main__":
    main()
