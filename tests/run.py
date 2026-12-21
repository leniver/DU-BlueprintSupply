"""Runs the offline tests of the board script in Lua 5.3 (lupa).

    python -m venv .venv && .venv/Scripts/pip install lupa
    .venv/Scripts/python tests/run.py [path to dkjson.lua's folder]

dkjson comes from the game client (Game/data/lua); its folder defaults to the MyDU client's.
"""
import json
import pathlib
import sys

from lupa import lua53

ROOT = pathlib.Path(__file__).resolve().parent.parent
DKJSON_DIR = pathlib.Path(sys.argv[1] if len(sys.argv) > 1 else r"E:/ProgramData/Dual Universe MyDU/Game/data/lua")


def main() -> int:
    if not (DKJSON_DIR / "dkjson.lua").exists():
        print(f"dkjson.lua not found in {DKJSON_DIR}: pass the game's Game/data/lua folder")
        return 2
    lua = lua53.LuaRuntime(unpack_returned_tuples=True)
    paths = [ROOT / "src", ROOT / "tests", DKJSON_DIR]
    lua.execute("package.path = ... .. ';' .. package.path", ";".join(f"{p.as_posix()}/?.lua" for p in paths))
    lua.globals().SRC_DIR = (ROOT / "src").as_posix() + "/"
    failures = lua.execute((ROOT / "tests" / "test_supply.lua").read_text(encoding="utf-8"))

    # The built board, if `du-lua build` ran: its handlers run in a fresh Lua state
    build = ROOT / "out" / "production" / "main.json"
    if build.exists():
        lua = lua53.LuaRuntime(unpack_returned_tuples=True)
        lua.execute("package.path = ... .. ';' .. package.path", ";".join(f"{p.as_posix()}/?.lua" for p in paths[1:]))
        handlers = json.loads(build.read_text(encoding="utf-8"))["handlers"]
        lua.globals().BUILD_HANDLERS = lua.table_from([
            lua.table_from({"slotKey": h["filter"]["slotKey"], "signature": h["filter"]["signature"], "code": h["code"]})
            for h in sorted(handlers, key=lambda h: int(h["key"]))
        ])
        failures += lua.execute((ROOT / "tests" / "test_build.lua").read_text(encoding="utf-8"))
    else:
        print("out/production/main.json missing: run `du-lua build` to test the built board too")
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main())
