"""Prints the Lua instructions of each board handler run on a large list (tests/profile.lua).

    .venv/Scripts/python tests/profile.py [seconds] [folder of dkjson.lua]
"""
import pathlib
import sys

from lupa import lua53

ROOT = pathlib.Path(__file__).resolve().parent.parent
SECONDS = int(sys.argv[1]) if len(sys.argv) > 1 else 600
DKJSON_DIR = pathlib.Path(sys.argv[2] if len(sys.argv) > 2 else r"E:/ProgramData/Dual Universe MyDU/Game/data/lua")

lua = lua53.LuaRuntime(unpack_returned_tuples=True)
paths = [ROOT / "src", ROOT / "tests", DKJSON_DIR]
lua.execute("package.path = ... .. ';' .. package.path", ";".join(f"{p.as_posix()}/?.lua" for p in paths))
lua.globals().SRC_DIR = (ROOT / "src").as_posix() + "/"
lua.globals().PROFILE_SECONDS = SECONDS
lua.execute((ROOT / "tests" / "profile.lua").read_text(encoding="utf-8"))
