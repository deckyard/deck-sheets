# SPDX-License-Identifier: LGPL-3.0-only
# SPDX-FileCopyrightText: Copyright (C) 2026 mplx <mplx@jennifer-lang.dev>
# pragma-jennifer-version: >=0.31.0

# sheets - the formula function library.
# Spliced into sheets.j via include - not a standalone module.
#
# About 110 functions (here, ffntext.j and ffnlogic.j), not the several
# hundred an application ships: the aggregates, arithmetic, text, conditionals,
# dates and lookups that appear in files. Any other name yields #NAME?, so an
# exotic file is visibly unsupported rather than quietly mis-evaluated.
#
# Two conventions throughout:
#
#   An aggregate reads a range argument cell by cell, as SUM(A1:A5) means. A
#   function that needs a range as a range (the lookups, COUNTIF) takes the
#   argument tree rather than its value. Where one value is wanted, a range of
#   several cells is #VALUE!, see `takesSingleValues`.
#
#   An error argument propagates, except in the functions whose job is to
#   catch one, such as IFERROR and ISERROR, and in COUNT, which skips it.

/**
 * Apply a function to its arguments.
 *
 * @param name {string} the function name, already upper-cased
 * @param args {list of Expr} the unevaluated arguments
 * @param book {Workbook} the workbook every reference reads from
 * @param scope {Scope} what the call can see
 * @return {Value} the result, or an error value
 */
func applyFunction(name as string, args as list of Expr, book as Workbook, scope as Scope) {
    if (not maps.has(FUNCTION_ARGUMENTS, $name)) {
        return Value.Err{code: ERR_NAME};
    }
    if (len($args) < FUNCTION_ARGUMENTS[$name][0] or len($args) > FUNCTION_ARGUMENTS[$name][1]) {
        return Value.Err{code: ERR_VALUE};
    }
    # The conditionals come first because they must not evaluate every
    # argument: IF has to leave the branch it did not take alone, and IFERROR
    # has to survive an argument that errors.
    match ($name) {
        when "IF" { return fnIf($args, $book, $scope); }
        when "IFERROR" { return fnIfError($args, $book, $scope, false); }
        when "IFNA" { return fnIfError($args, $book, $scope, true); }
        when "AND" { return fnAndOr($args, $book, $scope, true); }
        when "OR" { return fnAndOr($args, $book, $scope, false); }
        when "NOT" { return fnNot($args, $book, $scope); }
        when "XOR" { return fnXor($args, $book, $scope); }
        when "TRUE" { return Value.Bool{flag: true}; }
        when "FALSE" { return Value.Bool{flag: false}; }
        when "ISERROR" { return fnIsError($args, $book, $scope, false); }
        when "ISNA" { return fnIsError($args, $book, $scope, true); }
        when "ISBLANK" { return fnIsBlank($args, $book, $scope); }
        when "ISNUMBER" { return fnIsKind($args, $book, $scope, "number"); }
        when "ISTEXT" { return fnIsKind($args, $book, $scope, "text"); }
        when "ISLOGICAL" { return fnIsKind($args, $book, $scope, "bool"); }
        when "COUNT" { return fnCount($args, $book, $scope, false); }
        when "COUNTA" { return fnCount($args, $book, $scope, true); }
        when "COUNTBLANK" { return fnCountBlank($args, $book, $scope); }
        when "SUMIF" { return fnSumIf($args, $book, $scope); }
        when "COUNTIF" { return fnCountIf($args, $book, $scope); }
        when "VLOOKUP" { return fnVlookup($args, $book, $scope); }
        when "HLOOKUP" { return fnHlookup($args, $book, $scope); }
        when "INDEX" { return fnIndex($args, $book, $scope); }
        when "MATCH" { return fnMatch($args, $book, $scope); }
        when "ROW" { return fnRowCol($args, $book, $scope, true); }
        when "COLUMN" { return fnRowCol($args, $book, $scope, false); }
        when "ROWS" { return fnSpanSize($args, $book, $scope, true); }
        when "COLUMNS" { return fnSpanSize($args, $book, $scope, false); }
        when "NA" { return Value.Err{code: ERR_NA}; }
        else { return applyValueFunction($name, $args, $book, $scope); }
    }
}

/** No limit on a function's arguments, past what a formula can hold. */
def const MANY_ARGUMENTS as int init MAX_FORMULA_TOKENS;

/**
 * Every function this deck knows, with the least and the most arguments it
 * takes.
 *
 * The counts are the applications'. Where they differ, or where they read a
 * call without an argument, the wider reading is taken.
 */
def const FUNCTION_ARGUMENTS as map of string to list of int init {
    "ABS": [1, 1],
    "ACOS": [1, 1],
    "AND": [1, MANY_ARGUMENTS],
    "ASIN": [1, 1],
    "ATAN": [1, 1],
    "ATAN2": [2, 2],
    "AVERAGE": [0, MANY_ARGUMENTS],
    "CEILING": [1, 2],
    "CHAR": [1, 1],
    "CODE": [1, 1],
    "COLUMN": [0, 1],
    "COLUMNS": [1, 1],
    "CONCAT": [0, MANY_ARGUMENTS],
    "CONCATENATE": [0, MANY_ARGUMENTS],
    "COS": [1, 1],
    "COUNT": [0, MANY_ARGUMENTS],
    "COUNTA": [0, MANY_ARGUMENTS],
    "COUNTBLANK": [1, 1],
    "COUNTIF": [2, 2],
    "DATE": [3, 3],
    "DATEVALUE": [1, 1],
    "DAY": [1, 1],
    "DAYS": [2, 2],
    "DEGREES": [1, 1],
    "EDATE": [2, 2],
    "EVEN": [1, 1],
    "EXACT": [2, 2],
    "EXP": [1, 1],
    "FACT": [1, 1],
    "FALSE": [0, 0],
    "FIND": [2, 3],
    "FLOOR": [1, 2],
    "GCD": [1, MANY_ARGUMENTS],
    "HLOOKUP": [3, 4],
    "HOUR": [1, 1],
    "IF": [2, 3],
    "IFERROR": [2, 2],
    "IFNA": [2, 2],
    "INDEX": [2, 3],
    "INT": [1, 1],
    "ISBLANK": [1, 1],
    "ISERROR": [1, 1],
    "ISLOGICAL": [1, 1],
    "ISNA": [1, 1],
    "ISNUMBER": [1, 1],
    "ISTEXT": [1, 1],
    "LCM": [1, MANY_ARGUMENTS],
    "LEFT": [1, 2],
    "LEN": [1, 1],
    "LN": [1, 1],
    "LOG": [1, 2],
    "LOG10": [1, 1],
    "LOWER": [1, 1],
    "MATCH": [2, 3],
    "MAX": [0, MANY_ARGUMENTS],
    "MEDIAN": [0, MANY_ARGUMENTS],
    "MID": [3, 3],
    "MIN": [0, MANY_ARGUMENTS],
    "MINUTE": [1, 1],
    "MOD": [2, 2],
    "MONTH": [1, 1],
    "N": [1, 1],
    "NA": [0, 0],
    "NOT": [1, 1],
    "NOW": [0, 0],
    "ODD": [1, 1],
    "OR": [1, MANY_ARGUMENTS],
    "PI": [0, 0],
    "POWER": [2, 2],
    "PRODUCT": [0, MANY_ARGUMENTS],
    "PROPER": [1, 1],
    "QUOTIENT": [2, 2],
    "RADIANS": [1, 1],
    "REPLACE": [4, 4],
    "REPT": [2, 2],
    "RIGHT": [1, 2],
    "ROUND": [1, 2],
    "ROUNDDOWN": [1, 2],
    "ROUNDUP": [1, 2],
    "ROW": [0, 1],
    "ROWS": [1, 1],
    "SEARCH": [2, 3],
    "SECOND": [1, 1],
    "SIGN": [1, 1],
    "SIN": [1, 1],
    "SQRT": [1, 1],
    "SQRTPI": [1, 1],
    "STDEV": [0, MANY_ARGUMENTS],
    "STDEVP": [0, MANY_ARGUMENTS],
    "SUBSTITUTE": [3, 4],
    "SUM": [0, MANY_ARGUMENTS],
    "SUMIF": [2, 3],
    "SUMSQ": [0, MANY_ARGUMENTS],
    "T": [1, 1],
    "TAN": [1, 1],
    "TEXT": [2, 2],
    "TODAY": [0, 0],
    "TRIM": [1, 1],
    "TRUE": [0, 0],
    "TRUNC": [1, 2],
    "UPPER": [1, 1],
    "VALUE": [1, 1],
    "VAR": [0, MANY_ARGUMENTS],
    "VARP": [0, MANY_ARGUMENTS],
    "VLOOKUP": [3, 4],
    "WEEKDAY": [1, 2],
    "XOR": [1, MANY_ARGUMENTS],
    "YEAR": [1, 1]
};

/**
 * The functions that take each argument as one value, so a range is `#VALUE!`.
 *
 * The others read a range cell by cell, or take it as a range.
 *
 * @param name {string} the function name
 * @return {bool} whether a range of several cells is refused
 */
func takesSingleValues(name as string) {
    match ($name) {
        when "GCD", "LCM", "CONCATENATE", "CONCAT", "T", "N" { return false; }
        else { return true; }
    }
}

/**
 * Apply a function whose arguments are all just values.
 *
 * Split out because the dispatch above has to stay lazy, and one `match` of
 * ninety arms exceeds what the linter allows in a block.
 *
 * @param name {string} the function name
 * @param args {list of Expr} the unevaluated arguments
 * @param book {Workbook} the workbook every reference reads from
 * @param scope {Scope} what the call can see
 * @return {Value} the result, or an error value
 */
func applyValueFunction(name as string, args as list of Expr, book as Workbook, scope as Scope) {
    if (isAggregateName($name)) {
        return applyAggregate($name, $args, $book, $scope);
    }
    def flat as list of Value init [];
    if (takesSingleValues($name)) {
        for (def arg in $args) {
            $flat[] = evalExpr($arg, $book, $scope);
        }
    } else {
        $flat = flattenArgs($args, $book, $scope);
    }
    for (def v in $flat) {
        if (isErrorValue($v)) {
            return $v;
        }
    }
    def single as Value init applyUnaryFunction($name, $flat);
    if (not isUnknownName($single)) {
        return $single;
    }
    def text as Value init applyTextFunction($name, $flat);
    if (not isUnknownName($text)) {
        return $text;
    }
    return applyDateFunction($name, $flat);
}

/**
 * Whether a result means "no such function".
 *
 * The dispatch is a chain of families, and each hands on what it does not
 * recognise. `#NAME?` is the sentinel, which is also the right answer if the
 * chain runs out.
 *
 * @param v {Value} a family's answer
 * @return {bool} whether the family declined the name
 */
func isUnknownName(v as Value) {
    match ($v) {
        when Err(e) { return $e.code == ERR_NAME; }
        else { return false; }
    }
}

/**
 * Every argument's value, with ranges flattened to their cells.
 *
 * @param args {list of Expr} the unevaluated arguments
 * @param book {Workbook} the workbook every reference reads from
 * @param scope {Scope} what the call can see
 * @return {list of Value} the values
 */
func flattenArgs(args as list of Expr, book as Workbook, scope as Scope) {
    def out as list of Value init [];
    for (def arg in $args) {
        for (def v in flattenOne($arg, $book, $scope)) {
            $out[] = $v;
        }
    }
    return $out;
}

/**
 * One argument's values: a range's cells, or the single value.
 *
 * @param arg {Expr} the unevaluated argument
 * @param book {Workbook} the workbook every reference reads from
 * @param scope {Scope} what the call can see
 * @return {list of Value} the values
 */
func flattenOne(arg as Expr, book as Workbook, scope as Scope) {
    match ($arg) {
        when Span(sp) { return spanValues($sp.body, $book, $scope); }
        else {
            def out as list of Value init [];
            $out[] = evalExpr($arg, $book, $scope);
            return $out;
        }
    }
}

/**
 * Whether a value read from a cell counts in an aggregate.
 *
 * Text and booleans do not, even text that reads as a number: a column of
 * numbers stored as text sums to 0, as in the applications.
 *
 * @param v {Value} the cell's value
 * @return {bool} whether it is a number or a date
 */
func isCellNumber(v as Value) {
    match ($v) {
        when Number(n) { return true; }
        when Stamp(s) { return true; }
        else { return false; }
    }
}

/**
 * Whether an argument is read from cells rather than written in the call.
 *
 * @param arg {Expr} the unevaluated argument
 * @return {bool} whether it is a reference or a range
 */
func isReferenceExpr(arg as Expr) {
    match ($arg) {
        when Span(sp) { return true; }
        when Cell(c) { return true; }
        else { return false; }
    }
}

/**
 * Whether a function aggregates every number among its arguments.
 *
 * @param name {string} the function name
 * @return {bool} whether `aggregateOf` knows it
 */
func isAggregateName(name as string) {
    match ($name) {
        when "SUM", "PRODUCT", "AVERAGE", "MIN", "MAX", "MEDIAN", "STDEV", "STDEVP", "VAR",
             "VARP", "SUMSQ" { return true; }
        else { return false; }
    }
}

/**
 * Apply an aggregate over every argument.
 *
 * From a cell only a number counts, see `isCellNumber`. A value written in the
 * call is converted, and skipped when it has no numeric reading.
 *
 * @param name {string} the function name
 * @param args {list of Expr} the unevaluated arguments
 * @param book {Workbook} the workbook every reference reads from
 * @param scope {Scope} what the call can see
 * @return {Value} the result, or the first error among the arguments
 */
func applyAggregate(name as string, args as list of Expr, book as Workbook, scope as Scope) {
    def numbers as list of float init [];
    for (def arg in $args) {
        def fromCells as bool init isReferenceExpr($arg);
        for (def v in flattenOne($arg, $book, $scope)) {
            if (isErrorValue($v)) {
                return $v;
            }
            if (isEmpty($v) or ($fromCells and not isCellNumber($v))) {
                continue;
            }
            try {
                $numbers[] = asNumber($v);
            } catch (e) {
                continue;
            }
        }
    }
    try {
        return aggregateOf($name, $numbers);
    } catch (e) {
        # Jennifer raises on a float overflow, which would abort a whole
        # recalculation; the spreadsheet's answer is a value.
        return Value.Err{code: ERR_NUM};
    }
}

/**
 * Work out an aggregate.
 *
 * @param name {string} the function name
 * @param numbers {list of float} the numbers among the arguments
 * @return {Value} the result, or `#NAME?` when this family declines
 * @throws {Error} kind "runtime" when a total overflows a float
 */
func aggregateOf(name as string, numbers as list of float) {
    match ($name) {
        when "SUM" { return numberResult(totalOf($numbers)); }
        when "PRODUCT" { return numberResult(productOf($numbers)); }
        when "AVERAGE" { return meanOf($numbers); }
        when "MIN" { return extremeOf($numbers, true); }
        when "MAX" { return extremeOf($numbers, false); }
        when "MEDIAN" { return statOf($numbers, "median"); }
        when "STDEV" { return statOf($numbers, "sampleStddev"); }
        when "STDEVP" { return statOf($numbers, "stddev"); }
        when "VAR" { return statOf($numbers, "sampleVariance"); }
        when "VARP" { return statOf($numbers, "variance"); }
        when "SUMSQ" { return numberResult(sumOfSquares($numbers)); }
        else { return Value.Err{code: ERR_NAME}; }
    }
}

/**
 * The total of a list of numbers.
 *
 * @param numbers {list of float} the numbers
 * @return {float} the total
 */
func totalOf(numbers as list of float) {
    def out as float init 0.0;
    for (def n in $numbers) {
        $out = $out + $n;
    }
    return $out;
}

/**
 * The product of a list of numbers.
 *
 * @param numbers {list of float} the numbers
 * @return {float} the product, 0 for an empty list
 */
func productOf(numbers as list of float) {
    if (len($numbers) == 0) {
        return 0.0;
    }
    def out as float init 1.0;
    for (def n in $numbers) {
        $out = $out * $n;
    }
    return $out;
}

/**
 * The sum of squares of a list of numbers.
 *
 * @param numbers {list of float} the numbers
 * @return {float} the sum
 */
func sumOfSquares(numbers as list of float) {
    def out as float init 0.0;
    for (def n in $numbers) {
        $out = $out + $n * $n;
    }
    return $out;
}

/**
 * The mean, or `#DIV/0!` when there is nothing to average.
 *
 * @param numbers {list of float} the numbers
 * @return {Value} the result
 */
func meanOf(numbers as list of float) {
    if (len($numbers) == 0) {
        return Value.Err{code: ERR_DIV0};
    }
    return numberResult(totalOf($numbers) / convert.toFloat(len($numbers)));
}

/**
 * The smallest or largest of a list.
 *
 * Zero for an empty list, which is what a spreadsheet returns for `MIN()` of
 * nothing rather than an error.
 *
 * @param numbers {list of float} the numbers
 * @param wantLeast {bool} whether to take the smallest
 * @return {Value} the result
 */
func extremeOf(numbers as list of float, wantLeast as bool) {
    if (len($numbers) == 0) {
        return Value.Number{amount: 0.0};
    }
    def best as float init $numbers[0];
    for (def n in $numbers) {
        if ($wantLeast and $n < $best) {
            $best = $n;
        }
        if (not $wantLeast and $n > $best) {
            $best = $n;
        }
    }
    return Value.Number{amount: $best};
}

/**
 * A statistic from the `stats` library, with its errors turned into values.
 *
 * `stats` raises on a degenerate input (an empty list, a zero variance) where
 * a spreadsheet yields an error value, so every call is wrapped.
 *
 * @param numbers {list of float} the numbers
 * @param which {string} the statistic's name
 * @return {Value} the result, or an error value
 */
func statOf(numbers as list of float, which as string) {
    if (len($numbers) == 0) {
        return Value.Err{code: ERR_DIV0};
    }
    def out as float init 0.0;
    def ok as bool init true;
    try {
        $out = statValue($numbers, $which);
    } catch (e) {
        $ok = false;
    }
    if (not $ok) {
        return Value.Err{code: ERR_DIV0};
    }
    return numberResult($out);
}

/**
 * One named statistic over a list.
 *
 * @param numbers {list of float} the numbers
 * @param which {string} the statistic's name
 * @return {float} the value
 * @throws {Error} kind "sheets" when the input is degenerate for that statistic
 */
func statValue(numbers as list of float, which as string) {
    match ($which) {
        when "median" { return stats.median($numbers); }
        when "stddev" { return stats.stddev($numbers); }
        when "sampleStddev" { return stats.sampleStddev($numbers); }
        when "variance" { return stats.variance($numbers); }
        when "sampleVariance" { return stats.sampleVariance($numbers); }
        else { return 0.0; }
    }
}

/**
 * A number as a value.
 *
 * @param amount {float} the result
 * @return {Value} the number
 */
func numberResult(amount as float) {
    return Value.Number{amount: $amount};
}

/**
 * Apply a one-argument numeric function.
 *
 * @param name {string} the function name
 * @param flat {list of Value} the flattened arguments
 * @return {Value} the result, or `#NAME?` when this family declines
 */
func applyUnaryFunction(name as string, flat as list of Value) {
    if (not isUnaryName($name)) {
        return Value.Err{code: ERR_NAME};
    }
    # PI is in this family for dispatch but takes no argument, so the arity
    # check below would refuse it.
    if ($name == "PI") {
        return Value.Number{amount: math.PI};
    }
    if (len($flat) == 0) {
        return Value.Err{code: ERR_VALUE};
    }
    def a as float init 0.0;
    def ok as bool init true;
    try {
        $a = asNumber($flat[0]);
    } catch (e) {
        $ok = false;
    }
    if (not $ok) {
        return Value.Err{code: ERR_VALUE};
    }
    if (not numbersFrom($flat, 1)) {
        return Value.Err{code: ERR_VALUE};
    }
    if ($name == "GCD" or $name == "LCM") {
        return foldedDivisor($name, $flat);
    }
    def b as float init 0.0;
    if (len($flat) > 1) {
        $b = asNumber($flat[1]);
    }
    return unaryResult($name, $a, $b, len($flat));
}

/**
 * GCD or LCM over any number of arguments.
 *
 * @param name {string} `"GCD"` or `"LCM"`
 * @param flat {list of Value} the arguments, all of them numbers
 * @return {Value} the result, or `#NUM!` when it is too large
 */
func foldedDivisor(name as string, flat as list of Value) {
    try {
        def out as int init math.floor(asNumber($flat[0]));
        for (def v in $flat) {
            def next as int init math.floor(asNumber($v));
            if ($name == "GCD") {
                $out = math.gcd($out, $next);
            } else {
                $out = math.lcm($out, $next);
            }
        }
        return numberResult(convert.toFloat($out));
    } catch (e) {
        return Value.Err{code: ERR_NUM};
    }
}

/**
 * Whether a call would divide by zero.
 *
 * @param name {string} the function name
 * @param a {float} the first argument
 * @param b {float} the second argument
 * @param count {int} how many arguments the call had
 * @return {bool} whether the second argument is a zero divisor
 */
func dividesByZero(name as string, a as float, b as float, count as int) {
    if ($count < 2 or $b != 0.0) {
        return false;
    }
    return $name == "MOD" or $name == "QUOTIENT" or ($name == "FLOOR" and $a != 0.0);
}

/**
 * Whether a name is a one-argument numeric function.
 *
 * @param name {string} the function name
 * @return {bool} whether this family handles it
 */
func isUnaryName(name as string) {
    return stringIndex(UNARY_NAMES, $name) >= 0;
}

/**
 * The one-argument numeric functions this deck knows.
 *
 * A list rather than a `match`, because the dispatch has to answer "is this
 * mine?" before it evaluates anything.
 */
def const UNARY_NAMES as list of string init [
    "ABS",
    "SQRT",
    "INT",
    "TRUNC",
    "ROUND",
    "ROUNDUP",
    "ROUNDDOWN",
    "CEILING",
    "FLOOR",
    "SIGN",
    "EXP",
    "LN",
    "LOG10",
    "LOG",
    "POWER",
    "MOD",
    "PI",
    "SIN",
    "COS",
    "TAN",
    "ASIN",
    "ACOS",
    "ATAN",
    "ATAN2",
    "DEGREES",
    "RADIANS",
    "FACT",
    "GCD",
    "LCM",
    "QUOTIENT",
    "SQRTPI",
    "EVEN",
    "ODD"
];

/**
 * Work out a one-argument numeric function.
 *
 * @param name {string} the function name
 * @param a {float} the first argument
 * @param b {float} the second, zero when there was none
 * @param count {int} how many arguments there were
 * @return {Value} the result, or an error value
 */
func unaryResult(name as string, a as float, b as float, count as int) {
    # A zero divisor is `#DIV/0!`, not the `#NUM!` every other domain error
    # maps to, and both reference applications agree. Checked here because
    # the catch below cannot tell the two apart.
    if (dividesByZero($name, $a, $b, $count)) {
        return Value.Err{code: ERR_DIV0};
    }
    def out as float init 0.0;
    def ok as bool init true;
    try {
        $out = unaryMath($name, $a, $b, $count);
    } catch (e) {
        $ok = false;
    }
    if (not $ok) {
        # `math` raises where a spreadsheet yields a value: the square root of
        # a negative, a logarithm of zero, a factorial of a fraction.
        return Value.Err{code: ERR_NUM};
    }
    return numberResult($out);
}

/**
 * The arithmetic behind a one-argument numeric function.
 *
 * @param name {string} the function name
 * @param a {float} the first argument
 * @param b {float} the second
 * @param count {int} how many arguments there were
 * @return {float} the result
 * @throws {Error} kind "sheets" when the argument is outside the function's domain
 */
func unaryMath(name as string, a as float, b as float, count as int) {
    match ($name) {
        when "ABS" { return math.abs($a); }
        when "SQRT" { return math.sqrt($a); }
        when "INT" { return wholeBelow($a); }
        when "TRUNC" { return roundedAt($a, $b, ROUND_TOWARD); }
        when "SIGN" { return convert.toFloat(math.sign($a)); }
        when "EXP" { return math.exp($a); }
        when "LN" { return math.ln($a); }
        when "LOG10" { return math.log10($a); }
        when "PI" { return math.PI; }
        when "SIN" { return math.sin($a); }
        when "COS" { return math.cos($a); }
        when "TAN" { return math.tan($a); }
        when "ASIN" { return math.asin($a); }
        when "ACOS" { return math.acos($a); }
        when "ATAN" { return math.atan($a); }
        when "ATAN2" { return math.atan2($b, $a); }
        when "DEGREES" { return $a * 180.0 / math.PI; }
        when "RADIANS" { return $a * math.PI / 180.0; }
        when "FACT" { return factorialOf($a); }
        when "SQRTPI" { return math.sqrt($a * math.PI); }
        else { return unaryMathMore($name, $a, $b, $count); }
    }
}

/**
 * The rest of the one-argument numeric functions.
 *
 * Split only because a `match` of thirty arms nests past what the linter
 * allows.
 *
 * @param name {string} the function name
 * @param a {float} the first argument
 * @param b {float} the second
 * @param count {int} how many arguments there were
 * @return {float} the result
 * @throws {Error} kind "sheets" when the argument is outside the function's domain
 */
func unaryMathMore(name as string, a as float, b as float, count as int) {
    match ($name) {
        when "ROUND" { return roundedAt($a, $b, ROUND_HALF); }
        when "ROUNDUP" { return roundedAt($a, $b, ROUND_AWAY); }
        when "ROUNDDOWN" { return roundedAt($a, $b, ROUND_TOWARD); }
        when "CEILING" { return steppedUp($a, $b, $count); }
        when "FLOOR" { return steppedDown($a, $b, $count); }
        when "LOG" { return logBase($a, $b, $count); }
        when "POWER" { return math.pow($a, $b); }
        when "MOD" { return modulo($a, $b); }
        when "QUOTIENT" { return convert.toFloat(math.trunc($a / $b)); }
        when "EVEN" { return toEven($a); }
        when "ODD" { return toOdd($a); }
        else { return 0.0; }
    }
}

/**
 * Round at a number of decimal places.
 *
 * On the number's 15 significant digits, as the applications do: `1.005` is
 * less than its spelling in binary, and rounding the double gives `1` where
 * `1.01` is meant.
 *
 * @param a {float} the number
 * @param places {float} how many places to keep, negative for tens
 * @param mode {string} one of the `ROUND_` constants
 * @return {float} the result
 * @throws {Error} kind "runtime" when the result is past the range of a float
 */
func roundedAt(a as float, places as float, mode as string) {
    def size as float init math.abs($a);
    def digits as Decimal init decimalOf($size);
    def kept as int init truncated($places);
    def leading as int init $digits.exponent + len(convert.toString($digits.units));
    if ($leading + $kept >= SIGNIFICANT_DIGITS) {
        # The place is past the digits, where the double itself is as good.
        if ($kept != 0) {
            return $a;
        }
        return wholeDouble($a, $mode);
    }
    def out as float init decimalValue(placedDecimal($digits, $kept, $mode));
    if ($a < 0.0) {
        return -$out;
    }
    return $out;
}

/** From here on a double has no fraction. */
def const WHOLE_DOUBLES as float init 9007199254740992.0;

/**
 * A number without its fraction, rounded as a double.
 *
 * @param a {float} the number
 * @param mode {string} one of the `ROUND_` constants
 * @return {float} the result
 */
func wholeDouble(a as float, mode as string) {
    if (math.abs($a) >= WHOLE_DOUBLES) {
        return $a;
    }
    if ($mode == ROUND_HALF) {
        return convert.toFloat(math.round($a));
    }
    def whole as float init convert.toFloat(math.trunc($a));
    if ($mode == ROUND_AWAY and $whole != $a) {
        if ($a < 0.0) {
            return $whole - 1.0;
        }
        return $whole + 1.0;
    }
    return $whole;
}

/**
 * The largest whole number not above a number.
 *
 * @param a {float} the number
 * @return {float} the result
 */
func wholeBelow(a as float) {
    if ($a < 0.0) {
        return roundedAt($a, 0.0, ROUND_AWAY);
    }
    return roundedAt($a, 0.0, ROUND_TOWARD);
}

/**
 * The smallest whole number not below a number.
 *
 * @param a {float} the number
 * @return {float} the result
 */
func wholeAbove(a as float) {
    return -wholeBelow(-$a);
}

/**
 * The factorial of a number without its fraction.
 *
 * @param a {float} the number
 * @return {float} the factorial, exact up to 22!
 * @throws {Error} kind "sheets" when the number is negative or above 170,
 *   whose factorial is the last a float holds
 */
func factorialOf(a as float) {
    if ($a < 0.0 or $a >= 171.0) {
        fail("FACT has no answer for " + convert.toString($a));
    }
    def out as float init 1.0;
    for (def i in 1..(math.floor($a) + 1)) {
        $out = $out * convert.toFloat($i);
    }
    return $out;
}

/**
 * Refuse a positive number with a negative multiple, as the applications do.
 *
 * @param a {float} the number
 * @param step {float} the multiple
 * @throws {Error} kind "sheets" for that pair of signs
 */
func checkStepSign(a as float, step as float) {
    if ($a > 0.0 and $step < 0.0) {
        fail("a positive number has no negative multiple to round to");
    }
}

/**
 * Round up to a multiple.
 *
 * @param a {float} the number
 * @param step {float} the multiple
 * @param count {int} how many arguments there were
 * @return {float} the result
 * @throws {Error} kind "sheets" when a positive number has a negative multiple
 */
func steppedUp(a as float, step as float, count as int) {
    if ($count < 2) {
        return wholeAbove($a);
    }
    if ($step == 0.0) {
        return 0.0;
    }
    checkStepSign($a, $step);
    return tidied(wholeAbove($a / $step) * $step);
}

/**
 * Round down to a multiple.
 *
 * @param a {float} the number
 * @param step {float} the multiple
 * @param count {int} how many arguments there were
 * @return {float} the result
 * @throws {Error} kind "sheets" when a positive number has a negative multiple
 */
func steppedDown(a as float, step as float, count as int) {
    if ($count < 2) {
        return wholeBelow($a);
    }
    if ($step == 0.0) {
        # reached for 0 only: `unaryMath` answers #DIV/0! for the rest
        return 0.0;
    }
    checkStepSign($a, $step);
    return tidied(wholeBelow($a / $step) * $step);
}

/**
 * A logarithm in a chosen base, defaulting to ten.
 *
 * @param a {float} the number
 * @param base {float} the base
 * @param count {int} how many arguments there were
 * @return {float} the result
 * @throws {Error} kind "sheets" when the base is 0, negative or 1; the math
 *   library's own error when the number is outside the domain
 */
func logBase(a as float, base as float, count as int) {
    if ($count < 2) {
        return math.log10($a);
    }
    # A base of 0 or 1 has no logarithm. `math.log` answered 0 for base 0
    # rather than raising, so the domain is checked here; both reference
    # applications report #NUM!.
    if ($base <= 0.0 or $base == 1.0) {
        fail("LOG has no logarithm in base " + convert.toString($base));
    }
    return math.log($a, $base);
}

/**
 * The remainder, with the sign of the divisor as a spreadsheet gives it.
 *
 * @param a {float} the dividend
 * @param b {float} the divisor
 * @return {float} the remainder
 * @throws {Error} the interpreter's division error when the divisor is zero
 */
func modulo(a as float, b as float) {
    if ($b == 0.0) {
        # Raised rather than returned so the caller reports #DIV/0! through
        # the same path as every other domain error.
        return $a / $b;
    }
    def whole as float init convert.toFloat(math.floor($a / $b));
    return $a - $whole * $b;
}

/**
 * The next even number away from zero.
 *
 * @param a {float} the number
 * @return {float} the result
 */
func toEven(a as float) {
    def stepped as float init roundedAt($a / 2.0, 0.0, ROUND_AWAY);
    return $stepped * 2.0;
}

/**
 * The next odd number away from zero.
 *
 * @param a {float} the number
 * @return {float} the result
 */
func toOdd(a as float) {
    def rounded as float init toEven($a);
    if ($a >= 0.0) {
        if ($rounded - 1.0 >= $a) {
            return $rounded - 1.0;
        }
        return $rounded + 1.0;
    }
    if ($rounded + 1.0 <= $a) {
        return $rounded + 1.0;
    }
    return $rounded - 1.0;
}
