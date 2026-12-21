"""Runs test_supply.lua with the random overproduction test over other seeds than the usual 1-60.

    python tests/fuzz_more.py <first seed> <last seed> [dkjson folder]

The test's overall checks (most setups ran, several transfer units shared an item) need about 60 seeds or more:
they fail on a short range.
"""
import pathlib, sys
from lupa import lua53
ROOT = pathlib.Path(__file__).resolve().parent.parent
DKJSON = pathlib.Path(sys.argv[3] if len(sys.argv) > 3 else r"E:/ProgramData/Dual Universe MyDU/Game/data/lua")
lua = lua53.LuaRuntime(unpack_returned_tuples=True)
paths = [ROOT / "src", ROOT / "tests", DKJSON]
lua.execute("package.path = ... .. ';' .. package.path", ";".join(f"{p.as_posix()}/?.lua" for p in paths))
lua.globals().SRC_DIR = (ROOT / "src").as_posix() + "/"
text = (ROOT / "tests" / "test_supply.lua").read_text(encoding="utf-8")
assert "for seed = 1, 60 do" in text
text = text.replace("for seed = 1, 60 do", f"for seed = {sys.argv[1]}, {sys.argv[2]} do")
sys.exit(1 if lua.execute(text) else 0)
