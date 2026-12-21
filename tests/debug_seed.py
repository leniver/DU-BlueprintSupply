"""Replays one seed of the "overproduction, random setups" test of test_supply.lua and logs each factory start on
one item (debug_seed.lua holds a copy of that test's setup: keep it in step).

    python tests/debug_seed.py <seed> <item index> [dkjson folder]
"""
import pathlib
import sys

from lupa import lua53

ROOT = pathlib.Path(__file__).resolve().parent.parent
DKJSON = pathlib.Path(sys.argv[3] if len(sys.argv) > 3 else r"E:/ProgramData/Dual Universe MyDU/Game/data/lua")
lua = lua53.LuaRuntime(unpack_returned_tuples=True)
paths = [ROOT / "src", ROOT / "tests", DKJSON]
lua.execute("package.path = ... .. ';' .. package.path", ";".join(f"{p.as_posix()}/?.lua" for p in paths))
lua.globals().SRC_DIR = (ROOT / "src").as_posix() + "/"
lua.globals().SEED_ARG = int(sys.argv[1])
lua.globals().WATCH_ARG = int(sys.argv[2])
lua.execute(pathlib.Path(__file__).with_name("debug_seed.lua").read_text(encoding="utf-8"))
