# SPDX-License-Identifier: LGPL-3.0-only
# SPDX-FileCopyrightText: Copyright (C) 2026 mplx <mplx@jennifer-lang.dev>
# pragma-jennifer-version: >=0.31.0

# sheets - the OpenDocument spreadsheet reader.
# Spliced into sheets.j via include - not a standalone module.

/** The media type an ODS container declares. */
export def const ODS_MIMETYPE as string init "application/vnd.oasis.opendocument.spreadsheet";

/**
 * How many repeated columns or rows the reader will expand.
 *
 * ODS run-length encodes empty space, and a file routinely says
 * `table:number-columns-repeated="16384"` to pad a row out to the end of the
 * grid. Expanding those literally would turn a small file into millions of
 * cells, so a run of empty cells is skipped rather than materialised and only
 * a run carrying a value or a style is expanded, up to this many. The cells
 * after a run keep their place either way.
 */
def const MAX_REPEAT as int init 4096;

/**
 * The most cells one cell element may expand to.
 *
 * `MAX_REPEAT` alone is not enough, because the two axes multiply: a single
 * element carrying both `number-rows-repeated="1048576"` and
 * `number-columns-repeated="16384"` expands to 16.7 million cells, and a
 * 474-byte file built that way reached 7.1 GB before the kernel killed it.
 * Capping each axis caps the shape; capping the product caps the damage.
 *
 * A run past this is clamped rather than refused, because the file is still
 * readable and padding a row to the end of the grid is a normal thing for an
 * application to write.
 */
def const MAX_BLOCK_CELLS as int init 65536;

/**
 * Read an ODS container.
 *
 * The cells come out of `content.xml`, which is walked with the scanner
 * and never decoded into a tree - not even a row at a time, since a decoded
 * tree loses the order of a styled cell's mixed content. Peak memory follows
 * the largest row rather than the file.
 *
 * @param raw {bytes} the `.ods` file
 * @return {Workbook} the workbook
 * @throws {Error} kind "sheets" when the container or its content is unreadable,
 *   or two sheets have one name; kind "limit" when it holds more cells or text
 *   than a whole read keeps in memory
 * @example
 *   def wb as Workbook init readOds(fs.readBytes("sales.ods"));
 */
export func readOds(raw as bytes) as Workbook {
    def parts as map of string to bytes init unzip($raw);
    checkOdsMimetype($parts);
    if (not maps.has($parts, "content.xml")) {
        fail("the container has no content.xml, so it is not an ODS workbook");
    }
    # `styles.xml` matters for the formats. LibreOffice splits its number
    # styles between the two parts - a file it wrote had two of them in the
    # content and forty-nine in `styles.xml` - so reading only the content
    # loses most of a real document's formats.
    def extra as map of string to string init {};
    if (maps.has($parts, "styles.xml")) {
        $extra = odsNumberStylesIn($parts["styles.xml"]);
    }
    def wb as Workbook init readOdsDocument($parts["content.xml"], $extra);
    if (maps.has($parts, "settings.xml")) {
        def frozen as map of string to SheetLayout init readOdsFreezes($parts["settings.xml"]);
        for (def i in 0..len($wb.sheets)) {
            def name as string init $wb.sheets[$i].name;
            if (maps.has($frozen, $name)) {
                $wb.sheets[$i].layout.frozenRows = $frozen[$name].frozenRows;
                $wb.sheets[$i].layout.frozenColumns = $frozen[$name].frozenColumns;
            }
        }
    }
    return $wb;
}

/**
 * The frozen panes `settings.xml` records, by sheet name.
 *
 * View state is a hint: a part that does not decode, or a split it does not
 * spell as LibreOffice does, leaves the sheets unfrozen rather than failing
 * the workbook. A reached decoder cap still throws.
 *
 * @param part {bytes} the settings part
 * @return {map of string to SheetLayout} the panes, widths left empty
 */
func readOdsFreezes(part as bytes) {
    def out as map of string to SheetLayout init {};
    def root as xml.Value init xml.element("empty");
    try {
        $root = xml.decode(encoding.decode("utf-8", $part));
    } catch (e) {
        if (isGeneric($e.kind)) {
            throw $e;
        }
        return $out;
    }
    def tables as list of xml.Value init [];
    for (def set in xml.findAll($root, "*:settings/*:config-item-set")) {
        if (configName($set) == "ooo:view-settings") {
            $tables = viewTables($set);
        }
    }
    if (len($tables) == 0) {
        return $out;
    }
    for (def entry in xml.findAll($tables[0], "*:config-item-map-entry")) {
        def items as map of string to string init {};
        for (def item in xml.findAll($entry, "*:config-item")) {
            $items[configName($item)] = strings.trim(xml.text($item));
        }
        def layout as SheetLayout init plainLayout();
        $layout.frozenColumns = odsFrozenCount($items, "Horizontal", MAX_COLUMN);
        $layout.frozenRows = odsFrozenCount($items, "Vertical", MAX_ROW);
        $out[configName($entry)] = $layout;
    }
    return $out;
}

/**
 * The per-sheet view settings under `ooo:view-settings`.
 *
 * @param set {xml.Value} the view settings set
 * @return {list of xml.Value} the first view's `Tables` map, or nothing
 */
func viewTables(set as xml.Value) {
    def out as list of xml.Value init [];
    for (def views in xml.findAll($set, "*:config-item-map-indexed")) {
        if (configName($views) != "Views") {
            continue;
        }
        for (def named in xml.findAll($views, "*:config-item-map-entry/*:config-item-map-named")) {
            if (configName($named) == "Tables" and len($out) == 0) {
                $out[] = $named;
            }
        }
    }
    return $out;
}

/**
 * The `config:name` of a settings element.
 *
 * @param node {xml.Value} the element
 * @return {string} the name, or `""`
 */
func configName(node as xml.Value) {
    if (not xml.hasAttr($node, "config:name")) {
        return "";
    }
    return xml.attr($node, "config:name");
}

/**
 * How many rows or columns one axis of a sheet's view freezes.
 *
 * @param items {map of string to string} the sheet's config items
 * @param axis {string} `"Horizontal"` for columns, `"Vertical"` for rows
 * @param most {int} the grid's last index on that axis
 * @return {int} the count, 0 when the axis is not frozen
 */
func odsFrozenCount(items as map of string to string, axis as string, most as int) {
    def mode as string init $axis + "SplitMode";
    def position as string init $axis + "SplitPosition";
    if (not maps.has($items, $mode) or $items[$mode] != "2" or not maps.has($items, $position)) {
        return 0;
    }
    def count as int init 0;
    try {
        $count = convert.toInt($items[$position]);
    } catch (e) {
        return 0;
    }
    return clampedSplit($count, $most);
}

/**
 * Every number style a part declares, from either of its style containers.
 *
 * `styles.xml` puts them under `<office:styles>` and
 * `<office:automatic-styles>` both, and a document uses whichever.
 *
 * @param part {bytes} the part to read
 * @return {map of string to string} style name to format code
 */
func odsNumberStylesIn(part as bytes) {
    def out as map of string to string init {};
    def root as Node init rootNode($part);
    if (not isNode($root)) {
        return $out;
    }
    for (def container in ["styles", "automatic-styles"]) {
        def node as Node init childNamed($part, $root, $container);
        if (isNode($node)) {
            # Bound once: calling it inside the loop re-parsed all forty-nine
            # styles per name.
            def found as map of string to string init readOdsNumberStyles($part, $node);
            for (def name in maps.keys($found)) {
                $out[$name] = $found[$name];
            }
        }
    }
    return $out;
}

/**
 * Refuse a container that declares itself as something other than a spreadsheet.
 *
 * A missing `mimetype` is tolerated: the member is required by ODF but some
 * writers omit it, and `content.xml` is the authority on what is actually
 * inside. A *present* member naming a different document type is refused,
 * because opening a text document as a workbook helps nobody.
 *
 * @param parts {map of string to bytes} the container's members
 * @throws {Error} kind "sheets" when the declared media type is not a spreadsheet
 */
func checkOdsMimetype(parts as map of string to bytes) {
    if (not maps.has($parts, "mimetype")) {
        return;
    }
    def declared as string init strings.trim(partText($parts, "mimetype"));
    if ($declared != "" and $declared != ODS_MIMETYPE) {
        fail("the container declares the media type " + quoted($declared) +
            ", which is not an OpenDocument spreadsheet");
    }
}

/**
 * Read an ODS `content.xml`.
 *
 * For a caller holding an unpacked container. Number styles kept only in
 * `styles.xml` are not seen, so a cell whose format lives there reads without
 * it; {@link readOds} reads both parts.
 *
 * @param content {bytes} the `content.xml` member
 * @return {Workbook} the workbook
 * @throws {Error} kind "sheets" when the document has no spreadsheet in it
 * @example
 *   def wb as Workbook init readOdsContent($bytes);
 */
export func readOdsContent(content as bytes) as Workbook {
    return readOdsDocument($content, {});
}

/**
 * A content part as a workbook, with formats from elsewhere in the container.
 *
 * @param content {bytes} the content part
 * @param extra {map of string to string} number styles from `styles.xml`
 * @return {Workbook} the workbook
 * @throws {Error} kind "sheets" when the part is not a readable spreadsheet
 */
func readOdsDocument(content as bytes, extra as map of string to string) {
    def root as Node init rootNode($content);
    if (not isNode($root)) {
        fail("content.xml has no root element");
    }
    def spreadsheet as Node init findSpreadsheet($content, $root);
    if (not isNode($spreadsheet)) {
        fail("content.xml has no <office:spreadsheet>, so it is not a workbook");
    }
    def wb as Workbook init newWorkbook();
    def styles as map of string to Style init readOdsStyles($content, $root, $extra);
    def widths as map of string to float init readOdsColumnWidthStyles($content, $root);
    def sheets as list of Sheet init [];
    def names as map of string to bool init {};
    def load as WorkbookLoad init WorkbookLoad{cells: 0, styled: 0, text: 0};
    def child as Node init nextChild($content, $spreadsheet.openEnd, $spreadsheet.innerEnd);
    while (isNode($child)) {
        if (localName($child.name) == "table") {
            def one as Sheet init readOdsTable($content, $child, len($sheets), $styles, $widths);
            checkNewName($names, $one.name);
            $names[$one.name] = true;
            $load = loadWith($load, $one);
            $sheets[] = $one;
        }
        $child = nextChild($content, $child.end, $spreadsheet.innerEnd);
    }
    if (len($sheets) == 0) {
        fail("the workbook has no sheets");
    }
    $wb.sheets = $sheets;
    return $wb;
}

/**
 * The document's cell styles, by the name a cell points at.
 *
 * ODF puts a cell's look in a named `<style:style>` under
 * `<office:automatic-styles>`, split across three property groups - the cell's
 * own, its paragraph's and its text's - because the alignment belongs to the
 * paragraph in ODF's model and to the cell in OOXML's.
 *
 * A style that inherits from another through `style:parent-style-name` is
 * read as what it says itself: resolving the chain needs `styles.xml` as well
 * as the content, and a cell's own properties are what a writer puts there.
 *
 * @param src {bytes} the content part
 * @param root {Node} the document root
 * @param extra {map of string to string} number styles from `styles.xml`
 * @return {map of string to Style} the styles, keyed by name
 */
func readOdsStyles(src as bytes, root as Node, extra as map of string to string) {
    def out as map of string to Style init {};
    def automatic as Node init childNamed($src, $root, "automatic-styles");
    if (not isNode($automatic)) {
        return $out;
    }
    def formats as map of string to string init $extra;
    def own as map of string to string init readOdsNumberStyles($src, $automatic);
    for (def name in maps.keys($own)) {
        $formats[$name] = $own[$name];
    }
    def child as Node init nextChild($src, $automatic.openEnd, $automatic.innerEnd);
    while (isNode($child)) {
        if (localName($child.name) == "style" and
            nodeAttr($src, $child, "family") == "table-cell") {
            def name as string init nodeAttr($src, $child, "name");
            if ($name != "") {
                $out[$name] = readOdsCellStyle($src, $child, $formats);
            }
        }
        $child = nextChild($src, $child.end, $automatic.innerEnd);
    }
    return $out;
}

/**
 * The format code each number style describes.
 *
 * ODF builds a format out of components rather than a code string, so the
 * code is put back together from them - see `odfFormatCode` in odsfmt.j. Two
 * passes, because a style with several sections names its sub-styles by
 * `style:map` and a map may point forwards.
 *
 * @param src {bytes} the content part
 * @param automatic {Node} the automatic styles element
 * @return {map of string to string} style name to format code
 */
func readOdsNumberStyles(src as bytes, automatic as Node) {
    def byName as map of string to Node init {};
    def order as list of string init [];
    def child as Node init nextChild($src, $automatic.openEnd, $automatic.innerEnd);
    while (isNode($child)) {
        def name as string init nodeAttr($src, $child, "name");
        if ($name != "" and isOdfNumberStyle(localName($child.name))) {
            $byName[$name] = $child;
            $order[] = $name;
        }
        $child = nextChild($src, $child.end, $automatic.innerEnd);
    }
    def out as map of string to string init {};
    for (def i in 0..len($order)) {
        def name as string init $order[$i];
        def code as string init odfFormatCode($src, $byName[$name], $byName);
        if ($code != "") {
            $out[$name] = $code;
        }
    }
    return $out;
}

/**
 * Whether an element name is one of ODF's number style kinds.
 *
 * @param tag {string} the element's local name
 * @return {bool} whether it describes a format
 */
func isOdfNumberStyle(tag as string) {
    match ($tag) {
        when "number-style", "percentage-style", "currency-style",
             "date-style", "time-style", "text-style", "boolean-style" { return true; }
        else { return false; }
    }
}

/**
 * One `<style:style>` as a style.
 *
 * @param src {bytes} the content part
 * @param styleNode {Node} the style element
 * @param formats {map of string to string} number style name to format code
 * @return {Style} the style
 */
func readOdsCellStyle(src as bytes, styleNode as Node, formats as map of string to string) {
    def out as Style init style();
    def dataStyle as string init nodeAttr($src, $styleNode, "data-style-name");
    if (maps.has($formats, $dataStyle)) {
        $out.format = normalisedFormat($formats[$dataStyle]);
    }
    def child as Node init nextChild($src, $styleNode.openEnd, $styleNode.innerEnd);
    while (isNode($child)) {
        match (localName($child.name)) {
            when "table-cell-properties" { $out = readOdsCellProperties($out, $src, $child); }
            when "paragraph-properties" {
                $out.align = alignFromName(nodeAttr($src, $child, "text-align"));
            }
            when "text-properties" { $out = readOdsTextProperties($out, $src, $child); }
            else {
            }
        }
        $child = nextChild($src, $child.end, $styleNode.innerEnd);
    }
    return $out;
}

/**
 * The cell-level properties onto a style.
 *
 * @param st {Style} the style so far
 * @param src {bytes} the content part
 * @param props {Node} the properties element
 * @return {Style} a fresh style
 */
func readOdsCellProperties(st as Style, src as bytes, props as Node) {
    def out as Style init $st;
    $out.background = odsColour(nodeAttr($src, $props, "background-color"));
    $out.border = borderFromName(odsBorderWeight(nodeAttr($src, $props, "border")));
    $out.wrap = nodeAttr($src, $props, "wrap-option") == "wrap";
    def valign as string init nodeAttr($src, $props, "vertical-align");
    if ($valign != "") {
        $out.valign = valignFromName($valign);
    }
    return $out;
}

/**
 * The text-level properties onto a style.
 *
 * @param st {Style} the style so far
 * @param src {bytes} the content part
 * @param props {Node} the properties element
 * @return {Style} a fresh style
 */
func readOdsTextProperties(st as Style, src as bytes, props as Node) {
    def out as Style init $st;
    $out.bold = nodeAttr($src, $props, "font-weight") == "bold";
    $out.italic = nodeAttr($src, $props, "font-style") == "italic";
    def underline as string init nodeAttr($src, $props, "text-underline-style");
    $out.underline = $underline != "" and $underline != "none";
    def family as string init nodeAttr($src, $props, "font-name");
    if ($family == "") {
        $family = nodeAttr($src, $props, "font-family");
    }
    $out.fontName = $family;
    $out.fontSize = odsPoints(nodeAttr($src, $props, "font-size"));
    $out.colour = odsColour(nodeAttr($src, $props, "color"));
    return $out;
}

/**
 * An ODF colour as six hexadecimal digits.
 *
 * @param raw {string} the attribute, such as `"#FFF2CC"`
 * @return {string} the colour, or `""` when unreadable
 */
func odsColour(raw as string) {
    def body as string init strings.trim($raw);
    if (strings.startsWith($body, "#")) {
        $body = $body[1..len($body)];
    }
    if (len($body) != 6) {
        return "";
    }
    def upper as string init strings.upper($body);
    for (def ch in strings.chars($upper)) {
        if (strings.indexOf("0123456789ABCDEF", $ch) < 0) {
            return "";
        }
    }
    return $upper;
}

/**
 * A point measurement as a number.
 *
 * @param raw {string} the attribute, such as `"11pt"`
 * @return {float} the size, or `0.0` when unreadable
 */
func odsPoints(raw as string) {
    def body as string init strings.trim($raw);
    if (strings.endsWith($body, "pt")) {
        $body = $body[..len($body) - 2];
    }
    if ($body == "") {
        return 0.0;
    }
    def out as float init 0.0;
    try {
        $out = convert.toFloat($body);
    } catch (e) {
        return 0.0;
    }
    if ($out < 0.0 or $out > 4000.0) {
        return 0.0;
    }
    return $out;
}

/**
 * The weight word in an ODF border value.
 *
 * ODF writes a border as a width, a style and a colour in one attribute
 * (`0.5pt solid #000000`), so the weight has to come from the width.
 *
 * @param raw {string} the `fo:border` value
 * @return {string} a weight word the shared mapper understands
 */
func odsBorderWeight(raw as string) {
    def body as string init strings.trim($raw);
    if ($body == "" or $body == "none") {
        return "none";
    }
    def width as float init odsPoints(strings.split($body, " ")[0]);
    if ($width >= 1.5) {
        return "thick";
    }
    if ($width >= 0.9) {
        return "medium";
    }
    return "thin";
}

/**
 * The styles one row puts on the sheet.
 *
 * @field styles {list of Styled} the placements
 * @field own {bool} whether a cell names a style itself, not only its column
 */
def struct RowStyles {
    styles as list of Styled,
    own as bool
};

/**
 * The styles one `<table:table-row>` puts on the sheet.
 *
 * @param src {bytes} the content part
 * @param row {Node} the row element
 * @param rowIndex {int} the row's zero-based index
 * @param runLength {int} how many identical rows this element stands for
 * @param styles {map of string to Style} the document's cell styles by name
 * @param columnStyles {list of string} each column's default style name
 * @param budget {CellBudget} the sheet and its styled cells so far
 * @return {RowStyles} the styles the row places
 * @throws {Error} kind "limit" when the sheet styles more than `MAX_SHEET_CELLS`
 */
func readOdsRowStyles(
    src as bytes,
    row as Node,
    rowIndex as int,
    runLength as int,
    styles as map of string to Style,
    columnStyles as list of string,
    budget as CellBudget) {
    def out as RowStyles init RowStyles{styles: [], own: false};
    def colIndex as int init 0;
    def cellNode as Node init nextChild($src, $row.openEnd, $row.innerEnd);
    while (isNode($cellNode) and $colIndex <= MAX_COLUMN) {
        def span as int init odsCellSpan($src, $cellNode);
        if ($span > 0) {
            def named as string init nodeAttr($src, $cellNode, "style-name");
            if ($named == "") {
                $named = columnDefaultStyle($columnStyles, $colIndex);
            }
            def st as Style init namedStyle($styles, $named);
            if (nodeAttr($src, $cellNode, "style-name") != "" and not isPlain($st)) {
                $out.own = true;
            }
            for (def one in styledBlock($st, $rowIndex, $colIndex, $runLength, $span)) {
                $out.styles[] = $one;
            }
            checkSheetCells($budget.name, $budget.count + len($out.styles));
            $colIndex = $colIndex + $span;
        }
        $cellNode = nextChild($src, $cellNode.end, $row.innerEnd);
    }
    return $out;
}

/**
 * Each column's default cell style name, in column order.
 *
 * `<table:table-column table:default-cell-style-name="ce1"/>` says what a
 * cell in that column looks like when it names no style of its own, and
 * `table:number-columns-repeated` lets one element stand for many columns.
 * The list is bounded by the grid, because a file is free to repeat a column
 * sixteen thousand times and usually does.
 *
 * @param src {bytes} the content part
 * @param table {Node} the table element
 * @return {list of string} the names, `""` where a column declares none
 * @throws {Error} kind "limit" when column groups nest past `MAX_NESTING`
 */
func readOdsColumnStyles(src as bytes, table as Node) {
    def out as list of string init [];
    def child as Node init nextOdsColumn($src, $table.openEnd, $table.innerEnd);
    while (isNode($child) and len($out) <= MAX_COLUMN) {
        # Appended into this local rather than threaded through a helper
        # that takes and returns it: passing a growing list copies it
        # every time, and a document of 20 000 column elements took
        # 44.9 s that way against 4.5 s this way.
        def span as int init columnSpanOf($src, $child, len($out));
        def name as string init nodeAttr($src, $child, "default-cell-style-name");
        for (def i in 0..$span) {
            $out[] = $name;
        }
        $child = nextOdsColumn($src, $child.end, $table.innerEnd);
    }
    return $out;
}

/**
 * How many columns one column element covers, clipped to the grid.
 *
 * `table:number-columns-repeated` lets one element stand for many, and every
 * file LibreOffice writes repeats the last column sixteen thousand times -
 * so the span is clipped rather than believed.
 *
 * @param src {bytes} the content part
 * @param column {Node} the column element
 * @param sofar {int} how many columns have been recorded already
 * @return {int} the span to record
 */
func columnSpanOf(src as bytes, column as Node, sofar as int) {
    return repeatCount(
        $src,
        $column,
        "number-columns-repeated",
        math.max(MAX_COLUMN + 1 - $sofar, 1));
}

/**
 * The default cell style a column declares.
 *
 * @param columnStyles {list of string} each column's default style name
 * @param col {int} the zero-based column
 * @return {string} the name, `""` when the column declares none
 */
func columnDefaultStyle(columnStyles as list of string, col as int) {
    if ($col < 0 or $col >= len($columnStyles)) {
        return "";
    }
    return $columnStyles[$col];
}

/**
 * The style a name points at.
 *
 * @param styles {map of string to Style} the document's cell styles by name
 * @param name {string} the style name, `""` when the cell has none
 * @return {Style} the style, the default when the name is unknown
 */
func namedStyle(styles as map of string to Style, name as string) {
    if ($name == "" or not maps.has($styles, $name)) {
        return style();
    }
    return $styles[$name];
}

/**
 * One style spread across a block of cells.
 *
 * Capped the same way values are, and for the same reason: a repeated run
 * carrying a style is as cheap to write and as expensive to expand.
 *
 * @param st {Style} the style
 * @param rowIndex {int} the block's first row
 * @param colIndex {int} the block's first column
 * @param rowSpan {int} how many rows the block covers
 * @param colSpan {int} how many columns the block covers
 * @return {list of Styled} the placements
 */
func styledBlock(st as Style, rowIndex as int, colIndex as int, rowSpan as int, colSpan as int) {
    def out as list of Styled init [];
    if (isPlain($st)) {
        return $out;
    }
    def size as Ref init onGridBlock($rowIndex, $colIndex, clampedBlock($rowSpan, $colSpan));
    for (def r in 0..$size.row) {
        for (def c in 0..$size.col) {
            $out[] = Styled{at: Ref{row: $rowIndex + $r, col: $colIndex + $c}, style: $st};
        }
    }
    return $out;
}

/**
 * Find `<office:spreadsheet>` inside `<office:document-content>`.
 *
 * It sits under `<office:body>`, but a writer may nest it differently, so the
 * search is a bounded descent rather than a fixed path.
 *
 * @param src {bytes} the document
 * @param root {Node} the root element
 * @return {Node} the spreadsheet element, or a node pointing at nothing
 */
func findSpreadsheet(src as bytes, root as Node) {
    def child as Node init nextChild($src, $root.openEnd, $root.innerEnd);
    while (isNode($child)) {
        def name as string init localName($child.name);
        if ($name == "spreadsheet") {
            return $child;
        }
        if ($name == "body") {
            def inner as Node init childNamed($src, $child, "spreadsheet");
            if (isNode($inner)) {
                return $inner;
            }
        }
        $child = nextChild($src, $child.end, $root.innerEnd);
    }
    return missingNode();
}

/**
 * The first direct child of an element with a given local name.
 *
 * Streams rather than listing: the caller wants one element, and the parent
 * may have very many children.
 *
 * @param src {bytes} the document
 * @param parent {Node} the element to look inside
 * @param name {string} the local name to match
 * @return {Node} the child, or a node pointing at nothing
 */
func childNamed(src as bytes, parent as Node, name as string) {
    def child as Node init nextChild($src, $parent.openEnd, $parent.innerEnd);
    while (isNode($child)) {
        if (localName($child.name) == $name) {
            return $child;
        }
        $child = nextChild($src, $child.end, $parent.innerEnd);
    }
    return missingNode();
}

/**
 * Read one `<table:table>` into a sheet.
 *
 * @param src {bytes} the document
 * @param table {Node} the table element
 * @param index {int} the table's position, for a fallback name
 * @param styles {map of string to Style} the document's cell styles by name
 * @param widths {map of string to float} the column styles' widths by name
 * @return {Sheet} the sheet
 * @throws {Error} kind "limit" when there are too many cells or styled blanks,
 *   or row groups nest past `MAX_NESTING`
 */
func readOdsTable(
    src as bytes,
    table as Node,
    index as int,
    styles as map of string to Style,
    widths as map of string to float) {
    def name as string init nodeAttr($src, $table, "name");
    if ($name == "") {
        $name = "Sheet" + convert.toString($index + 1);
    }
    def placed as list of Placed init [];
    def styled as list of Styled init [];
    def rowIndex as int init 0;
    # A column may declare the style its cells take when they name none of
    # their own, and that is how an application stores "format this whole
    # column" - the most ordinary way a person applies a format. Without
    # this, a format LibreOffice put on a column was lost.
    def columnStyles as list of string init readOdsColumnStyles($src, $table);
    # Rows below the last one that says anything of its own keep no column
    # default: applications pad a sheet to the end of the grid, and the sheet
    # would grow with it.
    def kept as int init 0;
    def open as list of int init [];
    def child as Node init nextChild($src, $table.openEnd, $table.innerEnd);
    while (isNode($child)) {
        def tag as string init localName($child.name);
        if (isRowContainer($tag)) {
            # A grouped or repeated header block wraps its rows in another
            # element; its rows are the table's rows all the same.
            while (len($open) > 0 and $open[len($open) - 1] <= $child.start) {
                $open = $open[..len($open) - 1];
            }
            $open[] = $child.end;
            checkDepth(len($open), "row groups");
            $child = nextChild($src, $child.openEnd, $table.innerEnd);
            continue;
        }
        if ($tag == "table-row") {
            def runLength as int init repeatCount(
                $src,
                $child,
                "number-rows-repeated",
                MAX_ROW + 1);
            def cells as list of Placed init readOdsRowCells(
                $src,
                $child,
                $rowIndex,
                $runLength,
                CellBudget{name: $name, count: len($placed)});
            def looks as RowStyles init readOdsRowStyles(
                $src,
                $child,
                $rowIndex,
                $runLength,
                $styles,
                $columnStyles,
                CellBudget{name: $name, count: len($styled)});
            for (def st in $looks.styles) {
                $styled[] = $st;
            }
            if (len($cells) > 0 or $looks.own) {
                $kept = len($styled);
            }
            for (def p in $cells) {
                $placed[] = $p;
            }
            $rowIndex = $rowIndex + $runLength;
        }
        $child = nextChild($src, $child.end, $table.innerEnd);
    }
    def out as Sheet init styledSheetFrom($name, $placed, $styled[..$kept]);
    $out.layout.columnWidths = readOdsColumnWidths($src, $table, $widths, $out.colCount);
    return $out;
}

/**
 * The width each column style gives, in characters.
 *
 * @param src {bytes} the content part
 * @param root {Node} the document root
 * @return {map of string to float} style name to width, for the styles that set one
 */
func readOdsColumnWidthStyles(src as bytes, root as Node) {
    def out as map of string to float init {};
    def automatic as Node init childNamed($src, $root, "automatic-styles");
    if (not isNode($automatic)) {
        return $out;
    }
    def child as Node init nextChild($src, $automatic.openEnd, $automatic.innerEnd);
    while (isNode($child)) {
        if (localName($child.name) == "style" and
            nodeAttr($src, $child, "family") == "table-column") {
            def props as Node init childNamed($src, $child, "table-column-properties");
            def width as float init -1.0;
            if (isNode($props)) {
                $width = odsLengthCharacters(nodeAttr($src, $props, "column-width"));
            }
            def name as string init nodeAttr($src, $child, "name");
            if ($name != "" and $width > 0.0) {
                $out[$name] = $width;
            }
        }
        $child = nextChild($src, $child.end, $automatic.innerEnd);
    }
    return $out;
}

/**
 * An ODF length as a column width in characters.
 *
 * Rounded to 1/256 of a character, the precision XLSX stores.
 *
 * @param raw {string} the length, such as `"2.5cm"` or `"126pt"`
 * @return {float} the width, or `-1.0` when it is unreadable or past `MAX_COLUMN_WIDTH`
 */
func odsLengthCharacters(raw as string) {
    def body as string init strings.trim($raw);
    def points as float init 0.0;
    for (def unit in [
        ["cm", "28.346456692913385"],
        ["mm", "2.8346456692913385"],
        ["in", "72"],
        ["pt", "1"],
        ["pc", "12"],
        ["px", "0.75"]
    ]) {
        if (strings.endsWith($body, $unit[0])) {
            try {
                $points = convert.toFloat($body[..len($body) - 2]) * convert.toFloat($unit[1]);
            } catch (e) {
                return -1.0;
            }
            # Compared before the rounding too, which needs a value an int holds.
            if ($points / POINTS_PER_CHARACTER > MAX_COLUMN_WIDTH + 1.0 or $points < 0.0) {
                return -1.0;
            }
            def width as float init math.round($points / POINTS_PER_CHARACTER * 256.0) / 256.0;
            if ($width <= 0.0 or $width > MAX_COLUMN_WIDTH) {
                return -1.0;
            }
            return $width;
        }
    }
    return -1.0;
}

/**
 * Each column's width, from the column elements' style names.
 *
 * @param src {bytes} the content part
 * @param table {Node} the table element
 * @param widths {map of string to float} style name to width
 * @param colCount {int} the sheet's width: columns past it are not kept
 * @return {map of string to float} column name to width
 */
func readOdsColumnWidths(
    src as bytes,
    table as Node,
    widths as map of string to float,
    colCount as int) {
    def out as map of string to float init {};
    def at as int init 0;
    def child as Node init nextOdsColumn($src, $table.openEnd, $table.innerEnd);
    while (isNode($child) and $at < $colCount) {
        def span as int init columnSpanOf($src, $child, $at);
        def name as string init nodeAttr($src, $child, "style-name");
        def widened as int init $at;
        if (maps.has($widths, $name)) {
            $widened = math.min($at + $span, $colCount);
        }
        for (def c in $at..$widened) {
            $out[columnName($c)] = $widths[$name];
        }
        $at = $at + $span;
        $child = nextOdsColumn($src, $child.end, $table.innerEnd);
    }
    return $out;
}

/**
 * Whether a tag wraps rows rather than being one.
 *
 * @param tag {string} the element's local name
 * @return {bool} whether its children are rows
 */
func isRowContainer(tag as string) {
    return $tag == "table-row-group" or $tag == "table-header-rows" or
        $tag == "table-rows";
}

/**
 * Whether a tag wraps column elements rather than being one.
 *
 * @param tag {string} the element's local name
 * @return {bool} whether its children are columns
 */
func isColumnContainer(tag as string) {
    return $tag == "table-column-group" or $tag == "table-header-columns" or
        $tag == "table-columns";
}

/**
 * The next column element of a table, inside a group or not.
 *
 * @param src {bytes} the content part
 * @param from {int} the offset to start at
 * @param limit {int} where the table ends
 * @return {Node} the column, or a node pointing at nothing: the columns are
 *   declared before the rows, so the first row ends them
 * @throws {Error} kind "limit" when column groups nest past `MAX_NESTING`
 */
func nextOdsColumn(src as bytes, from as int, limit as int) {
    def child as Node init nextChild($src, $from, $limit);
    def depth as int init 0;
    while (isNode($child)) {
        def tag as string init localName($child.name);
        if ($tag == "table-column") {
            return $child;
        }
        if ($tag == "table-row" or isRowContainer($tag)) {
            return missingNode();
        }
        if (isColumnContainer($tag)) {
            $depth = $depth + 1;
            checkDepth($depth, "column groups");
            $child = nextChild($src, $child.openEnd, $limit);
        } else {
            $child = nextChild($src, $child.end, $limit);
        }
    }
    return missingNode();
}

/**
 * How many times a row or column repeats.
 *
 * @param src {bytes} the document
 * @param node {Node} the row or cell element
 * @param attribute {string} the repeat attribute's local name
 * @param most {int} what the grid leaves room for on that axis
 * @return {int} the count, at least 1 and at most `most`
 */
func repeatCount(src as bytes, node as Node, attribute as string, most as int) {
    def raw as string init nodeAttr($src, $node, $attribute);
    if ($raw == "") {
        return 1;
    }
    def count as int init 1;
    try {
        $count = convert.toInt(strings.trim($raw));
    } catch (e) {
        return 1;
    }
    if ($count < 1) {
        return 1;
    }
    return math.min($count, $most);
}

/**
 * The part of a repeated block that is materialised.
 *
 * @param rowSpan {int} how many rows the block covers
 * @param colSpan {int} how many columns the block covers
 * @return {Ref} the rows and columns to fill, at most `MAX_REPEAT` an axis and
 *   `MAX_BLOCK_CELLS` together, at least 1 each
 */
func clampedBlock(rowSpan as int, colSpan as int) {
    def tall as int init math.min($rowSpan, MAX_REPEAT);
    def wide as int init math.min($colSpan, MAX_REPEAT);
    if ($tall * $wide > MAX_BLOCK_CELLS) {
        # Trim the larger axis so that a short-and-wide or tall-and-narrow run
        # keeps its shape.
        if ($wide > $tall) {
            $wide = MAX_BLOCK_CELLS // $tall;
        } else {
            $tall = MAX_BLOCK_CELLS // $wide;
        }
    }
    return Ref{row: $tall, col: $wide};
}

/**
 * A block cut to what the grid has room for.
 *
 * @param rowIndex {int} the block's first row
 * @param colIndex {int} the block's first column
 * @param size {Ref} the block's rows and columns
 * @return {Ref} the rows and columns on the grid, 0 when the block starts off it
 */
func onGridBlock(rowIndex as int, colIndex as int, size as Ref) {
    return Ref{
        row: math.max(math.min($size.row, MAX_ROW + 1 - $rowIndex), 0),
        col: math.max(math.min($size.col, MAX_COLUMN + 1 - $colIndex), 0)
    };
}

/**
 * How many cells a sheet has taken before a row is read.
 *
 * A row may hold any number of elements that each stand for thousands of
 * cells, so the count goes into the row and is checked after every element.
 *
 * @field name {string} the sheet name, for the message
 * @field count {int} the cells so far
 */
def struct CellBudget {
    name as string,
    count as int
};

/**
 * The cells one `<table:table-row>` holds.
 *
 * Returns the row's own cells rather than taking the sheet, so that a sheet's
 * cell map is never deep-copied per row. See {@link Placed}.
 *
 * The cells are walked with the scanner over the row's own bytes rather than
 * decoded into a tree. Two reasons, and the second is the one that decided it:
 *
 * - attributes are read natively by `nodeAttr`, so peak memory follows the row
 *   rather than the sheet;
 * - `xml.children` returns only elements and `xml.text` concatenates all of
 *   an element's text at once, so a decoded `<text:p>a<text:span>B</text:span>b`
 *   cannot be put back in order - it reads as `abB`. Mixed content is the
 *   normal shape of a styled cell, so the tree is the wrong model here.
 *
 * @param src {bytes} the document
 * @param row {Node} the row element
 * @param rowIndex {int} the row's zero-based index
 * @param runLength {int} how many identical rows this element stands for
 * @param budget {CellBudget} the sheet and its cells so far
 * @return {list of Placed} the cells the row puts on the sheet
 * @throws {Error} kind "limit" when the sheet holds more than `MAX_SHEET_CELLS`
 */
func readOdsRowCells(
    src as bytes,
    row as Node,
    rowIndex as int,
    runLength as int,
    budget as CellBudget) {
    def out as list of Placed init [];
    def colIndex as int init 0;
    def cellNode as Node init nextChild($src, $row.openEnd, $row.innerEnd);
    while (isNode($cellNode) and $colIndex <= MAX_COLUMN) {
        def span as int init odsCellSpan($src, $cellNode);
        if ($span > 0) {
            def v as Value init odsCellValue($src, $cellNode);
            for (def p in placedBlock($v, $rowIndex, $colIndex, $runLength, $span)) {
                $out[] = $p;
            }
            checkSheetCells($budget.name, $budget.count + len($out));
            $colIndex = $colIndex + $span;
        }
        $cellNode = nextChild($src, $cellNode.end, $row.innerEnd);
    }
    return $out;
}

/**
 * How many columns an element in a row occupies.
 *
 * Zero for anything that is not a cell, which is how the caller skips the
 * annotations and shapes a row may also carry.
 *
 * @param src {bytes} the document
 * @param cellNode {Node} the element
 * @return {int} the column span, or 0 when this is not a cell
 */
func odsCellSpan(src as bytes, cellNode as Node) {
    def tag as string init localName($cellNode.name);
    if ($tag != "table-cell" and $tag != "covered-table-cell") {
        return 0;
    }
    return repeatCount($src, $cellNode, "number-columns-repeated", MAX_COLUMN + 1);
}

/**
 * One value spread across a block of cells.
 *
 * ODS run-length encodes both axes, so a single cell element can stand for a
 * rectangle: `number-columns-repeated` wide by `number-rows-repeated` tall.
 * Only a run carrying a value reaches here; an empty run is skipped by the
 * caller rather than materialised, which is what stops a file that pads to
 * column XFD from becoming millions of cells.
 *
 * @param v {Value} the value to spread
 * @param rowIndex {int} the block's first row
 * @param colIndex {int} the block's first column
 * @param rowSpan {int} how many rows the block covers
 * @param colSpan {int} how many columns the block covers
 * @return {list of Placed} the cells
 */
func placedBlock(v as Value, rowIndex as int, colIndex as int, rowSpan as int, colSpan as int) {
    def out as list of Placed init [];
    if (isEmpty($v)) {
        return $out;
    }
    def size as Ref init onGridBlock($rowIndex, $colIndex, clampedBlock($rowSpan, $colSpan));
    for (def r in 0..$size.row) {
        for (def c in 0..$size.col) {
            $out[] = Placed{at: Ref{row: $rowIndex + $r, col: $colIndex + $c}, value: $v};
        }
    }
    return $out;
}

/**
 * The value one `<table:table-cell>` holds.
 *
 * ODS carries the type in `office:value-type` and the machine-readable value
 * in a type-specific attribute, with the displayed text in `<text:p>`
 * children. The attribute is authoritative: the text is a rendering, so
 * reading it instead would lose precision and depend on the writer's locale.
 *
 * @param src {bytes} the document
 * @param cellNode {Node} the cell element
 * @return {Value} the value, `Empty` when the cell carries nothing
 */
func odsCellValue(src as bytes, cellNode as Node) {
    def formulaSource as string init nodeAttr($src, $cellNode, "formula");
    def valueType as string init nodeAttr($src, $cellNode, "value-type");
    def displayed as string init odsCellText($src, $cellNode);

    def held as Value init odsPlainValue($src, $cellNode, $valueType, $displayed);
    if ($formulaSource != "") {
        # The typed attribute rather than the text, which is rounded and in the
        # writer's locale ("0,33", "WAHR").
        return Value.Formula{source: odsFormulaSource($formulaSource), cached: asString($held)};
    }
    return $held;
}

/**
 * The value a cell holds, its formula aside.
 *
 * @param src {bytes} the document
 * @param cellNode {Node} the cell element
 * @param valueType {string} the cell's `office:value-type`
 * @param displayed {string} the cell's rendered text
 * @return {Value} the value, `Empty` when the cell carries nothing
 */
func odsPlainValue(src as bytes, cellNode as Node, valueType as string, displayed as string) {
    match ($valueType) {
        when "float", "percentage", "currency" { return odsNumber($src, $cellNode, $displayed); }
        when "boolean" { return odsBoolean($src, $cellNode, $displayed); }
        when "date" { return odsDate($src, $cellNode, $displayed); }
        when "time" { return odsTime($src, $cellNode, $displayed); }
        when "string" { return odsString($src, $cellNode, $displayed); }
        else { return odsUntyped($displayed); }
    }
}

/**
 * A numeric ODS cell.
 *
 * @param src {bytes} the document
 * @param cellNode {Node} the cell element
 * @param displayed {string} the cell's rendered text, as a fallback
 * @return {Value} the value
 */
func odsNumber(src as bytes, cellNode as Node, displayed as string) {
    def raw as string init nodeAttr($src, $cellNode, "value");
    if ($raw == "") {
        return odsUntyped($displayed);
    }
    def amount as float init 0.0;
    try {
        $amount = convert.toFloat(strings.trim($raw));
    } catch (e) {
        return Value.Text{body: $displayed};
    }
    return Value.Number{amount: $amount};
}

/**
 * A boolean ODS cell.
 *
 * @param src {bytes} the document
 * @param cellNode {Node} the cell element
 * @param displayed {string} the cell's rendered text, as a fallback
 * @return {Value} the value
 */
func odsBoolean(src as bytes, cellNode as Node, displayed as string) {
    def raw as string init nodeAttr($src, $cellNode, "boolean-value");
    if ($raw == "") {
        return odsUntyped($displayed);
    }
    match (strings.lower(strings.trim($raw))) {
        when "true" { return Value.Bool{flag: true}; }
        when "false" { return Value.Bool{flag: false}; }
        else { return Value.Text{body: $displayed}; }
    }
}

/**
 * A date ODS cell.
 *
 * A value carrying a time of day keeps it; a bare date does not, which is the
 * distinction `Stamp.dateOnly` exists for.
 *
 * @param src {bytes} the document
 * @param cellNode {Node} the cell element
 * @param displayed {string} the cell's rendered text, as a fallback
 * @return {Value} the value
 */
func odsDate(src as bytes, cellNode as Node, displayed as string) {
    def raw as string init nodeAttr($src, $cellNode, "date-value");
    if ($raw == "") {
        return odsUntyped($displayed);
    }
    def at as time.Time init time.fromIso("1970-01-01T00:00:00Z");
    try {
        $at = parseIsoDate($raw);
    } catch (e) {
        return Value.Text{body: $displayed};
    }
    return Value.Stamp{at: $at, dateOnly: not strings.contains($raw, "T")};
}

/**
 * A time-of-day ODS cell.
 *
 * ODS writes a duration (`PT14H30M00S`), not an instant. It is read as a
 * fraction of a day, which is how both formats treat a bare time: the
 * fractional part of a date serial.
 *
 * @param src {bytes} the document
 * @param cellNode {Node} the cell element
 * @param displayed {string} the cell's rendered text, as a fallback
 * @return {Value} the value
 */
func odsTime(src as bytes, cellNode as Node, displayed as string) {
    def raw as string init nodeAttr($src, $cellNode, "time-value");
    if ($raw == "") {
        return odsUntyped($displayed);
    }
    def seconds as int init parseOdsDuration($raw);
    if ($seconds < 0) {
        return Value.Text{body: $displayed};
    }
    return Value.Number{amount: convert.toFloat($seconds) / 86400.0};
}

/**
 * Read an ODS duration such as `PT14H30M00S` into seconds.
 *
 * Only the time components are read: a duration carrying years, months or
 * days is not a time of day and is refused.
 *
 * @param raw {string} the duration
 * @return {int} the seconds, or `-1` when the text is not a time duration or
 *   is past `MAX_DURATION`
 */
func parseOdsDuration(raw as string) {
    def body as string init strings.trim($raw);
    if (not strings.startsWith($body, "PT")) {
        return -1;
    }
    $body = $body[2..len($body)];
    def seconds as int init 0;
    def digits as string init "";
    for (def ch in strings.chars($body)) {
        if (strings.indexOf("0123456789.", $ch) >= 0) {
            $digits = $digits + $ch;
            continue;
        }
        def amount as float init 0.0;
        try {
            $amount = convert.toFloat($digits);
        } catch (e) {
            return -1;
        }
        $digits = "";
        def step as int init durationStep($amount, $ch);
        if ($step < 0 or $seconds + $step > MAX_DURATION) {
            return -1;
        }
        $seconds = $seconds + $step;
    }
    return $seconds;
}

/** The longest duration read as a time, in seconds: over 30 000 years. */
def const MAX_DURATION as int init 1000000000000;

/**
 * How many seconds one component of a duration contributes.
 *
 * @param amount {float} the component's value
 * @param unit {string} the component's unit letter
 * @return {int} the seconds, or `-1` when the unit is not a time unit or the
 *   value is past `MAX_DURATION`
 */
func durationStep(amount as float, unit as string) {
    if ($amount > convert.toFloat(MAX_DURATION)) {
        return -1;
    }
    match (strings.upper($unit)) {
        when "H" { return math.round($amount * 3600.0); }
        when "M" { return math.round($amount * 60.0); }
        when "S" { return math.round($amount); }
        else { return -1; }
    }
}

/**
 * A string ODS cell.
 *
 * The text usually sits in `<text:p>` children, but a writer may also put it
 * in `office:string-value`, which wins when it is there.
 *
 * @param src {bytes} the document
 * @param cellNode {Node} the cell element
 * @param displayed {string} the cell's rendered text
 * @return {Value} the value
 */
func odsString(src as bytes, cellNode as Node, displayed as string) {
    def raw as string init nodeAttr($src, $cellNode, "string-value");
    if ($raw != "") {
        return Value.Text{body: $raw};
    }
    return Value.Text{body: $displayed};
}

/**
 * A cell with no usable type: text if it says anything, empty otherwise.
 *
 * An error cell arrives this way too. ODS has no error type; an application
 * writes the code as the displayed text and leaves the value type off, so a
 * leading `#` is the only signal there is. The cost is that a text cell whose
 * content genuinely looks like a code reads back as an error, which the
 * format gives no way to tell apart.
 *
 * @param displayed {string} the cell's rendered text
 * @return {Value} the value
 */
func odsUntyped(displayed as string) {
    if ($displayed == "") {
        return Value.Empty;
    }
    if (looksLikeErrorCode($displayed)) {
        return Value.Err{code: $displayed};
    }
    return Value.Text{body: $displayed};
}

/**
 * Whether a piece of text is a spreadsheet error code.
 *
 * @param body {string} the text
 * @return {bool} whether it reads as an error code
 */
func looksLikeErrorCode(body as string) {
    if (not strings.startsWith($body, "#")) {
        return false;
    }
    return strings.endsWith($body, "!") or strings.endsWith($body, "?") or
        $body == "#N/A";
}

/**
 * The displayed text of a cell: its `<text:p>` children, joined by newlines.
 *
 * @param src {bytes} the document
 * @param cellNode {Node} the cell element
 * @return {string} the text
 */
func odsCellText(src as bytes, cellNode as Node) {
    def lines as list of string init [];
    def child as Node init nextChild($src, $cellNode.openEnd, $cellNode.innerEnd);
    while (isNode($child)) {
        if (localName($child.name) == "p") {
            checkInlineDepth($src, $child.openEnd, $child.innerEnd);
            $lines[] = odsParagraphText($src, $child);
        }
        $child = nextChild($src, $child.end, $cellNode.innerEnd);
    }
    return strings.join($lines, "\n");
}

/**
 * Refuse a paragraph whose inline elements nest too deep.
 *
 * One pass over the tags before the recursive read, in which every level
 * searches the paragraph for its own end.
 *
 * @param src {bytes} the document
 * @param from {int} where the paragraph's content starts
 * @param limit {int} where it ends
 * @throws {Error} kind "limit" when elements nest past `MAX_NESTING`
 */
func checkInlineDepth(src as bytes, from as int, limit as int) {
    def depth as int init 0;
    def lt as int init indexOfByte($src, LT_PROBE, $from, $limit);
    while ($lt >= 0) {
        def past as int init skipNonElement($src, $lt, $limit);
        if ($past < 0) {
            $past = endOfOpenTag($src, $lt + 1, $limit);
            if ($past < 0) {
                return;
            }
            if ($src[$past - 2] != SLASH) {
                $depth = $depth + 1;
                checkDepth($depth, "inline text");
            }
        } elseif ($lt + 1 < $limit and $src[$lt + 1] == SLASH) {
            $depth = $depth - 1;
        }
        $lt = indexOfByte($src, LT_PROBE, $past, $limit);
    }
}

/**
 * The text of one `<text:p>`, in document order.
 *
 * A paragraph is mixed content: a styled fragment becomes a `<text:span>`
 * child, a run of spaces becomes `<text:s/>`, and a tab or a break has its own
 * element. The text between the children has to be interleaved with them, so
 * this walks the byte range and takes each piece as it comes.
 *
 * @param src {bytes} the document
 * @param paragraph {Node} the paragraph element, or an inline one inside it;
 *   {@link checkInlineDepth} has bounded the nesting
 * @return {string} the text
 */
func odsParagraphText(src as bytes, paragraph as Node) {
    def parts as list of string init [];
    def at as int init $paragraph.openEnd;
    def child as Node init nextChild($src, $at, $paragraph.innerEnd);
    while (isNode($child)) {
        $parts[] = charText(byteText($src, $at, $child.start));
        $parts[] = odsInlineText($src, $child);
        $at = $child.end;
        $child = nextChild($src, $child.end, $paragraph.innerEnd);
    }
    $parts[] = charText(byteText($src, $at, $paragraph.innerEnd));
    return strings.join($parts, "");
}

/**
 * The text one inline element inside a paragraph contributes.
 *
 * @param src {bytes} the document
 * @param element {Node} the inline element
 * @return {string} the text
 */
func odsInlineText(src as bytes, element as Node) {
    match (localName($element.name)) {
        when "s" { return repeatedSpaces($src, $element); }
        when "tab" { return "\t"; }
        when "line-break" { return "\n"; }
        else { return odsParagraphText($src, $element); }
    }
}

/**
 * The spaces a `<text:s/>` stands for.
 *
 * ODS collapses runs of spaces into one element carrying a count, because XML
 * character data would otherwise lose them.
 *
 * @param src {bytes} the document
 * @param element {Node} the `<text:s/>` element
 * @return {string} the spaces
 */
func repeatedSpaces(src as bytes, element as Node) {
    def raw as string init nodeAttr($src, $element, "c");
    if ($raw == "") {
        return " ";
    }
    def count as int init 1;
    try {
        $count = convert.toInt(strings.trim($raw));
    } catch (e) {
        return " ";
    }
    if ($count < 1) {
        return "";
    }
    if ($count > MAX_REPEAT) {
        $count = MAX_REPEAT;
    }
    return strings.replicate(" ", $count);
}

/**
 * Read an ODS formula attribute into the model's A1 dialect.
 *
 * ODS writes `of:=[.B3]*[.C2]`: a namespace prefix, an `=`, then the
 * expression in OpenFormula. The prefix and the `=` come off here and the
 * expression goes through `toA1Formula`, because the model stores every
 * formula in A1 regardless of the format it came from. Without that, an
 * ODS-to-XLSX conversion would hand Excel an expression it cannot read.
 *
 * @param raw {string} the formula attribute as written
 * @return {string} the expression in A1, with no prefix and no leading `=`
 * @example
 *   odsFormulaSource("of:=[.B3]*[.C2]");   # "B3*C2"
 */
export func odsFormulaSource(raw as string) as string {
    def body as string init strings.trim($raw);
    def colon as int init strings.indexOf($body, ":");
    def equals as int init strings.indexOf($body, "=");
    if ($colon >= 0 and ($equals < 0 or $colon < $equals)) {
        $body = $body[$colon + 1..len($body)];
    }
    if (strings.startsWith($body, "=")) {
        $body = $body[1..len($body)];
    }
    return toA1Formula($body);
}
