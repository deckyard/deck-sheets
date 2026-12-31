# Reading untrusted files

Each case below was tested with a file built to trigger it, and the tests are
in the overlays.

## Handled

**External entities are not resolved.** A document with
`<!ENTITY x SYSTEM "file:///etc/passwd">` and `&x;` in a cell reads back the
literal text `&x;`, and no file is opened. The deck decodes only the five
predefined entities and numeric character references itself (`core.j`) and
never uses a DTD-aware parser, so there is nothing that could resolve a SYSTEM
entity.

**Entity expansion cannot amplify.** A billion-laughs document reads back
`&e19;` as text, for the same reason.

**ZIP path traversal is refused.** `archive.unpack` rejects a member named
`../../../../tmp/evil.txt` before this deck sees it, and nothing is written
outside the working directory.

**A ZIP that declares too much is refused before inflating.** `archive.unpack`
inflates every member before returning, so the deck first sums the sizes the
central directory declares, so a small file declaring gigabytes is refused
before anything is inflated. Limits: `MAX_INFLATED` (256 MiB) in total and
`MAX_ENTRIES` (4096) members. `archive.unpack` refuses a member that is not
the size its directory entry says.

**Run-length amplification is capped.** An ODS run carrying a value or a style is
expanded up to `MAX_REPEAT` (4096) per axis. The two axes multiply: one cell
element with `table:number-rows-repeated="1048576"` and
`table:number-columns-repeated="16384"` asks for 16.7 million cells, enough
for a file of a few hundred bytes to exhaust memory. Each
element is clamped to `MAX_BLOCK_CELLS` (65536) cells, and a whole sheet past
`MAX_SHEET_CELLS` (1 000 000), styled blanks included, is refused with an error
pointing at the streaming reader.

**A workbook has a total too.** All sheets together may hold 4 000 000 cells, as
many styled blanks, and 268 435 456 characters of text. The text counts per
cell, so one long shared string named by thousands of cells is refused although
the file holds it once.

**A cell far away costs nothing.** One value in `XFD1048576` makes a sheet of
17 billion cells. The ODS, XLSX and Gnumeric writers and the row cursor visit
the stored cells only. What has to be a full rectangle (`rows`, `valuesIn`,
CSV) is refused past `MAX_DENSE_CELLS` (16 000 000), an export past
`MAX_EXPORT_CELLS` (4 000 000), before anything is built.

**Shared formulas are capped.** A cell that uses another cell's formula takes a
few bytes in an XLSX or Gnumeric™ file and a whole expression in memory. A sheet
whose shared formulas expand past `MAX_SHARED_TEXT` (67 108 864 characters) is
refused, as is one whose `<cols>` cover more columns than the grid has.

**Off-grid addresses are dropped.** A worksheet claiming `r="999999999999"`
would otherwise set the sheet's extent to that, and any caller walking the
sheet would loop about a trillion times: a denial of service from a 657-byte
file. A cell outside `MAX_ROW` by `MAX_COLUMN` is discarded as damage and the rest of
the sheet reads.

**Nesting is bounded** by `MAX_NESTING` (100), the spans inside a cell's text
included. Error messages quote input
through `quoted`, which truncates past 48 characters, so a megabyte-long
attribute does not become a megabyte-long message.

**Malformed markup is damage, not a refusal.** A truncated document returns
the rows before the truncation, an unknown entity is left as text, and a
number, a duration or a boolean that will not parse falls back to the cell's
text. The deck raises an error only when continuing would mean inventing data;
two sheets of one name are such a case.

Every refusal has `kind: "sheets"`, except a reached cap (`MAX_NESTING`,
`MAX_SHEET_CELLS`, the workbook's totals, `MAX_DENSE_CELLS`, a ZIP container's member count or declared content size,
`MAX_EXPORT_ROWS`, `MAX_EXPORT_CELLS`, `MAX_SHARED_TEXT`, the formula caps, a Gnumeric gzip member that expands past
`compress`'s 256 MiB output cap, a row past the XML decoder's nesting or node
cap), which has `kind: "limit"`. Tests cover this, including a 20-letter
column name and a 40-digit row number, which would overflow `int64` during
parsing and are length-checked first.

## Not handled

**Memory is a multiple of the file's content.** Decoded text and the model cost
several times the inflated size, and a container may inflate to 256 MiB.

**There is no overall time or memory budget.** A large legitimate file and a
large hostile one look the same.

For untrusted input, **limit the input size before calling the deck, and read
it in a process you can afford to lose.** Only the operating system can
enforce a memory limit.

## Evaluating formulas from an untrusted file

Reading never evaluates a formula; `evaluate` and `recalculate` do. The
amplifications a hostile file can hold, each covered by a test:

| Shape | Cost | Bound |
|---|---|---|
| `REPT("x",99999999)` | a huge string from a tiny formula | `MAX_TEXT_RESULT` (32 767 characters) |
| `REPT(...)&REPT(...)&...` | the text grows with every term | `MAX_FORMULA_TOKENS` (512), then `MAX_TEXT_GROWTH` (2 097 152 characters) |
| a column where each cell doubles the text above | 2^n characters | `MAX_TEXT_GROWTH` |
| a column where each cell adds the one above to itself | 2^n evaluations | each cell is resolved once |
| `REPLACE(A1,1,0,A1)` down a column | 2^n characters | `MAX_TEXT_RESULT` |
| `TEXT(A1,"@@@@...")` | the text once per `@` | `MAX_TEXT_GROWTH` |
| `SUM(A1:XFD1048576)` | 17 billion cells | `MAX_RANGE_CELLS`, which gives `#NUM!` |
| `SUM(A1:Z38000,A1:Z38000,...)` | 250 large ranges in one formula | `MAX_FORMULA_CELLS` (2 000 000 together), which gives `#NUM!` |
| 2 000 brackets, or `----...-1` | crashed the interpreter with no catchable error | `MAX_FORMULA_DEPTH`, checked before the walk |

The total is not bounded: a hundred thousand legitimate formulas cost what
they cost. See [Evaluating formulas](evaluation.md#cycles-chains-and-limits).

## Gnumeric style regions

A Gnumeric style region states its own bounds; `ssconvert` writes one over
all 16 384 columns and 1 048 576 rows to fill a sheet's unused area. A region
is clipped to the cells the sheet has, and one whose style sets nothing is
never walked, so a file declaring hundreds of whole-grid regions costs no more
than the cells it holds.

## A format code is untrusted input too

Two scans over a format code are quadratic in its length, so a code of
thousands of unclosed brackets or commas stalls rendering.
`MAX_FORMAT_CODE` (255, Excel™'s own limit and eight times the longest built-in
code) bounds it; a longer code renders the value plainly. So does one whose `%`
signs or denominator take the number out of range.

Reading a file never applies a format. This matters only once you call
`displayAt`, `displayRows`, `toHtml` or `toPdf` on content you did not write.

## Writing files for others

A CSV field that a spreadsheet reads as a formula runs when the file is
opened. Write text from elsewhere with `writeCsvSafe`:

```jennifer
fs.writeString("export.csv", sheet.writeCsvSafe($wb, ""));
```

See [Delimited text](csv.md). The XML formats type every cell, so text written
through this deck stays text and only a `Formula` value becomes a formula.
