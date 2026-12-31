# Formats

```jennifer
sheet.save(sheet.open("in.xlsx"), "out.ods");
```

`open` and `save` choose the format by extension, `openDetected` by the
file's bytes. `readFormat` and `writeFormat` take a `Format`, and each codec
has its own `bytes` entry point (`readOds`, `writeXlsx`, ...).

```jennifer
sheet.formatOf("sales.xlsx");                  # Format.Xlsx
sheet.formatOfBytes(fs.readBytes("x.bin"));    # by signature
sheet.formatName(sheet.Format.Ods);            # "ods"
```

Extensions: `.ods`, `.xlsx`, `.xlsm`, `.gnumeric`, `.gnm`, `.csv`, `.tsv`,
`.tab`. `formatOfBytes` recognises the two ZIP containers by their members, a
gzip stream as Gnumeric™, and uncompressed Gnumeric XML by its first 512 bytes.
Delimited text has no signature and is not detected. Through `readFormat` and
`writeFormat`, CSV and TSV are UTF-8, read with typing on, and written from the
first sheet.

## What each format keeps

| | ODS | XLSX | Gnumeric | CSV / TSV |
|---|---|---|---|---|
| text, numbers, booleans | yes | yes | yes | yes |
| several sheets | yes | yes | yes | no, one |
| dates as dates | yes | yes | as a serial number | as ISO text |
| error codes | yes | yes | yes | as text |
| formula expression | yes | yes | yes | no |
| formula cached result | yes | yes | **no** | the result only |
| sheet names | yes | yes | yes | no |
| styles (fonts, colours, borders) | yes | yes | yes | no |
| number format code | yes | yes | yes | no |
| column widths, frozen panes | yes | yes | no | no |

ODS and XLSX keep everything the model holds, in a round trip and in a
conversion between them. Gnumeric loses a formula's cached result and turns a
date into its serial number. ODS stores a format code as a tree of components,
so the code is taken apart on write and rebuilt on read; see
[Number formats](formats-applied.md). Tests assert each of these losses.

Line ends in cell text follow the XML rule in all three XML formats, whole
or streamed: a CR LF pair and a lone CR read as LF, so a header saved as
`"Unit \r\nprice"` reads as `"Unit \nprice"`. A CR written as the
reference `&#13;` is kept. The XLSX and Gnumeric writers keep a CR in a text; in
ODS a line break is a paragraph, so CR LF and CR come back as LF.

A control character has no place in XML. XLSX text carries it as `_x0001_`,
Excel™'s escape, which the readers resolve; an ODS or Gnumeric file with one, or
a formula or style holding one, is refused on write.

## OpenDocument (.ods)

A ZIP container of XML. The reader tolerates a missing `mimetype` member
(some writers omit it) and refuses one that declares another document type.

- **Run-length encoding.** ODS compresses empty space; a row is routinely
  padded with `table:number-columns-repeated="16384"`. Runs that carry a value
  are expanded; empty runs only advance the position, so a small file does not
  become millions of cells. The writer compresses runs again.
- **Mixed content.** Styled text inside a cell is a `<text:span>`, a run of
  spaces is `<text:s/>`, and tabs and line breaks have their own elements. The
  reader keeps document order, so `a<text:span>B</text:span>b` reads as `aBb`,
  not `abB`.
- **White space.** ODF collapses spaces, so the writer puts leading, trailing
  and repeated ones into `<text:s/>` and a tab into `<text:tab/>`.
- **Row and column groups**, nested ones included, are read as their rows and
  columns; the grouping itself is not kept.
- **Number styles** are read from both `content.xml` and `styles.xml`, and a
  column's `table:default-cell-style-name` applies to cells that name no style,
  down to the last row that holds something.
- **A formula's cached result** is the cell's typed value (`office:value`), not
  the displayed text, which is rounded and in the writer's locale.

The writer puts `mimetype` first and uncompressed, as ODF requires; see
[The ZIP container](../internal/zip.md).

ODF has no error type, so an error is written as the cell's text with no value
type, and the reader turns it back into an error. A text cell that looks like
an error code (`#N/A`) therefore reads back as an error.

## Office Open XML (.xlsx)

A ZIP container of XML with `[Content_Types].xml`, relationship parts, a
shared string table and an indexed style sheet.

- **Sheets are found through relationships**, not by part name. Nothing says
  `sheet1.xml`, `sheet2.xml` are in tab order; the workbook's sheet list is.
- **Text is in a shared table**, one entry per distinct string. Rich text is
  split into `<r>` runs, which the reader joins.
- **A date is a number with a date format.** The reader resolves `c/@s`
  through `cellXfs` to a `numFmtId`, treats built-in formats 14-22 and 45-47 as
  dates, and checks a custom format code for date tokens outside quoted
  and escaped literals. `46297` and `2026-10-02` differ only in that style. The
  writer adds the date formats it needs. A date past 2262-04-11, the end of
  `time.Time`, reads as its number.
- **A formula's cached result** is written in its type: a number, `TRUE` and
  `FALSE` as a boolean, and an ISO date as a serial when the cell has a date
  format. Any other result is text. A cached date reads back as its serial,
  which `asTime` takes.
- **A shared formula** is one expression stored for a range. Every cell of the
  range reads with its own; see [Formulas](formulas.md#shared-formulas).
- **What Excel would repair is refused.** A text past 32 767 characters or a
  format code past 255 is an error of kind `"limit"` on write.
- **Absent cells are not written.** A cell carries its own reference, and the
  reader trusts `r` over position.
- **Excel's extension attributes** (`x14ac:dyDescent` on nearly every row of a
  file Excel 2010 or later saved) are declared on `<worksheet>`; both readers
  carry those declarations into each row they decode.
- **Built-in number formats** are written by their id, as Excel writes them,
  where the id displays the same in every locale: `@` is 49, `0.00` is 2.
  Everything else, dates, times and percentages included, is written as the
  file's own format: an application draws a built-in id in the reader's
  locale (LibreOffice™ in German shows id 9, `0%`, as `8 %`).

### Changing cells of an existing file

A read and a write rebuild every part from the model, so whatever the model
does not hold (charts, defined names, conditional formats) is gone, and the
styles and shared strings are renumbered. To fill in a few cells of someone
else's workbook, patch it instead:

```jennifer
def raw as bytes init fs.readBytes("report.xlsx");
fs.writeBytes("report.xlsx", sheet.patchXlsx($raw, "Summary", {
    "D2": sheet.number(1250.0),
    "D3": sheet.text("checked")
}));
```

Every other part keeps its bytes, and so do the untouched rows and cells of
the sheet. A replaced cell keeps its style. Text is written inline, so the
shared string table is not touched; `Empty` clears a value and keeps the
style. A formula goes in with the cached result its `Value` carries.

`patchXlsxCells` takes a `CellPatch{value, format}` per cell, and a change
with a format shows in it. The cell's `cellXfs` entry is copied with only its
number format replaced, appended to `styles.xml` once per distinct pair of old
entry and format, and the cell points at the copy, so font, fill, border and
alignment stay. A date then goes into a General cell, and text can be kept
as text with `@`:

```jennifer
fs.writeBytes("report.xlsx", sheet.patchXlsxCells($raw, "Summary", {
    "T2": sheet.CellPatch{value: sheet.date($due), format: "yyyy-mm-dd"},
    "V2": sheet.CellPatch{value: sheet.text("01/12"), format: "@"},
    "W2": sheet.CellPatch{value: sheet.number(3.0), format: ""}
}));
```

`""` keeps the cell's format and `General` sets the general one. A code that
is not a built-in format is found in or added to `<numFmts>`. `styles.xml`
keeps its bytes unless a change carries a format.

Refused rather than written wrong: the cell holding a shared formula other
cells use, a cell inside an array formula, and a date in a cell without a
date format when the change gives none. When a formula cell gets a plain value, `calcChain.xml` would
point at a cell with no formula, so it is dropped and Excel rebuilds it.
A worksheet written with a namespace prefix, or one cut short, is not patched.

## Gnumeric

One gzipped XML document; an uncompressed one is read too.

Cells are addressed by zero-based `Row` and `Col` attributes. A formula is
stored as its expression with a leading `=`, and Gnumeric recalculates on
open, so there is no cached result to store. A formula stored once for several
cells (`ExprID`) reads in each of them.

Styles are a `<gnm:Styles>` block of rectangular regions before the cells,
each naming a span of rows and columns and the style its cells take. The
writer emits regions for styled cells only and merges adjacent cells with the
same style into one region, the shape `ssconvert` writes. The reader never
expands a region whose style sets nothing: Gnumeric fills a sheet's unused
area with one region over all 16 384 columns and 1 048 576 rows, which would
be 17 billion entries.

## Delimited text

See [Delimited text](csv.md).
