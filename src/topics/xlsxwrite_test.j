# SPDX-License-Identifier: LGPL-3.0-only
# SPDX-FileCopyrightText: Copyright (C) 2026 mplx <mplx@jennifer-lang.dev>
# pragma-jennifer-version: >=0.31.0

# sheets - tests for xlsxwrite.j.
# Spliced into sheets_test.j via include - not a standalone module.
#
# Includes the cross-format conversions, which are what the formula dialect
# translator exists for.

func testXlsxKeepsEverythingTheModelHolds() {
    def wb as Workbook init readXlsx(writeXlsx(fixtureWorkbook()));
    assertFixtureSurvived($wb, true);
}

func testOdsToXlsx() {
    # The conversion the formula dialect translator exists for.
    def wb as Workbook init readXlsx(writeXlsx(readOds(writeOds(fixtureWorkbook()))));
    assertFixtureSurvived($wb, true);
}

func testXlsxToOds() {
    def wb as Workbook init readOds(writeOds(readXlsx(writeXlsx(fixtureWorkbook()))));
    assertFixtureSurvived($wb, true);
}

func testAWrittenXlsxCarriesTheRequiredParts() {
    def parts as map of string to bytes init unzip(writeXlsx(fixtureWorkbook()));
    for (def required in [
        "[Content_Types].xml",
        "_rels/.rels",
        "xl/workbook.xml",
        "xl/_rels/workbook.xml.rels",
        "xl/styles.xml",
        "xl/sharedStrings.xml",
        "xl/worksheets/sheet1.xml",
        "xl/worksheets/sheet2.xml"
    ]) {
        testing.assertTrue(maps.has($parts, $required));
    }
}

func testAnEmptyTextIsNotTheFirstSharedString() {
    # "" left out of the shared table with its cell pointing at entry 0 would
    # show the first string of the workbook. Read back, an empty text is an
    # empty cell, as in every format.
    def s as Sheet init sheetOf("S", [[text("Header")], [text("")]]);
    def back as Workbook init readXlsx(writeXlsx(addSheet(newWorkbook(), $s)));
    testing.assertEqual(cellAt(sheetByName($back, "S"), Ref{row: 1, col: 0}), empty());
}

func testATextMissingFromTheSharedTableIsRefused() {
    testing.assertThrows("lookUpAMissingSharedString", ERROR_KIND);
}

func lookUpAMissingSharedString() {
    sharedIndex(SharedStrings{texts: ["a"], index: {"a": 0}}, "b");
}

func testABuiltInFormatIsWrittenByItsId() {
    # As Excel writes them: Text is id 49, "0.00" id 2, with no <numFmt>.
    def s as Sheet init sheetOf("S", [[text("a"), number(1.5), number(2.0)]]);
    $s = setStyle($s, "A1", withFormat(style(), "@"));
    $s = setStyle($s, "B1", withFormat(style(), "0.00"));
    $s = setStyle($s, "C1", withFormat(style(), "dd/mm/yyyy"));
    $s = setStyle($s, "D1", withFormat(style(), "0%"));
    def raw as bytes init writeXlsx(addSheet(newWorkbook(), $s));
    def doc as string init encoding.decode("utf-8", unzip($raw)["xl/styles.xml"]);
    testing.assertTrue(strings.contains($doc, "numFmtId=\"49\""));
    testing.assertTrue(strings.contains($doc, "numFmtId=\"2\""));
    testing.assertFalse(strings.contains($doc, "formatCode=\"@\""));
    # A date code is the file's own: a built-in date id is drawn per locale.
    # So is a percent, which LibreOffice in German draws as `8 %` for id 9.
    testing.assertTrue(strings.contains($doc, "formatCode=\"dd/mm/yyyy\""));
    testing.assertTrue(strings.contains($doc, "formatCode=\"0%\""));
    def back as Sheet init sheetByName(readXlsx($raw), "S");
    testing.assertEqual(styleAt($back, "A1").format, "@");
    testing.assertEqual(styleAt($back, "B1").format, "0.00");
    testing.assertEqual(styleAt($back, "C1").format, "dd/mm/yyyy");
}

func testXlsxKeepsEveryStyleProperty() {
    def s as Sheet init sheetOf("S", [[text("styled")]]);
    $s = setStyle($s, "A1", fixtureStyle());
    def back as Workbook init readXlsx(writeXlsx(addSheet(newWorkbook(), $s)));
    # OOXML stores the format as a code, so it survives verbatim.
    assertStyleSurvived(styleAt(sheetByName($back, "S"), "A1"), fixtureStyle(), true);
}

func testTheWorkbookHasOneStyleTable() {
    # OOXML has one cellXfs for the package, so two sheets using the same
    # style must share an entry rather than each getting one.
    def a as Sheet init sheetOf("A", [[text("x")]]);
    def b as Sheet init sheetOf("B", [[text("y")]]);
    def st as Style init withBold(style(), true);
    $a = setStyle($a, "A1", $st);
    $b = setStyle($b, "A1", $st);
    def wb as Workbook init addSheet(addSheet(newWorkbook(), $a), $b);
    def doc as string init encoding.decode("utf-8", unzip(writeXlsx($wb))["xl/styles.xml"]);
    # The three reserved entries plus one shared style.
    testing.assertTrue(strings.contains($doc, "<cellXfs count=\"4\">"));
    def back as Workbook init readXlsx(writeXlsx($wb));
    testing.assertTrue(styleAt(sheetByName($back, "A"), "A1").bold);
    testing.assertTrue(styleAt(sheetByName($back, "B"), "A1").bold);
}

func testADateKeepsADateFormatEvenWithAStyle() {
    # A style with no number format of its own must not cost a date cell its
    # date format, or the serial would display.
    def s as Sheet init sheetOf("S", [[date(time.fromIso("2026-10-02T00:00:00Z"))]]);
    $s = setStyle($s, "A1", withBold(style(), true));
    def back as Workbook init readXlsx(writeXlsx(addSheet(newWorkbook(), $s)));
    def v as Value init cell(sheetByName($back, "S"), "A1");
    testing.assertEqual(kindOf($v), "stamp");
    testing.assertEqual(time.format(asTime($v), "%Y-%m-%d"), "2026-10-02");
}

func testAStyleWithItsOwnDateFormatIsKept() {
    def s as Sheet init sheetOf("S", [[date(time.fromIso("2026-10-02T00:00:00Z"))]]);
    $s = setStyle($s, "A1", withFormat(style(), "dd/mm/yyyy"));
    def back as Workbook init readXlsx(writeXlsx(addSheet(newWorkbook(), $s)));
    def b as Sheet init sheetByName($back, "S");
    testing.assertEqual(styleAt($b, "A1").format, "dd/mm/yyyy");
    testing.assertEqual(kindOf(cell($b, "A1")), "stamp");
}

func testTheStyleTablesAreBuiltFromWhatIsUsed() {
    def s as Sheet init sheetOf("S", [[text("a"), text("b")]]);
    $s = setStyle($s, "A1", withBackground(style(), "FFF2CC"));
    $s = setStyle($s, "B1", withFormat(style(), "#,##0.000"));
    def doc as string init encoding.decode(
        "utf-8",
        unzip(writeXlsx(addSheet(newWorkbook(), $s)))["xl/styles.xml"]);
    # Two reserved fills plus the one used; a file's own formats start at 164.
    testing.assertTrue(strings.contains($doc, "<fills count=\"3\">"));
    testing.assertTrue(strings.contains($doc, "numFmtId=\"164\""));
    testing.assertTrue(strings.contains($doc, "formatCode=\"#,##0.000\""));
    # Excel ignores a property the xf does not claim to apply.
    testing.assertTrue(strings.contains($doc, "applyFill=\"1\""));
    testing.assertTrue(strings.contains($doc, "applyNumberFormat=\"1\""));
}

func testStylesCrossBetweenTheFormats() {
    def s as Sheet init sheetOf("S", [[text("x")]]);
    $s = setStyle($s, "A1", fixtureStyle());
    def viaOds as Workbook init readOds(writeOds(addSheet(newWorkbook(), $s)));
    def andBack as Workbook init readXlsx(writeXlsx($viaOds));
    def got as Style init styleAt(sheetByName($andBack, "S"), "A1");
    # Everything but the exact format code, which ODF cannot carry verbatim.
    assertStyleSurvived($got, fixtureStyle(), false);
}

func testXlsxKeepsColumnWidthsAndFrozenPanes() {
    def s as Sheet init sheetOf("S", [[text("a"), text("b"), text("c")]]);
    $s = setColumnWidth($s, "A", 30.0);
    $s = setColumnWidth($s, "C", 8.25);
    $s = freezePanes($s, 1, 1);
    def raw as bytes init writeXlsx(addSheet(newWorkbook(), $s));
    def doc as string init encoding.decode("utf-8", unzip($raw)["xl/worksheets/sheet1.xml"]);
    # The schema's order, or Excel repairs the file.
    testing.assertTrue(strings.indexOf($doc, "<sheetViews>") < strings.indexOf($doc, "<cols>"));
    testing.assertTrue(strings.indexOf($doc, "<cols>") < strings.indexOf($doc, "<sheetData>"));
    def back as Sheet init sheetByName(readXlsx($raw), "S");
    testing.assertEqual($back.layout, $s.layout);
}

func testOdsKeepsColumnWidthsAndFrozenPanes() {
    def s as Sheet init sheetOf("S", [[text("a"), text("b"), text("c")]]);
    $s = setColumnWidth($s, "B", 30.0);
    $s = setColumnWidth($s, "C", 8.25);
    $s = freezePanes($s, 2, 0);
    def raw as bytes init writeOds(addSheet(newWorkbook(), $s));
    testing.assertTrue(maps.has(unzip($raw), "settings.xml"));
    def back as Sheet init sheetByName(readOds($raw), "S");
    testing.assertEqual($back.layout, $s.layout);
}

func testAnUnfrozenOdsHasNoSettingsPart() {
    def raw as bytes init writeOds(addSheet(newWorkbook(), sheetOf("S", [[text("a")]])));
    testing.assertFalse(maps.has(unzip($raw), "settings.xml"));
}

func testAFrozenPaneSelectsItsFirstScrollingCell() {
    # Excel writes the active cell and its range on the pane's selection.
    def s as Sheet init freezePanes(sheetOf("S", [[text("a")]]), 1, 0);
    def raw as bytes init writeXlsx(addSheet(newWorkbook(), $s));
    def doc as string init encoding.decode("utf-8", unzip($raw)["xl/worksheets/sheet1.xml"]);
    testing.assertTrue(strings.contains(
        $doc,
        "<selection pane=\"bottomLeft\" activeCell=\"A2\" sqref=\"A2\"/>"));
    $s = freezePanes($s, 2, 3);
    $raw = writeXlsx(addSheet(newWorkbook(), $s));
    $doc = encoding.decode("utf-8", unzip($raw)["xl/worksheets/sheet1.xml"]);
    testing.assertTrue(strings.contains(
        $doc,
        "<selection pane=\"bottomRight\" activeCell=\"D3\" sqref=\"D3\"/>"));
}

func testADateWithAnOffsetIsWrittenAsItsOwnDay() {
    def at as time.Time init time.fromIso("2026-10-02T23:30:00-05:00");
    def wb as Workbook init addSheet(newWorkbook(), sheetOf("S", [[date($at)]]));
    for (def kind in [Format.Xlsx, Format.Gnumeric, Format.Ods]) {
        # Gnumeric gives the serial back, not a date.
        def back as Sheet init readFormat(writeFormat($wb, $kind), $kind).sheets[0];
        testing.assertEqual(asNumber(cell($back, "A1")), 46297.0);
    }
}

/**
 * A text cell after a round trip through a format.
 *
 * @param body {string} the text
 * @param kind {Format} the format to write and read
 * @return {string} what comes back
 */
func textThrough(body as string, kind as Format) {
    def wb as Workbook init addSheet(newWorkbook(), sheetOf("S", [[text($body)]]));
    return asString(cell(readFormat(writeFormat($wb, $kind), $kind).sheets[0], "A1"));
}

func testXlsxTextKeepsEveryCharacter() {
    def control as string init convert.fromCodepoint(1);
    for (def body in ["a" + $control + "b", "a\r\nb", "_x0041_", "_x0041_x0042_", "x_x_\t"]) {
        testing.assertEqual(textThrough($body, Format.Xlsx), $body);
    }
    testing.assertEqual(xstringText("a_x0001_"), "a" + $control);
    testing.assertEqual(xstringEscape("a" + $control + "\r"), "a_x0001__x000D_");
    testing.assertEqual(hexUnit(65535), "FFFF");
}

func testAFormulaKeepsItsLineBreakAndTab() {
    def source as string init "\"a\nb\tc\"&1";
    def wb as Workbook init addSheet(newWorkbook(), sheetOf("S", [[formula($source, "")]]));
    for (def kind in [Format.Xlsx, Format.Ods]) {
        def back as Sheet init readFormat(writeFormat($wb, $kind), $kind).sheets[0];
        assertFormulaSource($back, "A1", $source);
    }
}

func writeAControlCharacterToOds() {
    textThrough("a" + convert.fromCodepoint(1), Format.Ods);
}

func writeAControlCharacterToGnumeric() {
    textThrough("a" + convert.fromCodepoint(1), Format.Gnumeric);
}

func testACharacterXmlCannotHoldIsRefused() {
    testing.assertThrows("writeAControlCharacterToOds", ERROR_KIND);
    testing.assertThrows("writeAControlCharacterToGnumeric", ERROR_KIND);
}

func testAStyledDateKeepsItsStyleAndStaysADate() {
    def day as time.Time init time.fromIso("2026-10-02T00:00:00Z");
    def s as Sheet init sheetOf("S", [[date($day), date($day), stamp($day), number(1.0)]]);
    $s = setStyle($s, "A1", withBold(style(), true));
    $s = setStyle($s, "C1", withBold(style(), true));
    $s = setStyle($s, "D1", withBold(style(), true));
    def back as Sheet init readXlsx(writeXlsx(addSheet(newWorkbook(), $s))).sheets[0];
    testing.assertEqual(asString(cell($back, "A1")), "2026-10-02");
    testing.assertTrue(styleAt($back, "A1").bold);
    testing.assertTrue(styleAt($back, "C1").bold);
    testing.assertTrue(isDateFormat(styleAt($back, "C1")));
    testing.assertFalse(styleAt($back, "B1").bold);
    testing.assertEqual(cell($back, "D1"), number(1.0));
    testing.assertEqual(styleAt($back, "A1").format, stampFormat(cell($s, "A1")));
    testing.assertEqual(len(xlsxDatedStyles($s)), 2);
}

/**
 * The first worksheet part of an XLSX container, as text.
 *
 * @param raw {bytes} the container
 * @return {string} the part
 */
func firstSheetPart(raw as bytes) {
    return encoding.decode("utf-8", unzip($raw)["xl/worksheets/sheet1.xml"]);
}

func testAFormulasResultIsWrittenInItsType() {
    def s as Sheet init sheetOf(
        "S",
        [
            [
                formula("1=1", "TRUE"),
                formula("1=2", "FALSE"),
                formula("TODAY()", "2026-10-02"),
                formula("NOW()", "2026-10-02T12:00:00Z"),
                formula("TEXT(TODAY(),\"yyyy-mm-dd\")", "2026-10-02")
            ]
        ]);
    $s = setStyle($s, "C1", withFormat(style(), "yyyy-mm-dd"));
    $s = setStyle($s, "D1", withFormat(style(), "yyyy-mm-dd hh:mm"));
    def wb as Workbook init addSheet(newWorkbook(), $s);
    def raw as bytes init writeXlsx($wb);
    def part as string init firstSheetPart($raw);
    testing.assertTrue(strings.contains($part, '<c r="A1" t="b"><f>1=1</f><v>1</v></c>'));
    testing.assertTrue(strings.contains($part, '<c r="B1" t="b"><f>1=2</f><v>0</v></c>'));
    testing.assertTrue(strings.contains($part, "<f>TODAY()</f><v>46297</v>"));
    testing.assertTrue(strings.contains($part, "<f>NOW()</f><v>46297.5</v>"));
    # With no date format it is text, and stays text.
    testing.assertTrue(strings.contains($part, "<v>2026-10-02</v>"));
    def back as Sheet init readXlsx($raw).sheets[0];
    testing.assertEqual(cell($back, "A1"), formula("1=1", "TRUE"));
    testing.assertEqual(asTime(cell($back, "C1")), time.fromIso("2026-10-02T00:00:00Z"));
    testing.assertEqual(streamRows($raw, Format.Xlsx, "")[0][0], "TRUE");
    # A 1904 workbook counts its serials from there.
    $wb.date1904 = true;
    testing.assertTrue(strings.contains(firstSheetPart(writeXlsx($wb)), "<v>44835</v>"));
}

func testOnlyAFormulasDateBecomesASerial() {
    for (def v in [text("2026-10-02"), formula("A1", "x"), formula("A1", "2026-99-99")]) {
        testing.assertEqual(withSerialResult($v, false), $v);
    }
}

func writeALongText() {
    writeXlsx(addSheet(
        newWorkbook(),
        sheetOf("S", [[text(strings.replicate("x", MAX_CELL_TEXT + 1))]])));
}

func writeALongFormat() {
    writeXlsx(addSheet(
        newWorkbook(),
        setStyle(newSheet("S"), "A1", withFormat(style(), strings.replicate("0", 256)))));
}

func testTheFormatsTextLimitsAreEnforced() {
    testing.assertThrows("writeALongText", "limit");
    testing.assertThrows("writeALongFormat", "limit");
    def fits as Sheet init sheetOf("S", [[text(strings.replicate("x", MAX_CELL_TEXT))]]);
    testing.assertTrue(len(writeXlsx(addSheet(newWorkbook(), $fits))) > 0);
}

func testANumberPastTheIntRangeIsWritten() {
    def s as Sheet init sheetOf("S", [[number(1e19), number(-1e300), number(3.0), number(2.5)]]);
    def wb as Workbook init addSheet(newWorkbook(), $s);
    for (def kind in [Format.Xlsx, Format.Ods]) {
        testing.assertEqual(rows(readFormat(writeFormat($wb, $kind), $kind).sheets[0]), rows($s));
    }
}

func testStyleKeysTellStylesApart() {
    # The font name and the format are free text on either side of a separator.
    def a as Style init withFormat(withFont(style(), "x|y", 0.0), "z");
    def b as Style init withFormat(withFont(style(), "x", 0.0), "y|z");
    testing.assertFalse(styleKey($a) == styleKey($b));
    testing.assertEqual(styleKey($a), styleKey(withFormat(withFont(style(), "x|y", 0.0), "z")));
    def tables as StyleTables init styleTables([
        $a,
        $b,
        withBackground($a, "AABBCC"),
        withBold(style(), true)
    ]);
    testing.assertEqual($tables.numFmts, ["z", "y|z"]);
    testing.assertEqual(len($tables.fonts), 4);
    testing.assertEqual($tables.fills, ["", "", "AABBCC"]);
}
