# SPDX-License-Identifier: LGPL-3.0-only
# SPDX-FileCopyrightText: Copyright (C) 2026 mplx <mplx@jennifer-lang.dev>
# pragma-jennifer-version: >=0.31.0

# sheets - the format-independent workbook model.
# Spliced into sheets.j via include - not a standalone module.

/**
 * One sheet: a name and its cells.
 *
 * Cells are held sparsely, row by row, because a spreadsheet is mostly empty
 * and every format stores it that way. `cellRows` maps a zero-based row index
 * to that row's cells; a row with no cells has no entry. `rowCount` and
 * `colCount` carry the extent, so a reader that walked a 10,000-row sheet does
 * not make a caller re-derive its shape from the keys.
 *
 * Styles are interned. The sheet holds a table of the distinct `Style`s it
 * uses, and each column a list of runs of rows that share one, which is how
 * a file saved by a spreadsheet application styles cells: a column alike from
 * top to bottom costs one run, not one entry per cell. Index 0 is always the
 * default style, so a cell no run covers has the default.
 *
 * Both tables are the model's internals. Reach cells through {@link cell},
 * {@link setCell}, {@link rows} and {@link styleAt} rather than the fields.
 *
 * @field name {string} the sheet name as the file spells it
 * @field cellRows {map of int to CellRow} the non-empty cells, by zero-based row
 * @field styleRuns {map of int to list of StyleRun} the styled runs, by zero-based column
 * @field styles {list of Style} the distinct styles, index 0 the default
 * @field rowCount {int} one past the highest row index used
 * @field colCount {int} one past the highest column index used
 * @field layout {SheetLayout} column widths and frozen panes
 */
export def struct Sheet {
    name as string,
    cellRows as map of int to CellRow,
    styleRuns as map of int to list of StyleRun,
    styles as list of Style,
    rowCount as int,
    colCount as int,
    layout as SheetLayout
};

/**
 * The cells of one row.
 *
 * Two parallel lists rather than a map: a list entry costs a fraction of a
 * map entry, and the model of a 139,000-cell sheet took about a third of the
 * memory it took keyed by A1.
 *
 * @field cols {list of int} the zero-based columns that hold a value, ascending
 * @field values {list of Value} the value in each of those columns, never `Empty`
 */
export def struct CellRow {
    cols as list of int,
    values as list of Value
};

/**
 * Rows of one column that share a style.
 *
 * @field first {int} the zero-based first row of the run
 * @field last {int} the zero-based last row of the run, inclusive
 * @field index {int} the style's index in the sheet's `styles`, never 0
 */
export def struct StyleRun {
    first as int,
    last as int,
    index as int
};

/**
 * How a sheet is shown: its column widths and frozen panes.
 *
 * A width is in characters of the default font, the unit XLSX stores and
 * Excel shows; ODS stores a length, converted at 5.25 points a character
 * (a 7-pixel digit at 96 dpi). A column with no entry has the
 * application's default width. Gnumeric and CSV carry no layout.
 *
 * @field columnWidths {map of string to float} the width per column name (`"B"`)
 * @field frozenRows {int} how many rows at the top stay in view, 0 for none
 * @field frozenColumns {int} how many columns at the left stay in view, 0 for none
 */
export def struct SheetLayout {
    columnWidths as map of string to float,
    frozenRows as int,
    frozenColumns as int
};

/** How many points of ODS column width one character of XLSX width is. */
def const POINTS_PER_CHARACTER as float init 5.25;

/** The widest column XLSX allows, in characters. */
export def const MAX_COLUMN_WIDTH as float init 255.0;

/**
 * The layout of a sheet nobody has arranged.
 *
 * @return {SheetLayout} default widths, nothing frozen
 */
func plainLayout() {
    return SheetLayout{columnWidths: {}, frozenRows: 0, frozenColumns: 0};
}

/**
 * A workbook: an ordered list of sheets, and the date system they share.
 *
 * `date1904` belongs to the workbook rather than the cell because that is
 * where both formats keep it: one flag decides how every date serial in the
 * file is read. It is almost always false; old Mac workbooks set it.
 *
 * @field sheets {list of Sheet} the sheets, in the order the file lists them
 * @field date1904 {bool} whether date serials count from 1904 rather than 1900
 */
export def struct Workbook {
    sheets as list of Sheet,
    date1904 as bool
};

/**
 * One cell and where it goes.
 *
 * Lets a reader hand back a row's cells without being handed the sheet.
 * Threading a growing sheet through a per-row call deep-copies its cell map
 * on every call, which makes reading a sheet quadratic: 10,000 cells measured
 * 67 s that way against well under a second once each row returned only its
 * own cells.
 *
 * @field at {Ref} where the cell goes
 * @field value {Value} what it holds
 */
def struct Placed {
    at as Ref,
    value as Value
};

/**
 * An empty sheet with a name.
 *
 * @param name {string} the sheet name
 * @return {Sheet} the sheet, with no cells
 * @throws {Error} kind "sheets" when the name is empty or unusable
 * @example
 *   newSheet("Sheet1");
 */
export func newSheet(name as string) as Sheet {
    checkSheetName($name);
    return Sheet{
        name: $name,
        cellRows: {},
        styleRuns: {},
        styles: defaultStyleTable(),
        rowCount: 0,
        colCount: 0,
        layout: plainLayout()
    };
}

/**
 * Refuse a sheet name no spreadsheet application would accept.
 *
 * The intersection of what both formats allow: non-empty, at most 31
 * characters, none of `[ ] * ? : / \`, and no quote at either end. A name read
 * from a file is kept as it is.
 *
 * @param name {string} the proposed sheet name
 * @throws {Error} kind "sheets" when the name cannot be used
 */
func checkSheetName(name as string) {
    if ($name == "") {
        fail("a sheet name cannot be empty");
    }
    if (len($name) > 31) {
        fail("sheet name " + quoted($name) +
            " is longer than the 31 characters a sheet name may have");
    }
    for (def ch in strings.chars("[]*?:/\\")) {
        if (strings.contains($name, $ch)) {
            fail("sheet name " + quoted($name) + " holds " + quoted($ch) +
                ", which a sheet name may not");
        }
    }
    if (strings.startsWith($name, "'") or strings.endsWith($name, "'")) {
        fail("sheet name " + quoted($name) + " may not start or end with a quote");
    }
}

/**
 * Refuse a workbook the spreadsheet formats cannot hold.
 *
 * Applications compare sheet names ignoring case, so a file with `Data` and
 * `DATA` is one they repair or refuse.
 *
 * @param wb {Workbook} the workbook
 * @throws {Error} kind "sheets" when it has no sheets, or two names are equal
 *   ignoring case
 */
func checkWritable(wb as Workbook) {
    if (len($wb.sheets) == 0) {
        fail("cannot write a workbook with no sheets");
    }
    def seen as map of string to bool init {};
    for (def i in 0..len($wb.sheets)) {
        def folded as string init strings.lower($wb.sheets[$i].name);
        if (maps.has($seen, $folded)) {
            fail("cannot write two sheets named " + quoted($wb.sheets[$i].name) +
                "; sheet names are compared ignoring case");
        }
        $seen[$folded] = true;
    }
}

/**
 * Refuse a sheet name a file has already used.
 *
 * @param names {map of string to bool} the names read so far
 * @param name {string} the next sheet's name
 * @throws {Error} kind "sheets" when the name is among them
 */
func checkNewName(names as map of string to bool, name as string) {
    if (maps.has($names, $name)) {
        fail("the workbook has two sheets named " + quoted($name));
    }
}

/**
 * An empty workbook.
 *
 * @return {Workbook} the workbook, with no sheets and the 1900 date system
 * @example
 *   newWorkbook();
 */
export func newWorkbook() as Workbook {
    return Workbook{sheets: [], date1904: false};
}

/**
 * A workbook holding one empty sheet.
 *
 * The common starting point: every spreadsheet application opens a new file
 * with one sheet, and a workbook with none is invalid in both formats.
 *
 * @param name {string} the name of the first sheet
 * @return {Workbook} the workbook
 * @throws {Error} kind "sheets" when the name is unusable
 * @example
 *   workbookWith("Sheet1");
 */
export func workbookWith(name as string) as Workbook {
    def sheets as list of Sheet init [];
    $sheets[] = newSheet($name);
    return Workbook{sheets: $sheets, date1904: false};
}

/**
 * The most cells one sheet may hold when read whole.
 *
 * A per-element cap bounds how far one run can be amplified, but not how many
 * runs a file carries, so a hostile file can still ask for more cells than
 * fit in memory. Reading an xlsx peaks at about 0.6 KB a cell, so this is the
 * point past which a whole-sheet read would be the wrong tool anyway: it fails
 * with a message pointing at the streaming reader rather than being killed by
 * the kernel with nothing said.
 *
 * It is not a format limit. `MAX_ROW` times `MAX_COLUMN` is far larger, and a
 * sheet that big is read a row at a time with {@link openRows}.
 */
def const MAX_SHEET_CELLS as int init 1000000;

/**
 * Refuse a sheet with more cells than a whole-sheet read holds.
 *
 * @param name {string} the sheet name, for the message
 * @param count {int} how many cells have been collected
 * @throws {Error} kind "limit" when the count is past `MAX_SHEET_CELLS`
 */
func checkSheetCells(name as string, count as int) {
    if ($count > MAX_SHEET_CELLS) {
        failLimit("sheet " + quoted($name) + " holds at least " + convert.toString($count) +
            " cells, past the " + convert.toString(MAX_SHEET_CELLS) +
            " a whole-sheet read keeps in memory; read it a row at a time " +
            "with openRows");
    }
}

/**
 * The most cells of a rectangle that is built whole, empty ones included.
 *
 * {@link rows}, {@link valuesIn} and the delimited writers give every cell of
 * a rectangle a place. A sheet is stored sparsely, so two cells at opposite
 * corners of the grid would otherwise ask for 17 billion. {@link openRows} and
 * a smaller area for {@link valuesIn} read such a sheet, and the workbook
 * writers cost what is stored, not the rectangle.
 */
export def const MAX_DENSE_CELLS as int init 16000000;

/**
 * Refuse a rectangle too large to build whole.
 *
 * @param name {string} the sheet name, for the message
 * @param rowCount {int} the rectangle's rows
 * @param colCount {int} the rectangle's columns
 * @throws {Error} kind "limit" when it has more cells than `MAX_DENSE_CELLS`
 */
func checkDenseArea(name as string, rowCount as int, colCount as int) {
    if ($rowCount * $colCount > MAX_DENSE_CELLS) {
        failLimit("sheet " + quoted($name) + ": " + convert.toString($rowCount) + " rows by " +
            convert.toString($colCount) + " columns are more than the " +
            convert.toString(MAX_DENSE_CELLS) +
            " cells laid out at once; take a smaller area with valuesIn, or " +
            "read the file a row at a time with openRows");
    }
}

/**
 * The most cells all sheets of one file may hold together, the styled ones
 * counted on their own as for `MAX_SHEET_CELLS`.
 */
def const MAX_WORKBOOK_CELLS as int init 4000000;

/**
 * The most characters the cells of one file may hold together.
 *
 * A file stores a text once and names it from any number of cells, so the
 * text a workbook stands for has no relation to the file's size: a writer or
 * an export spells it out per cell. Text that is not shared cannot pass this,
 * because the container may not inflate past the same size.
 */
def const MAX_WORKBOOK_TEXT as int init 268435456;

/**
 * What the sheets read so far hold.
 *
 * @field cells {int} the cells with a value
 * @field styled {int} the cells with a style
 * @field text {int} the characters of texts, formulas and cached results
 */
def struct WorkbookLoad {
    cells as int,
    styled as int,
    text as int
};

/**
 * The load with one more sheet, refused when the workbook gets too large.
 *
 * @param load {WorkbookLoad} the sheets before
 * @param s {Sheet} the sheet just read
 * @return {WorkbookLoad} the new load
 * @throws {Error} kind "limit" past `MAX_WORKBOOK_CELLS` or `MAX_WORKBOOK_TEXT`
 */
func loadWith(load as WorkbookLoad, s as Sheet) {
    def out as WorkbookLoad init WorkbookLoad{
        cells: $load.cells + cellCount($s),
        styled: $load.styled + styledCount($s),
        text: $load.text
    };
    if ($out.cells > MAX_WORKBOOK_CELLS or $out.styled > MAX_WORKBOOK_CELLS) {
        failLimit("the workbook holds more than the " + convert.toString(MAX_WORKBOOK_CELLS) +
            " cells read into memory at once; read its sheets a row at a time with openRows");
    }
    for (def r in $s.cellRows) {
        for (def i in 0..len($s.cellRows[$r].values)) {
            match ($s.cellRows[$r].values[$i]) {
                when Text(t) { $out.text = $out.text + len($t.body); }
                when Formula(f) { $out.text = $out.text + len($f.source) + len($f.cached); }
                else { continue; }
            }
            if ($out.text > MAX_WORKBOOK_TEXT) {
                failLimit("the cells of the workbook hold more than " +
                    convert.toString(MAX_WORKBOOK_TEXT) + " characters of text together");
            }
        }
    }
    return $out;
}

/**
 * One style and where it goes.
 *
 * The style-side counterpart of {@link Placed}, and it exists for the same
 * reason: a reader hands back the styles a row places rather than being
 * handed the sheet, so the sheet's tables are never copied per row.
 *
 * @field at {Ref} where the style goes
 * @field style {Style} the style
 */
def struct Styled {
    at as Ref,
    style as Style
};

/**
 * Build a sheet from placed cells and placed styles.
 *
 * Both tables are filled in one pass, with the styles interned as they are
 * seen, so a styled column costs one table entry.
 *
 * @param name {string} the sheet name
 * @param placed {list of Placed} the cells
 * @param styled {list of Styled} the styles
 * @return {Sheet} the sheet
 * @throws {Error} kind "sheets" when the name is unusable; kind "limit" when there are too many
 *   cells
 */
func styledSheetFrom(name as string, placed as list of Placed, styled as list of Styled) {
    def out as Sheet init sheetFrom($name, $placed);
    if (len($styled) == 0) {
        return $out;
    }
    def table as list of Style init $out.styles;
    def slots as map of string to int init {};
    def index as int init 0;
    def runs as map of int to list of StyleRun init {};
    def late as map of int to list of StyleRun init {};
    def rowCount as int init $out.rowCount;
    def colCount as int init $out.colCount;
    for (def one in $styled) {
        if (not onGrid($one.at) or isPlain($one.style)) {
            continue;
        }
        # Neighbours mostly share a style, so the key is only built for a
        # style other than the last one.
        if ($table[$index] != $one.style) {
            def slot as string init styleKey($one.style);
            if (not maps.has($slots, $slot)) {
                $table[] = $one.style;
                $slots[$slot] = len($table) - 1;
            }
            $index = $slots[$slot];
        }
        # A cell below the column's last run extends it or starts the next
        # one in place; anything else is merged into the column at the end.
        def r as int init $one.at.row;
        def c as int init $one.at.col;
        if (not maps.has($runs, $c)) {
            $runs[$c] = [StyleRun{first: $r, last: $r, index: $index}];
        } else {
            def n as int init len($runs[$c]);
            if ($runs[$c][$n - 1].last == $r - 1 and $runs[$c][$n - 1].index == $index) {
                $runs[$c][$n - 1].last = $r;
            } elseif ($runs[$c][$n - 1].last < $r) {
                $runs[$c][] = StyleRun{first: $r, last: $r, index: $index};
            } elseif (maps.has($late, $c)) {
                $late[$c][] = StyleRun{first: $r, last: $r, index: $index};
            } else {
                $late[$c] = [StyleRun{first: $r, last: $r, index: $index}];
            }
        }
        if ($r + 1 > $rowCount) {
            $rowCount = $r + 1;
        }
        if ($c + 1 > $colCount) {
            $colCount = $c + 1;
        }
    }
    for (def c in $late) {
        $runs[$c] = mergedRuns($runs[$c], $late[$c]);
    }
    $out.styles = $table;
    $out.styleRuns = $runs;
    $out.rowCount = $rowCount;
    $out.colCount = $colCount;
    return $out;
}

/**
 * A fresh style table holding only the default style.
 *
 * Index 0 is the default by construction, everywhere, so a cell with no style
 * index and a cell pointing at 0 mean the same thing.
 *
 * @return {list of Style} the table
 */
func defaultStyleTable() {
    def out as list of Style init [];
    $out[] = style();
    return $out;
}

/**
 * Whether a reference is inside the addressable grid.
 *
 * The guard every reader funnels through. A file is free to claim
 * `r="999999999999"`, and taking it at face value makes that row count the
 * sheet's extent - after which any caller walking the sheet loops about a
 * trillion times. That is a denial of service out of a 657-byte file, so an
 * off-grid cell is dropped as damage and the rest of the sheet still reads.
 *
 * @param at {Ref} the reference
 * @return {bool} whether both indices are within the grid
 */
func onGrid(at as Ref) {
    return $at.row >= 0 and $at.row <= MAX_ROW and $at.col >= 0 and
        $at.col <= MAX_COLUMN;
}

/**
 * Build a sheet from cells that have already been placed.
 *
 * The map is filled in one local loop, so it is mutated in place rather than
 * copied per cell. This is the entry point every reader uses.
 *
 * @param name {string} the sheet name
 * @param placed {list of Placed} the cells, in any order
 * @return {Sheet} the sheet
 * @throws {Error} kind "sheets" when the name is unusable
 */
func sheetFrom(name as string, placed as list of Placed) {
    def cells as map of int to CellRow init {};
    def late as map of int to CellRow init {};
    def rowCount as int init 0;
    def colCount as int init 0;
    checkSheetCells($name, len($placed));
    for (def p in $placed) {
        if (isEmpty($p.value) or not onGrid($p.at)) {
            continue;
        }
        # A cell right of the row's last one is appended in place, which is
        # every cell of a file written in order; anything else is merged into
        # the row at the end.
        def r as int init $p.at.row;
        def c as int init $p.at.col;
        if (not maps.has($cells, $r)) {
            $cells[$r] = CellRow{cols: [$c], values: [$p.value]};
        } elseif ($cells[$r].cols[len($cells[$r].cols) - 1] < $c) {
            $cells[$r].cols[] = $c;
            $cells[$r].values[] = $p.value;
        } elseif (maps.has($late, $r)) {
            $late[$r].cols[] = $c;
            $late[$r].values[] = $p.value;
        } else {
            $late[$r] = CellRow{cols: [$c], values: [$p.value]};
        }
        if ($r + 1 > $rowCount) {
            $rowCount = $r + 1;
        }
        if ($c + 1 > $colCount) {
            $colCount = $c + 1;
        }
    }
    for (def r in $late) {
        $cells[$r] = mergedRow($cells[$r], $late[$r]);
    }
    return Sheet{
        name: $name,
        cellRows: $cells,
        styleRuns: {},
        styles: defaultStyleTable(),
        rowCount: $rowCount,
        colCount: $colCount,
        layout: plainLayout()
    };
}

/**
 * A row with the cells that arrived out of order merged in, in one pass.
 *
 * @param line {CellRow} the row, ascending
 * @param late {CellRow} further cells in any order; the last one for a column
 *   wins, over the row's own as well
 * @return {CellRow} the row holding both, ascending
 */
func mergedRow(line as CellRow, late as CellRow) {
    def slots as map of int to int init {};
    for (def i in 0..len($late.cols)) {
        $slots[$late.cols[$i]] = $i;
    }
    def out as CellRow init CellRow{cols: [], values: []};
    def next as int init 0;
    for (def c in lists.sort(maps.keys($slots))) {
        while ($next < len($line.cols) and $line.cols[$next] < $c) {
            $out.cols[] = $line.cols[$next];
            $out.values[] = $line.values[$next];
            $next = $next + 1;
        }
        if ($next < len($line.cols) and $line.cols[$next] == $c) {
            $next = $next + 1;
        }
        $out.cols[] = $c;
        $out.values[] = $late.values[$slots[$c]];
    }
    for (def i in $next..len($line.cols)) {
        $out.cols[] = $line.cols[$i];
        $out.values[] = $line.values[$i];
    }
    return $out;
}

/**
 * A column's runs with the styled cells that arrived out of order merged in.
 *
 * The one-pass form of {@link runsWith} for any number of single cells.
 *
 * @param runs {list of StyleRun} the column's runs, in row order
 * @param late {list of StyleRun} one-row runs in any order; the last one for a
 *   row wins, over the column's own as well
 * @return {list of StyleRun} the column's new runs, neighbours of one style joined
 */
func mergedRuns(runs as list of StyleRun, late as list of StyleRun) {
    def indices as map of int to int init {};
    for (def i in 0..len($late)) {
        $indices[$late[$i].first] = $late[$i].index;
    }
    def marks as list of int init lists.sort(maps.keys($indices));
    def cut as list of StyleRun init [];
    def next as int init 0;
    for (def i in 0..len($runs)) {
        def from as int init $runs[$i].first;
        while ($next < len($marks) and $marks[$next] <= $runs[$i].last) {
            def r as int init $marks[$next];
            if ($r > $from) {
                $cut[] = StyleRun{first: $from, last: $r - 1, index: $runs[$i].index};
            }
            $cut[] = StyleRun{first: $r, last: $r, index: $indices[$r]};
            $from = math.max($from, $r + 1);
            $next = $next + 1;
        }
        if ($from <= $runs[$i].last) {
            $cut[] = StyleRun{first: $from, last: $runs[$i].last, index: $runs[$i].index};
        }
    }
    for (def i in $next..len($marks)) {
        $cut[] = StyleRun{first: $marks[$i], last: $marks[$i], index: $indices[$marks[$i]]};
    }
    return joinedRuns($cut);
}

/**
 * Where a column sits in a row's ascending column list.
 *
 * @param cols {list of int} the row's columns, ascending
 * @param col {int} the column to find
 * @return {int} its position, or `-1 - p` when it is absent and belongs at `p`
 */
func cellSlot(cols as list of int, col as int) {
    def lo as int init 0;
    def hi as int init len($cols);
    while ($lo < $hi) {
        def mid as int init ($lo + $hi) // 2;
        if ($cols[$mid] < $col) {
            $lo = $mid + 1;
        } else {
            $hi = $mid;
        }
    }
    if ($lo < len($cols) and $cols[$lo] == $col) {
        return $lo;
    }
    return -1 - $lo;
}

/**
 * A row with one cell set, or removed when the value is `Empty`.
 *
 * @param line {CellRow} the row
 * @param col {int} the zero-based column
 * @param v {Value} the value
 * @return {CellRow} a fresh row
 */
func rowWithCell(line as CellRow, col as int, v as Value) {
    def at as int init cellSlot($line.cols, $col);
    if ($at >= 0 and not isEmpty($v)) {
        def out as CellRow init $line;
        $out.values[$at] = $v;
        return $out;
    }
    def cols as list of int init [];
    def values as list of Value init [];
    def placed as bool init false;
    for (def i in 0..len($line.cols)) {
        if (not $placed and $line.cols[$i] >= $col) {
            $placed = true;
            if (not isEmpty($v)) {
                $cols[] = $col;
                $values[] = $v;
            }
            if ($line.cols[$i] == $col) {
                continue;
            }
        }
        $cols[] = $line.cols[$i];
        $values[] = $line.values[$i];
    }
    if (not $placed and not isEmpty($v)) {
        $cols[] = $col;
        $values[] = $v;
    }
    return CellRow{cols: $cols, values: $values};
}

/**
 * A column's runs with one span of rows given a style.
 *
 * The runs the span overlaps are cut back or dropped, the span takes their
 * place, and neighbours left with the same style are joined, so a column
 * stays the fewest runs that describe it.
 *
 * @param runs {list of StyleRun} the column's runs, in row order
 * @param first {int} the span's first row
 * @param last {int} the span's last row, inclusive
 * @param index {int} the style index, 0 to clear the span
 * @return {list of StyleRun} the column's new runs
 */
func runsWith(runs as list of StyleRun, first as int, last as int, index as int) {
    def cut as list of StyleRun init [];
    def placed as bool init false;
    for (def one in $runs) {
        if ($one.last < $first) {
            $cut[] = $one;
            continue;
        }
        if ($one.first < $first) {
            $cut[] = StyleRun{first: $one.first, last: $first - 1, index: $one.index};
        }
        if (not $placed) {
            $placed = true;
            if ($index > 0) {
                $cut[] = StyleRun{first: $first, last: $last, index: $index};
            }
        }
        if ($one.first > $last) {
            $cut[] = $one;
        } elseif ($one.last > $last) {
            $cut[] = StyleRun{first: $last + 1, last: $one.last, index: $one.index};
        }
    }
    if (not $placed and $index > 0) {
        $cut[] = StyleRun{first: $first, last: $last, index: $index};
    }
    return joinedRuns($cut);
}

/**
 * Runs with touching neighbours of one style joined.
 *
 * @param cut {list of StyleRun} the runs, in row order
 * @return {list of StyleRun} the fewest runs that say the same
 */
func joinedRuns(cut as list of StyleRun) {
    def out as list of StyleRun init [];
    for (def one in $cut) {
        def n as int init len($out);
        if ($n > 0 and $out[$n - 1].last + 1 == $one.first and
            $out[$n - 1].index == $one.index) {
            $out[$n - 1].last = $one.last;
        } else {
            $out[] = $one;
        }
    }
    return $out;
}

/**
 * The style index a column's runs give a row.
 *
 * @param runs {list of StyleRun} the column's runs, in row order
 * @param row {int} the zero-based row
 * @return {int} the index, 0 when no run covers the row
 */
func runIndexAt(runs as list of StyleRun, row as int) {
    def lo as int init 0;
    def hi as int init len($runs);
    while ($lo < $hi) {
        def mid as int init ($lo + $hi) // 2;
        if ($runs[$mid].last < $row) {
            $lo = $mid + 1;
        } else {
            $hi = $mid;
        }
    }
    if ($lo < len($runs) and $runs[$lo].first <= $row) {
        return $runs[$lo].index;
    }
    return 0;
}

/**
 * The style index of one cell.
 *
 * @param s {Sheet} the sheet
 * @param row {int} the zero-based row
 * @param col {int} the zero-based column
 * @return {int} the index into `styles`, 0 for the default
 */
func styleIndexAt(s as Sheet, row as int, col as int) {
    if (not maps.has($s.styleRuns, $col)) {
        return 0;
    }
    return runIndexAt($s.styleRuns[$col], $row);
}

/**
 * What one row of a sheet stores: its cells and its styled blanks.
 *
 * @field row {int} the zero-based row
 * @field cols {list of int} the zero-based columns, ascending
 * @field values {list of Value} the value in each of those columns, `Empty`
 *   for a styled blank
 * @field styles {list of int} the style index in each, 0 for the default
 */
def struct SheetLine {
    row as int,
    cols as list of int,
    values as list of Value,
    styles as list of int
};

/**
 * One column's style run while the rows it covers are walked.
 *
 * @field col {int} the zero-based column
 * @field last {int} the run's last row
 * @field index {int} the style index
 */
def struct ColumnRun {
    col as int,
    last as int,
    index as int
};

/**
 * The style runs of a sheet, by the row they start on.
 *
 * @param s {Sheet} the sheet
 * @return {map of int to list of ColumnRun} the runs, ascending by column
 */
func runsByFirstRow(s as Sheet) {
    def out as map of int to list of ColumnRun init {};
    for (def c in lists.sort(maps.keys($s.styleRuns))) {
        for (def i in 0..len($s.styleRuns[$c])) {
            def first as int init $s.styleRuns[$c][$i].first;
            def one as ColumnRun init ColumnRun{
                col: $c,
                last: $s.styleRuns[$c][$i].last,
                index: $s.styleRuns[$c][$i].index
            };
            if (maps.has($out, $first)) {
                $out[$first][] = $one;
            } else {
                $out[$first] = [$one];
            }
        }
    }
    return $out;
}

/**
 * The runs that cover a row, from those of the row walked before it.
 *
 * @param active {list of ColumnRun} the runs covering the earlier row, by column
 * @param starting {list of ColumnRun} the runs that start on this row, by column
 * @param row {int} the zero-based row
 * @return {list of ColumnRun} the runs covering the row, by column
 */
func runsAt(active as list of ColumnRun, starting as list of ColumnRun, row as int) {
    def out as list of ColumnRun init [];
    def next as int init 0;
    for (def i in 0..len($active)) {
        if ($active[$i].last < $row) {
            continue;
        }
        while ($next < len($starting) and $starting[$next].col < $active[$i].col) {
            $out[] = $starting[$next];
            $next = $next + 1;
        }
        $out[] = $active[$i];
    }
    for (def i in $next..len($starting)) {
        $out[] = $starting[$i];
    }
    return $out;
}

/**
 * The first row on which one of the runs no longer applies.
 *
 * @param active {list of ColumnRun} the runs
 * @return {int} the row, `MAX_ROW + 1` when there are no runs
 */
func firstRunEnd(active as list of ColumnRun) {
    def out as int init MAX_ROW + 1;
    for (def i in 0..len($active)) {
        $out = math.min($out, $active[$i].last + 1);
    }
    return $out;
}

/**
 * One row's cells and styled blanks.
 *
 * @param s {Sheet} the sheet
 * @param row {int} the zero-based row
 * @param active {list of ColumnRun} the style runs covering the row, by column
 * @return {SheetLine} the row
 */
func lineAt(s as Sheet, row as int, active as list of ColumnRun) {
    def cols as list of int init [];
    def values as list of Value init [];
    def styles as list of int init [];
    def next as int init 0;
    def count as int init 0;
    if (maps.has($s.cellRows, $row)) {
        $count = len($s.cellRows[$row].cols);
    }
    for (def i in 0..$count) {
        def c as int init $s.cellRows[$row].cols[$i];
        while ($next < len($active) and $active[$next].col < $c) {
            $cols[] = $active[$next].col;
            $values[] = Value.Empty;
            $styles[] = $active[$next].index;
            $next = $next + 1;
        }
        $cols[] = $c;
        $values[] = $s.cellRows[$row].values[$i];
        if ($next < len($active) and $active[$next].col == $c) {
            $styles[] = $active[$next].index;
            $next = $next + 1;
        } else {
            $styles[] = 0;
        }
    }
    for (def i in $next..len($active)) {
        $cols[] = $active[$i].col;
        $values[] = Value.Empty;
        $styles[] = $active[$i].index;
    }
    return SheetLine{row: $row, cols: $cols, values: $values, styles: $styles};
}

/**
 * Every row that stores a cell or a styled blank, top to bottom.
 *
 * What the workbook writers walk: the cost follows what the sheet stores, not
 * the rectangle its extent spans.
 *
 * @param s {Sheet} the sheet
 * @return {list of SheetLine} the rows; one with nothing in it is left out
 * @throws {Error} kind "limit" when more than `MAX_DENSE_CELLS` cells are styled
 */
func sheetLines(s as Sheet) {
    if (styledCount($s) > MAX_DENSE_CELLS) {
        failLimit("sheet " + quoted($s.name) + " styles " + convert.toString(styledCount($s)) +
            " cells, past the " + convert.toString(MAX_DENSE_CELLS) +
            " a file is written with; style the area that is used");
    }
    def out as list of SheetLine init [];
    def starts as map of int to list of ColumnRun init runsByFirstRow($s);
    def marks as list of int init lists.sort(
        lists.concat(maps.keys($s.cellRows), maps.keys($starts)));
    def active as list of ColumnRun init [];
    def none as list of ColumnRun init [];
    def ends as int init MAX_ROW + 1;
    def r as int init 0;
    def at as int init 0;
    while ($at < len($marks) or len($active) > 0) {
        # A styled row is followed by the next one; past the styles, the walk
        # goes on at the next row that holds or starts something.
        if (len($active) == 0) {
            $r = $marks[$at];
        }
        while ($at < len($marks) and $marks[$at] <= $r) {
            $at = $at + 1;
        }
        if (maps.has($starts, $r)) {
            $active = runsAt($active, $starts[$r], $r);
            $ends = firstRunEnd($active);
        } elseif ($r >= $ends) {
            $active = runsAt($active, $none, $r);
            $ends = firstRunEnd($active);
        }
        if (len($active) > 0 or maps.has($s.cellRows, $r)) {
            $out[] = lineAt($s, $r, $active);
        }
        $r = $r + 1;
    }
    return $out;
}

/**
 * A cell's value, by A1 reference.
 *
 * An absent cell reads as `Empty`, so walking a rectangle needs no
 * presence test.
 *
 * **Do not call this per cell to read a whole sheet.** A `Sheet` is a value,
 * so every call across the module boundary copies its cell map. Reading 5,000
 * cells one at a time measured 10.9 s against 70 ms through {@link rows} -
 * about 155 times slower, and it gets worse with the size of the sheet. Use
 * {@link rows}, {@link row} or {@link valuesIn} to read in bulk, and keep
 * this for the handful of lookups where you know the reference.
 *
 * @param s {Sheet} the sheet
 * @param at {string} an A1 reference such as `"B7"`
 * @return {Value} the value, or `Empty` when the cell is not set
 * @throws {Error} kind "sheets" when the reference is malformed
 * @example
 *   cell($s, "B7");
 */
export func cell(s as Sheet, at as string) as Value {
    return cellAt($s, parseRef($at));
}

/**
 * A cell's value, by reference.
 *
 * @param s {Sheet} the sheet
 * @param at {Ref} the reference
 * @return {Value} the value, or `Empty` when the cell is not set
 * @example
 *   cellAt($s, ref(6, 1));
 */
export func cellAt(s as Sheet, at as Ref) as Value {
    if (not maps.has($s.cellRows, $at.row)) {
        return Value.Empty;
    }
    def slot as int init cellSlot($s.cellRows[$at.row].cols, $at.col);
    if ($slot < 0) {
        return Value.Empty;
    }
    return $s.cellRows[$at.row].values[$slot];
}

/**
 * Set a cell, by A1 reference.
 *
 * Setting a cell to `Empty` removes it, so a sheet never accumulates keys for
 * cells that hold nothing. The extent grows to cover the cell but never
 * shrinks: a sheet that held a thousand rows keeps that shape even after they
 * are cleared, which is what both formats do and what a caller walking the
 * sheet expects.
 *
 * @param s {Sheet} the sheet
 * @param at {string} an A1 reference such as `"B7"`
 * @param v {Value} the value to store
 * @return {Sheet} a fresh sheet with the cell set
 * @throws {Error} kind "sheets" when the reference is malformed
 * @example
 *   $s = setCell($s, "B7", number(42.5));
 */
export func setCell(s as Sheet, at as string, v as Value) as Sheet {
    return setCellAt($s, parseRef($at), $v);
}

/**
 * Set a cell, by reference.
 *
 * @param s {Sheet} the sheet
 * @param at {Ref} the reference
 * @param v {Value} the value to store
 * @return {Sheet} a fresh sheet with the cell set
 * @example
 *   $s = setCellAt($s, ref(6, 1), number(42.5));
 */
export func setCellAt(s as Sheet, at as Ref, v as Value) as Sheet {
    checkRowCol($at.row, $at.col);
    def cells as map of int to CellRow init $s.cellRows;
    if (maps.has($cells, $at.row)) {
        $cells[$at.row] = rowWithCell($cells[$at.row], $at.col, $v);
        if (len($cells[$at.row].cols) == 0) {
            $cells = maps.delete($cells, $at.row);
        }
    } elseif (not isEmpty($v)) {
        $cells[$at.row] = CellRow{cols: [$at.col], values: [$v]};
    }
    if (isEmpty($v)) {
        return sheetWith($s, $cells, $s.styleRuns, $s.styles, NO_REACH);
    }
    return sheetWith($s, $cells, $s.styleRuns, $s.styles, $at);
}

/**
 * The style a cell carries.
 *
 * A cell with no style of its own reads as the default, so a caller never has
 * to test for absence.
 *
 * @param s {Sheet} the sheet
 * @param at {string} an A1 reference such as `"B7"`
 * @return {Style} the style
 * @throws {Error} kind "sheets" when the reference is malformed
 * @example
 *   styleAt($s, "B7");
 */
export func styleAt(s as Sheet, at as string) as Style {
    return styleAtRef($s, parseRef($at));
}

/**
 * The style a cell carries, by reference.
 *
 * @param s {Sheet} the sheet
 * @param at {Ref} the reference
 * @return {Style} the style
 * @example
 *   styleAtRef($s, ref(6, 1));
 */
export func styleAtRef(s as Sheet, at as Ref) as Style {
    def index as int init styleIndexAt($s, $at.row, $at.col);
    if ($index <= 0 or $index >= len($s.styles)) {
        return style();
    }
    return $s.styles[$index];
}

/**
 * Set a cell's style.
 *
 * The style is interned into the sheet's table, so setting the same style on
 * a thousand cells costs one table entry. Setting the default style removes
 * the cell's style.
 *
 * A style is independent of a value: styling an empty cell is allowed and is
 * how a blank cell gets a background or a border.
 *
 * @param s {Sheet} the sheet
 * @param at {string} an A1 reference such as `"B7"`
 * @param st {Style} the style
 * @return {Sheet} a fresh sheet with the style set
 * @throws {Error} kind "sheets" when the reference is malformed
 * @example
 *   $s = setStyle($s, "A1", withBold(style(), true));
 */
export func setStyle(s as Sheet, at as string, st as Style) as Sheet {
    return setStyleAt($s, parseRef($at), $st);
}

/**
 * Set a cell's style, by reference.
 *
 * @param s {Sheet} the sheet
 * @param at {Ref} the reference
 * @param st {Style} the style
 * @return {Sheet} a fresh sheet with the style set
 * @example
 *   $s = setStyleAt($s, ref(0, 0), withBold(style(), true));
 */
export func setStyleAt(s as Sheet, at as Ref, st as Style) as Sheet {
    return styledArea($s, Area{from: $at, to2: $at}, $st);
}

/**
 * Set one style across an area.
 *
 * The bulk form, and the one to use: it interns the style once and gives each
 * column of the area one run, where calling {@link setStyle} per cell would
 * copy the sheet each time. Its cost follows the area's width, not its size.
 *
 * @param s {Sheet} the sheet
 * @param ref {string} an A1 area such as `"A1:C1"`, or a single reference
 * @param st {Style} the style
 * @return {Sheet} a fresh sheet with the area styled
 * @throws {Error} kind "sheets" when the area is malformed
 * @example
 *   $s = setAreaStyle($s, "A1:C1", withBold(style(), true));
 */
export func setAreaStyle(s as Sheet, ref as string, st as Style) as Sheet {
    return styledArea($s, parseArea($ref), $st);
}

/**
 * A sheet with one style set across an area.
 *
 * @param s {Sheet} the sheet
 * @param box {Area} the area
 * @param st {Style} the style; the default clears the area's styles
 * @return {Sheet} a fresh sheet
 * @throws {Error} kind "sheets" when the area is off the grid
 */
func styledArea(s as Sheet, box as Area, st as Style) {
    checkRowCol($box.from.row, $box.from.col);
    checkRowCol($box.to2.row, $box.to2.col);
    def table as list of Style init $s.styles;
    def index as int init 0;
    if (not isPlain($st)) {
        $index = styleIndexIn($table, $st);
        if ($index < 0) {
            $table[] = $st;
            $index = len($table) - 1;
        }
    }
    def runs as map of int to list of StyleRun init $s.styleRuns;
    for (def c in $box.from.col..($box.to2.col + 1)) {
        if (maps.has($runs, $c)) {
            $runs[$c] = runsWith($runs[$c], $box.from.row, $box.to2.row, $index);
            if (len($runs[$c]) == 0) {
                $runs = maps.delete($runs, $c);
            }
        } elseif ($index > 0) {
            $runs[$c] = [StyleRun{first: $box.from.row, last: $box.to2.row, index: $index}];
        }
    }
    if ($index == 0) {
        return sheetWith($s, $s.cellRows, $runs, $s.styles, NO_REACH);
    }
    return sheetWith($s, $s.cellRows, $runs, $table, $box.to2);
}

/**
 * Where a style sits in a table.
 *
 * @param styles {list of Style} the table
 * @param st {Style} the style to find
 * @return {int} its index, or -1 when it is not there
 */
func styleIndexIn(styles as list of Style, st as Style) {
    for (def i in 0..len($styles)) {
        if ($styles[$i] == $st) {
            return $i;
        }
    }
    return -1;
}

/**
 * A reach that grows no extent, for {@link sheetWith}.
 */
def const NO_REACH as Ref init Ref{row: -1, col: -1};

/**
 * A sheet with new cell and style tables, its extent grown to cover a cell.
 *
 * Every changing function builds its result here, so a call copies the
 * sheet once: `def out as Sheet init $s` and then a changed table would copy
 * the changed part twice. A field read into a literal is still deep-copied (the
 * interpreter's M30.2), so the cell map is copied once per call either way.
 *
 * A style can sit on an empty cell, so the extent follows styles as well as
 * values or a styled blank row would not be written.
 *
 * @param s {Sheet} the sheet it is based on
 * @param cells {map of int to CellRow} the cells
 * @param runs {map of int to list of StyleRun} the style runs
 * @param styles {list of Style} the style table
 * @param reach {Ref} a cell the extent must cover, or {@link NO_REACH}
 * @return {Sheet} the sheet
 */
func sheetWith(
    s as Sheet,
    cells as map of int to CellRow,
    runs as map of int to list of StyleRun,
    styles as list of Style,
    reach as Ref) {
    return Sheet{
        name: $s.name,
        cellRows: $cells,
        styleRuns: $runs,
        styles: $styles,
        rowCount: math.max($s.rowCount, $reach.row + 1),
        colCount: math.max($s.colCount, $reach.col + 1),
        layout: $s.layout
    };
}

/**
 * Clear a cell.
 *
 * @param s {Sheet} the sheet
 * @param at {string} an A1 reference
 * @return {Sheet} a fresh sheet with the cell removed
 * @throws {Error} kind "sheets" when the reference is malformed
 * @example
 *   $s = clearCell($s, "B7");
 */
export func clearCell(s as Sheet, at as string) as Sheet {
    return setCell($s, $at, Value.Empty);
}

/**
 * Set a column's width.
 *
 * @param s {Sheet} the sheet
 * @param column {string} the column name, such as `"B"`
 * @param width {float} the width in characters of the default font; `0.0`
 *   returns the column to the application's default
 * @return {Sheet} a fresh sheet with the width set
 * @throws {Error} kind "sheets" when the column name is malformed, or the
 *   width is negative or past `MAX_COLUMN_WIDTH`
 * @example
 *   $s = setColumnWidth($s, "B", 24.0);
 */
export func setColumnWidth(s as Sheet, column as string, width as float) as Sheet {
    def key as string init columnName(columnIndex($column));
    if ($width < 0.0 or $width > MAX_COLUMN_WIDTH) {
        fail("a column width must be from 0 to " + convert.toString(MAX_COLUMN_WIDTH) +
            " characters, got " + convert.toString($width));
    }
    def layout as SheetLayout init $s.layout;
    if ($width == 0.0) {
        if (maps.has($layout.columnWidths, $key)) {
            $layout.columnWidths = maps.delete($layout.columnWidths, $key);
        }
    } else {
        $layout.columnWidths[$key] = $width;
    }
    return withLayout($s, $layout);
}

/**
 * A column's width.
 *
 * @param s {Sheet} the sheet
 * @param column {string} the column name, such as `"B"`
 * @return {float} the width in characters, `0.0` when the column has the default
 * @throws {Error} kind "sheets" when the column name is malformed
 * @example
 *   columnWidth($s, "B");   # 24.0
 */
export func columnWidth(s as Sheet, column as string) as float {
    def key as string init columnName(columnIndex($column));
    if (not maps.has($s.layout.columnWidths, $key)) {
        return 0.0;
    }
    return $s.layout.columnWidths[$key];
}

/**
 * Freeze the top rows and the left columns, so they stay in view.
 *
 * @param s {Sheet} the sheet
 * @param rows {int} how many rows to freeze, 0 for none
 * @param columns {int} how many columns to freeze, 0 for none
 * @return {Sheet} a fresh sheet with the panes frozen; `0, 0` unfreezes
 * @throws {Error} kind "sheets" when a count is negative or past the grid
 * @example
 *   $s = freezePanes($s, 1, 0);   # keep the header row in view
 */
export func freezePanes(s as Sheet, rows as int, columns as int) as Sheet {
    checkRowCol($rows, $columns);
    def layout as SheetLayout init $s.layout;
    $layout.frozenRows = $rows;
    $layout.frozenColumns = $columns;
    return withLayout($s, $layout);
}

/**
 * A sheet with another layout, sharing everything else.
 *
 * @param s {Sheet} the sheet
 * @param layout {SheetLayout} the layout
 * @return {Sheet} the sheet
 */
func withLayout(s as Sheet, layout as SheetLayout) {
    return Sheet{
        name: $s.name,
        cellRows: $s.cellRows,
        styleRuns: $s.styleRuns,
        styles: $s.styles,
        rowCount: $s.rowCount,
        colCount: $s.colCount,
        layout: $layout
    };
}

/**
 * The columns that have a width, in column order.
 *
 * @param layout {SheetLayout} the layout
 * @return {list of int} the zero-based column indices
 */
func widenedColumns(layout as SheetLayout) {
    def out as list of int init [];
    for (def name in $layout.columnWidths) {
        $out[] = columnIndex($name);
    }
    return lists.sort($out);
}

/**
 * How many cells a sheet holds.
 *
 * The count of stored cells, not the area of the extent: a sheet with one
 * cell at Z100 has a count of 1.
 *
 * @param s {Sheet} the sheet
 * @return {int} the number of non-empty cells
 * @example
 *   cellCount($s);
 */
export func cellCount(s as Sheet) as int {
    def count as int init 0;
    for (def r in maps.keys($s.cellRows)) {
        $count = $count + len($s.cellRows[$r].cols);
    }
    return $count;
}

/**
 * How many cells carry a style other than the default.
 *
 * Styled cells need not hold a value, so this can be more than
 * {@link cellCount}.
 *
 * @param s {Sheet} the sheet
 * @return {int} the number of styled cells
 * @example
 *   styledCount($s);
 */
export func styledCount(s as Sheet) as int {
    def count as int init 0;
    for (def c in maps.keys($s.styleRuns)) {
        for (def i in 0..len($s.styleRuns[$c])) {
            $count = $count + $s.styleRuns[$c][$i].last - $s.styleRuns[$c][$i].first + 1;
        }
    }
    return $count;
}

/**
 * The area a sheet's cells span.
 *
 * @param s {Sheet} the sheet
 * @return {Area} the extent, `A1:A1` for an empty sheet
 * @example
 *   areaRef(extent($s));   # "A1:C4"
 */
export func extent(s as Sheet) as Area {
    if ($s.rowCount == 0 or $s.colCount == 0) {
        return Area{from: Ref{row: 0, col: 0}, to2: Ref{row: 0, col: 0}};
    }
    return Area{from: Ref{row: 0, col: 0}, to2: Ref{row: $s.rowCount - 1, col: $s.colCount - 1}};
}

/**
 * One row of values, left to right.
 *
 * Always `colCount` long, padded with `Empty`, so every row a sheet yields has
 * the same width and a caller can index it without a bounds test.
 *
 * To walk every row, call {@link rows} once rather than this in a loop: each
 * call from outside the module copies the sheet, so a per-row loop is
 * quadratic in the number of rows. See {@link cell} for the measurement.
 *
 * @param s {Sheet} the sheet
 * @param row {int} the zero-based row index
 * @return {list of Value} the row's values
 * @example
 *   row($s, 0);
 */
export func row(s as Sheet, row as int) as list of Value {
    def out as list of Value init [];
    for (def c in 0..$s.colCount) {
        $out[] = Value.Empty;
    }
    if (maps.has($s.cellRows, $row)) {
        for (def i in 0..len($s.cellRows[$row].cols)) {
            $out[$s.cellRows[$row].cols[$i]] = $s.cellRows[$row].values[$i];
        }
    }
    return $out;
}

/**
 * Every row of a sheet, top to bottom.
 *
 * **The way to read a sheet.** One call hands back every row, so the sheet is
 * copied once instead of once per access - which is the difference between 70
 * ms and 10.9 s over 5,000 cells (see {@link cell}).
 *
 * Reads the whole sheet into memory. For a sheet too large for that, use the
 * streaming reader: {@link openRows}.
 *
 * @param s {Sheet} the sheet
 * @return {list of list of Value} the rows
 * @throws {Error} kind "limit" when the sheet's extent is more than
 *   `MAX_DENSE_CELLS` cells
 * @example
 *   for (def r in rows($s)) { process($r); }
 */
export func rows(s as Sheet) as list of list of Value {
    checkDenseArea($s.name, $s.rowCount, $s.colCount);
    # Each row starts as a copy of one blank row and takes its cells by
    # position; no reference is spelled.
    def blank as list of Value init [];
    for (def c in 0..$s.colCount) {
        $blank[] = Value.Empty;
    }
    def out as list of list of Value init [];
    for (def r in 0..$s.rowCount) {
        $out[] = $blank;
        if (maps.has($s.cellRows, $r)) {
            for (def i in 0..len($s.cellRows[$r].cols)) {
                $out[$r][$s.cellRows[$r].cols[$i]] = $s.cellRows[$r].values[$i];
            }
        }
    }
    return $out;
}

/**
 * Every value in an area, row by row.
 *
 * The bulk reader for part of a sheet: one call, one copy of the sheet, and a
 * rectangle of values back. Cells outside what the sheet holds read as
 * `Empty`, so the shape is always exactly the area asked for.
 *
 * @param s {Sheet} the sheet
 * @param ref {string} an A1 area such as `"A1:C7"`, or a single reference
 * @return {list of list of Value} the values, one list per row of the area
 * @throws {Error} kind "sheets" when the area is malformed; kind "limit" when
 *   it is more than `MAX_DENSE_CELLS` cells
 * @example
 *   for (def r in valuesIn($s, "A1:C7")) { process($r); }
 */
export func valuesIn(s as Sheet, ref as string) as list of list of Value {
    def box as Area init parseArea($ref);
    checkDenseArea($s.name, $box.to2.row - $box.from.row + 1, $box.to2.col - $box.from.col + 1);
    def blank as list of Value init [];
    for (def c in $box.from.col..($box.to2.col + 1)) {
        $blank[] = Value.Empty;
    }
    def out as list of list of Value init [];
    for (def r in $box.from.row..($box.to2.row + 1)) {
        $out[] = $blank;
        if (not maps.has($s.cellRows, $r)) {
            continue;
        }
        def at as int init len($out) - 1;
        for (def i in 0..len($s.cellRows[$r].cols)) {
            def c as int init $s.cellRows[$r].cols[$i];
            if ($c >= $box.from.col and $c <= $box.to2.col) {
                $out[$at][$c - $box.from.col] = $s.cellRows[$r].values[$i];
            }
        }
    }
    return $out;
}

/**
 * Replace a row's values, left to right from column A.
 *
 * The cell map is detached once for the whole row rather than once per cell,
 * where looping over {@link setCellAt} would copy the growing map per cell.
 *
 * **Building a whole sheet this way is still quadratic**, because a `Sheet` is
 * a value and each call has to copy its map once. A 2 000-row sheet measured
 * 72 s row by row against 0.4 s through {@link sheetOf}. Use `sheetOf` to
 * build a sheet from data you already have, and this to change a row of one
 * that exists.
 *
 * @param s {Sheet} the sheet
 * @param row {int} the zero-based row index
 * @param values {list of Value} the values to write
 * @return {Sheet} a fresh sheet with the row set
 * @example
 *   $s = setRow($s, 0, [text("Name"), text("Qty")]);
 */
export func setRow(s as Sheet, row as int, values as list of Value) as Sheet {
    checkRowCol($row, 0);
    if (len($values) > 0) {
        checkRowCol($row, len($values) - 1);
    }
    def cols as list of int init [];
    def kept as list of Value init [];
    def colCount as int init $s.colCount;
    for (def c in 0..len($values)) {
        if (not isEmpty($values[$c])) {
            $cols[] = $c;
            $kept[] = $values[$c];
            $colCount = math.max($colCount, $c + 1);
        }
    }
    def cells as map of int to CellRow init $s.cellRows;
    if (maps.has($cells, $row)) {
        # The cells right of the new values stay.
        for (def i in 0..len($cells[$row].cols)) {
            if ($cells[$row].cols[$i] >= len($values)) {
                $cols[] = $cells[$row].cols[$i];
                $kept[] = $cells[$row].values[$i];
            }
        }
    }
    def rowCount as int init $s.rowCount;
    if (len($cols) == 0) {
        if (maps.has($cells, $row)) {
            $cells = maps.delete($cells, $row);
        }
    } else {
        $cells[$row] = CellRow{cols: $cols, values: $kept};
        $rowCount = math.max($rowCount, $row + 1);
    }
    return Sheet{
        name: $s.name,
        cellRows: $cells,
        styleRuns: $s.styleRuns,
        styles: $s.styles,
        rowCount: $rowCount,
        colCount: $colCount,
        layout: $s.layout
    };
}

/**
 * A sheet built from rows of values in one pass.
 *
 * **The way to build a sheet.** The cell map is filled once, so this is linear
 * where calling {@link setRow} per row is quadratic: 2 000 rows measured 0.4 s
 * here against 72 s row by row, and the gap widens with size.
 *
 * Rows are taken top to bottom from row 1 and left to right from column A.
 * Ragged rows are fine, and an `Empty` is not stored.
 *
 * @param name {string} the sheet name
 * @param lines {list of list of Value} the rows, top to bottom
 * @return {Sheet} the sheet
 * @throws {Error} kind "sheets" when the name is unusable or the data is off the grid
 * @example
 *   def s as Sheet init sheetOf("Sales", [
 *       [text("Item"), text("Qty")],
 *       [text("Widget"), integer(4)]
 *   ]);
 */
export func sheetOf(name as string, lines as list of list of Value) as Sheet {
    checkSheetName($name);
    def cells as map of int to CellRow init {};
    def rowCount as int init 0;
    def colCount as int init 0;
    for (def r in 0..len($lines)) {
        def cols as list of int init [];
        def kept as list of Value init [];
        for (def c in 0..len($lines[$r])) {
            if (isEmpty($lines[$r][$c])) {
                continue;
            }
            checkRowCol($r, $c);
            $cols[] = $c;
            $kept[] = $lines[$r][$c];
            if ($c + 1 > $colCount) {
                $colCount = $c + 1;
            }
        }
        if (len($cols) > 0) {
            $cells[$r] = CellRow{cols: $cols, values: $kept};
            $rowCount = $r + 1;
        }
    }
    return Sheet{
        name: $name,
        cellRows: $cells,
        styleRuns: {},
        styles: defaultStyleTable(),
        rowCount: $rowCount,
        colCount: $colCount,
        layout: plainLayout()
    };
}

/**
 * Append a row below everything the sheet holds.
 *
 * @param s {Sheet} the sheet
 * @param values {list of Value} the values to write
 * @return {Sheet} a fresh sheet with the row added
 * @example
 *   $s = addRow($s, [text("Gadget"), integer(2)]);
 */
export func addRow(s as Sheet, values as list of Value) as Sheet {
    return setRow($s, $s.rowCount, $values);
}

# Every loop below walks `$wb.sheets` **by index**. `for (def s in $wb.sheets)`
# binds each sheet to `$s`, and Jennifer's value semantics deep-copy its whole
# cells map to do it - so a name lookup over a workbook of 3 000-cell sheets
# costs a 3 000-entry map copy per sheet it walks past. `hasSheet` alone
# measured 2.4 s of a recalculation that way. Indexing copies nothing, so a
# sheet is only ever materialised where one is returned.

/**
 * A sheet by name.
 *
 * @param wb {Workbook} the workbook
 * @param name {string} the sheet name, matched exactly
 * @return {Sheet} the sheet
 * @throws {Error} kind "sheets" when no sheet has that name
 * @example
 *   sheetByName($wb, "Q3");
 */
export func sheetByName(wb as Workbook, name as string) as Sheet {
    for (def i in 0..len($wb.sheets)) {
        if ($wb.sheets[$i].name == $name) {
            return $wb.sheets[$i];
        }
    }
    fail("the workbook has no sheet named " + quoted($name) +
        " (it has " + sheetNameList($wb) + ")");
    return newSheet("unreachable");
}

/**
 * The sheet names, for an error message.
 *
 * @param wb {Workbook} the workbook
 * @return {string} the names quoted and joined, or a note that there are none
 */
func sheetNameList(wb as Workbook) {
    if (len($wb.sheets) == 0) {
        return "no sheets";
    }
    def names as list of string init [];
    for (def i in 0..len($wb.sheets)) {
        $names[] = quoted($wb.sheets[$i].name);
    }
    return strings.join($names, ", ");
}

/**
 * Whether a workbook has a sheet by that name.
 *
 * @param wb {Workbook} the workbook
 * @param name {string} the sheet name
 * @return {bool} whether it is there
 * @example
 *   hasSheet($wb, "Q3");
 */
export func hasSheet(wb as Workbook, name as string) as bool {
    for (def i in 0..len($wb.sheets)) {
        if ($wb.sheets[$i].name == $name) {
            return true;
        }
    }
    return false;
}

/**
 * Where a sheet sits, its name compared as applications do.
 *
 * @param wb {Workbook} the workbook
 * @param name {string} the sheet name
 * @return {int} the index of the sheet with exactly that name, else of the
 *   first that differs in case only, else `-1`
 */
func sheetIndexIgnoringCase(wb as Workbook, name as string) {
    def folded as string init strings.lower($name);
    def found as int init -1;
    for (def i in 0..len($wb.sheets)) {
        if ($wb.sheets[$i].name == $name) {
            return $i;
        }
        if ($found < 0 and strings.lower($wb.sheets[$i].name) == $folded) {
            $found = $i;
        }
    }
    return $found;
}

/**
 * The sheet names, in file order.
 *
 * @param wb {Workbook} the workbook
 * @return {list of string} the names
 * @example
 *   sheetNames($wb);   # ["Sheet1", "Second Sheet"]
 */
export func sheetNames(wb as Workbook) as list of string {
    def out as list of string init [];
    for (def i in 0..len($wb.sheets)) {
        $out[] = $wb.sheets[$i].name;
    }
    return $out;
}

/**
 * Store a sheet, replacing the one of the same name or appending it.
 *
 * The round trip for an edit: take a sheet out with {@link sheetByName},
 * change it, and put it back. Renaming a sheet through this adds a second
 * sheet rather than renaming the first, which is why {@link renameSheet}
 * exists.
 *
 * @param wb {Workbook} the workbook
 * @param s {Sheet} the sheet to store
 * @return {Workbook} a fresh workbook holding the sheet
 * @example
 *   $wb = putSheet($wb, $s);
 */
export func putSheet(wb as Workbook, s as Sheet) as Workbook {
    # One copy of the sheet list: copying the workbook first and then its
    # sheet list copied every sheet twice.
    def sheets as list of Sheet init $wb.sheets;
    def replaced as bool init false;
    for (def i in 0..len($sheets)) {
        if ($sheets[$i].name == $s.name) {
            $sheets[$i] = $s;
            $replaced = true;
            break;
        }
    }
    if (not $replaced) {
        $sheets[] = $s;
    }
    return Workbook{sheets: $sheets, date1904: $wb.date1904};
}

/**
 * Add a sheet, refusing a duplicate name.
 *
 * Names are compared ignoring case, as spreadsheet applications do.
 *
 * @param wb {Workbook} the workbook
 * @param s {Sheet} the sheet to add
 * @return {Workbook} a fresh workbook holding the sheet
 * @throws {Error} kind "sheets" when a sheet of that name is already there
 * @example
 *   $wb = addSheet($wb, newSheet("Q4"));
 */
export func addSheet(wb as Workbook, s as Sheet) as Workbook {
    def taken as int init sheetIndexIgnoringCase($wb, $s.name);
    if ($taken >= 0) {
        fail("the workbook already has a sheet named " + quoted($wb.sheets[$taken].name));
    }
    def sheets as list of Sheet init $wb.sheets;
    $sheets[] = $s;
    return Workbook{sheets: $sheets, date1904: $wb.date1904};
}

/**
 * Remove a sheet by name.
 *
 * @param wb {Workbook} the workbook
 * @param name {string} the sheet to remove
 * @return {Workbook} a fresh workbook without it
 * @throws {Error} kind "sheets" when no sheet has that name, or it is the only sheet
 * @example
 *   $wb = removeSheet($wb, "Scratch");
 */
export func removeSheet(wb as Workbook, name as string) as Workbook {
    if (not hasSheet($wb, $name)) {
        fail("the workbook has no sheet named " + quoted($name));
    }
    if (len($wb.sheets) == 1) {
        fail("cannot remove " + quoted($name) +
            ": a workbook must keep at least one sheet");
    }
    def kept as list of Sheet init [];
    for (def i in 0..len($wb.sheets)) {
        if ($wb.sheets[$i].name != $name) {
            $kept[] = $wb.sheets[$i];
        }
    }
    return Workbook{sheets: $kept, date1904: $wb.date1904};
}

/**
 * Rename a sheet, keeping its position.
 *
 * @param wb {Workbook} the workbook
 * @param from {string} the current name
 * @param to2 {string} the new name
 * @return {Workbook} a fresh workbook with the sheet renamed
 * @throws {Error} kind "sheets" when `from` is absent, `to2` is taken (ignoring
 *   case) or `to2` is unusable
 * @example
 *   $wb = renameSheet($wb, "Sheet1", "Q3");
 */
export func renameSheet(wb as Workbook, from as string, to2 as string) as Workbook {
    if (not hasSheet($wb, $from)) {
        fail("the workbook has no sheet named " + quoted($from));
    }
    def taken as int init sheetIndexIgnoringCase($wb, $to2);
    if ($taken >= 0 and $wb.sheets[$taken].name != $from) {
        fail("the workbook already has a sheet named " + quoted($wb.sheets[$taken].name));
    }
    checkSheetName($to2);
    def sheets as list of Sheet init $wb.sheets;
    for (def i in 0..len($sheets)) {
        if ($sheets[$i].name == $from) {
            $sheets[$i].name = $to2;
        }
    }
    return Workbook{sheets: $sheets, date1904: $wb.date1904};
}
