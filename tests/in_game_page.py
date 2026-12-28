"""Writes the in-game test page, temp/in_game_test.html: one step at a time, the board configuration to copy
(out/production/main.json: run `du-lua build` first), answers kept in the page (localStorage) and a "Copy results"
button. Bump KEY when the steps change, so old answers don't stick.

    python tests/in_game_page.py
"""
import json, html, pathlib
root = pathlib.Path(__file__).resolve().parent.parent
config = (root / "out/production/main.json").read_text(encoding="utf-8")
example = """[
  { "Id": "5824030", "Name": "Space Core Unit XL", "Quantity": 1, "Category": "Elements" },
  { "Id": "3708327780", "Name": "Luminescent Red Glass", "Quantity": 6.75, "Category": "Materials" },
  { "Id": "2393759360", "Name": "Matte beige plastic (cold)", "Quantity": 1063.65625, "Category": "Materials" },
  { "Id": "2053573878", "Name": "Matte dark gray plastic", "Quantity": 551.5625, "Category": "Materials" },
  { "Id": "3311407122", "Name": "Matte dark yellow plastic (cold)", "Quantity": 1664.59375, "Category": "Materials" },
  { "Id": "2952839305", "Name": "Matte gray plastic", "Quantity": 1220.15625, "Category": "Materials" },
  { "Id": "2875516706", "Name": "Matte light beige marble (cold)", "Quantity": 4382.28125, "Category": "Materials" },
  { "Id": "3824635717", "Name": "Matte light beige plastic(cold)", "Quantity": 1531.71875, "Category": "Materials" }
]"""
steps = [
 ("Set up and paste the board",
  "Link the board to at least 1 honeycomb refinery, 1 glass furnace, 1 transfer unit and the screen. Every unit's output: the blueprint container. Inputs: the storage. Copy <b>Board configuration</b> below (version 16 of 28 Dec: the master drives the satellites' units like its own, through the databank; a satellite's units stop with it, and with the master; version 15 of 28 Dec:the master's screen shows the satellite boards and their units (SATELLITES), a board's name no longer shows its id twice; version 14 of 28 Dec:the same configuration on every board, the one with the screen is the master, a board with a databank and no screen is a satellite that finds the master and says so, without driving its units yet; version 13 of 28 Dec:transfer units also try the elements the storage lacks in their other input containers, not linked to the board; the list is no longer kept in a databank, a linked one is ignored; version 12 of 20 Dec:the screen loads the item icons again at each frame, which fixes the render script error at line 354, and the pages turn only when you click the screen (right half next, left half back); version 11: several transfer units share an item whose stock in Voxels covers a batch for each, an item with stock and no transfer unit first, never beyond the need; a refinery let go when Pending is stopped at once; an item a transfer unit found missing is tried again at the next Voxels read that shows it; also large lists without CPU overload, loads in slices with a LOADING card; click the screen to turn pages, right half next, left half back; reads Voxels and Order 2 in turn, transfer units start right away, several factories per large honeycomb without overproduction, Production and Transfer columns, screen every second; also units stop after each batch and the board restarts them, Lua parameter stopEachBatch; also Order 2 = the transfer units' destination, Voxels = their source; factories into Voxels make only what Order 2 still lacks; it replaces the previous one), then on the board: right click &gt; Advanced &gt; Paste Lua configuration from clipboard. Start the board.",
  "Lua chat: <code>Blueprint Supply: N factory units, M transfer units, 1 screen</code> with your counts, <code>final container Order 2, storage Voxels</code> and <code>20 factories deliver to Voxels, 0 to Order 2</code>, then a line asking to paste the blueprint JSONs. The screen shows that message in red, no render script error.",
  "The board finds its links by itself and tells transfer units from factories.", ["config"]),
 ("Paste a blueprint",
  "Copy a blueprint's JSON in the game (or <b>Example blueprint</b> below). Ctrl+L on the board, filter <code>unit</code> &gt; <code>onStart</code>, click on the empty line between <code>local BLUEPRINTS = [==[</code> and <code>]==]</code> and paste (no selection). Apply, restart the board. Your first paste (<code>[[ {...}, {...} ]]</code>) now reads too.",
  "Lua chat: <code>Blueprint Supply: 19 blueprint entries, 19 items</code>. No <code>no linked factory can make ...</code> line, except for an item you have no factory for. The screen lists every item with its Needed amount and no render script error (no icons for a list of more than 15 items).",
  "Parsing, and that the recipes' producers match your units.", ["example"]),
 ("Maintain amount",
  "Open the window of a refinery the screen shows as <i>Producing</i>.",
  "Its Maintain amount equals the item's <b>Needed</b> on the screen (e.g. 1064 for Matte beige plastic (cold) in the example). The amount already in the container shows in the screen's <b>In container</b> column after a batch.",
  "The JSON's quantities and the Maintain use the same unit (the one point the offline tests can't check).", []),
 ("Element from storage",
  "Put the blueprint's core unit (or any element of it) in the storage, or leave it out to see the other case.",
  "In storage: a transfer unit shows on its line (<i>Transferring</i>), then <i>Ready</i>. Not in storage: <i>Not in storage &middot; retry in 5 min</i>; after you add it, <code>/retry</code> in the Lua chat moves it at once.",
  "Transfer units move elements on Maintain.", []),
 ("Element from another container",
  "Link a container holding an element of the blueprint to a transfer unit's input, not to the board; the storage holds none of that element. Restart the board.",
  "The Lua chat says <code>1 transfer unit also takes from containers the board doesn't read</code>. After the first Voxels read the element's line shows <i>Waiting</i>, not <i>Not in storage</i>; a transfer unit takes it (<i>Transferring</i>), then <i>Ready</i>. An element in no container shows <i>Not in storage &middot; retry in 5 min</i> once every such transfer unit tried it.",
  "Elements are tried in containers the board can't read.", []),
 ("Satellite board",
  "Link a databank to the master (the board with the screen) and to a second board; give the second board its transfer units (inputs: the storage, output: the blueprint container), no screen and no container. Paste this same configuration on the second board and start both, in any order.",
  "Second board's Lua chat: <code>satellite board (databank linked, no screen): N transfer units, ...</code>, no line about containers or blueprints, then <code>master board found: ...</code> and about 10 s later <code>databank delay from the master: X s</code>. Master's Lua chat: <code>satellite board found: ...</code>. Within a minute the second board's transfer units work: on the master's screen TRANSFER UNITS counts them with its own (e.g. <code>/ 20</code> for 16 + 4), the Transfer column names them, SATELLITES shows <code>1 board · 4 transfer units</code>. Nothing goes beyond the need. Stop the second board: its units end their batch and stop, the master says it is gone and goes on with its own units; start it again: its units work again.",
  "The master drives the satellite's units through the databank like its own.", ["config"]),
 ("Honeycomb from stock first",
  "Put some (at least 10) of one needed honeycomb in the storage before starting the board.",
  "A transfer unit moves it first; when the storage has less than 10 left, a refinery takes the item and makes the rest.",
  "Stock before production, then hand-over to a factory.", []),
 ("Several transfer units on one item",
  "Have more transfer units than items with stock in Voxels (your screen of 19 Dec: 3 items in progress, 4 transfer units idle). Watch the Transfer column for a minute.",
  "Within about a minute (the next Voxels read) the idle transfer units join the items Voxels holds: the column shows e.g. <i>Transferring [4720] +2</i>, and the TRANSFER UNITS chip counts them as busy. An item whose stock runs out keeps one unit (<i>Waiting for stock</i>), the others go elsewhere. An item that gets stock in Voxels while every unit is busy gets one within about a minute. At the end, Order 2 holds the need plus less than 10 of each honeycomb.",
  "Several transfer units per item, first units before extra ones, no overshoot.", []),
 ("Missing ingredients rotate",
  "Leave out the ingredients of one honeycomb (e.g. the marble's).",
  "About 30 s after its refinery jams, the line shows <i>Missing ingredients &middot; retry in 5 min</i> and that refinery takes another honeycomb. After 5 min the honeycomb is tried again.",
  "Rotation gives the other industries time to make ingredients.", []),
 ("Restart keeps the work",
  "While units produce, stop the board and start it again.",
  "The producing units keep running (their window doesn't go to Stopped); items already in the container turn <i>Ready</i> within a minute.",
  "A restart doesn't waste batches.", []),
 ("Ready and deploy",
  "Wait until the screen shows every item <i>Ready</i> (<code>8 / 8 ready</code>), then deploy the blueprint from the container.",
  "The deploy takes every honeycomb and element; the units are stopped.",
  "Amounts are enough for NQ's deploy.", []),
]
blocks = {"config": ("Board configuration (main.json)", config), "example": ("Example blueprint", example)}
page = """<!DOCTYPE html><html lang="en-GB"><head><meta charset="utf-8"><title>Blueprint Supply: in-game test</title>
<style>
body{background:#10151c;color:#dde5ee;font:15px/1.5 Segoe UI,Arial,sans-serif;margin:0;padding:24px 40px;max-width:980px}
h1{font-size:22px;margin:0 0 4px}.meta{color:#8a97a6;margin-bottom:18px}
.step{background:#18202b;border:1px solid #2a3646;border-radius:8px;padding:18px 22px}
.step h2{font-size:18px;margin:0 0 12px}.label{color:#7fb6ff;font-weight:600;margin-top:10px}
code{background:#0b1016;border-radius:4px;padding:1px 5px}
.block{margin-top:14px;border:1px solid #2a3646;border-radius:6px}
.block header{background:#202a37;display:flex;justify-content:space-between;align-items:center;padding:6px 10px}
.block pre{margin:0;max-height:180px;overflow:auto;padding:8px 10px;white-space:pre-wrap;word-break:break-all;font-size:12px}
button{background:#2d6cdf;border:0;border-radius:5px;color:#fff;cursor:pointer;font-size:14px;padding:6px 14px}
button.ok{background:#2e9e57}button.bad{background:#c4483c}button.nav{background:#3a4656}
textarea{background:#0b1016;border:1px solid #2a3646;border-radius:5px;color:#dde5ee;width:100%;min-height:60px;margin-top:8px}
.row{display:flex;gap:10px;margin-top:12px;align-items:center;flex-wrap:wrap}.verdict{font-weight:600}
.done{color:#8a97a6;margin-top:16px;font-size:13px}
</style></head><body>
<h1>Blueprint Supply: in-game test</h1>
<div class="meta">Source: D:\\Development\\DU-BlueprintSupply &middot; one step at a time; your answers stay in this page (localStorage)</div>
<div id="step"></div>
<div class="row"><button class="nav" id="prev">&larr; Previous</button><span id="pos"></span><button class="nav" id="next">Next &rarr;</button>
<button id="copyResults">Copy results</button><span id="copied"></span></div>
<div class="done" id="summary"></div>
<script>
const STEPS = __STEPS__;
const BLOCKS = __BLOCKS__;
const KEY = "blueprint-supply-test-16";
const state = JSON.parse(localStorage.getItem(KEY) || '{"i":0,"r":{}}');
function save(){localStorage.setItem(KEY, JSON.stringify(state));}
function copy(text, label){
  const done = () => { label.textContent = "Copied"; setTimeout(() => label.textContent = "", 1500); };
  if (navigator.clipboard && window.isSecureContext) { navigator.clipboard.writeText(text).then(done, () => fallback(text, done)); }
  else { fallback(text, done); }
}
function fallback(text, done){
  const area = document.createElement("textarea"); area.value = text; area.style.position = "fixed"; area.style.opacity = "0";
  document.body.appendChild(area); area.select(); document.execCommand("copy"); document.body.removeChild(area); done();
}
function render(){
  const s = STEPS[state.i]; const r = state.r[state.i] || {};
  let h = `<div class="step"><h2>${state.i + 1}. ${s[0]}</h2><div class="label">Do</div><div>${s[1]}</div>`
        + `<div class="label">You should see</div><div>${s[2]}</div><div class="label">What it proves</div><div>${s[3]}</div>`;
  for (const b of s[4]) {
    const [title, text] = BLOCKS[b];
    h += `<div class="block"><header><span>${title} (${text.length.toLocaleString("en-GB")} characters)</span>`
       + `<span><span id="c-${b}"></span> <button data-copy="${b}">Copy</button></span></header><pre></pre></div>`;
  }
  h += `<div class="row"><button class="ok" data-v="OK">OK</button><button class="bad" data-v="Problem">Problem</button>`
     + `<button class="nav" data-v="Not tested">Not tested</button><span class="verdict">${r.v || ""}</span></div>`
     + `<textarea id="notes" placeholder="Notes (what you saw)">${r.n || ""}</textarea></div>`;
  document.getElementById("step").innerHTML = h;
  document.querySelectorAll(".block pre").forEach((pre, k) => pre.textContent = BLOCKS[s[4][k]][1]);
  document.querySelectorAll("[data-copy]").forEach(btn => btn.onclick = () => copy(BLOCKS[btn.dataset.copy][1], document.getElementById("c-" + btn.dataset.copy)));
  document.querySelectorAll("[data-v]").forEach(btn => btn.onclick = () => { state.r[state.i] = Object.assign(state.r[state.i] || {}, {v: btn.dataset.v}); save(); render(); });
  document.getElementById("notes").oninput = e => { state.r[state.i] = Object.assign(state.r[state.i] || {}, {n: e.target.value}); save(); summary(); };
  document.getElementById("pos").textContent = `Step ${state.i + 1} / ${STEPS.length}`;
  summary();
}
function summary(){
  const parts = STEPS.map((s, k) => `${k + 1} ${(state.r[k] && state.r[k].v) || "-"}`);
  document.getElementById("summary").textContent = "Done so far: " + parts.join(" · ");
}
function results(){
  return STEPS.map((s, k) => { const r = state.r[k] || {}; return `${k + 1}. ${s[0]}: ${r.v || "not answered"}${r.n ? " | " + r.n : ""}`; }).join("\\n");
}
document.getElementById("prev").onclick = () => { if (state.i > 0) { state.i--; save(); render(); } };
document.getElementById("next").onclick = () => { if (state.i < STEPS.length - 1) { state.i++; save(); render(); } };
document.getElementById("copyResults").onclick = () => copy("Blueprint Supply in-game test\\n" + results(), document.getElementById("copied"));
render();
</script></body></html>"""
page = page.replace("__STEPS__", json.dumps(steps)).replace("__BLOCKS__", json.dumps(blocks))
out = root / "temp" / "in_game_test.html"
out.parent.mkdir(exist_ok=True)
out.write_text(page, encoding="utf-8")
print(out)
