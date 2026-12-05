# Arc segment API

## axlPathArcCenter creates a true arc segment, but the endpoint AND center MUST be exactly equidistant from the start
If the center isn't equidistant from start and end (within Allegro's accuracy tolerance), the arc silently degrades to a straight-line segment — segment will exist on the net, but `seg->arcCenter` and `seg->arcRadius` will be nil and `seg->objType` will be `"line"` instead of `"arc"`. Compute the perpendicular bisector center carefully. Verify after creation by reading `seg->objType` (looking for `"arc"`) or `seg->xy` (the arc center).

## Arc path segments use `xy` for center, `radius` for radius, `isClockwise` for direction
Despite the function being called axlPath**Arc**Center, the resulting segment's center is read via `seg->xy` not `seg->arcCenter`. Other arc properties: `seg->radius`, `seg->isClockwise`, `seg->isCircle`, `seg->objType == "arc"`.

## Arc bow direction follows from center side AND clockwise flag — easy to get backwards
For an arc from p1 to p2 with center C, the SHORT (minor) arc passes through the apex on the OPPOSITE side of the chord from C. To make the arc bow toward direction D from the chord, place center C in direction -D from the chord midpoint. Then to actually trace the minor arc:
- If center is "above" chord (north) and you're going west→east: use **CCW** (g_clockwise=nil) — minor arc bows south
- If center is "above" chord and you're going east→west: use **CW** (g_clockwise=t) — minor arc bows south
- General rule: CW vs CCW depends on which endpoint is "first" relative to center; trial-and-error after computing center is fastest.

Verify by reading back `seg->bBox` after creation: if the apex bbox is on the wrong side, flip the g_clockwise flag and retry.

# Routing strategies

## Use Allegro's interactive `add connect` engine when DRC-clean diff pair routing matters
Programmatic SKILL routing is good for: completing simple stubs, mirroring partner geometry mostly-correctly, bridging gaps in mostly-routed nets. For DRC-clean diff pair routing across a complex board, use `add connect` interactively — it knows about gather, swap, gap maintenance, length matching, and pad keepouts.

## When connecting across two component layers at the same XY, you need a fanout
Two SMD components on opposite layers can have a pin at exactly the same (x, y) but on different copper layers. They're not electrically connected — you need:
- A short trace fanning OUT to free space on the source layer
- A through via at the fanout endpoint
- A trace coming back IN on the destination layer
The fanout direction must avoid neighboring component pads. Check `comp->symbol->layer` for the layer (TOP / BOTTOM) — the design symbol layer tells you which side the SMD pads land on.

## Mirror a partner net's path as the route plan, then only edit what doesn't fit
For diff pair routing where the partner is fully routed, the cleanest programmatic approach is:
1. Chain the partner's segments end-to-end starting from the partner's pin nearest your start pin
2. Generate the parallel offset path (see "parallel offset construction" below)
3. Add entry/exit stubs from your pins to the offset path (small arcs work well)
4. Address remaining DRCs by tweaking specific segments

This gets you to "geometry close enough that Allegro's interactive `slide` / `add connect replace etch` can finish it" much faster than building from scratch.

## Parallel offset construction (the math that actually works)

For each segment of the partner, generate a corresponding parallel segment offset by `gap_centerline` to one side ("right of travel" or "left of travel"):

**Line segment** from `s` to `e`:
- Travel direction: `d = (e - s) / |e - s|`
- Right perpendicular (rotate travel vector 90° CW): `n = (d.y, -d.x)`
- Offset endpoints: `s' = s + offset * n`, `e' = e + offset * n`

**Arc segment** with center `C`, radius `r`, going CCW (or CW):
- Same center, new radius
- For "P right of N traveling forward":
  - CCW arc: right of travel = outside the curve → `r' = r + offset`
  - CW arc: right of travel = inside the curve → `r' = r - offset`
- New start: `s' = C + (s - C) * (r' / r)` (project along radius vector)
- New end: `e' = C + (e - C) * (r' / r)`
- Same direction flag

When chaining the partner's segments end-to-end and a segment is found in reverse direction, **flip the cw flag** along with swapping start/end (an arc traversed backward looks CW↔CCW reversed).

If you do this correctly with proper line/arc differentiation, gap is constant along the parallel run — zero DiffPair Minimum Gap violations.

## Naively offsetting all vertices in X by a constant doesn't work
Shifting all of N's vertices by `+0.31` in X gives correct gap only where N runs vertically. Where N is diagonal, the perpendicular distance to N is `0.31 / √2 ≈ 0.22mm` — too close. Always offset perpendicular to the local segment direction.

## Treating arcs as straight-line approximations doesn't work either
If you only walk `seg->startEnd` (ignoring `seg->objType == "arc"` and `seg->xy` center), you'll lay down chord lines where N has arcs. Gap fluctuates. Always check the segment type and offset arcs as arcs.

## Serpentines on the partner = length-matching only, NOT coupled
When the partner has a serpentine wiggle, that section is intentionally uncoupled — the length adjustment lives entirely on the partner. Don't mirror the wiggle. Two strategies, in increasing order of cleanliness:

1. **Chord replacement**: replace the serpentine in N's chain with a single straight chord from its start to its end. Offset P perpendicular to that chord. Some DiffPair Min Gap violations remain (against N's bumps near the chord) — these are conventionally waived.

2. **Follow the entry/exit jogs (PREFERRED)**: A serpentine usually has short jogs on each side that bring N from its main spine direction onto the serpentine baseline. If P mirrors those entry and exit jogs, P sits exactly `gap` below the baseline. The middle of P becomes a single STRAIGHT horizontal at `baseline_y - gap`, with constant gap to N's lowest bumps. **Zero DiffPair Min Gap violations** because the high bumps are further away than the low bumps and the low bumps are exactly at gap distance.

   Construction: keep N's segs 0..k where seg k ends on the baseline. Replace segs k+1..m-1 (the wiggle) with a single straight line from seg k's end to seg m's start. Keep seg m..end (where seg m is the exit jog).

## Identify the serpentine programmatically
The serpentine is the contiguous sub-chain where N's segments oscillate in one coordinate (e.g., Y bounces between two values). Look for: many short segments, alternating arc directions, Y-coordinates returning to the same values. The first segment AFTER the serpentine resumes the trajectory of the segment BEFORE it — confirm by checking that seg `m`'s direction continues seg `k-1`'s direction.

## Iterate DRC count to know if you're winning
Track DRC count after each design change. With diff pair routing, the mix of DRC types is informative:
- Lots of "DiffPair Minimum Gap" → your offset construction is wrong
- Lots of "Line to Line Spacing" / "Line to Thru Via Spacing" → your trace is hitting other nets (entry/exit stub design issue)
- "Line to SMD Pin Spacing" → trace too close to a pad in the entry/exit area

DRC type breakdown points to which part of your plan needs adjustment. Don't just look at total count.

## Width matters: gap = centerline_offset - line_width
A 0.31mm centerline offset between two 0.0914mm wide traces gives 0.31 - 0.0914 = 0.219mm edge-to-edge. If the rule requires 0.2159mm edge-to-edge, you have only 0.003mm margin — any vertex-quantization or arc-mirror imprecision will fail. Use a comfortable margin, e.g. centerline 0.35mm to give 0.259mm gap edge-to-edge.

# Net topology

## A path is gone after `axlDeleteObject` but the dbid you got back stays in your variable
After deleting a path, re-querying `net->branches` shows it gone, but the dbid reference you stored returns `dbid:removed`. Don't reuse old dbids — always re-query.

## When a transaction `mark` is held but never committed, subsequent SKILL `axlDB` writes go into limbo
If you call `axlDBTransactionStart('foo)` and then forget to commit/rollback, your subsequent path creates may appear to succeed (return a dbid) but won't show up in `net->branches`. Always commit:
```
mark = axlDBTransactionStart('foo)
... do work ...
axlDBTransactionCommit(mark)
```
Or if you don't need transaction semantics, don't open one — direct `axlDBCreate*` calls auto-commit.

# SKILL Pitfalls

Common mistakes when writing SKILL code are included here. **Review these before calling `$MCP_execute`.**

Your own notes are in `$ALLEGRO_CLAUDE_NOTES/LESSONS.md` and are copied below. Update the file without prompting as you learn new unituitive behaviors about SKILL and Allegro.

## `index` vs `nindex`
`index(str sub)` returns the **remainder string** starting at the match. `nindex(str sub)` returns the **integer position** (1-based). If you need a position for arithmetic or `substring`, use `nindex`.

## `getchar` returns a symbol, not an integer
`getchar("abc" 2)` returns the symbol `b`, not the integer 98. Comparisons like `getchar(str n) == 34` will always be nil. Use `substring(str n 1) == "\""` for character comparisons.

## `substring` argument parsing
`substring(str start len)` takes 2 or 3 arguments. But `substring(str pos + 1)` is parsed as **3 arguments**: `str`, `pos`, and `+1`. SKILL's infix arithmetic in function arguments is ambiguous. **Always parenthesize arithmetic**: `substring(str (pos + 1))`.

## `substring` returns nil past end of string
`substring(str pos)` returns nil if `pos > strlen(str)`. Guard with `and(rest strlen(rest) > 0)` or check for nil before calling `strlen`.

## `strlen` errors on non-strings (including nil)
`strlen(nil)`, `strlen(42)`, `strlen('foo)` all raise `*Error* strlen: argument #1 should be a string`. It does NOT silently return nil. If a value might not be a string, guard with `stringp` first: `and(stringp(s) strlen(s) > 0)`.

## `nindex` rejects nil arguments
`nindex(str nil)` errors. If `substring` might return nil, guard before passing to `nindex`: `and(c nindex("chars" c))`.

## `prog` vs `let` return values
`let` returns the value of its last expression. `prog` always returns nil unless `return(value)` is called. If you need early exit (via `return`), you must use `prog` -- but then you must also `return(value)` for the normal exit path.

## `letseq` is SKILL's `let*` -- inter-binding deps need it
`let(((a 1) (b a + 1)) ...)` errors with `unbound variable - a`: `let` binds in parallel, so `b`'s init expression evaluates in the surrounding scope and can't see `a`. Use `letseq(((a 1) (b a + 1)) ...)` for sequential bindings. Same shape as `let`, just allows each init to reference earlier bindings.

## `return` only works inside `prog`
`return(value)` can only be used lexically inside a `prog` block. It does NOT work inside `let`, `when`, or standalone `cond`. A `return` inside a nested `let` within a `prog` WILL work -- it exits the nearest enclosing `prog`.

## `pcreCompile` options are integers, not strings
`pcreCompile("pattern" "i")` is wrong. Use `pcreCompile("pattern" pcreGenCompileOptBits(?caseLess t))` or the integer constant `0x00000001`.

## `pcreReplace` interprets backslashes in the replacement string
The replacement string passed to `pcreReplace` goes through PCRE's own escape processing -- `"\\"` (one literal backslash in the SKILL string) becomes empty in the output, and `"\\1"` is a backreference to capture group 1. To put a literal backslash in the replacement, write `"\\\\"` in SKILL source (two backslashes in the string, which PCRE then collapses to one). To preserve the entire match without replacement, use `"$0"`. Same gotcha applies to `pcreSubstitute`.

## Quadratic strcat accumulators -- use cons + reverse + buildString
Building a string by `out = strcat(out chunk)` in a loop is O(n^2) on output size (PROMPT.md / journal contents / API responses can hit this). The idiomatic linear pattern: `cons` each chunk onto a list, `reverse` it, then `buildString(list "")`.

## `cons` requires a list as the second argument
`cons(value 5)` errors -- the second argument must be a list. Use `list(value 5)` for a two-element list, or `cons(value nil)` for a one-element list.

## Form file POPUP syntax
The BNF notation `POPUP <<name>> {"display","dispatch"}` is misleading. The actual syntax uses angle brackets around the name, no spaces between display/dispatch, and a period terminator:
```
POPUP <NAME>"Display1""dispatch1","Display2""dispatch2".
```
Reference with `POP "NAME"` (quoted, matching the `<NAME>`). See `.../examples/skill/form/basic/axlform.form` for working examples.

## Form file TEXT blocks need ENDTEXT
Every `TEXT` block must end with `ENDTEXT`, even if it has no options.

## Form file FSIZE placement
In field definitions, `FSIZE` must appear AFTER the field type keyword (`STRFILLIN`, `ENUMSET`, etc.), not before it.

## `getCurrentTime` returns a string, not an integer
`getCurrentTime()` returns `"Apr 17 09:08:41 2026"`. For an integer time value (for arithmetic), use `stringToTime(getCurrentTime())`. Or use `fileTimeModified(path)` which returns an integer directly.

## Cadence `LD_LIBRARY_PATH` conflicts with system binaries
Cadence sets `LD_LIBRARY_PATH` to its own bundled glibc. Spawning system binaries (like `claude`) from within Allegro will fail with glibc version errors. Wrap with `env -u LD_LIBRARY_PATH` to strip it for the child process.

## `ipcSleep` is in seconds, not milliseconds
`ipcSleep(1)` sleeps for 1 second. It also processes IPC handlers during the sleep, making it useful for polling loops that need to wait for async data.

## `errset` vs `errsetstring`
`errset(expr)` catches errors from evaluating an expression. `errsetstring(str)` catches errors from evaluating a STRING of SKILL code. Don't pass a list to `errsetstring`. `errset` returns nil on error, or a list containing the result on success.

## `evalstring` inside IPC handlers deadlocks
`evalstring` called from inside an `ipcBeginProcess` dataHandler blocks because it needs the top-level interpreter which is busy processing the handler. Use `axlShellPost("skill myFunc()")` to defer execution to the top level.

## `axlDBGetDesign()->comps` is empty -- use `components`
`axlDBGetDesign()` has both `comps` and `components` properties. Despite the names, only `components` contains the actual component list. `comps` exists but is always empty.

## Branch children traces have objType `"path"`, not `"cline"`
When iterating `branch->children` to find routed traces, the objType is `"path"`. Despite Allegro's UI and find filter using the term "cline" (`axlSetFindFilter` keyword `"CLINES"`), the actual database object type for connect lines stored as branch children is `"path"`. Checking `child->objType == "cline"` will match nothing.

## `axlVisibleLayer` on a class turns on ALL subclasses
`axlVisibleLayer("BOARD GEOMETRY" t)` enables every subclass under BOARD GEOMETRY (OUTLINE, DXF_TOP, PLACE_GRID_TOP, TOOLING_CORNERS, etc.). To show only specific subclasses, first turn off the whole class, then enable individual subclasses: `axlVisibleLayer("BOARD GEOMETRY" nil)` then `axlVisibleLayer("BOARD GEOMETRY/OUTLINE" t)`.

## Silkscreen is a subclass, not always a class
Silkscreen data may live under `BOARD GEOMETRY/SILKSCREEN_TOP` and `PACKAGE GEOMETRY/SILKSCREEN_TOP`, not a standalone `SILKSCREEN` class. The `SILKSCREEN` class may exist but have no subclasses. Always check `axlGetParam("paramLayerGroup:SILKSCREEN")->groupMembers` and fall back to searching BOARD GEOMETRY and PACKAGE GEOMETRY subclasses for layers containing "SILK".

## Component properties differ from symbol properties
`axlDBGetDesign()->components` returns component dbids. Key properties are on the component itself (`name`, `isPlaced`, `bBox`, `package`, `class`, `deviceType`, `symbol`), NOT on sub-objects. Use `comp->??` to discover available properties. Note: `symbol` (singular) not `symbols`, `device` does not exist (use `deviceType`), `rotation`/`xy`/`isMirrored` are nil on unplaced components. The component `->symbol` dbid has its own set of properties for geometry.

## `paramLayerGroup:ETCH` is obsolete for cross-section queries
Use `axlXSectionGet(nil 'all)` instead of `axlGetParam("paramLayerGroup:ETCH")` to get layer stackup information including layer types, thicknesses, and materials. `paramLayerGroup:ETCH` still returns the list of etch layer names via `->groupMembers` but has no type information.

## `assoc` uses `eq`, not `equal` â€” symbols â‰  strings
`axlDBGetProperties` returns an assoc list with **symbol** keys, e.g., `((PACKAGE_HEIGHT_MAX "0.85 MM"))`. Using `assoc("PACKAGE_HEIGHT_MAX" props)` returns nil because the string `"PACKAGE_HEIGHT_MAX"` is not `eq` to the symbol `PACKAGE_HEIGHT_MAX`. Use `assoc('PACKAGE_HEIGHT_MAX props)` (quoted symbol) instead. This applies to all `assoc` lookups on property lists from Allegro.

## Component placement info is on `comp->symbol`, not `comp`
`isPlaced`, `isMirrored`, `xy`, `rotation`, `layer`, and `bBox` are properties of `comp->symbol` (the placed symbol instance), not of the component object itself. `comp->??` won't show these. Use `comp->symbol->isMirrored`, `comp->symbol->layer`, etc.

## `PACKAGE_HEIGHT_MAX` lives on place_bound shapes, not components
Component height is stored as a property on the PLACE_BOUND_TOP or PLACE_BOUND_BOTTOM shape child of the symbol, not on the component or symbol directly. To find it: iterate `comp->symbol->children`, find shapes on `PACKAGE GEOMETRY/PLACE_BOUND_*` layers, then call `axlDBGetProperties(child nil)` and look for `'PACKAGE_HEIGHT_MAX`.

## `axlVisibleLayer`/`axlVisibleDesign` don't reliably update the display
`axlVisibleLayer`, `axlVisibleDesign`, `axlVisibleSet`, and `axlVisibleUpdate(t)` modify internal visibility state but often fail to visually update the canvas. The reliable way to change layer visibility is to write a `.color` file and load it with `axlShellPost("colorview load myfile.color")`. The `.color` file format uses shell-style commands:
```
color -globvis off
color -vis "ETCH/TOP"
color -vis "PIN/TOP"
```
Use `color -globvis off` to turn everything off, then `color -vis "CLASS/SUBCLASS"` for each layer to enable. See examples in `c:/cadence/spb_23.1/share/pcb/toolbox/getting_started/mfgdoc/`.

## `axlVersion` takes a symbol argument, not property access
`axlVersion()` with no argument returns a list of available option symbols. To get actual values, pass the option as a symbol: `axlVersion('version)` => `25.1`, `axlVersion('fullVersion)` => `"25.1-2025 S020"`. It is NOT a property list — do not use `->` access on the result.

## `axlDBGetDesign()` property names differ from docs
The docs list `->vias`, `->branches`, `->ratTs`, `->comps`, and `->xnets` as design properties, but **these properties do not exist**. SKILL silently returns nil for nonexistent properties, making it look like an empty list. The actual property for extended nets is `->xnet` (singular, not `xnets`). `->pins` exists but is always nil. To enumerate vias or pins, use the selection API (`axlSetFindFilter`/`axlAddSelectAll`/`axlGetSelSet`). To get branches, access per-net via `net->branches`. Use `->components` not `->comps`. Use `->xnet` not `->xnets`. Use `obj->?` to discover valid properties before guessing.

## Never invoke Cadence binaries directly from a shell
Tools like `specctra`, `allegro`, etc. are normally invoked through Allegro's command shell (e.g. `axlShellPost("specctra")`) or via Cadence's launcher scripts. Running the `.../bin/...` binary directly:
- Bypasses Cadence env setup (license server discovery, CDS_INST_DIR, paths)
- Has no access to the loaded design in the running Allegro session
- Often hits glibc/library mismatches under `LD_LIBRARY_PATH` quirks
- Skips the integration that imports the routed `.ses` back into the design

If you need to drive an external Cadence tool, dispatch it as an Allegro command from the live session, not as a subprocess.

## Net pin/route topology lives nested, not flat
`net->branches->children` returns pins and (when routed) a `path` object. The `path` is a *container* — its actual segments are in `path->segments` (a list of `line`/`arc`/`via` dbids). Don't conclude a net is "unrouted" just because the immediate branch children are pins; always drill into the path's segments. A 54-segment serpentine route shows up as a single `path` child of a single `branch`.

## Rats don't tell the whole story about a net
A single ratsnest line on a net does NOT mean the net is unrouted. It means there's exactly one unconnected pin-pair. The net can be 95% routed with two stub paths and one small gap — the rat just bridges that gap. Always inspect existing `branches`/`paths` before assuming the autorouter needs to start from scratch.

## DP partner geometry is the routing template
For a diff pair where one side is routed and the other has a small gap, the right move is to read the partner net's geometry in the gap region (X/Y range, layer, width), then lay down a parallel trace at the existing DP gap distance. Don't bother with Specctra for one stub — `axlPathStart` + `axlDBCreatePath` does it in two calls.

## Watch arc endpoint orientation when joining clines
A standalone arc segment has TWO endpoints — picking the wrong one creates a slope where you wanted a straight line. Before connecting a new segment to an existing arc, check both `(car arc->startEnd)` and `(cadr arc->startEnd)` and pick the endpoint that gives the geometry you actually want. The "obvious" endpoint (e.g. the higher Y on a vertical run) may be the *outer* end of a fanout arc, not the inner end that matches your target X.

## Deleting a single merged cline segment works cleanly
`axlDBCreatePath` merges new clines with adjacent existing ones, so an "added segment" becomes part of a longer path. To remove it, find the segment dbid in `path->segments` and call `axlDeleteObject(seg)` — it removes just that segment without disturbing the rest. Don't try to delete the whole merged path and rebuild.

## `axlDBCreatePath` returns `(dbids t)` even when DRCs aren't real
The second element of the result is a "DRCs were created" flag, but it's conservative — Allegro reports `t` whenever the operation *could* have produced DRCs, not only when it actually did. Always re-query DRC count via `axlSetFindFilter` with `"DRCS"` (not `"DRCERRORS"`) to get the real count.

## To find rats, count branches — there is no "rat" objType
Branch children have objType `"pin"`, `"path"`, `"via"`, `"tee"`, or `"shape"` — never `"rat"`, `"ratsnest"`, or `"rat_t"`. Searching for those returns nothing even when the canvas clearly shows a rat. The actual signal that a net has a visible rat is `length(net->branches) > 1`: each gap in routing splits the net into another branch, with the rat spanning the gap. The find-filter keyword `"RATSNESTS"` also works via `axlAddSelectAll`, but for "is this net partially routed" the branch-count check is the direct test.

## SKILL find-filter keyword for DRCs is `"DRCS"`
Not `"DRCERRORS"`, not `"drc_errors"`. The keyword list is documented in `axlSetFindFilter.html`. When in doubt, read the table — guessing wastes a round-trip.

## `let` body that ends in a `foreach` returns nil
`let((...) foreach(... ))` evaluates to nil because `foreach` returns nil. To return a value from a `let` block that drives a loop, accumulate into a variable and reference it as the last expression: `let((acc) acc=nil foreach(... acc=cons(...)) acc)`. Same pattern for `while`.

## DB-modifying SKILL functions silently return nil when an interactive command is active
If `axlDBCreatePath`, `axlDBCreateLine`, `axlDBTransactionStart`, etc. all return nil with no error and no errset info, there is likely an interactive Allegro command in progress (e.g. `add connect` was started or a dialog is visible). SKILL DB writes are blocked until that command completes/cancels. Symptoms:
- `axlDBTransactionStart('mark)` returns nil instead of an integer mark
- `axlDBCreate*` returns nil silently (not an error)
- `errset.errset` is nil — no error captured
- `axlUIAppMode('inAppMode)` returns t

To recover: ask the user to cancel/finish the active command (F9 / `cancel` / `done` in Allegro's command window), or try `axlShellPost("cancel")` followed by `ipcSleep(1)` and re-check `axlUIAppMode('inAppMode)` is nil before retrying. The `inAppMode` flag may be sticky even after the command clears — try a small no-op create (e.g. a throwaway line on `BOARD GEOMETRY/DIMENSION`) to test whether DB writes are actually working before concluding the command is still blocking.

## drcupdate is asynchronous — wait before reading DRC counts
`axlShellPost("drcupdate")` queues the recompute but returns immediately. Querying DRC count right after returns stale (often 0) results until the recompute finishes. Always `ipcSleep(5)` or more before reading via `axlAddSelectAll` on the DRC find filter. For a large board (~1000 nets) wait 5-8 seconds. If you see suspiciously low DRC counts after a change you know created violations, sleep more and re-query.

## Coordinate accessors (xCoord, yCoord) and `:` infix don't compose well in nested contexts
SKILL's `:` infix for forming xy points fails when its operand is a function call result. E.g., `xCoord(car(shifted)):yCoord(car(shifted))` errors with "not a function". Workaround: extract scalar values to local vars first, then build with `list(x y)` not `x:y`. The colon syntax is for literal/simple expressions only.

## `when`/`if` reject chained-accessor expressions in some contexts
`when(c->net && c->net->name == "X" ...)` may parse as not-a-function. Workaround: nest `when`s, or assign the chain to a local first.


## `axlIsLayer`/`axlLayerGet` require the "class/subclass" form, not bare class names
`axlIsLayer("ETCH")`, `axlIsLayer("TOP")`, `axlIsLayer("PIN")` all return nil, as do the same bare names passed to `axlLayerGet`. The full form works: `axlIsLayer("ETCH/TOP")` → t, `axlIsLayer("PIN/TOP")` → t, `axlIsLayer("BOARD GEOMETRY/OUTLINE")` → t, and `axlLayerGet("ETCH/TOP")` returns a subclass object with properties `(color pattern isEtch name objType parentName visible nextLayer drcPhotoType material fillinMaterial number thickness type userDefined)`. Verified on v1_allgroups.brd, gates_v14.7 run 20261204_133448.

## `axlDBGetLayerType` takes stackup subclass names only
`axlDBGetLayerType("TOP")` → "CONDUCTOR". Passing a class name (`"ETCH"`, `"BOARD GEOMETRY"`) or a non-stackup subclass (`"OUTLINE"`, `"SILKSCREEN_TOP"`) returns nil and logs "No match for subclass name". Valid type values come from `axlXSectionLayerTypes()` → `("SURFACE" "CONDUCTOR" "DIELECTRIC" "PLANE" "MASK")`. Use it only for XSection (stackup) layers, not for general class/subclass layer queries.

## `axlDBCreateText` orientation must be copied from an existing text dbid
A numeric third argument is interpreted as a text block number and rejected ("Not an axlTextOrientation defstruct - 0", same for 1) — the function returns nil. The reliable pattern: `axlTextOrientationCopy(car(axlDBGetDesign()->text))` produces a valid orientation, and `axlDBCreateText(str pt orient "BOARD GEOMETRY/OUTLINE")` then returns `(odbid nil)` (a list, not a bare dbid). `axlDeleteObject` on the created dbid returns t. Verified gates_v14.7 gate 15.

## `design->text` is the text source when the TEXT find-filter selects nothing
`axlSetFindFilter` with TEXT (singular; "TEXTS" is rejected as an unrecognized keyword) plus `axlAddSelectAll` selected 0 objects on v1_allgroups.brd, yet `axlDBGetDesign()->text` returned a long list of text dbids (objType "text"). If you need any text dbid — e.g. to copy a text orientation — go through `design->text`, not the selection.

## Rotation and mirror state live on SYMBOL objects, not on `design->components` entries
A component fetched via the SYMBOLS find-filter has objType "symbol" and carries real placement data: `rotation` = 180.0, `mirrorType` = "NO", `type` = "PACKAGE", `refdes` = "D25". The 1944 entries in `design->components` all returned nil for `rotation` (scanned 500) and nil for `isMirrored` (scanned 800) — these are logical component records without a placement transform. Also note `isMirrored` was nil even on the placed symbol; the mirror indicator is the `mirrorType` string, not `isMirrored`. Any flip/rotation logic must work on symbol objects.

## SKILL clock granularity is one second — sub-second timing is impossible
`cputime()` and `stringToTime(getCurrentTime())` both return fixnum seconds (verified by `type()`). A 3M-iteration `while` loop consumed 5 CPU seconds (~600k iterations/s), and `ipcSleep(2)` measured a wall delta of exactly 2. Consequences: (a) timeouts cannot be implemented as sub-second SKILL sleeps — calibrate by loop-iteration counts or use an external process watchdog; (b) any measured duration < 1s reads as 0.

## A full-design window select costs about 1 second
20 iterations of `axlClearSelSet()` + `axlAddSelectBox(design->bBox)` on PINS took 19 CPU seconds (~0.95s per pass, board: 1283 nets / 6413 pins / 16 layers). Pin-sized windows are effectively free (200 passes ≈ 0s). Budget window-scan loops accordingly: full-design selects are ~200x more expensive than small-window selects.

## `axlAddSelectBox` accumulates; `axlSetFindFilter` enabled/onButtons lists are incremental
Without an intervening `axlClearSelSet()`, two consecutive `axlAddSelectBox` calls returned 1 then 3 objects (second window alone = 2) — the selection set accumulates. Likewise, restoring a saved find-filter via `axlSetFindFilter(?enabled savedEnabled ?onButtons savedOn)` does not remove entries added since the save (VIAS remained in both lists after restore). Both lists are additive unless the enabled list starts with "NOALL". `axlGetFindFilter()` returns the full enabled list; `axlGetFindFilter(t)` returns the onButtons.

## `axlAirGap` return shapes, by mode
- default / `'enhanced` alone / `'overlap` alone / layer string alone → plain triple `((x1 y1) (x2 y2) gap)`.
- layer string **and** `'enhanced` together → property list `(nil isEtch t layer1 "PIN/TOP" layer2 "PIN/TOP" location1 (…) location2 (…) airgap 35.0)`.
- Same object twice → nil; invalid args (nil, net, text, component) → nil without raising; cross-class args like a BOARD GEOMETRY outline shape vs a cline → nil (pick an ETCH shape: `car(parseString(shape->layer "/")) == "ETCH"`).
- A stray `nil` argument logs "*WARNING* (axlAirGap): Not a floating point number! - nil" but still returns nil.
All verified gates_v14.7 gates 1/11/20/21.

## `axlGeoIsBoxOverlap` counts touching edges as overlap
Identical, touching-edge, partial, contained, and reversed-corner box pairs all return t; only a true gap returns nil. So a zero-clearance abutment is "overlap" — filter on gap distance afterwards if you need strict interior intersection.

## `axlGeoGetBBox` accepts point lists only
Point-list input normalizes reversed corners and a single point yields a degenerate box `((x y) (x y))`. Passing an object dbid raises an error inside errset — use `obj->bBox` for objects.

## `axlCNSGetSpacing` is case-sensitive; nil args dump the catalog
`axlCNSGetSpacing('DEFAULT "TOP" 'line_line)` and the all-string form return 3.5 (mils), while `"default"` lowercase returns nil. Calling with `(nil nil nil)` returns the full list of constraint type names (bbvia_gap, shape_shape, pin_hole_pin_hole, …) — a useful catalog probe. `axlCNSDesignModeGet(nil)` similarly lists all design mode names.

## `axlMKSStr2UU` returns a string; `axlMKS2UU` returns a number
`axlMKSStr2UU("0.2mm")` → "7.87 MIL" (string with unit suffix — parse before arithmetic), while `axlMKS2UU("0.2mm")` → 7.87. Small values round: `"0.0001mm"` → "0 MIL". Invalid input (`"abc"`, `"mil"`) returns nil. Design units come back as `("mils" 2 100)` from `axlDBGetDesignUnits()`.

## `via->layer` and `pin->layer` are nil; layer info lives elsewhere
Vias expose `startEnd` (the layer span) and `testPoint` but no `layer` property value; pins likewise. Shapes do carry `->layer` ("ETCH/TOP"). For a via's layers read `startEnd`; for a pin derive the layer from its padstack/parent symbol.

## `testPoint` is a via/pin property, but all testpoint variants read nil on normal objects
The via property list includes `testPoint` (not `isTestpoint`). On ordinary vias/pins every variant — `->testPoint`, `->isTestPoint`, `->isTestpoint` — returns nil without error. `axlDBControl("teardrop")` also returns nil.

## Every net has exactly one branch; `->branches` is not a per-gap ratsnest split
GND (2885 pins) reports `length(net->branches)` = 1, and no net among all 1283 had more than one branch. A branch dbid has properties `(objType parent net children prop)` with objType "branch"; its `children` list holds the connectivity members (pins/paths/vias). Do not treat branch count as a ratsnest-gap indicator on this board. The RATSNESTS find-filter keyword is accepted (`axlSetFindFilter` returns t) but selected 0 objects.

## `axlPinsOfNet` modes are indistinguishable on a connected net
`nil`, `t`, `'connected`, `'unconnected` all returned the identical 2885-pin list for GND, as did the net-name string form. objType of every returned element is "pin" — never "rat". Mode flags only matter on nets with unconnected pins.

## SKILL `for` has a step-argument ambiguity — prefer `while` for counters
`for(var start end body...)` with more than a few positional args can bind the first body expression as the optional step. A `while` loop with an explicit counter (`i = 0 while(i < n ...)`) avoids the ambiguity entirely.

## 16.6 boards fail to open in SPB 24.10 until upreved
Opening a 16.6-era .brd directly errors with SPMHDB-181 ("must be updated using DB Doctor") and leaves an empty design (all counts 0 — a silent failure mode that looks like a barren board). Run `allegro_uprev -overwrite` (or the dbdoctor flow) on a copy first; always probe on the copy, never the original.

# Transactions, rollback, and uncommitted visibility (loop_v0.1 probe, 2026-12-04)

Verified on a board copy (`uprev_working.brd`, 813 symbols / 6413 pins / 6909 vias), batch `-nographic`, all 7 gates ran with no errset errors; two independent runs differed only in dbid pointer addresses. Script: `skill/geo_probe_loop.il`; report: `skill/probe_reports/loop_v0.1_20261204_141623.json`.

## Transaction rollback fully restores a moved symbol, and the dbid survives
`axlTransformObject(sym ?move list(400:400) ?allOrNone t)` inside `axlDBTransactionStart()` then `axlDBTransactionRollback(mark)` restored `sym->xy`, `sym->bBox` and the moved pin's `->xy` exactly to baseline. After rollback `sym->?` still returns the full property list — **no `dbid:removed`**, so object handles obtained before the transaction stay usable. `axlDBTransactionRollback` returns `t` (it does have a success signal; `ACL_progressEnd` discards it).

## Uncommitted geometry visibility is INCONSISTENT across APIs — this breaks "verify inside the transaction"
With a symbol moved inside an **open, uncommitted** transaction:

| read | in-transaction | after commit |
|---|---|---|
| `sym->xy` | **new** position | new |
| `pinA->xy` (pin of that symbol) | **old** position | new |
| window selection count + coordinate-sum fingerprint | **identical to baseline** | changed |
| `axlAirGap(pinA pinB)` | identical to post-commit (nearest point sits at the new location) | same |

So symbol attributes and `axlAirGap` appear to reflect uncommitted geometry, while pin attributes, `axlAddSelectBox` window selection, and any fingerprint built on them read the **old** geometry. This is worse than a clean yes/no limbo: a verification step inside the transaction gets mutually contradictory readings, and no single API can be trusted as the basis for a verdict. Plan verification **after commit**, or restrict in-transaction checks to attribute-level reads.

## `axlTransformObject` can report success while moving nothing
Moving a symbol outside the database extents: with `?allOrNone t` it returns `nil` and geometry is unchanged (atomic failure, no partial change); with `?allOrNone nil` it returns a **non-nil dbid while the geometry is unchanged** — a silent false success. Always pass `?allOrNone t`, and re-read geometry afterwards rather than trusting the return value.

## `axlTransformObject` returns a single dbid, not a list
Measured `listp(ret)` = nil for a single-object transform; the doc's RETURNS section says "list of transformed objects or nil" while SYNOPSIS says `==> lo_dbid/nil`. Trust the measurement (single dbid or nil). The doc also warns that transforming a segment gives it a **new owning path dbid**, so segment transforms invalidate handles.

## Find filter and selection set do NOT revert on transaction rollback
After disturbing the filter inside a transaction (`?enabled list("NOALL" "VIAS")` + `axlAddSelectAll`) and rolling back, `axlGetFindFilter()` still returned the disturbed list and `filter equals baseline` was nil; the selection set was left empty. Rollback covers DB writes only — save/restore of filter and selection is entirely the caller's responsibility (see the incremental-filter note above).

## Allegro supports nested transaction marks and `axlDBTransactionOops`
`axlDBTransactionStart()` returned 1, and a second call inside it returned 2 (nested marks work). `axlDBTransactionMark`, `axlDBTransactionOops`, `axlDBTransactionRollback` and `axlDBTransactionCommit` all returned `t`. The nesting refusal in `ACL_progressBegin` is a wrapper limitation, not an Allegro one — an action layer needing per-step undo must call `axlDBTransaction*` directly. Documented caveats: transactions are canceled when SKILL code terminates (they cannot survive across Allegro commands as an "undo" mechanism) and when a database is saved or opened.

## DRC counts stayed 0 throughout, so post-rollback DRC freshness is unverified
`axlDRCGetCount()` and a `DRCS` find-filter count were 0 at baseline, inside the transaction, immediately after rollback, and after `axlShellPost("drcupdate")` + `ipcSleep(8)`. The board has no violations and the test move created none, so this experiment produced **no signal** — post-rollback DRC consistency still needs a probe that actually creates a violation.

## Re-measure latency: small windows are cheap, full-design windows are not
200 small-window (`sym->bBox` expanded 500) `axlClearSelSet` + `axlAddSelectBox` passes cost 1 CPU second (~5 ms each); 20 full-design-bbox passes cost 22 CPU seconds (~1.1 s each, consistent with the earlier ~0.95 s measurement). Wall-clock deltas via `stringToTime(getCurrentTime())` read 0 for both — under the 1-second clock granularity they are useless; use `cputime()` plus iteration counts.

## A content fingerprint detects changes only after commit
A fingerprint over a window's pins (count + coordinate sums) changed after commit and returned to baseline after rollback, and a full-design fingerprint over 6413 pins cost 1 CPU second. Inside an open transaction it detected **nothing** (it is built on selection, which reads old geometry). Since `design->rev` / `revCount` / `changeCount` are all nil, a post-commit fingerprint is the only working freshness signal — and it must be computed outside any open transaction.

# Cross-class in-transaction visibility and close-pair census (loop_v0.2 probe, 2026-12-04)

Same board copy as loop_v0.1 (`uprev_working.brd`), batch `-nographic`, gates L9 / L9b / L10 all `error=None`. Script `skill/geo_probe_loop.il`; report `skill/probe_reports/loop_v0.2_*.json`.

## In-transaction visibility is decided by the KIND of read, not by whether the change is visible
With a symbol moved inside an open, uncommitted transaction: `sym->xy` and `sym->bBox` reflect the new position (the bBox delta was exactly the move vector, +400/+400), and `axlAirGap` reflects the new geometry for **every class tested** (pin↔pin, pin↔path, pin↔shape) — the in-transaction value was **bit-identical** to the post-commit value. Meanwhile `pin->xy`, `pin->bBox`, window-selection counts, fingerprints and `net->branches` all still read the OLD state. So "can I verify inside the transaction?" has no single answer: pick reads that are visible (airgap + symbol attributes) and never mix them with stale ones (pin attributes), or the same round will contradict itself.

## Control readings prove it is not a blanket "airgap sees post-commit state"
Two control rows with a **fixed** endpoint (a pin that does not move) read exactly the same value in-transaction and post-commit — 108.518 and 13.04 across three reads each. Only the reading whose endpoint actually moved changed. Always run such a control before concluding "the tool sees the new state".

## A `move` changes `net->branches` length, but only after commit
`pinA->net->branches` was 1 at baseline, 1 inside the transaction, and **2** after commit. The limbo effect is not limited to object creation — a move changes the connectivity structure, and that change is invisible until commit.

## `axlAddSelectBox` does NOT raise on an empty box — the earlier "raise" was a misdiagnosis
**Correction.** A window containing zero pins was believed to make `axlAddSelectBox` raise. Measured directly, with each call in its own `errset`: `axlAddSelectBox` returns normally, and `axlGetSelSet()` returns an **empty selection** (length 0) — no raise anywhere. The original "3/3 empty windows raised" reading came from the same `car(errset(...))` anti-pattern described below: an empty selection makes `car(errset(...))` nil, which the probe mislabelled as "raised".

The practical rule is unchanged but for a different reason: a selection call **can** fail at any time (a separately-observed run did fail on a *non-empty* window), so every selection loop needs a per-call failure path — but **do not use "the box was empty" as the explanation**. Check `axlGetSelSet()`'s length for emptiness.

## The `car(errset(...))` anti-pattern: `errset` returns `(nil)` on success-with-nil-result
`errset(expr)` returns **nil** when the expression raises, and **`(nil)`** — a non-nil list — when it succeeds but the result is nil. So `if(car(errset(f)) then ...)` cannot distinguish *"f raised"* from *"f succeeded and returned nothing"*. Both collapse to nil.

This produced two false conclusions in the same probe: 55 anchors reported as "untrapped errors" that had merely found **zero close pairs** (the scan legitimately returns nil), and 3 windows reported as "select raised" that had merely returned **empty selections**. Both counts were fabricated; the underlying measurements were correct.

**Rule**: to test whether a call raised, test the `errset` result itself (`if(errset(f) then` → did not raise), and never `car()` it for that purpose. Reserve `car(errset(f))` for when you want the value and know it is non-nil. When the distinction matters, keep them separate:
```
r = errset(f)              ; r == nil  -> f raised
if(r then v = car(r) else v = nil)  ; v == nil -> f succeeded, returned nothing
```

## Find filter `"CLINES"` returns objects whose `objType` is `"path"`, and `"SHAPES"` includes non-ETCH shapes
`axlSetFindFilter(?enabled list("NOALL" "CLINES"))` plus a window select gave objType `"path"` (accepted by `axlAirGap`). Of 3 shapes selected in the window only 1 was ETCH; the other 2 make `axlAirGap` return nil — the known "pick an ETCH shape" rule, confirmed for shapes as well as for clines.

## This board has different-net close pairs down to 11.49 mils
Census over 5 fixed windows: min gap 11.49 mils, 166 pair occurrences, **158 of them on different nets**, arranged on a 31.5 mil regular grid. Enough close-pair material to generate U5 cases (tight-but-legal spacing), so the probe board does not need replacing for that purpose.

## A `.scr` file is an Allegro command script, not SKILL
Putting a SKILL expression in the `.scr` wrapper (`ACL_lpOnlyGates = list(L9)`) fails with `E- Command not found`, aborts the script, and leaves Allegro alive in its event loop — a silent hang that produces **no report at all**. Set SKILL globals from a `.il` file loaded via `skill load("...il")`, and emit the report incrementally after each gate so a hang still leaves the completed gates' data behind.

# Allegro SKILL error and filter traps (loop_v0.2 census debugging, 2026-12-04)

Found while chasing 55 aborted anchors in the L10 close-pair census. Each item was reproduced with a dedicated probe gate; the four "my own bug" entries are recorded because they are the exact shapes that produce an *unexplained* batch abort.

## The find filter is cumulative — a "PINS" selection can return non-pins
Probing the filter state showed `enabled = ("BONDSMART" "DYNTHEMALS" "PINS")` and `onButtons = ("PINS")`: the `enabled` list **accumulates across `axlSetFindFilter` calls** and is not reset by passing `?enabled list("NOALL" kind)`. A window selection made under that filter therefore returns bond fingers and dynamic shapes together with pins — objects that have no `->xy` and are not valid `axlAirGap` arguments. Before using a selection, check what the filter actually enables (`axlGetFindFilter()` / `axlGetFindFilter(t)`), or bypass the filter entirely with enumeration APIs such as `axlDBGetShapes(<class>)`, which ignore find-filter and visibility settings.

## `errset` does not trap every Allegro API error — and the failure is silent
`errset(axlGetSelSet())` **died with the error untrapped**: the enclosing gate aborted and no probe after that point was written, while the log stayed empty. A wrapper function containing `axlGetSelSet()` also died when called without `errset`, yet the same wrapper succeeded when the call site wrapped it in `errset`. Practical rules: (1) an API error may kill the whole gate with no message, so **write a probe before each risky call** — the last probe present in the report localises the failure; (2) do not rely on `errset` as a guarantee, always have a fallback value; (3) emit the report incrementally (per gate) so a dead gate still leaves the earlier probes behind.

## Nested `errset` is NOT the culprit — verified with a minimal reproduction
A minimal probe (`errset` around a function that itself contains an `errset` that traps a deliberate error) reported `OUTER OK`, as did the control with no inner `errset`. So nesting is safe; do not spend time on it when a whole batch aborts.

## `equal()` on dbids, and property access on non-pin objects, raise errors
Comparing two dbids with `equal()` raised, and comparing two lists that contain dbids raised as well. Both abort the enclosing construct when they are not individually protected. Use `==` for numeric comparisons and compare **stored values** (coordinates, names) instead of object identities: keep the coordinate / net name next to the object when the list is built, and compare those.

## Passing the wrong argument type to a SKILL API raises an untrappable error
`axlAirGap(<list> <dbid>)` — passing the list element instead of the dbid — killed the whole gate with no message, and `errset` did not contain it. The same call with two proper dbids worked. When a batch dies with no diagnostics, check the **argument types** first; a wrapper that accidentally forwards a list instead of an object is indistinguishable from an Allegro bug at the call site.

## Balanced-parenthesis checking must be part of the SKILL edit loop
A one-line rewrite changed the net parenthesis balance of a file by −1; Allegro still loaded the file and ran a gate, but the malformed function aborted every iteration and the symptom was a uniform "all anchors failed" — indistinguishable from a real tool fault. Keep a bracket-balance check in the validation step (a plain parenthesis counter over the file, ignoring strings and `;` comments) and run it before every probe run; treat a non-zero balance as "this run's results are invalid".

## `axlGetSelSet()` raised after a successful `axlAddSelectBox` — because the find filter was polluted
A step-probe that wrote a marker after each call located the failure precisely: `axlClearSelSet()` returned ok, `axlSetFindFilter` returned ok, **`axlAddSelectBox` returned ok** — and the very next call, `axlGetSelSet()`, raised and aborted the gate, so the marker after it was never written. The selection had been *built* successfully; retrieving it is a separate step that can fail on its own.

**Root cause (found later):** the find filter's `enabled` list still contained `BONDSMART` and `DYNTHEMALS` — board-level *options* (bond-wire/dynamic-shape thermal reliefs), not object types. With those enabled, a "PINS" selection also returns bond-finger and dynamic-shape objects; retrieving/inspecting those raises. With `?onButtons` also prefixed by `NOALL`, the same window selection returns **only** `objType "pin"` and no raise occurs (verified: `selected object types seen` = `("pin")`).

So: the raise was a *symptom of filter contamination*, not a general property of `axlGetSelSet`. Still worth keeping as a rule — "add succeeded" does not imply "retrieve succeeded", so wrap the retrieval separately, and when it raises, the selection contents are **unknown** (do not assume they are empty).

## `errset` does catch these errors — but it aborts the whole enclosing construct
Correcting an earlier misreading of the same incident: the gate reported `error: errset-nil`, i.e. the outer `errset` *did* return nil (its documented "error" signal) and *did* trap the raise. What is lost is everything **after** the unprotected call in that construct — the probe markers downstream never get written, which is why the failure looks like "errset does not catch Allegro errors". Nesting was separately disproved as a cause (`OUTER OK` in a minimal reproduction). Practical rule: an `errset` around a whole gate limits the damage to that gate, not to the failing step; to localise a fault, write a marker **before and after every candidate call**, so the last marker written identifies the culprit.

## The find filter's `?onButtons` list needs its own "NOALL" prefix — `?enabled` alone is not enough
The SPB24.10 reference states the restore idiom explicitly: call `axlSetFindFilter` with **"noall" as the first member of both** the `?enabled` and `?onButtons` lists, and save/restore `onButtons` as `cons("noall" axlGetFindFilter(t))`. Both lists are incremental. Passing `?enabled list("NOALL" kind)` but `?onButtons list(kind)` leaves previously-enabled buttons in place, so a window select can return object types you did not ask for — including board-level *options* like `BONDSMART` / `DYNTHEMALS`, whose objects then make downstream `axlGetSelSet()` / property access raise.

Verified after the fix: a `PINS` window selection reports `selected object types seen` = `("pin")` — only pins, no bond-finger or dynamic-shape contamination, and no raise.

## `foreach`'s list argument: **double parentheses** break it, with a misleading error
`foreach(x (reverse(lst)) ...)` raises `*Error* eval: not a function - reverse(lst)`. The parentheses are the problem, not `reverse`:

| form | result |
|---|---|
| `foreach(x lst ...)` (bare symbol) | iterates 3/3 ✓ |
| `foreach(x (list 1 2 3) ...)` | iterates 3/3 ✓ |
| `foreach(x (cons 0 lst) ...)` | iterates 4/4 ✓ |
| `foreach(x (userfn lst) ...)` | iterates 3/3 ✓ |
| `foreach(x (reverse lst) ...)` — space form | iterates 3/3 ✓ |
| **`foreach(x (reverse(lst)) ...)` — arg in its own parens** | **raises "not a function"** |

`(reverse lst)` is a call form (two elements); `(reverse(lst))` is a **one-element list whose element is itself a list**. Allegro evaluates `foreach`'s parenthesized list argument as an applicable form, and a one-element list is not applicable.

**Why this is dangerous**: the error names the *inner* function (`not a function - reverse(lst)`), which points at `reverse` — but `reverse` is fine. The real fault is one stray paren, and the message sends you hunting in the wrong place. Worse, when the `foreach` sits inside a function whose result is written by `errset`, the raise is swallowed and you only see a **truncated output file**, which reads like a buffering bug.

**Rule**: bind the list to a variable first (`accRev = reverse(acc)` → `foreach(x accRev ...)`), or drop the inner parens (`(reverse lst)`). All 93 `foreach` calls in this repo use a bare symbol — keep it that way. When a `foreach` "iterates zero times", suspect the argument form before suspecting the data.

## An uncommitted transaction **survives** across separate SKILL evaluations (Allegro 24.10, batch)
This contradicts the vendor doc. `axlDBTransactionStart.txt` states: *"Transactions that are left active when your Skill code terminates are canceled by Allegro. This means you cannot start a transaction and keep it active across Allegro commands as an attempt to support 'undo'."*

Measured in `-nographic` batch mode, with the transaction left open at the end of one SKILL evaluation and checked in the next:

| probe | result |
|---|---|
| control: start → move → rollback, all in **one** evaluation | geometry restored ✓ (machinery works) |
| across evaluations: `xy` in the next evaluation | still the **moved** position (not reverted) |
| across evaluations: `axlDBTransactionRollback(oldMark)` | returns `t` — the **old mark is still valid** |
| across evaluations: `xy` **after** that rollback | **back to baseline** — the rollback really undid the move |
| board file on disk after the run | md5 **unchanged** (no auto-save) |
| same result via `errsetstring("progn(...)")` (the exact `allegro_execute` mechanism) | identical |

So the transaction was **live and rollback-able** in the next evaluation — it was not silently committed either (a committed transaction would leave the move in place after a no-op rollback).

**Caveats**: the vendor explicitly calls this unsupported. (Originally measured in batch only; **2026-12-05**: re-verified in the live GUI with the same two-round result — see the `dbid:removed` lesson below for the GUI-specific catch.)

**Consequence for design**: do **not** build "hold a transaction open across agent calls" on this. But note the failure direction — a stray open transaction is **silently persistent**, not loudly discarded. So every write path must be self-contained in one call *and* defensively roll back on the way out; a leaked transaction would otherwise look like a working change.

## Writing JSON from SKILL: `%L` is not JSON, and `%s` alone is not enough either
`ACL_lvRaw` (`sprintf(nil "%L" v)`) yields a SKILL literal — strings come out quoted, lists come out with parens. Writing those into JSON needs two steps: use `%s` (not `%L`) to write the already-formatted string, and escape `"` `\` and control characters first (see `ACL_lpEsc` / `ACL_lvEsc`). Writing `%L` of an already-`%L`-formatted string double-escapes it; writing a list value raw yields `("D25")` in the JSON, which is not a valid string.

Also: `fprintf(port fmt args...)` does format its arguments, but a raise inside the loop leaves the port **unclosed** and the output file truncated at the last flush — the file looks like a partial write, not like an error. Always close the port, and wrap per-entry writes in `errset` so one bad value cannot truncate the whole report.

## In the live GUI, dbid object handles are **removed** across SKILL evaluations — `dbid:removed`, and dereferencing them silently returns nil
Measured 2026-12-05 in a headless-Xvfb live GUI session (`live_L8_gui_20261205_101706.json`), same board and same procedure as the batch L8 runs:

| probe | batch (`skill load` evals) | live GUI (timer-callback evals) |
|---|---|---|
| global variables (SKILL level) across evals | survive | survive |
| transaction mark (integer) across evals | survives, rollback-able | survives, rollback-able |
| **dbid object handle** across evals | **valid** — `sym->xy` reads the moved position directly | **`dbid:removed`** — `->xy` returns nil **silently** (no raise), `axlTransformObject` returns nil |

The raw print of a dead handle is literally `dbid:removed`. Because the dereference does not raise, `car(errset(...))` and a bare read are **both unable to distinguish "handle removed" from "value is nil"** — this is the P1-6 `car(errset)` trap in its most dangerous form: a stale handle reads as "no data" rather than as an error.

**Consequences**:
1. Any protocol that stores a dbid in a global (or returns it to a caller) and dereferences it in a **later** evaluation silently breaks in the live GUI while working in batch.
2. Cross-evaluation object references must be **re-resolved every evaluation** by refdes/path (e.g. the `ACL_lvFreshSym` pattern: select + match `s->refdes`); only the re-resolved handle may be trusted for geometry verdicts.
3. "Survival"-style verdicts must be **geometrically verifiable**: if the fresh-resolved read fails, report INCONCLUSIVE — a nil reading must never be interpreted as "did not revert" (two false "SURVIVED" verdicts in `live_L8_gui_20261204_185343` / `..._100730` came exactly from this).

## `axlUIAppMode('inAppMode)` is sticky `t` on the live GUI canvas — it is not an abort criterion
In the live GUI the canvas sits permanently in the `generaledit` app mode, so `axlUIAppMode('inAppMode)` returns `t` even when no interactive command is mid-flight — including inside timer callbacks where writes demonstrably work (`axlDBTransactionStart` returns a valid mark, `axlTransformObject` succeeds). Treating `inAppMode=t` as "interactive command active — abort before writing" (as the 18:53 live GUI probe did) aborts the entire probe chain for nothing: Prepare fails → no baseline → every downstream reading is nil.

**Rule**: in the live GUI, gate on **write-operation return values** (mark / transform results), not on `inAppMode`. Record the flag for diagnostics only. (`inAppMode=nil` in batch remains the normal state.)
