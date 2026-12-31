# SPDX-License-Identifier: LGPL-3.0-only
# SPDX-FileCopyrightText: Copyright (C) 2026 mplx <mplx@jennifer-lang.dev>
# pragma-jennifer-version: >=0.31.0

# sheets - tests for model.j, and the fixtures the format overlays share.
# Spliced into sheets_test.j via include - not a standalone module.

/**
 * The workbook every format overlay round-trips.
 *
 * Deliberately awkward: an ampersand that must be escaped, a float and a
 * whole number, a formula with a cached result, a date, a boolean, a gap in
 * the middle of a row, and a second sheet whose name needs quoting in a
 * reference. If a codec survives this it survives most real files.
 *
 * @return {Workbook} the fixture
 */
func fixtureWorkbook() {
    def s as Sheet init newSheet("Sheet1");
    $s = setRow($s, 0, [text("Name"), text("Qty"), text("Price")]);
    $s = setRow($s, 1, [text("Widget & Co"), integer(4), number(9.99)]);
    $s = setCell($s, "A3", text("Gadget"));
    $s = setCell($s, "B3", integer(2));
    $s = setCell($s, "C3", formula("B3*C2", "19.98"));
    # Row 4 leaves A and B empty: a gap a reader has to carry through.
    $s = setCell($s, "C4", date(time.fromIso("2026-10-02T00:00:00Z")));
    $s = setCell($s, "A5", boolean(true));
    $s = setCell($s, "B5", errorValue("#DIV/0!"));

    def other as Sheet init newSheet("Second Sheet");
    $other = setCell($other, "A1", text("hello"));

    def wb as Workbook init newWorkbook();
    $wb = addSheet($wb, $s);
    $wb = addSheet($wb, $other);
    return $wb;
}

/**
 * Assert that a workbook still carries everything `fixtureWorkbook` put in.
 *
 * Every format overlay calls this after a round trip, so a codec that drops a
 * value fails in the overlay that lost it rather than somewhere downstream.
 *
 * @param wb {Workbook} the workbook to check
 * @param keepsFormulas {bool} whether the format round-trips a formula's source
 */
func assertFixtureSurvived(wb as Workbook, keepsFormulas as bool) {
    testing.assertEqual(sheetNames($wb), ["Sheet1", "Second Sheet"]);
    def s as Sheet init sheetByName($wb, "Sheet1");

    testing.assertEqual(asString(cell($s, "A1")), "Name");
    testing.assertEqual(asString(cell($s, "C1")), "Price");
    testing.assertEqual(asString(cell($s, "A2")), "Widget & Co");
    testing.assertEqual(asNumber(cell($s, "B2")), 4.0);
    testing.assertEqual(asNumber(cell($s, "C2")), 9.99);
    testing.assertEqual(asString(cell($s, "A3")), "Gadget");

    # The gap has to still be a gap.
    testing.assertTrue(isEmpty(cell($s, "A4")));
    testing.assertTrue(isEmpty(cell($s, "B4")));

    testing.assertEqual(time.format(asTime(cell($s, "C4")), "%Y-%m-%d"), "2026-10-02");
    testing.assertTrue(asBool(cell($s, "A5")));
    testing.assertEqual(asString(cell($s, "B5")), "#DIV/0!");

    def c3 as Value init cell($s, "C3");
    testing.assertEqual(asString($c3), "19.98");
    if ($keepsFormulas) {
        testing.assertEqual(kindOf($c3), "formula");
        match ($c3) {
            when Formula(f) { testing.assertEqual($f.source, "B3*C2"); }
            else {
                throw Error{
                    kind: "test",
                    message: "C3 is not a formula",
                    file: "",
                    line: 0,
                    col: 0
                };
            }
        }
    }

    def other as Sheet init sheetByName($wb, "Second Sheet");
    testing.assertEqual(asString(cell($other, "A1")), "hello");
}

func testNewSheetIsEmpty() {
    def s as Sheet init newSheet("Sheet1");
    testing.assertEqual($s.name, "Sheet1");
    testing.assertEqual(cellCount($s), 0);
    testing.assertEqual($s.rowCount, 0);
    testing.assertEqual($s.colCount, 0);
}

func failOnEmptySheetName() {
    newSheet("");
}

func failOnLongSheetName() {
    newSheet(strings.replicate("x", 32));
}

func failOnSheetNameWithBracket() {
    newSheet("a[b]");
}

func failOnSheetNameWithSlash() {
    newSheet("a/b");
}

func failOnSheetNameWithColon() {
    newSheet("a:b");
}

func failOnSheetNameInQuotes() {
    newSheet("'quoted'");
}

func testNewSheetRefusesANameNoApplicationAccepts() {
    testing.assertThrows("failOnEmptySheetName", ERROR_KIND);
    testing.assertThrows("failOnLongSheetName", ERROR_KIND);
    testing.assertThrows("failOnSheetNameWithBracket", ERROR_KIND);
    testing.assertThrows("failOnSheetNameWithSlash", ERROR_KIND);
    testing.assertThrows("failOnSheetNameWithColon", ERROR_KIND);
    testing.assertThrows("failOnSheetNameInQuotes", ERROR_KIND);
}

func testASheetNameOf31CharactersIsAllowed() {
    def s as Sheet init newSheet(strings.replicate("x", 31));
    testing.assertEqual(len($s.name), 31);
}

func testAnAbsentCellReadsAsEmpty() {
    def s as Sheet init newSheet("Sheet1");
    testing.assertTrue(isEmpty(cell($s, "Z100")));
    testing.assertEqual(asString(cell($s, "A1")), "");
}

func testSetCellStoresAndReadsBack() {
    def s as Sheet init newSheet("Sheet1");
    $s = setCell($s, "B7", number(42.5));
    testing.assertEqual(asNumber(cell($s, "B7")), 42.5);
    testing.assertEqual(cellCount($s), 1);
}

func testSetCellIsKeyedCanonically() {
    # A lowercase or dollar-laden spelling must reach the same cell.
    def s as Sheet init newSheet("Sheet1");
    $s = setCell($s, "b7", number(1.0));
    testing.assertEqual(asNumber(cell($s, "B7")), 1.0);
    testing.assertEqual(asNumber(cell($s, "$B$7")), 1.0);
    testing.assertEqual(cellCount($s), 1);
}

func testSetCellGrowsTheExtent() {
    def s as Sheet init newSheet("Sheet1");
    $s = setCell($s, "C4", number(1.0));
    testing.assertEqual($s.rowCount, 4);
    testing.assertEqual($s.colCount, 3);
    testing.assertEqual(areaRef(extent($s)), "A1:C4");
}

func testSettingEmptyRemovesTheCell() {
    def s as Sheet init newSheet("Sheet1");
    $s = setCell($s, "B7", number(1.0));
    $s = setCell($s, "B7", empty());
    testing.assertEqual(cellCount($s), 0);
    testing.assertTrue(isEmpty(cell($s, "B7")));
}

func testClearCellRemovesTheCellButKeepsTheExtent() {
    # Both formats keep a sheet's shape after its cells are cleared.
    def s as Sheet init newSheet("Sheet1");
    $s = setCell($s, "C4", number(1.0));
    $s = clearCell($s, "C4");
    testing.assertEqual(cellCount($s), 0);
    testing.assertEqual($s.rowCount, 4);
    testing.assertEqual($s.colCount, 3);
}

func testClearingAnAbsentCellIsHarmless() {
    def s as Sheet init newSheet("Sheet1");
    $s = clearCell($s, "B7");
    testing.assertEqual(cellCount($s), 0);
}

func testValueSemanticsHoldForASheet() {
    def a as Sheet init newSheet("Sheet1");
    def b as Sheet init setCell($a, "A1", number(1.0));
    testing.assertEqual(cellCount($a), 0);
    testing.assertEqual(cellCount($b), 1);
}

func testExtentOfAnEmptySheet() {
    testing.assertEqual(areaRef(extent(newSheet("Sheet1"))), "A1");
}

func testRowIsPaddedToTheSheetWidth() {
    def s as Sheet init newSheet("Sheet1");
    $s = setCell($s, "C1", number(1.0));
    def r as list of Value init row($s, 0);
    testing.assertEqual(len($r), 3);
    testing.assertTrue(isEmpty($r[0]));
    testing.assertTrue(isEmpty($r[1]));
    testing.assertEqual(asNumber($r[2]), 1.0);
}

func testRowsCoversEveryRow() {
    def s as Sheet init newSheet("Sheet1");
    $s = setRow($s, 0, [text("a"), text("b")]);
    $s = setRow($s, 2, [text("c")]);
    def rs as list of list of Value init rows($s);
    testing.assertEqual(len($rs), 3);
    testing.assertEqual(asString($rs[0][0]), "a");
    testing.assertTrue(isEmpty($rs[1][0]));
    testing.assertEqual(asString($rs[2][0]), "c");
}

func testAddRowAppendsBelowEverything() {
    def s as Sheet init newSheet("Sheet1");
    $s = addRow($s, [text("a")]);
    $s = addRow($s, [text("b")]);
    testing.assertEqual($s.rowCount, 2);
    testing.assertEqual(asString(cell($s, "A1")), "a");
    testing.assertEqual(asString(cell($s, "A2")), "b");
}

func testSheetByNameFindsIt() {
    def wb as Workbook init fixtureWorkbook();
    testing.assertEqual(sheetByName($wb, "Second Sheet").name, "Second Sheet");
}

func failOnMissingSheet() {
    sheetByName(workbookWith("Sheet1"), "Nope");
}

func testSheetByNameRefusesAMissingSheet() {
    testing.assertThrows("failOnMissingSheet", ERROR_KIND);
}

func testTheMissingSheetErrorNamesWhatIsThere() {
    def message as string init "";
    try {
        sheetByName(workbookWith("Sheet1"), "Nope");
    } catch (e) {
        $message = $e.message;
    }
    testing.assertTrue(strings.contains($message, "\"Sheet1\""));
}

func testHasSheetAndSheetNames() {
    def wb as Workbook init fixtureWorkbook();
    testing.assertTrue(hasSheet($wb, "Sheet1"));
    testing.assertFalse(hasSheet($wb, "sheet1"));
    testing.assertEqual(sheetNames($wb), ["Sheet1", "Second Sheet"]);
}

func testWorkbookWithStartsWithOneSheet() {
    def wb as Workbook init workbookWith("Sheet1");
    testing.assertEqual(sheetNames($wb), ["Sheet1"]);
    testing.assertFalse($wb.date1904);
}

func testPutSheetReplacesInPlace() {
    def wb as Workbook init fixtureWorkbook();
    def s as Sheet init sheetByName($wb, "Sheet1");
    $s = setCell($s, "Z1", text("new"));
    $wb = putSheet($wb, $s);
    testing.assertEqual(sheetNames($wb), ["Sheet1", "Second Sheet"]);
    testing.assertEqual(asString(cell(sheetByName($wb, "Sheet1"), "Z1")), "new");
}

func testPutSheetAppendsAnUnknownSheet() {
    def wb as Workbook init workbookWith("Sheet1");
    $wb = putSheet($wb, newSheet("Extra"));
    testing.assertEqual(sheetNames($wb), ["Sheet1", "Extra"]);
}

func failOnDuplicateSheet() {
    addSheet(workbookWith("Sheet1"), newSheet("Sheet1"));
}

func testAddSheetRefusesADuplicateName() {
    testing.assertThrows("failOnDuplicateSheet", ERROR_KIND);
}

func testRemoveSheetDropsIt() {
    def wb as Workbook init fixtureWorkbook();
    $wb = removeSheet($wb, "Second Sheet");
    testing.assertEqual(sheetNames($wb), ["Sheet1"]);
}

func testRemoveSheetKeepsTheDateSystem() {
    def wb as Workbook init fixtureWorkbook();
    $wb.date1904 = true;
    $wb = removeSheet($wb, "Second Sheet");
    testing.assertTrue($wb.date1904);
}

func failOnRemovingTheLastSheet() {
    removeSheet(workbookWith("Sheet1"), "Sheet1");
}

func failOnRemovingAMissingSheet() {
    removeSheet(fixtureWorkbook(), "Nope");
}

func testRemoveSheetRefusesWhatWouldBreakTheFile() {
    testing.assertThrows("failOnRemovingTheLastSheet", ERROR_KIND);
    testing.assertThrows("failOnRemovingAMissingSheet", ERROR_KIND);
}

func testRenameSheetKeepsItsPosition() {
    def wb as Workbook init fixtureWorkbook();
    $wb = renameSheet($wb, "Sheet1", "Q3");
    testing.assertEqual(sheetNames($wb), ["Q3", "Second Sheet"]);
    testing.assertEqual(asString(cell(sheetByName($wb, "Q3"), "A1")), "Name");
}

func testRenameSheetToItsOwnNameIsHarmless() {
    def wb as Workbook init fixtureWorkbook();
    $wb = renameSheet($wb, "Sheet1", "Sheet1");
    testing.assertEqual(sheetNames($wb), ["Sheet1", "Second Sheet"]);
}

func failOnRenamingToATakenName() {
    renameSheet(fixtureWorkbook(), "Sheet1", "Second Sheet");
}

func failOnRenamingAMissingSheet() {
    renameSheet(fixtureWorkbook(), "Nope", "Q3");
}

func failOnRenamingToABadName() {
    renameSheet(fixtureWorkbook(), "Sheet1", "a/b");
}

func testRenameSheetRefusesWhatItCannotDo() {
    testing.assertThrows("failOnRenamingToATakenName", ERROR_KIND);
    testing.assertThrows("failOnRenamingAMissingSheet", ERROR_KIND);
    testing.assertThrows("failOnRenamingToABadName", ERROR_KIND);
}

func testTheFixtureIsSelfConsistent() {
    # The fixture is the contract every codec is held to, so it is worth
    # checking that it says what the assertions expect before a codec runs.
    assertFixtureSurvived(fixtureWorkbook(), true);
}

func testValuesInReadsARectangle() {
    def s as Sheet init sheetByName(fixtureWorkbook(), "Sheet1");
    def block as list of list of Value init valuesIn($s, "A1:C2");
    testing.assertEqual(len($block), 2);
    testing.assertEqual(len($block[0]), 3);
    testing.assertEqual(asString($block[0][0]), "Name");
    testing.assertEqual(asString($block[0][2]), "Price");
    testing.assertEqual(asString($block[1][0]), "Widget & Co");
    testing.assertEqual(asNumber($block[1][1]), 4.0);
}

func testValuesInPadsOutsideTheSheet() {
    def s as Sheet init newSheet("S");
    $s = setCell($s, "A1", text("only"));
    def block as list of list of Value init valuesIn($s, "A1:C3");
    testing.assertEqual(len($block), 3);
    testing.assertEqual(len($block[2]), 3);
    testing.assertEqual(asString($block[0][0]), "only");
    testing.assertTrue(isEmpty($block[2][2]));
}

func testValuesInTakesASingleReference() {
    def s as Sheet init sheetByName(fixtureWorkbook(), "Sheet1");
    def block as list of list of Value init valuesIn($s, "B2");
    testing.assertEqual(len($block), 1);
    testing.assertEqual(len($block[0]), 1);
    testing.assertEqual(asNumber($block[0][0]), 4.0);
}

func failOnValuesInWithABadArea() {
    valuesIn(newSheet("S"), "not an area");
}

func testValuesInRefusesABadArea() {
    testing.assertThrows("failOnValuesInWithABadArea", ERROR_KIND);
}

func testSheetOfBuildsFromRows() {
    def s as Sheet init sheetOf(
        "Sales",
        [[text("Item"), text("Qty")], [text("Widget & Co"), integer(4)]]);
    testing.assertEqual($s.name, "Sales");
    testing.assertEqual($s.rowCount, 2);
    testing.assertEqual($s.colCount, 2);
    testing.assertEqual(cellCount($s), 4);
    testing.assertEqual(asString(cell($s, "A1")), "Item");
    testing.assertEqual(asNumber(cell($s, "B2")), 4.0);
}

func testSheetOfAgreesWithSetRow() {
    # The fast path and the incremental path must build the same sheet.
    def lines as list of list of Value init [
        [text("a"), integer(1), number(2.5)],
        [empty(), text("b")],
        [text("c")]
    ];
    def bulk as Sheet init sheetOf("S", $lines);
    def stepwise as Sheet init newSheet("S");
    for (def r in 0..len($lines)) {
        $stepwise = setRow($stepwise, $r, $lines[$r]);
    }
    testing.assertEqual(cellCount($bulk), cellCount($stepwise));
    testing.assertEqual($bulk.rowCount, $stepwise.rowCount);
    testing.assertEqual($bulk.colCount, $stepwise.colCount);
    for (def r in 0..$bulk.rowCount) {
        for (def c in 0..$bulk.colCount) {
            def at as Ref init Ref{row: $r, col: $c};
            testing.assertEqual(asString(cellAt($bulk, $at)), asString(cellAt($stepwise, $at)));
        }
    }
}

func testSheetOfSkipsEmptyCells() {
    def s as Sheet init sheetOf("S", [[empty(), text("b"), empty()]]);
    testing.assertEqual(cellCount($s), 1);
    testing.assertEqual($s.colCount, 2);
    testing.assertTrue(isEmpty(cell($s, "A1")));
    testing.assertEqual(asString(cell($s, "B1")), "b");
}

func testSheetOfTakesRaggedRows() {
    def s as Sheet init sheetOf("S", [[text("a")], [text("b"), text("c")]]);
    testing.assertEqual($s.colCount, 2);
    testing.assertEqual(asString(cell($s, "B2")), "c");
}

func testSheetOfWithNoRowsIsEmpty() {
    def s as Sheet init sheetOf("S", []);
    testing.assertEqual(cellCount($s), 0);
    testing.assertEqual($s.rowCount, 0);
}

func failOnSheetOfWithABadName() {
    sheetOf("a/b", [[text("a")]]);
}

func testSheetOfRefusesABadName() {
    testing.assertThrows("failOnSheetOfWithABadName", ERROR_KIND);
}

func failOnSetRowPastTheGrid() {
    setRow(newSheet("S"), MAX_ROW + 1, [text("a")]);
}

func testSetRowRefusesARowOffTheGrid() {
    # setRow checks up front so it cannot write a key it would refuse.
    testing.assertThrows("failOnSetRowPastTheGrid", ERROR_KIND);
}

func testSetRowClearsWithAnEmptyValue() {
    def s as Sheet init sheetOf("S", [[text("a"), text("b")]]);
    $s = setRow($s, 0, [text("a"), empty()]);
    testing.assertEqual(cellCount($s), 1);
    testing.assertTrue(isEmpty(cell($s, "B1")));
}

func testACellStartsWithTheDefaultStyle() {
    def s as Sheet init newSheet("S");
    testing.assertTrue(isPlain(styleAt($s, "A1")));
}

func testSetStyleStoresAndReadsBack() {
    def s as Sheet init newSheet("S");
    $s = setStyle($s, "B7", fixtureStyle());
    assertStyleSurvived(styleAt($s, "B7"), fixtureStyle(), true);
    testing.assertTrue(isPlain(styleAt($s, "B8")));
}

func testStylesAreInterned() {
    # The point of the table: one entry however many cells point at it.
    def s as Sheet init newSheet("S");
    def st as Style init withBold(style(), true);
    $s = setAreaStyle($s, "A1:A100", $st);
    # The default plus the one style.
    testing.assertEqual(len($s.styles), 2);
    testing.assertEqual(styledCount($s), 100);
    testing.assertTrue(styleAt($s, "A50").bold);
}

func testTwoDistinctStylesTakeTwoEntries() {
    def s as Sheet init newSheet("S");
    $s = setStyle($s, "A1", withBold(style(), true));
    $s = setStyle($s, "A2", withItalic(style(), true));
    $s = setStyle($s, "A3", withBold(style(), true));
    testing.assertEqual(len($s.styles), 3);
    testing.assertTrue(styleAt($s, "A3").bold);
}

func testSettingTheDefaultStyleRemovesIt() {
    def s as Sheet init newSheet("S");
    $s = setStyle($s, "A1", withBold(style(), true));
    $s = setStyle($s, "A1", style());
    testing.assertEqual(styledCount($s), 0);
    testing.assertEqual(len($s.styleRuns), 0);
    testing.assertTrue(isPlain(styleAt($s, "A1")));
}

func testSetAreaStyleCanClearAnArea() {
    def s as Sheet init newSheet("S");
    $s = setAreaStyle($s, "A1:C3", withBold(style(), true));
    testing.assertEqual(styledCount($s), 9);
    $s = setAreaStyle($s, "A1:B2", style());
    testing.assertEqual(styledCount($s), 5);
    testing.assertTrue(isPlain(styleAt($s, "A1")));
    testing.assertTrue(styleAt($s, "C3").bold);
}

func testAStyleOnAnEmptyCellGrowsTheExtent() {
    # A blank cell with a background or a border has to be written, so the
    # extent follows styles as well as values.
    def s as Sheet init newSheet("S");
    $s = setStyle($s, "C4", withBackground(style(), "FFF2CC"));
    testing.assertEqual($s.rowCount, 4);
    testing.assertEqual($s.colCount, 3);
    testing.assertEqual(cellCount($s), 0);
}

func testAStyleIsIndependentOfItsValue() {
    def s as Sheet init newSheet("S");
    $s = setStyle($s, "A1", withBold(style(), true));
    $s = setCell($s, "A1", text("after"));
    testing.assertTrue(styleAt($s, "A1").bold);
    testing.assertEqual(asString(cell($s, "A1")), "after");
    $s = clearCell($s, "A1");
    testing.assertTrue(styleAt($s, "A1").bold);
}

func failOnStylingOffTheGrid() {
    setStyleAt(newSheet("S"), Ref{row: MAX_ROW + 1, col: 0}, withBold(style(), true));
}

func testSetStyleRefusesWhatIsOffTheGrid() {
    testing.assertThrows("failOnStylingOffTheGrid", ERROR_KIND);
}

func testStyleAtRefReadsByZeroBasedRowAndColumn() {
    # B7 is row 6, column 1: the same cell styleAt reaches by name.
    def s as Sheet init newSheet("S");
    $s = setStyle($s, "B7", withBold(style(), true));
    testing.assertTrue(styleAtRef($s, ref(6, 1)).bold);
    testing.assertTrue(isPlain(styleAtRef($s, ref(6, 2))));
    testing.assertTrue(isPlain(styleAtRef($s, ref(5, 1))));
}

func testStyleAtRefReadsADanglingIndexAsTheDefault() {
    def s as Sheet init newSheet("S");
    $s.styleRuns[0] = [StyleRun{first: 0, last: 0, index: 99}];
    testing.assertTrue(isPlain(styleAtRef($s, ref(0, 0))));
}

func failOnTooManySheetCells() {
    checkSheetCells("Big", MAX_SHEET_CELLS + 1);
}

func testCheckSheetCellsRaisesKindLimitPastTheCap() {
    checkSheetCells("Big", MAX_SHEET_CELLS);
    testing.assertThrows("failOnTooManySheetCells", "limit");
}

func testAColumnWidthIsSetReadAndCleared() {
    def s as Sheet init sheetOf("S", [[text("a"), text("b")]]);
    testing.assertEqual(columnWidth($s, "B"), 0.0);
    $s = setColumnWidth($s, "b", 24.5);
    testing.assertEqual(columnWidth($s, "B"), 24.5);
    $s = setColumnWidth($s, "B", 0.0);
    testing.assertEqual(columnWidth($s, "B"), 0.0);
    testing.assertEqual(len($s.layout.columnWidths), 0);
}

func testAColumnWidthOutsideTheRangeIsRefused() {
    testing.assertThrows("widthTooLarge", ERROR_KIND);
    testing.assertThrows("widthNegative", ERROR_KIND);
    testing.assertThrows("widthOfABadColumn", ERROR_KIND);
}

func widthTooLarge() {
    setColumnWidth(newSheet("S"), "A", 256.0);
}

func widthNegative() {
    setColumnWidth(newSheet("S"), "A", -1.0);
}

func widthOfABadColumn() {
    setColumnWidth(newSheet("S"), "A1", 10.0);
}

func testFreezePanesSetsAndClearsTheCounts() {
    def s as Sheet init freezePanes(newSheet("S"), 1, 2);
    testing.assertEqual($s.layout.frozenRows, 1);
    testing.assertEqual($s.layout.frozenColumns, 2);
    $s = freezePanes($s, 0, 0);
    testing.assertEqual($s.layout, plainLayout());
    testing.assertThrows("freezeNegative", ERROR_KIND);
}

func freezeNegative() {
    freezePanes(newSheet("S"), -1, 0);
}

func testEditingASheetKeepsItsLayout() {
    def s as Sheet init freezePanes(setColumnWidth(newSheet("S"), "C", 12.0), 1, 0);
    $s = setCell($s, "A1", text("x"));
    $s = setStyle($s, "A1", withBold(style(), true));
    $s = setAreaStyle($s, "A1:B2", withBold(style(), true));
    $s = setRow($s, 2, [number(1.0)]);
    testing.assertEqual(columnWidth($s, "C"), 12.0);
    testing.assertEqual($s.layout.frozenRows, 1);
}

func testACellIsStoredInItsRowNotByItsA1Name() {
    def s as Sheet init sheetOf("S", [[text("a"), Value.Empty, text("c")]]);
    testing.assertEqual(len($s.cellRows), 1);
    testing.assertEqual($s.cellRows[0].cols, [0, 2]);
    testing.assertEqual(cellCount($s), 2);
}

func testCellsSetOutOfOrderReadBackInColumnOrder() {
    def s as Sheet init newSheet("S");
    $s = setCell($s, "C1", text("c"));
    $s = setCell($s, "A1", text("a"));
    $s = setCell($s, "B1", text("b"));
    $s = setCell($s, "A1", text("again"));
    testing.assertEqual($s.cellRows[0].cols, [0, 1, 2]);
    testing.assertEqual(firstRowText($s), ["again", "b", "c"]);
    $s = clearCell($s, "B1");
    testing.assertEqual($s.cellRows[0].cols, [0, 2]);
    $s = clearCell($s, "A1");
    $s = clearCell($s, "C1");
    testing.assertEqual(len($s.cellRows), 0);
    testing.assertEqual(cellCount($s), 0);
}

/**
 * The first row of a sheet as text.
 *
 * @param s {Sheet} the sheet
 * @return {list of string} the row's values
 */
func firstRowText(s as Sheet) {
    def out as list of string init [];
    for (def v in row($s, 0)) {
        $out[] = asString($v);
    }
    return $out;
}

func testSheetFromKeepsTheLastOfTwoCellsAtOnePlace() {
    # A damaged file can name a cell twice; the later one wins, as it did
    # when the cells were a map.
    def s as Sheet init sheetFrom(
        "S",
        [
            Placed{at: ref(0, 2), value: text("first")},
            Placed{at: ref(0, 0), value: text("left")},
            Placed{at: ref(0, 2), value: text("second")}
        ]);
    testing.assertEqual(asString(cell($s, "C1")), "second");
    testing.assertEqual(asString(cell($s, "A1")), "left");
    testing.assertEqual(cellCount($s), 2);
}

func testSetRowKeepsTheCellsRightOfIt() {
    def s as Sheet init sheetOf("S", [[text("a"), text("b"), text("c"), text("d")]]);
    $s = setRow($s, 0, [text("x"), Value.Empty]);
    testing.assertEqual($s.cellRows[0].cols, [0, 2, 3]);
    testing.assertEqual(asString(cell($s, "A1")), "x");
    testing.assertTrue(isEmpty(cell($s, "B1")));
    testing.assertEqual(asString(cell($s, "D1")), "d");
}

func testAStyledAreaIsOneRunPerColumn() {
    # Its cost follows the width: a thousand rows are one run, not a
    # thousand entries.
    def s as Sheet init newSheet("S");
    $s = setAreaStyle($s, "A1:C1000", withBold(style(), true));
    testing.assertEqual(len($s.styleRuns), 3);
    testing.assertEqual(len($s.styleRuns[1]), 1);
    testing.assertEqual(styledCount($s), 3000);
}

func testRestylingTheMiddleOfARunSplitsIt() {
    def bold as Style init withBold(style(), true);
    def s as Sheet init newSheet("S");
    $s = setAreaStyle($s, "A1:A10", $bold);
    $s = setStyle($s, "A5", withItalic(style(), true));
    testing.assertEqual(len($s.styleRuns[0]), 3);
    testing.assertTrue(styleAt($s, "A4").bold);
    testing.assertTrue(styleAt($s, "A5").italic);
    testing.assertTrue(styleAt($s, "A6").bold);
    testing.assertTrue(isPlain(styleAt($s, "A11")));
    # Giving it back the run's style joins the three again.
    $s = setStyle($s, "A5", $bold);
    testing.assertEqual(len($s.styleRuns[0]), 1);
    testing.assertEqual($s.styleRuns[0][0].first, 0);
    testing.assertEqual($s.styleRuns[0][0].last, 9);
}

func testClearingTheEndsOfARunTrimsIt() {
    def s as Sheet init newSheet("S");
    $s = setAreaStyle($s, "B2:B9", withBold(style(), true));
    $s = setAreaStyle($s, "B1:B3", style());
    $s = setAreaStyle($s, "B8:B20", style());
    testing.assertEqual(len($s.styleRuns[1]), 1);
    testing.assertEqual($s.styleRuns[1][0].first, 3);
    testing.assertEqual($s.styleRuns[1][0].last, 6);
    testing.assertEqual(styledCount($s), 4);
}

func testRunsWithSplicesEveryOverlap() {
    def runs as list of StyleRun init [
        StyleRun{first: 0, last: 2, index: 1},
        StyleRun{first: 4, last: 6, index: 2},
        StyleRun{first: 8, last: 9, index: 1}
    ];
    def got as list of StyleRun init runsWith($runs, 2, 8, 3);
    testing.assertEqual(len($got), 3);
    testing.assertEqual([$got[0].first, $got[0].last, $got[0].index], [0, 1, 1]);
    testing.assertEqual([$got[1].first, $got[1].last, $got[1].index], [2, 8, 3]);
    testing.assertEqual([$got[2].first, $got[2].last, $got[2].index], [9, 9, 1]);
    testing.assertEqual(runIndexAt($got, 5), 3);
    testing.assertEqual(runIndexAt($got, 10), 0);
    # Past every run, and before every run.
    testing.assertEqual(len(runsWith($runs, 20, 21, 1)), 4);
    testing.assertEqual(runsWith($runs, 0, 0, 2)[0].index, 2);
}

func testAWorkbookHasATotalOfCellsAndText() {
    def none as WorkbookLoad init WorkbookLoad{cells: 0, styled: 0, text: 0};
    def s as Sheet init setStyle(
        sheetOf("S", [[text("abc"), formula("A1&1", "abc1"), integer(4)]]),
        "D1",
        withBold(style(), true));
    testing.assertEqual(loadWith($none, $s), WorkbookLoad{cells: 3, styled: 1, text: 11});
    for (def full in [
        WorkbookLoad{cells: MAX_WORKBOOK_CELLS - 2, styled: 0, text: 0},
        WorkbookLoad{cells: 0, styled: MAX_WORKBOOK_CELLS, text: 0},
        WorkbookLoad{cells: 0, styled: 0, text: MAX_WORKBOOK_TEXT - 10}
    ]) {
        def kind as string init "";
        try {
            loadWith($full, $s);
        } catch (e) {
            $kind = $e.kind;
        }
        testing.assertEqual($kind, "limit");
    }
}

/**
 * A sheet whose two cells sit at opposite corners of the grid.
 *
 * @return {Sheet} the sheet
 */
func farApart() {
    return setCell(setCell(newSheet("Far"), "A1", integer(1)), "XFD1048576", text("end"));
}

func denseRows() {
    rows(farApart());
}

func denseValuesIn() {
    valuesIn(farApart(), "A1:XFD1048576");
}

func denseCsv() {
    writeCsv(addSheet(newWorkbook(), farApart()), "");
}

func denseSafeCsv() {
    writeCsvSafe(addSheet(newWorkbook(), farApart()), "");
}

func denseHtml() {
    # Below the row cap, over the cell cap.
    toHtml(setCell(setCell(newSheet("Far"), "A60000", integer(1)), "XFD1", integer(2)));
}

func styledGrid() {
    writeXlsx(addSheet(
        newWorkbook(),
        setAreaStyle(newSheet("Far"), "A1:XFD1048576", withBold(style(), true))));
}

func testARectangleIsBoundedBeforeItIsBuilt() {
    testing.assertThrows("denseRows", "limit");
    testing.assertThrows("denseValuesIn", "limit");
    testing.assertThrows("denseCsv", "limit");
    testing.assertThrows("denseSafeCsv", "limit");
    testing.assertThrows("denseHtml", "limit");
    testing.assertThrows("styledGrid", "limit");
}

func testCellsFarApartAreWrittenSparsely() {
    def wb as Workbook init addSheet(newWorkbook(), farApart());
    for (def kind in [Format.Xlsx, Format.Ods, Format.Gnumeric]) {
        def raw as bytes init writeFormat($wb, $kind);
        testing.assertTrue(len($raw) < 4096);
        def back as Sheet init readFormat($raw, $kind).sheets[0];
        testing.assertEqual(cellCount($back), 2);
        testing.assertEqual(cell($back, "A1"), integer(1));
        testing.assertEqual(cell($back, "XFD1048576"), text("end"));
    }
}

func testSheetLinesHoldCellsAndStyledBlanks() {
    def bold as Style init withBold(style(), true);
    def s as Sheet init setCell(setCell(newSheet("S"), "B2", integer(1)), "D9", integer(2));
    $s = setAreaStyle($s, "C2:C4", $bold);
    $s = setAreaStyle($s, "A3:A3", withItalic(style(), true));
    $s = setStyle($s, "D9", $bold);
    def seen as list of list of int init [];
    for (def line in sheetLines($s)) {
        for (def i in 0..len($line.cols)) {
            def filled as int init 1;
            if (isEmpty($line.values[$i])) {
                $filled = 0;
            }
            $seen[] = [$line.row, $line.cols[$i], $filled, $line.styles[$i]];
        }
    }
    testing.assertEqual(
        $seen,
        [[1, 1, 1, 0], [1, 2, 0, 1], [2, 0, 0, 2], [2, 2, 0, 1], [3, 2, 0, 1], [8, 3, 1, 1]]);
}

func testMergingLateCellsAndRunsLetsTheLastWin() {
    def line as CellRow init CellRow{cols: [1, 4], values: [integer(1), integer(4)]};
    def late as CellRow init CellRow{
        cols: [3, 0, 4, 3],
        values: [integer(9), integer(0), integer(44), integer(3)]
    };
    testing.assertEqual(
        mergedRow($line, $late),
        CellRow{cols: [0, 1, 3, 4], values: [integer(0), integer(1), integer(3), integer(44)]});
    def runs as list of StyleRun init [
        StyleRun{first: 2, last: 6, index: 1},
        StyleRun{first: 9, last: 9, index: 2}
    ];
    def marks as list of StyleRun init [];
    def expected as list of StyleRun init $runs;
    for (def r in [4, 0, 8, 6, 11, 4, 1]) {
        def index as int init 1 + $r % 3;
        $marks[] = StyleRun{first: $r, last: $r, index: $index};
        $expected = runsWith($expected, $r, $r, $index);
    }
    testing.assertEqual(mergedRuns($runs, $marks), $expected);
}

func addTheSameNameInAnotherCase() {
    addSheet(workbookWith("Data"), newSheet("DATA"));
}

func renameToAnotherCaseOfATakenName() {
    renameSheet(addSheet(workbookWith("Data"), newSheet("B")), "B", "data");
}

func writeNamesEqualIgnoringCase() {
    writeOds(Workbook{sheets: [newSheet("Data"), newSheet("DATA")], date1904: false});
}

func testSheetNamesAreComparedIgnoringCase() {
    testing.assertThrows("addTheSameNameInAnotherCase", ERROR_KIND);
    testing.assertThrows("renameToAnotherCaseOfATakenName", ERROR_KIND);
    testing.assertThrows("writeNamesEqualIgnoringCase", ERROR_KIND);
    # A sheet's own name in another case is free.
    testing.assertEqual(sheetNames(renameSheet(workbookWith("Data"), "Data", "DATA")), ["DATA"]);
}
