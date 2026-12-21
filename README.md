# Blueprint Supply

Programming board script for MyDU. It fills one container with everything the blueprints you paste need: transfer
units bring the elements and the honeycomb your storage already holds, honeycomb refineries and glass furnaces make
the honeycomb the storage lacks, and a screen shows what is ready, moving, being made or stuck.

## Setup

```
Storage (Voxels) ──input──> Transfer units ──output──> Final container (Order 2)
Factories ──output──> Storage, or straight to the final container
Programming board ──links──> factories, transfer units, screen, final container, storage, databank
```

- **Final container**: the transfer units' output, where everything the blueprints need gathers; deploy from it. Every
  transfer unit must deliver there: if they don't, the board stops and names each unit with its output.
- **Storage**: the transfer units' input. Factories deliver to it (or straight to the final container).
- **Board links**: up to 30 on the TTV server. The board finds them by themselves (transfer unit, screen, container,
  databank, any other industry unit is a factory) and tells the containers apart by the units' plugs; the link order
  doesn't matter. A factory delivering somewhere no transfer unit takes from is left out (named in the Lua chat).
- **Containers linked**: the board reads both every 30 seconds (the game's limit) and, between two reads, adds what
  the transfer units deliver (their finished batches). Factories delivering to the storage need the final container
  linked: they make only what it still lacks.
- **Databank** (optional): keeps the list, so a restart or a new configuration doesn't need the JSON again.
- **A unit without output on the server:** a link batch that replaces a unit's output with a container hub in one go
  (the mod's Paste links did, 2026-12-19) can leave the running unit without output: NQ applies "new output" and "old
  output removed" in the wrong order. The unit then jams with "Unknown server error" although its link is right; make
  its output link again by hand. The board names such a unit in the Lua chat, stops it (its ingredients go back) and
  leaves it out until `/retry`.

## Use

1. Paste `out/production/main.json` on the board: right click > Advanced > Paste Lua configuration from clipboard.
2. Copy the JSON of a blueprint in the game. Open the board's Lua editor (Ctrl+L), filter `unit` > `onStart`, click on
   the empty line between `[==[` and `]==]` and paste. Paste more blueprints below it, one after the other: the same
   item in several blueprints is added up, and a blueprint pasted twice is needed twice. Only the entries
   (`{ "Id": ..., "Quantity": ... }`) count: if the JSON's `[ ]` end up merged with the block's brackets
   (`[[ {...}, {...} ]]`), it still reads. Any other text is reported with its line.
3. Apply, then start the board. Each new list needs a restart of the board.

Pasting a new version of the configuration (step 1) replaces the `BLUEPRINTS` block: paste the JSONs again.

### Lua parameters (right click > Advanced > Edit Lua parameters)

| Parameter | Default | What it changes |
|---|---|---|
| `retryMinutes` | 5 | Minutes before an item that could not be moved or made (not in storage, missing ingredients, missing schematic) is tried again |
| `jamSeconds` | 30 | Seconds a factory may wait for missing ingredients before it moves to another honeycomb |
| `switchMinutes` | 30 | Minutes a factory works on one honeycomb before it gives way to one that waits (0: only when it jams) |
| `stopEachBatch` | on | Units stop after each batch and the board starts them again, so they all stop when the board stops. Transfer units move 10-20% less per hour. Off: they run on until their Maintain amount |

### Lua chat commands

- `/reset`: empty the databank; the list becomes what the BLUEPRINTS block holds now.
- `/reload`: read the linked containers now (or as soon as the game allows) and list each item: in the final
  container / needed, in the storage.
- `/retry`: try every item again now (after you filled the storage or fixed a unit's output).
- `/status`: how many items are ready.
- `/help`: the commands.

## How it works

- **Maintain only.** Every unit runs on Maintain, never on batch counts; NQ counts the unit's output container and
  turns the unit Pending once it holds the amount. A transfer unit, or a factory delivering to the final container,
  maintains what the blueprints need. A factory delivering to the storage maintains what the final container still
  lacks, updated as the transfer units deliver: what the storage and the final container hold together never goes
  beyond the need by more than one factory batch (the server's `minRecipeTime` makes big batches).
- **One batch at a time** (`stopEachBatch`, DU-Honeycomb's way): a running unit gets a soft stop at once, so it
  ends its batch and stops; the board starts it again with an updated Maintain. When the board stops (or the game
  closes), every unit stops after its batch; on the board's stop, a jammed or pending unit stops at once.
- **Units per item** (several only with `stopEachBatch`; without it, one of each kind per item).
  - Factories on a large honeycomb: another one joins only once the storage was read and when what is left to make
    covers the batches in progress plus its own (batch size read from the units), and a factory goes on after a batch
    only under the same rule; so ten factories on one honeycomb never end with ten extra batches.
  - Transfer units: another one joins when what the final container lacks covers a batch for each of them, and the
    storage holds a batch for it and for each one not carrying one yet. Every item with stock gets a first transfer
    unit before any item gets a second: an extra unit gives way to such an item after its batch. When the storage
    runs short, the extra units leave and one waits for the stock.
  - Factories and transfer units of an item work independently.
- **No overproduction.** All together the factories never make more than one batch beyond what is missing, give or
  take two transfer batches (20), and the transfer units never move a batch (10) beyond the need. The board counts a
  transfer batch out of the storage from its start and into the final container at its end, so the batches on their way
  count once. A unit the board lets go of while Pending or jammed gets a stop at once: NQ would otherwise start it again
  on its old Maintain as its container empties. `tests/test_supply.lua` checks it on 60 random setups (layouts, unit
  counts, speeds, batch sizes, stocks, ingredient outages, `stopEachBatch` on and off); 340 more passed once.
- **Elements**: a transfer unit moves them from the storage. If the storage has none, the item shows *Not in storage*.
- **Honeycomb**: the transfer units move what the storage holds; the factories make what is missing. Only a factory
  whose recipes list a honeycomb makes it, so glass goes to the glass furnaces.
- **Rotation.** A factory short of ingredients waits `jamSeconds`, then moves on to the honeycomb waiting longest;
  the honeycomb comes back after `retryMinutes`, which gives your other industries time to make its ingredients. After
  `switchMinutes` on one honeycomb, a factory finishes its batch and gives way to a waiting one. A transfer unit whose
  storage runs dry moves on when another item waits for it; the item is tried again at the first storage read after
  that shows a batch of it (filled by hand or made), else after `retryMinutes`.
- **Ready** comes from NQ only: a read of the final container, or a unit delivering there turning Pending.
- **Restart.** A board restart keeps the units already working on a needed item.

## Screen

Header: ready count and progress bar, the units at work, units left out, the final container and the storage. One line
per item: a colour mark of its status, the amount in the storage, the amount in the final container / needed with a
progress bar (`–` until known), then two columns, Production and Transfer: each the live state of its unit (with its
name, or `[element id]` when the name is too long, `+N` for more factories) or why none works on it (Waiting, Enough
in storage, Not in storage, Missing ingredients and the retry time, No factory makes it...). The screen gets new data
every second (when something changed).

Long lists have pages, which only a click on the screen turns: right half next, left half back (from the last page
the right half goes to the first one, and the other way round). The screen's own script reads the click
(`getCursorPressed`), so the screen needs no particular link on the board.

`tests/preview.py` draws the screen to PNG files offline. Item icons show only when the list needs at most 15 of them: a render script can load
about 16 images in one frame ("exceeded maximum number of loaded images"; images, fonts and layers last one frame,
so the screen loads its icons again at each one), and the icons of mod honeycomb (TTV assets) can't be
loaded by screens at all. Statuses: Ready, Transferring, Producing, Starting, Waiting, Not in storage,
Missing ingredients (with the retry time), Missing schematic, No linked factory makes it, Blueprint container full,
No transfer unit linked.

## Large lists

The game stops a board whose Lua runs too long at once ("Lua: CPU Overload, shutdown"). The first version read 14
blueprints of 650 entries with dkjson in `onStart`, about 1.2 million instructions, and was stopped. Now:

- The JSON is read with Lua's string functions (they run in C), in slices of 150 entries on a 0.05 s timer; the screen
  shows "Loading" meanwhile. The databank keeps one line per item, not JSON.
- At most 4 idle units look for an item per second; busy units look for a better one every 10 seconds at most; the
  amounts of every item are recomputed only when a container was read.
- The screen data is plain text (tab-separated lines), not JSON, on both sides.

`python tests/profile.py [seconds]` counts the instructions of every run on a list of that size (650 entries, 140
items, 20 factories, 9 transfer units): about 7,000 for `onStart`, 35,000 at most per loading slice, 52,000 at most
per look at the units, 36,000 for the screen data, 48,000 at most per screen frame.

## Build and tests

- Build with [DU-LuaC](https://github.com/wolfe-labs/DU-LuaC): `du-lua build`; `du-lua build --copy=production/main`
  also copies the configuration to the clipboard.
- Offline tests (Lua 5.3 through [lupa](https://pypi.org/project/lupa/)), on a simulated server that behaves like
  NQ's industry units: `python tests/run.py [folder of dkjson.lua]` (default: the MyDU client's `Game/data/lua`). They
  run the sources and, after a build, the built `main.json` as the game runs it.
- `.gitattributes` keeps LF line ends: DU-LuaC's `library.embedFile` doesn't escape `\r`, and a CRLF render script
  would break the board.
