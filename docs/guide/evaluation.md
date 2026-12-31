# Evaluating formulas

`evaluate` computes one expression and returns a `Value`. `recalculate`
recomputes every formula cell on a sheet and writes the results into their
caches.

```jennifer
def answer as sheet.Value init sheet.evaluate($wb, "Sheet1", "SUM(A1:A10)*1.2");
io.printf("%s\n", sheet.asString($answer));

def done as sheet.Recalculated init sheet.recalculate($wb, "Sheet1");
io.printf("%d formulas, %d of them errors\n", $done.evaluated, $done.failed);
$wb = sheet.putSheet($wb, $done.sheet);
```

The sheet name says what an unqualified reference such as `A1` means; a
qualified one (`'Other Sheet'!A1`) reads that sheet, its name compared ignoring
case. A leading `=` is
accepted. Cached results in referenced cells are not trusted: a cell holding
`=A1*2` is followed to `A1`.

`recalculate` writes back only the named sheet; formulas on other sheets are
read through. A formula that does not parse caches `#NAME?` and counts as
failed instead of refusing the sheet.

## Errors are values

A formula that cannot be computed yields an error value, as in a spreadsheet:

```jennifer
sheet.evaluate($wb, "S", "1/0");                        # Value.Err{code: "#DIV/0!"}
sheet.evaluate($wb, "S", "NOSUCH(1)");                  # Value.Err{code: "#NAME?"}
sheet.asString(sheet.evaluate($wb, "S", "1/0"));        # "#DIV/0!"
sheet.isErrorValue(sheet.evaluate($wb, "S", "1/0"));    # true
```

An error operand makes the whole expression that error (`1/0+1` is
`#DIV/0!`); `IFERROR` and `IFNA` catch one.

`evaluate` throws only when the caller is at fault: with `kind: "sheets"` for
a sheet the workbook lacks or an expression that does not parse, with
`kind: "limit"` for one past `MAX_FORMULA_DEPTH` or `MAX_FORMULA_TOKENS`.

## Spreadsheet semantics

Each of these was checked against LibreOffice™ and Gnumeric™, and
`tools/formula-oracle.sh` re-checks them.

| Expression | Answer | Why |
|---|---|---|
| `2^3^2` | 64 | `^` is **left**-associative |
| `-2^2` | 4 | unary minus binds tighter than `^` |
| `"beta"="BETA"` | TRUE | `=` on text ignores case; `EXACT` does not |
| `D1>A1` | TRUE | across types, number < text < boolean, so any text beats any number |
| `E1=0` and `E1=""` | both TRUE | a blank cell takes the type of what it is compared with |
| `MOD(-7,3)` | 2 | the sign follows the divisor |
| `COUNT(A1:E1)` | numbers only | a boolean in a cell is not counted; one written in the call is |
| `SUM(A1:E1)` | numbers only | text and booleans in cells are skipped, `"5"` too; `SUM("5",TRUE)` is 6. The same for the other aggregates and `SUMIF` |
| `MATCH(5,A1:A9)` | the last value up to 5 | a blank cell is never a match, in `VLOOKUP` and `HLOOKUP` neither |
| `COUNTIF(r,"a*")` | texts beginning with a | `*`, `?` and `~` work in an equality criterion, in `SEARCH`, and in an exact lookup; not in `FIND` |
| `ROUND(1.005,2)` | 1.01 | rounding works on 15 significant decimal digits, not on the double |
| `0.1+0.2&""` | 0.3 | a number becomes text with 15 significant digits |
| `CEILING(2.5,-2)` | `#NUM!` | a positive number has no negative multiple; `CEILING(-2.5,2)` is -2 |
| `SQRT(4,9)`, `POWER(2)` | `#VALUE!` | the number of arguments is checked |
| `COUNTIF(r,">1")` | numbers only | an ordering criterion never matches text or blanks |
| `0^-1` | `#NUM!` | though `1/0` is `#DIV/0!` |
| `VLOOKUP(x,A3:E3,1,FALSE)` | often `#N/A` | it searches the first **column**, one cell of a single row |

## Cycles, chains and limits

A formula that depends on itself, directly or through other cells, yields
`#REF!`:

```jennifer
# A1 is =A1+1, A2 is =A3, A3 is =A2
sheet.asString(sheet.evaluate($wb, "C", "A1"));    # "#REF!"
```

Chain length is not limited by recursion. Dependencies are resolved first, by
an iterative walk, then the formula is evaluated, so a thousand-row running
total (`B3` is `B2+A3`, `B4` is `B3+A4`, ...) computes correctly. Each cell is
computed once, so a column where every cell refers to the one above twice is
linear, not 2^n.

A result past the range of a float is `#NUM!`.

| Limit | Value | Bounds | Past it |
|---|---|---|---|
| `MAX_FORMULA_DEPTH` | 64 | bracket nesting and runs of prefix operators such as `----1` (Excel™'s own nesting limit) | throws |
| `MAX_FORMULA_TOKENS` | 512 | tokens in one formula; parsing is quadratic in it | throws |
| `MAX_RESOLVED_CELLS` | 500 000 | cells one evaluation resolves | `#NUM!` |
| `MAX_RANGE_CELLS` | 1 000 000 | cells one range covers | `#NUM!` |
| `MAX_FORMULA_CELLS` | 2 000 000 | cells all ranges and references of one formula cover | `#NUM!` |

The first two are checked before the formula is walked, so a long run of
prefix operators throws instead of exhausting the interpreter's stack. They
apply only to evaluation. Reading and writing a file never parses a formula,
so a formula of any size round-trips. The text limits are in
[Reading untrusted files](untrusted.md#evaluating-formulas-from-an-untrusted-file).

## Functions

About 110, besides the arithmetic and comparison operators, `&` and `%`:

- **Aggregates**: `SUM`, `AVERAGE`, `MIN`, `MAX`, `PRODUCT`, `COUNT`,
  `COUNTA`, `COUNTBLANK`, `MEDIAN`, `SUMSQ`, `STDEV`, `STDEVP`, `VAR`, `VARP`
- **Rounding and number theory**: `ROUND`, `ROUNDUP`, `ROUNDDOWN`, `INT`,
  `TRUNC`, `CEILING`, `FLOOR`, `ABS`, `SIGN`, `SQRT`, `MOD`, `POWER`,
  `QUOTIENT`, `GCD`, `LCM`, `EVEN`, `ODD`, `FACT` (up to 170)
- **Transcendental**: `EXP`, `LN`, `LOG`, `LOG10`, `PI`, `SQRTPI`, `SIN`,
  `COS`, `TAN`, `ASIN`, `ACOS`, `ATAN`, `ATAN2`, `DEGREES`, `RADIANS`
- **Text**: `LEN`, `UPPER`, `LOWER`, `PROPER`, `TRIM`, `LEFT`, `RIGHT`, `MID`,
  `FIND`, `SEARCH`, `SUBSTITUTE`, `REPLACE`, `REPT`, `TEXT`, `VALUE`, `EXACT`,
  `CHAR`, `CODE`, `T`, `N`, `CONCATENATE`, `CONCAT`
- **Logic**: `IF`, `IFERROR`, `IFNA`, `AND`, `OR`, `NOT`, `XOR`, `TRUE`,
  `FALSE`, the `IS` family, `NA`
- **Criteria**: `SUMIF`, `COUNTIF`
- **Lookup**: `VLOOKUP`, `HLOOKUP`, `INDEX`, `MATCH` (match types 0, 1 and
  -1), `ROW`, `COLUMN`, `ROWS`, `COLUMNS`
- **Dates**: `TODAY`, `NOW`, `DATE` (`#NUM!` before 1900 and past 2262-04-11),
  `YEAR`, `MONTH`, `DAY`, `HOUR`, `MINUTE`, `SECOND`, `WEEKDAY`, `DATEVALUE`,
  `DAYS`, `EDATE` (clamps to the end of a shorter month)

`TEXT` uses the same engine as [number formats](formats-applied.md).

`IF`, `IFERROR` and `IFNA` are lazy: the branch not taken is not evaluated, so
`IF(B1=0,0,A1/B1)` is safe.

An unknown function is `#NAME?`, as is a bare name that is not a call:
defined names are not resolved.

Array formulas are not computed. A range where one value is wanted
(`A1:A5*2`, `OR(A1:A5>4)`, `SQRT(A1:A5)`) is `#VALUE!`, as in both reference applications.
Taking the first cell instead would give answers that look right and are not.

## Cost

A range function is linear in the cells it covers, `recalculate` in the
formula cells, and a dependency chain in its length. Parsing is the only superlinear step, and `MAX_FORMULA_TOKENS` bounds it. See
[Memory](../internal/memory.md).
