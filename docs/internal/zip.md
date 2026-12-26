<!-- SPDX-License-Identifier: LGPL-3.0-only -->
<!-- SPDX-FileCopyrightText: Copyright (C) 2026 mplx <mplx@jennifer-lang.dev> -->

# The ZIP container

Reading uses `archive.unpack`, writing `archive.pack`.

## ODF requires a stored first member

An ODF container must carry `mimetype` as its **first** member, **stored
uncompressed** and with no extra field, so that a magic-byte sniffer finds the
media type at a fixed offset:

```
0..30    the local file header
30..38   the member name, which must be exactly "mimetype"
38..     the media type, in the clear
```

`archive.pack` keeps the order it is given. An `archive.Entry` with
`stored: true` is written with method 0, its sizes and CRC in the local header,
no data descriptor and no extra field. The other members
are deflated.

| Writer | what `file(1)` reports |
|---|---|
| `archive.pack`, every member deflated | `Zip archive data, ... method=deflate` |
| `archive.pack`, `mimetype` stored first | **`OpenDocument Spreadsheet`** |

A desktop treats a file identified as a generic archive as an archive, not a
spreadsheet. A well-formed container can still be refused by a spreadsheet
application, which is what `tools/validate-output.sh` checks in its own CI
job.

## Timestamps

Every member is written with `mtime` 0: an all-zero MS-DOS date and no
timestamp field, so the same workbook always gives the same bytes and no tool
shows an invented date.

## Reading

`archive.unpack` reads the central directory, so it handles **data
descriptors** (general-purpose bit 3, sizes after the payload), which Excel™
emits. Tested. Before it inflates anything, the deck sums the sizes the
central directory declares and refuses a container past `MAX_INFLATED` or
`MAX_ENTRIES`. `archive.unpack` refuses a member whose size is not
the declared one.
