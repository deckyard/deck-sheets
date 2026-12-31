# SPDX-License-Identifier: LGPL-3.0-only
# SPDX-FileCopyrightText: Copyright (C) 2026 mplx <mplx@jennifer-lang.dev>
# pragma-jennifer-version: >=0.31.0

# sheets - translating formulas between the A1 and OpenFormula dialects.
# Spliced into sheets.j via include - not a standalone module.

# The model stores every formula in **A1** - `B3*C2`, `SUM(A1:A5)`, the
# spelling a user types and XLSX stores. ODS stores OpenFormula instead:
# references are bracketed and dot-qualified (`[.B3]`), and arguments are
# separated by semicolons (`SUM([.A1:.A5])`).
#
# Writing an A1 formula into an ODS file unchanged produces a document
# LibreOffice reads as a broken expression, and writing OpenFormula into XLSX
# does the same to Excel, so every conversion translates.

/** What one piece of a formula is. */
def enum Piece {
    Ref{body as string},
    Str{body as string},
    Sep,
    Other{body as string}
};

/**
 * Translate a formula from OpenFormula to A1.
 *
 * @param source {string} the formula, with no leading `=`
 * @return {string} the A1 spelling
 * @example
 *   toA1Formula("[.B3]*[.C2]");         # "B3*C2"
 *   toA1Formula("SUM([.A1:.A5])");      # "SUM(A1:A5)"
 */
export func toA1Formula(source as string) as string {
    def out as list of string init [];
    def pieces as list of Piece init tokenizeOpenFormula(strings.chars($source));
    for (def piece in $pieces) {
        def part as Piece init $piece;
        match ($part) {
            when Ref(r) { $out[] = $r.body; }
            when Str(s) { $out[] = "\"" + $s.body + "\""; }
            when Sep { $out[] = ","; }
            when Other(o) { $out[] = $o.body; }
        }
    }
    return strings.join($out, "");
}

/**
 * Translate a formula from A1 to OpenFormula.
 *
 * @param source {string} the formula, with no leading `=`
 * @return {string} the OpenFormula spelling
 * @example
 *   toOpenFormula("B3*C2");        # "[.B3]*[.C2]"
 *   toOpenFormula("SUM(A1:A5)");   # "SUM([.A1:.A5])"
 */
export func toOpenFormula(source as string) as string {
    def out as list of string init [];
    def pieces as list of Piece init tokenizeA1(strings.chars($source));
    for (def piece in $pieces) {
        def part as Piece init $piece;
        match ($part) {
            when Ref(r) { $out[] = bracketReference($r.body); }
            when Str(s) { $out[] = "\"" + $s.body + "\""; }
            when Sep { $out[] = ";"; }
            when Other(o) { $out[] = $o.body; }
        }
    }
    return strings.join($out, "");
}

/**
 * Split an OpenFormula expression into references, strings and everything else.
 *
 * A tokeniser rather than a search and replace, because a `;` or a `[` inside
 * a string literal is literal text. `SUM([.A1];"a;b")` has one separator, not
 * two.
 *
 * Works over a list of characters rather than the string itself.
 * `strings.substring($s, $i, $i + 1)` is rune-indexed, so reading the i-th
 * character walks i runes and a per-character loop is quadratic: 64 000
 * characters measured 4 878 ms that way against 41 ms over a character list.
 *
 * @param chars {list of string} the formula, one character per entry
 * @return {list of Piece} the pieces, in order
 */
func tokenizeOpenFormula(chars as list of string) {
    def out as list of Piece init [];
    def plain as list of string init [];
    def inArray as bool init false;
    def i as int init 0;
    while ($i < len($chars)) {
        def ch as string init $chars[$i];
        if ($ch == '{' or $ch == '}') {
            $inArray = $ch == '{';
        } elseif ($ch == "|" and $inArray) {
            # An inline array's rows are separated by `|` here, by `;` in A1.
            $ch = ";";
            $plain[] = $ch;
            $i = $i + 1;
            continue;
        }
        if ($ch != "\"" and $ch != "[" and $ch != ";") {
            $plain[] = $ch;
            $i = $i + 1;
            continue;
        }
        # The accumulated text is appended into the local list here rather than
        # through a helper taking the list: handing a growing list to a
        # function copies it every call. See emit.j for the same lesson.
        if (len($plain) > 0) {
            $out[] = Piece.Other{body: strings.join($plain, "")};
            $plain = [];
        }
        if ($ch == "\"") {
            def closed as int init closingQuoteAt($chars, $i);
            $out[] = Piece.Str{body: unquoteBody($chars, $i, $closed)};
            $i = $closed + 1;
        } elseif ($ch == "[") {
            def end as int init charIndexFrom($chars, "]", $i);
            if ($end < 0) {
                # Unclosed: take the rest of the text as the reference body
                # rather than dropping its last character.
                $end = len($chars);
            }
            $out[] = Piece.Ref{body: unbracketReference(joinChars($chars, $i + 1, $end))};
            $i = $end + 1;
        } else {
            $out[] = Piece.Sep;
            $i = $i + 1;
        }
    }
    if (len($plain) > 0) {
        $out[] = Piece.Other{body: strings.join($plain, "")};
    }
    return $out;
}

/**
 * Split an A1 expression into references, strings and everything else.
 *
 * A reference is recognised by shape: letters then digits, at a position
 * where a name could not be a function call. `SUM(A1:A5)` has one reference
 * pair; `LOG10(A1)` has one reference and a function whose name ends in
 * digits, which is the case a naive scan gets wrong.
 *
 * @param chars {list of string} the formula, one character per entry
 * @return {list of Piece} the pieces, in order
 */
func tokenizeA1(chars as list of string) {
    def out as list of Piece init [];
    def plain as list of string init [];
    def inArray as bool init false;
    def hasColon as bool init charIndexFrom($chars, ":", 0) >= 0;
    def ends as list of int init qualifierEnds($chars);
    def i as int init 0;
    while ($i < len($chars)) {
        def ch as string init $chars[$i];
        def span as int init 0;
        if ($ch == '{' or $ch == '}') {
            $inArray = $ch == '{';
        } elseif ($ch == ";" and $inArray) {
            $ch = "|";
        }
        if ($ch != "\"" and $ch != ",") {
            $span = referenceSpan($chars, $i, $ends);
            if ($span == 0 and $hasColon) {
                $span = wholeRangeSpanAt($chars, $i, $ends);
            }
            if ($span == 0) {
                $plain[] = $ch;
                $i = $i + 1;
                continue;
            }
        }
        if (len($plain) > 0) {
            $out[] = Piece.Other{body: strings.join($plain, "")};
            $plain = [];
        }
        if ($span > 0) {
            $out[] = Piece.Ref{body: joinChars($chars, $i, $i + $span)};
            $i = $i + $span;
        } elseif ($ch == "\"") {
            def closed as int init closingQuoteAt($chars, $i);
            $out[] = Piece.Str{body: unquoteBody($chars, $i, $closed)};
            $i = $closed + 1;
        } else {
            $out[] = Piece.Sep;
            $i = $i + 1;
        }
    }
    if (len($plain) > 0) {
        $out[] = Piece.Other{body: strings.join($plain, "")};
    }
    return $out;
}

/**
 * A run of characters back as a string.
 *
 * @param chars {list of string} the characters
 * @param from {int} the first index, inclusive
 * @param to2 {int} the last index, exclusive
 * @return {string} the run
 */
func joinChars(chars as list of string, from as int, to2 as int) {
    def stop as int init $to2;
    if ($stop > len($chars)) {
        $stop = len($chars);
    }
    if ($from >= $stop) {
        return "";
    }
    return strings.join($chars[$from..$stop], "");
}

/**
 * The index of a character at or after a position.
 *
 * @param chars {list of string} the characters
 * @param needle {string} the character to find
 * @param from {int} the index to start at
 * @return {int} the index, or `-1` when it is not there
 */
func charIndexFrom(chars as list of string, needle as string, from as int) {
    def i as int init $from;
    while ($i < len($chars)) {
        if ($chars[$i] == $needle) {
            return $i;
        }
        $i = $i + 1;
    }
    return -1;
}

/**
 * Where the string literal starting at a quote closes.
 *
 * A doubled quote is an escaped quote and does not close the literal, which
 * both dialects spell the same way.
 *
 * @param chars {list of string} the characters
 * @param open {int} the index of the opening quote
 * @return {int} the index of the closing quote, or one past the end when the
 *   literal is unterminated
 */
func closingQuoteAt(chars as list of string, open as int) {
    def i as int init $open + 1;
    while ($i < len($chars)) {
        if ($chars[$i] == "\"") {
            if ($i + 1 < len($chars) and $chars[$i + 1] == "\"") {
                $i = $i + 2;
                continue;
            }
            return $i;
        }
        $i = $i + 1;
    }
    # Unterminated: report one past the end so the body runs to the end of the
    # text rather than losing its last character.
    return len($chars);
}

/**
 * The body of a string literal, without its quotes.
 *
 * @param chars {list of string} the characters
 * @param open {int} the index of the opening quote
 * @param close {int} the index of the closing quote
 * @return {string} the body as written, doubled quotes intact
 */
func unquoteBody(chars as list of string, open as int, close as int) {
    return joinChars($chars, $open + 1, $close);
}

/**
 * How many characters of an A1 reference start at a position, if any.
 *
 * A reference is an optional sheet qualifier, `$`-decorated letters, then
 * `$`-decorated digits, not followed by a `(` (which would make it a function
 * name).
 *
 * @param chars {list of string} the characters
 * @param at {int} the index to test
 * @return {int} the reference's length, or 0 when there is none here
 */
func referenceSpanAt(chars as list of string, at as int) {
    return referenceSpan($chars, $at, []);
}

/**
 * `referenceSpanAt` with the quoted sheet names already looked up.
 *
 * @param chars {list of string} the characters
 * @param at {int} the index to test
 * @param ends {list of int} what `qualifierEnds` gives, or `[]` to scan
 * @return {int} the reference's length, or 0 when there is none here
 */
func referenceSpan(chars as list of string, at as int, ends as list of int) {
    if ($at > 0 and isNameByte($chars[$at - 1])) {
        # Mid-identifier: this is part of a name that started earlier.
        return 0;
    }
    def first as int init cellPartSpan($chars, $at, $ends);
    if ($first == 0) {
        return 0;
    }
    def end as int init $at + $first;
    # A range is one reference, not two: "A1:A5" has to come out as
    # "[.A1:.A5]", and tokenising it as two references would produce
    # "[.A1]:[.A5]", which neither application reads as a range.
    if ($end < len($chars) and $chars[$end] == ":") {
        def second as int init cellPartSpan($chars, $end + 1, $ends);
        if ($second > 0 and not followedByName($chars, $end + 1 + $second)) {
            return $end + 1 + $second - $at;
        }
    }
    if (followedByName($chars, $end)) {
        return 0;
    }
    return $first;
}

/**
 * How many characters a whole-column or whole-row range spans, if one starts here.
 *
 * `A:C`, `$A:$C` or `1:3`, optionally sheet-qualified. The evaluator does not
 * know these; the translator has to, because OpenFormula brackets them too.
 *
 * @param chars {list of string} the characters
 * @param at {int} the index to test
 * @param ends {list of int} what `qualifierEnds` gives, or `[]` to scan
 * @return {int} the range's length, or 0 when there is none here
 */
func wholeRangeSpanAt(chars as list of string, at as int, ends as list of int) {
    if ($at > 0 and
        (isNameByte($chars[$at - 1]) or $chars[$at - 1] == ":" or
        $chars[$at - 1] == "$")) {
        return 0;
    }
    def from as int init sheetQualifierEnd($chars, $at, $ends);
    def columns as int init axisSpan($chars, $from, true);
    def rows as int init axisSpan($chars, $from, false);
    def first as int init math.max($columns, $rows);
    def colon as int init $from + $first;
    if ($first == 0 or $colon >= len($chars) or $chars[$colon] != ":") {
        return 0;
    }
    def second as int init axisSpan($chars, $colon + 1, $columns > 0);
    def end as int init $colon + 1 + $second;
    if ($second == 0 or followedByName($chars, $end) or
        ($end < len($chars) and ($chars[$end] == "!" or $chars[$end] == "$"))) {
        return 0;
    }
    return $end - $at;
}

/**
 * How many characters a column name or a row number spans, with its `$`.
 *
 * @param chars {list of string} the characters
 * @param at {int} the index to test
 * @param letters {bool} true for a column name, false for a row number
 * @return {int} the length, or 0 when neither a name nor a number starts here
 */
func axisSpan(chars as list of string, at as int, letters as bool) {
    def i as int init $at;
    if ($i < len($chars) and $chars[$i] == "$") {
        $i = $i + 1;
    }
    def from as int init $i;
    while ($i < len($chars) and
        (($letters and isLetter($chars[$i])) or (not $letters and isDigit($chars[$i])))) {
        $i = $i + 1;
    }
    if ($i == $from or ($letters and $i - $from > MAX_COLUMN_LETTERS)) {
        return 0;
    }
    return $i - $at;
}

/**
 * Whether the position begins a `(` or continues a name.
 *
 * Both mean what preceded it was not a cell reference: `LOG10(` is a call,
 * and `A1B` is part of a longer name.
 *
 * @param chars {list of string} the characters
 * @param at {int} the index just past a candidate reference
 * @return {bool} whether the candidate is disqualified
 */
func followedByName(chars as list of string, at as int) {
    if ($at >= len($chars)) {
        return false;
    }
    return $chars[$at] == "(" or isNameByte($chars[$at]);
}

/**
 * How many characters one half of a reference occupies, if any.
 *
 * Optionally a sheet qualifier, then `$`-decorated letters (at most three,
 * since no column name is longer), then `$`-decorated digits. No trailing
 * check: the caller decides whether a `(` or a name byte after it disqualifies
 * the match, because that differs between a single reference and a range half.
 *
 * @param chars {list of string} the characters
 * @param at {int} the index to test
 * @param ends {list of int} what `qualifierEnds` gives, or `[]` to scan
 * @return {int} the length, or 0 when no reference half starts here
 */
func cellPartSpan(chars as list of string, at as int, ends as list of int) {
    def i as int init $at;
    def sheetEnd as int init sheetQualifierEnd($chars, $at, $ends);
    if ($sheetEnd > $at) {
        $i = $sheetEnd;
    }
    if ($i < len($chars) and $chars[$i] == "$") {
        $i = $i + 1;
    }
    def letters as int init 0;
    while ($i < len($chars) and isLetter($chars[$i])) {
        $letters = $letters + 1;
        $i = $i + 1;
    }
    if ($letters == 0 or $letters > 3) {
        return 0;
    }
    if ($i < len($chars) and $chars[$i] == "$") {
        $i = $i + 1;
    }
    def digits as int init 0;
    while ($i < len($chars) and isDigit($chars[$i])) {
        $digits = $digits + 1;
        $i = $i + 1;
    }
    if ($digits == 0) {
        return 0;
    }
    return $i - $at;
}

/**
 * Where a sheet qualifier ending in `!` stops, if one starts here.
 *
 * Scanned forward over the name rather than searched to the end of the
 * formula, so the cost is the name's length and not the document's.
 *
 * @param chars {list of string} the characters
 * @param at {int} the index to test
 * @param ends {list of int} what `qualifierEnds` gives, or `[]` to scan
 * @return {int} the index just past the `!`, or `at` when there is no qualifier
 */
func sheetQualifierEnd(chars as list of string, at as int, ends as list of int) {
    if ($at < len($chars) and $chars[$at] == "'") {
        if (len($ends) > 0) {
            return $ends[$at];
        }
        return quotedQualifierEnd($chars, $at);
    }
    def i as int init $at;
    while ($i < len($chars)) {
        if ($chars[$i] == "!") {
            if ($i == $at) {
                return $at;
            }
            return $i + 1;
        }
        if (not isNameByte($chars[$i])) {
            return $at;
        }
        $i = $i + 1;
    }
    return $at;
}

/**
 * Where a quoted sheet qualifier ends, given its opening quote.
 *
 * @param chars {list of string} the characters
 * @param at {int} the index of the opening quote
 * @return {int} the index just past the `!`, or `at` when this is not a
 *   qualifier after all
 */
func quotedQualifierEnd(chars as list of string, at as int) {
    def closing as int init $at + 1;
    while ($closing < len($chars)) {
        if ($chars[$closing] != "'") {
            $closing = $closing + 1;
            continue;
        }
        if ($closing + 1 < len($chars) and $chars[$closing + 1] == "'") {
            $closing = $closing + 2;
            continue;
        }
        if ($closing + 1 < len($chars) and $chars[$closing + 1] == "!") {
            return $closing + 2;
        }
        return $at;
    }
    return $at;
}

/**
 * `quotedQualifierEnd` for every quote of a formula, in one pass.
 *
 * From the last quote to the first: a doubled quote continues the name, so
 * its answer is the one already known for the second of the two.
 *
 * @param chars {list of string} the characters
 * @return {list of int} per index what `quotedQualifierEnd` gives there, `[]`
 *   when the formula holds no quote
 */
func qualifierEnds(chars as list of string) {
    if (charIndexFrom($chars, "'", 0) < 0) {
        return [];
    }
    def ends as list of int init [];
    for (def i in 0..len($chars)) {
        $ends[] = $i;
    }
    def next as int init -1;
    for (def back in 1..(len($chars) + 1)) {
        def i as int init len($chars) - $back;
        if ($chars[$i] != "'") {
            continue;
        }
        if ($next >= 0 and $next + 1 < len($chars)) {
            if ($chars[$next + 1] == "!") {
                $ends[$i] = $next + 2;
            } elseif ($chars[$next + 1] == "'" and $ends[$next + 1] > $next + 1) {
                $ends[$i] = $ends[$next + 1];
            }
        }
        $next = $i;
    }
    return $ends;
}

/**
 * Whether a character can appear inside an unquoted name.
 *
 * @param ch {string} a single character
 * @return {bool} whether it is a letter of any script, a digit, an underscore
 *   or a dot
 */
func isNameByte(ch as string) {
    return isLetter($ch) or isDigit($ch) or $ch == "_" or $ch == "." or $ch > "~";
}

/**
 * Whether a character is an ASCII letter.
 *
 * @param ch {string} a single character
 * @return {bool} whether it is a letter
 */
func isLetter(ch as string) {
    return ($ch >= "A" and $ch <= "Z") or ($ch >= "a" and $ch <= "z");
}

/**
 * Whether a character is an ASCII digit.
 *
 * @param ch {string} a single character
 * @return {bool} whether it is a digit
 */
func isDigit(ch as string) {
    return $ch != "" and strings.indexOf("0123456789", $ch) >= 0;
}

/**
 * Wrap an A1 reference or range in OpenFormula brackets.
 *
 * `B3` becomes `[.B3]`, `A1:A5` becomes `[.A1:.A5]`, and a sheet qualifier
 * moves inside the bracket and loses its `!`: `Sheet2!B3` becomes `[Sheet2.B3]`.
 *
 * @param body {string} the A1 reference or range
 * @return {string} the bracketed form
 * @example
 *   bracketReference("B3");          # "[.B3]"
 *   bracketReference("Sheet2!B3");   # "[Sheet2.B3]"
 */
func bracketReference(body as string) {
    def colon as int init rangeColonAt($body);
    if ($colon < 0) {
        return "[" + qualifyPart($body) + "]";
    }
    def left as string init $body[..$colon];
    def right as string init $body[$colon + 1..len($body)];
    return "[" + qualifyPart($left) + ":" + qualifyPart($right) + "]";
}

/**
 * The index of the colon separating a range's halves, if there is one.
 *
 * A colon inside a quoted sheet name does not separate anything.
 *
 * @param body {string} the A1 reference or range
 * @return {int} the colon's index, or `-1` when this is a single reference
 */
func rangeColonAt(body as string) {
    def inQuote as bool init false;
    def chars as list of string init strings.chars($body);
    for (def i in 0..len($chars)) {
        def ch as string init $chars[$i];
        if ($ch == "'") {
            $inQuote = not $inQuote;
        } elseif ($ch == ":" and not $inQuote) {
            return $i;
        }
    }
    return -1;
}

/**
 * One half of a bracketed reference: a dot, with any sheet name before it.
 *
 * @param part {string} an A1 reference, possibly sheet-qualified
 * @return {string} the OpenFormula inner form, such as `.B3` or `Sheet2.B3`
 */
func qualifyPart(part as string) {
    def halves as list of string init splitSheetRef($part);
    if ($halves[0] == "") {
        return "." + $halves[1];
    }
    if (needsOpenFormulaQuotes($halves[0])) {
        return "'" + strings.replace($halves[0], "'", "''") + "'." + $halves[1];
    }
    return $halves[0] + "." + $halves[1];
}

/**
 * Whether a sheet name has to be quoted inside an OpenFormula bracket.
 *
 * @param sheetName {string} the sheet name
 * @return {bool} whether it needs quoting
 */
func needsOpenFormulaQuotes(sheetName as string) {
    if ($sheetName == "") {
        return false;
    }
    for (def ch in strings.chars($sheetName)) {
        if (not isLetter($ch) and not isDigit($ch) and $ch != "_") {
            return true;
        }
    }
    return isDigit($sheetName[..1]);
}

/**
 * Unwrap the inside of an OpenFormula bracket into A1.
 *
 * `.B3` becomes `B3`, `.A1:.A5` becomes `A1:A5`, `Sheet2.B3` becomes
 * `Sheet2!B3`, and `'Second Sheet'.B3` becomes `'Second Sheet'!B3`. The `$`
 * of an absolute sheet (`$Sheet2.B3`) is dropped: A1 has no spelling for it.
 *
 * @param inner {string} what stood between `[` and `]`
 * @return {string} the A1 spelling
 * @example
 *   unbracketReference(".B3");        # "B3"
 *   unbracketReference("Sheet2.B3");  # "Sheet2!B3"
 */
func unbracketReference(inner as string) {
    def colon as int init rangeColonAt($inner);
    if ($colon < 0) {
        return unqualifyPart($inner);
    }
    def left as string init unqualifyPart($inner[..$colon]);
    def right as string init unqualifyPart($inner[$colon + 1..len($inner)]);
    return $left + ":" + dropSheet($right);
}

/**
 * One half of a bracketed reference, as A1.
 *
 * @param part {string} the inner form, such as `.B3` or `Sheet2.B3`
 * @return {string} the A1 spelling
 */
func unqualifyPart(part as string) {
    if (strings.startsWith($part, "#REF!")) {
        # A deleted sheet: `[#REF!.A1]` is the error, not a sheet by that name.
        return "#REF!";
    }
    if (strings.startsWith($part, "$") and strings.contains($part, ".")) {
        $part = $part[1..len($part)];
    }
    if (strings.startsWith($part, ".")) {
        return $part[1..len($part)];
    }
    if (strings.startsWith($part, "'")) {
        def closing as int init closingSheetQuoteAt($part);
        if ($closing > 0 and $closing + 1 < len($part) and
            $part[$closing + 1..$closing + 2] == ".") {
            return $part[..$closing + 1] + "!" +
                $part[$closing + 2..len($part)];
        }
        return $part;
    }
    def dot as int init strings.indexOf($part, ".");
    if ($dot < 0) {
        return $part;
    }
    if (needsSheetQuotes($part[..$dot])) {
        return "'" + $part[..$dot] + "'!" + $part[$dot + 1..len($part)];
    }
    return $part[..$dot] + "!" +
        $part[$dot + 1..len($part)];
}

/**
 * The closing quote of a quoted sheet name at the start of a reference.
 *
 * @param part {string} the reference
 * @return {int} the closing quote's index, or `-1` when there is none
 */
func closingSheetQuoteAt(part as string) {
    def i as int init 1;
    while ($i < len($part)) {
        if ($part[$i..$i + 1] == "'") {
            if ($i + 1 < len($part) and $part[$i + 1..$i + 2] == "'") {
                $i = $i + 2;
                continue;
            }
            return $i;
        }
        $i = $i + 1;
    }
    return -1;
}

/**
 * Strip a sheet qualifier from the far half of a range.
 *
 * A1 writes a range's sheet once (`Sheet2!A1:A5`), where OpenFormula repeats
 * it on both halves (`[Sheet2.A1:Sheet2.A5]`), so the second one comes off.
 *
 * @param part {string} the A1 spelling of a range's far half
 * @return {string} the half with no sheet qualifier
 */
func dropSheet(part as string) {
    def halves as list of string init splitSheetRef($part);
    return $halves[1];
}

# --- one expression stored for many cells -----------------------------------

/**
 * The most characters the expanded formulas of one sheet may add up to.
 *
 * A follower costs a few bytes in the file and a whole expression in memory,
 * so a small file could ask for gigabytes.
 */
export def const MAX_SHARED_TEXT as int init 67108864;

/**
 * One end of a reference, taken apart so it can be moved.
 *
 * @field sheet {string} the qualifier with its `!`, or `""`
 * @field col {int} the zero-based column, `-1` for a whole-row range
 * @field colFixed {bool} whether the column carries a `$`
 * @field row {int} the zero-based row, `-1` for a whole-column range
 * @field rowFixed {bool} whether the row carries a `$`
 */
def struct RefEnd {
    sheet as string,
    col as int,
    colFixed as bool,
    row as int,
    rowFixed as bool
};

/**
 * One piece of a shared expression: text, or a reference.
 *
 * @field literal {string} the text, when `ends` is empty
 * @field ends {list of RefEnd} a reference's one or two ends
 */
def struct SharedPiece {
    literal as string,
    ends as list of RefEnd
};

/**
 * An expression other cells use, and the cell it was written for.
 *
 * @field at {Ref} the cell that holds the text
 * @field pieces {list of SharedPiece} the expression, taken apart
 */
def struct SharedFormula {
    at as Ref,
    pieces as list of SharedPiece
};

/**
 * Take an expression apart once, for {@link sharedSourceAt}.
 *
 * @param at {Ref} the cell the expression was written for
 * @param source {string} the expression in A1, with no leading `=`
 * @return {SharedFormula} the expression
 */
func sharedFormulaOf(at as Ref, source as string) {
    def pieces as list of SharedPiece init [];
    for (def one in tokenizeA1(strings.chars($source))) {
        def piece as Piece init $one;
        match ($piece) {
            when Ref(r) {
                def ends as list of RefEnd init [];
                def colon as int init rangeColonAt($r.body);
                if ($colon < 0) {
                    $ends[] = refEndOf($r.body);
                } else {
                    $ends[] = refEndOf($r.body[..$colon]);
                    $ends[] = refEndOf($r.body[$colon + 1..]);
                }
                $pieces[] = SharedPiece{literal: "", ends: $ends};
            }
            when Str(s) { $pieces[] = SharedPiece{literal: "\"" + $s.body + "\"", ends: []}; }
            when Sep { $pieces[] = SharedPiece{literal: ",", ends: []}; }
            when Other(o) {
                # The tokeniser hands an array's row separator over in
                # OpenFormula's spelling.
                $pieces[] = SharedPiece{literal: strings.replace($o.body, "|", ";"), ends: []};
            }
        }
    }
    return SharedFormula{at: $at, pieces: $pieces};
}

/**
 * One end of a reference, from its A1 spelling.
 *
 * @param body {string} such as `$B3`, `Sheet2!A1`, `$C` or `7`
 * @return {RefEnd} the end
 */
func refEndOf(body as string) {
    def bang as int init strings.lastIndexOf($body, "!");
    def m as regex.Match init regex.find("([$]?)([A-Za-z]*)([$]?)([0-9]*)$", $body[$bang + 1..]);
    def col as int init -1;
    def row as int init -1;
    def rowFixed as bool init $m.groups[2] == "$";
    if ($m.groups[1] != "") {
        $col = columnIndex($m.groups[1]);
    } else {
        $rowFixed = $m.groups[0] == "$";
    }
    if ($m.groups[3] != "") {
        $row = convert.toInt($m.groups[3]) - 1;
    }
    return RefEnd{
        sheet: $body[..$bang + 1],
        col: $col,
        colFixed: $m.groups[0] == "$",
        row: $row,
        rowFixed: $rowFixed
    };
}

/**
 * A shared expression as another cell uses it.
 *
 * Relative references move by the distance between the cells, `$` ones stay,
 * and one moved off the grid becomes `#REF!`.
 *
 * @param shared {SharedFormula} the expression
 * @param at {Ref} the cell that uses it
 * @return {string} the expression for that cell
 * @example
 *   sharedSourceAt(sharedFormulaOf(ref(0, 1), "A1*$C$1"), ref(1, 1));   # "A2*$C$1"
 */
func sharedSourceAt(shared as SharedFormula, at as Ref) {
    def down as int init $at.row - $shared.at.row;
    def right as int init $at.col - $shared.at.col;
    def out as list of string init [];
    for (def piece in $shared.pieces) {
        if (len($piece.ends) == 0) {
            $out[] = $piece.literal;
            continue;
        }
        def spelled as list of string init [];
        for (def end in $piece.ends) {
            $spelled[] = movedEnd($end, $down, $right);
        }
        if (lists.contains($spelled, "")) {
            $out[] = "#REF!";
        } else {
            $out[] = strings.join($spelled, ":");
        }
    }
    return strings.join($out, "");
}

/**
 * One end of a reference, moved.
 *
 * @param end {RefEnd} the end
 * @param down {int} how many rows the expression moves
 * @param right {int} how many columns it moves
 * @return {string} its A1 spelling, `""` when it leaves the grid
 */
func movedEnd(end as RefEnd, down as int, right as int) {
    def out as string init $end.sheet;
    if ($end.col >= 0) {
        def col as int init $end.col;
        if ($end.colFixed) {
            $out = $out + "$";
        } else {
            $col = $col + $right;
        }
        if ($col < 0 or $col > MAX_COLUMN) {
            return "";
        }
        $out = $out + columnName($col);
    }
    if ($end.row >= 0) {
        def row as int init $end.row;
        if ($end.rowFixed) {
            $out = $out + "$";
        } else {
            $row = $row + $down;
        }
        if ($row < 0 or $row > MAX_ROW) {
            return "";
        }
        $out = $out + convert.toString($row + 1);
    }
    return $out;
}

/**
 * Refuse a sheet whose shared expressions expand past `MAX_SHARED_TEXT`.
 *
 * @param name {string} the sheet name, for the message
 * @param size {int} the characters so far
 * @throws {Error} kind "limit" past the cap
 */
func checkSharedText(name as string, size as int) {
    if ($size > MAX_SHARED_TEXT) {
        failLimit("the shared formulas of " + quoted($name) + " expand past " +
            convert.toString(MAX_SHARED_TEXT) + " characters");
    }
}
