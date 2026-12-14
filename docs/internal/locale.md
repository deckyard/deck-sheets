<!-- SPDX-License-Identifier: LGPL-3.0-only -->
<!-- SPDX-FileCopyrightText: Copyright (C) 2026 mplx <mplx@jennifer-lang.dev> -->

# Locale findings

## Locale

Measured by running LibreOffice™ under `de_DE.UTF-8`.

Not locale-dependent:

- a format code: a German LibreOffice writes `#,##0.00` and `dd/mm/yyyy` into
  an XLSX as an English one does;
- a stored value: `office:value="1234.5"` and `<v>1234.5</v>` always use a
  dot;
- a date separator inside ODS, stored as a literal
  `<number:text>.</number:text>`, so the code reads back as `dd.mm.yyyy`.

Locale-dependent, and the reason `Locale` exists: the decimal separator, the
grouping separator, and month and weekday names. All seven codes rendered
match a German LibreOffice.

Two traps:

- `time.format` ignores the process locale (`%B` is `May` under
  `LC_ALL=de_DE.UTF-8`), so the caller supplies the names.
- The plain fallback used wherever a format cannot be applied (`@` on a
  number, a value past `MAX_FORMATTED`, a date code on a non-date) must
  follow the locale too; `numberText` always writes a dot. Only a German pass
  of the format oracle shows the difference.

## What the ODS reader must read

A German test file showed two places a reader that skips them loses most of a
real document's formats:

1. **Number styles are in `styles.xml` as well as `content.xml`.** The file
   had two in the content and forty-nine in `styles.xml` (48 in
   `<office:styles>`, one in `<office:automatic-styles>`). Reading only the
   content loses five of seven formats.
2. **A column can set its cells' style.**
   `<table:table-column table:default-cell-style-name="ce1"/>` is how an
   application stores a whole-column format, and the cells then name no style.

The reader reads both, and all seven formats survive.
