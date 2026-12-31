# Memory

Why the readers scan instead of parsing, why the writers emit text, and the
cost behind each decision.

## A tree costs many times its file

`xml.decode` builds a tree that is only useful whole. Decoding and walking a
sheet are linear in its cells, but the tree costs many times the size of its
XML in memory. Memory is the limit: an ordinary large export does not fit.

## Scanning instead

`src/topics/scan.j` walks element boundaries over the raw `bytes`. The codecs
find each row with the scanner and hold no more than that row, so streaming a
sheet holds a small fraction of what `xml.decode` of the whole sheet does.

Three properties of the scanner are load-bearing:

1. **The hot primitives stay native.** `indexOfByte` wraps `binary.indexOf`;
   `matchesAt` is one `binary.slice` and a comparison, and takes `bytes` so a
   caller in a loop converts its probe once.
2. **Name matching respects boundaries.** `<row` occurs inside `<rowBreaks>`
   and `<c` inside `<cols>`, so `openTagAt` and `closeTagAt` check the byte
   after the probe. Without that every worksheet takes the nesting-aware slow
   path.
3. **Large child lists stream.** `nextChild` yields one child at a time.
   `childNodes` builds a list and is only for small, bounded cases; a
   `<sheetData>` has one child per row.

## Where a tree is still right

For an XLSX row, `decodeLeaf` passes the row to `xml.decode` once and reads
the cells from the tree, which is several times faster than an interpreted
scan with one `nodeAttr` per attribute.

ODS cannot do this, for correctness rather than speed: `xml.children` returns
only elements and `xml.text` concatenates all of an element's text, so
`<text:p>a<text:span>B</text:span>b` decoded to a tree reads as `abB`. Styled
cells are mixed content, so ODS is read by the byte walk.

## The `xml` builder is quadratic

Building output with `xml.element` / `setAttr` / `append` copies on write, so
it is quadratic in the output where string assembly is linear.
`src/topics/emit.j` appends pieces to a `list of string` and joins once;
`xml.encode` is kept for small bounded parts.

## Accumulators passed through calls

Under value semantics a growing accumulator passed to a function is
deep-copied on every call, which makes the loop around it quadratic.

**In the readers.** Passing the `Sheet` through a per-row call and merging
cells into it is quadratic. Each row returns its own cells (`Placed`), and the
sheet's map is filled once in a local loop.

**At the API.** A consumer's call crosses the module boundary, so the cost is
higher: one `cellAt($s, ...)` per cell copies the cell map each time and is
far slower than one `rows($s)`. That is why `rows`, `row` and `valuesIn`
exist.

**In the XML emitter.** Threading an `Emitter` struct in and out of every
builder copies the accumulated list each time, which brings the builder's
quadratic back. The builders are pure string functions and each writer keeps
its list as a local.

**In the formula tokeniser**, twice over. Passing its growing token list
through a helper copies it, and `strings.substring($s, $i, $i + 1)` is
rune-indexed and so walks i runes to reach the i-th: a per-character scan
that way is quadratic. The tokeniser keeps its list local and indexes a
`strings.chars($s)` list, and is linear.

## Building a sheet

`setRow` copies the cell map once per row rather than once per cell, but
building a whole sheet that way stays quadratic because every call returns a
fresh `Sheet`. `sheetOf` fills the map once and is linear, so it is the
documented way to build a sheet.

## Binding copies, indexing does not

Reading one entry of a map held in a struct in a list in a struct:

| shape | cost of one read |
|---|---|
| `$book.sheets[$i].cellRows[$r].values[$k]`: index the chain in place | no copy |
| `f($book.sheets[$i], $key)`: pass the sheet to a helper | copies the sheet |
| `def s as Sheet init $book.sheets[$i]`, then index `$s` | copies the sheet |
| `def held as map init $s.cellRows`, then index `$held` | copies the map |

Writing, `$work.sheets[0].cellRows[$r].values[$k] = $v` mutates a local in
place without a copy, while `$acc = setOne($acc, $key, $v)`, a setter returning a fresh value,
copies the map on every write.

**Binding or passing a compound value copies it; indexing through it does
not.** A struct parameter is free (passing `$sc` costs nothing), but
`def x init <compound>` and `Struct{field: <compound>}` deep-copy. Binding
where indexing would do makes every range quadratic. In the evaluator:

- `Scope{book: $wb, ...}` would copy the workbook once per nested reference,
  so the workbook is not in `Scope`;
- `for (def s in $wb.sheets)` copies every sheet it passes, so the workbook
  loops in `model.j` index instead of binding;
- `sheetByName` copies the sheet it returns, so reading one cell through it
  costs a map copy.

`recalculate` builds its result map once. `SUM` and recalculation are both
linear.

## The model's tables

A map entry costs several times a list entry, whatever its key. 138,800
short text cells (5,552 rows of 25), RSS over an empty program's 65 MiB, on
0.30.0: keyed by A1 50 MiB, by an int 38 MiB, as `map of int to CellRow`
(a row's columns and values as two lists) 15 MiB, as one list 3 MiB.

So a sheet holds its cells by row (`cellRows`) and its styles as runs of rows
per column (`styleRuns`): Excel styles a column alike, one run where a
per-cell index was one map entry per cell. The XLSX reader fills both a row
at a time, in place; collecting the sheet's cells and styles as lists first
held more than the model. Max RSS of `open` plus `rows`, every cell styled:

| cells | before | after | `openRows` |
|---|---|---|---|
| 694 x 25 | 74-77 MiB | 69-77 MiB | 67-77 MiB |
| 5,552 x 25 | 336-360 MiB | 141-155 MiB | 125-133 MiB |

At 694 rows the interpreter and the deck's code (about 70 MiB) are most of
it. `sheetOf` of the larger sheet went from 138 to 89 MiB, with
`setAreaStyle` over every cell from 178 to 119 MiB.

## The streaming cursor across modules

From another module, a call whose body binds the cursor to a local copies
the whole cursor on every call. `hasRow` did, for the rare widening path,
which is now its own function. 694 rows read with `hasRow`, `nextRow`,
`rowValues` and `rowNumber` from another module copied 52.8 MiB before (45 MiB
in `hasRow`) and 8.1 MiB after; 5,552 rows 444.5 and 66.7 MiB. What is left
is linear: each row's values, and the window refills.

## Iterative resolution

Following a reference by recursively evaluating its target has two defects.

A **fan-out** costs 2^n. In a column where each cell is `A{n-1}+A{n-1}`, every
level doubles the work; resolving each cell once makes it linear.

A **chain** recurses as deep as it is long, and bounding the recursion at
`MAX_FORMULA_DEPTH` (64) to protect the interpreter would make a 100-row
running total answer `#REF!`.

`resolveFrom` fixes both. It walks the dependency graph iteratively over an
explicit stack and writes each computed value into a working copy of the
workbook in place, which indexing makes free (see above). The formula is then
evaluated with every reference already a literal. Chain length is bounded by
`MAX_RESOLVED_CELLS`, not by the interpreter's stack.

What a formula depends on is kept as areas, and only the formula cells the
sheet stores inside them are listed. A key per covered cell took 15 s and
440 MB for one range of a million cells. Cells are tracked by a number
(`cellId`), not by a `Sheet!A1` text, which a sheet name holding `!` would make
ambiguous.

The walk itself must not copy. Popping with
`$stack = lists.slice($stack, 0, len($stack) - 1)` copies the list, and
removing a key by rebuilding the map copies the map, once per cell each,
which makes the walk quadratic. It keeps a live length and sets
`$onStack[$key] = false` instead.

A list or a map is only cheap if you never replace it.

## Parsing stays quadratic in formula width

The one known problem with no fix in this language. A left-associative chain
builds a left-leaning tree, and `Expr.Binary{parts: [$acc, $next]}`
deep-copies the subtree at every step, so building it is quadratic in the
number of nodes even on a bare enum, with no parser involved.

An arena (nodes in a flat list, children by index) would make it linear and
needs language support. Until then `MAX_FORMULA_TOKENS` (512) caps the width.
Reading and writing never parse a formula, so the cap does not affect them.

## Read cost per cell

An ODS read is roughly linear in the cells, with a slowly growing factor. The
profile shows no copying to remove: `binary.indexOf` runs dozens of times per
cell, and the small `bytes` probes in `matchingClose` and `nodeAttr` make most
of the allocations. This architecture buys memory, not throughput.

## Number format cost

Linear, and many times the cost of reading values, because `formatSections`,
`visibleSection`, `scanNumShape` and `layOutNumber` each scan the code again
for every cell. A cell with no format goes straight to `asString`. If it is
ever needed, `displayRows` could parse each distinct code once and keep the
parsed shapes in a local map.

## Bounded probes

`indexOfByte` passes its range to `binary.indexOf` as a window (`from`,
`limit`), so a probe stops at the end of its range and nothing is copied out.
Unbounded, a missing probe would scan the rest of the document: Gnumeric
styles, thousands of regions each probing a dozen attributes, would rescan it
for every probe. This changes how reading scales with styled cells more than
its constant, and since all readers share `indexOfByte`, ODS reads gain too.

## Gnumeric styles

Writing styles is linear in the styled cells, and reading a styled cell costs
about what an ODS read costs per cell. The writer merges regions along both
axes (see the verification pass below).

## Choices that keep it linear

**The Gnumeric writer merges regions along both axes**, not one region per
row, which makes the file several times smaller and both reading and writing
faster. Gnumeric is the fastest of the three readers: its file is a fraction
of the size and has no container.

**The formula parser keeps its cursor and token list as parameters.** In one
struct, `Parse{tokens: $p.tokens, at: $at + 1}` would copy the list on every
step of a long parse.

**Appending loops stay in the caller.** A helper that takes the accumulator
and returns it, the only way to move an appending loop body into a function,
makes the loop quadratic; only pure helpers are extracted.

**`General` is no format.** It is normalised to `""` in `withFormat` and in
each reader; kept as a code, the writers would disagree: XLSX writes it back,
Gnumeric drops it, and ODF, with no component for it, writes it as a literal,
so the cell shows the word "General".

## Remaining hot spot

`nodeAttr` runs a dozen times per element, each a windowed `indexOfByte`
probe. Finding the end of an element's open tag once and probing only that
would scan fewer bytes; it needs a new `nodeAttr` shape that every reader
sees, and has not been worth it.

## Tools

`jennifer profile --allocs` finds the line that copies; `jennifer profile`
finds the line that spends time. Use both: the allocation profile called the
copies linear while the statement profile pointed at the API trap, and the
statement profile blamed the scanner while the allocation profile found the
emitter. There is no `jennifer perf`.
