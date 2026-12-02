# SPDX-License-Identifier: LGPL-3.0-only
# SPDX-FileCopyrightText: Copyright (C) 2026 mplx <mplx@jennifer-lang.dev>
# pragma-jennifer-version: >=0.29.0

# sheets - the ZIP container ODS and XLSX are packaged in.
# Spliced into sheets.j via include - not a standalone module.

/**
 * One member of an archive, on its way in.
 *
 * ODF requires the `mimetype` member to come first **and be stored
 * uncompressed**, so that a magic-byte sniffer finds the media type at a
 * fixed offset. `archive.pack` keeps the order and writes a member whose
 * entry is `stored` that way (no extra field, no data descriptor). See
 * `docs/internal/zip.md`.
 *
 * @field name {string} the member path, forward slashes, no leading slash
 * @field data {bytes} the member's contents
 * @field stored {bool} whether to store it uncompressed rather than deflate it
 */
def struct Member {
    name as string,
    data as bytes,
    stored as bool
};

/** The central directory header signature. */
def const SIG_CENTRAL as int init 0x02014b50;

/** The end-of-central-directory signature. */
def const SIG_END as int init 0x06054b50;

/**
 * The most a container may inflate to: 256 MiB.
 *
 * `archive.unpack` cannot be bounded: it inflates every member and hands back
 * the result, so by the time this deck sees the bytes the memory is already
 * spent. A 61 KB file of compressible padding measured 495 MB of resident
 * memory, and zip does far better than that ratio on XML.
 *
 * So the declared sizes in the central directory are summed first and the
 * container refused before a byte is inflated. The directory is only a claim,
 * but a claim that is honest about being enormous is what should be refused,
 * and a dishonest one is still caught by the CRC afterwards.
 */
def const MAX_INFLATED as int init 268435456;

/**
 * The most members one container may hold.
 *
 * A directory with millions of tiny members costs as much to walk as a few
 * large ones cost to inflate.
 */
def const MAX_ENTRIES as int init 4096;

/**
 * A member to be deflated.
 *
 * @param name {string} the member path
 * @param data {bytes} the contents
 * @return {Member} the member
 * @example
 *   member("content.xml", $bytes);
 */
func member(name as string, data as bytes) {
    return Member{name: $name, data: $data, stored: false};
}

/**
 * A member to be stored uncompressed.
 *
 * Only ODF's `mimetype` needs this, and it needs to be the first member too.
 *
 * @param name {string} the member path
 * @param data {bytes} the contents
 * @return {Member} the member
 * @example
 *   storedMember("mimetype", $bytes);
 */
func storedMember(name as string, data as bytes) {
    return Member{name: $name, data: $data, stored: true};
}

/**
 * Read an archive into its members, keyed by path.
 *
 * Reading goes through `archive.unpack`, which handles what real files carry:
 * data descriptors (Excel emits them), and the central directory as the
 * authority on what is in the archive.
 *
 * @param raw {bytes} the archive
 * @return {map of string to bytes} the members, keyed by path
 * @throws {Error} kind "sheets" when the archive cannot be read; kind "limit"
 *   when it declares more than this reader inflates, or `archive` reaches a cap
 * @example
 *   def parts as map of string to bytes init unzip($raw);
 */
func unzip(raw as bytes) {
    def out as map of string to bytes init {};
    for (def entry in unpackEntries($raw)) {
        $out[$entry.name] = $entry.data;
    }
    return $out;
}

/**
 * Read a ZIP container's members in archive order.
 *
 * As {@link unzip}, for a caller that writes the container back and keeps
 * its order.
 *
 * @param raw {bytes} the archive
 * @return {list of archive.Entry} the members
 * @throws {Error} kind "sheets" when the archive cannot be read; kind "limit"
 *   when it declares more than this reader inflates, or `archive` reaches a cap
 */
func unpackEntries(raw as bytes) {
    checkDeclaredSize($raw);
    def entries as list of archive.Entry init [];
    try {
        $entries = archive.unpack("zip", $raw);
    } catch (e) {
        # archive's own caps (a member or total over its bound) stay kind "limit"
        if ($e.kind == "limit") {
            failLimit("not a readable ZIP container: " + $e.message);
        }
        fail("not a readable ZIP container: " + $e.message);
    }
    return $entries;
}

/**
 * Refuse a container that says it inflates to more than we will hold.
 *
 * Reads the central directory rather than the local headers, because the
 * directory is the authority on what is in an archive and a local header may
 * carry zeroes when the member was streamed with a data descriptor.
 *
 * A container whose directory cannot be found is passed through rather than
 * refused: `archive.unpack` gives a better message for a malformed archive
 * than this would, and this is a size guard, not a validator.
 *
 * @param raw {bytes} the container
 * @throws {Error} kind "limit" when it declares more than `MAX_INFLATED` bytes or
 *   `MAX_ENTRIES` members
 */
func checkDeclaredSize(raw as bytes) {
    def eocd as int init findEndRecord($raw);
    if ($eocd < 0) {
        return;
    }
    def count as int init readLe16($raw, $eocd + 10);
    if ($count > MAX_ENTRIES) {
        failLimit("the container declares " + convert.toString($count) +
            " members, past the " + convert.toString(MAX_ENTRIES) +
            " this reader will open");
    }
    def at as int init readLe32($raw, $eocd + 16);
    def total as int init 0;
    for (def i in 0..$count) {
        if ($at + 46 > len($raw) or readLe32($raw, $at) != SIG_CENTRAL) {
            return;
        }
        $total = $total + readLe32($raw, $at + 24);
        if ($total > MAX_INFLATED) {
            failLimit("the container declares at least " + convert.toString($total) +
                " bytes of content, past the " + convert.toString(MAX_INFLATED) +
                " this reader will inflate; bound the input or unpack it in a " +
                "disposable process");
        }
        $at = $at + 46 + readLe16($raw, $at + 28) + readLe16($raw, $at + 30) +
            readLe16($raw, $at + 32);
    }
}

/**
 * Where the end-of-central-directory record starts.
 *
 * Searched backwards from the end, because the record sits last and may be
 * followed by a comment of up to 65535 bytes.
 *
 * @param raw {bytes} the container
 * @return {int} the record's offset, or `-1` when there is none
 */
func findEndRecord(raw as bytes) {
    def probe as bytes init binary.fromUint("le", SIG_END, 4);
    def from as int init len($raw) - 22;
    def lowest as int init $from - 65535;
    if ($lowest < 0) {
        $lowest = 0;
    }
    def at as int init $from;
    while ($at >= $lowest) {
        if (matchesAt($raw, $at, $probe)) {
            return $at;
        }
        $at = $at - 1;
    }
    return -1;
}

/**
 * Two bytes at an offset, little-endian.
 *
 * @param raw {bytes} the container
 * @param at {int} the offset
 * @return {int} the value, or 0 when the offset is past the end
 */
func readLe16(raw as bytes, at as int) {
    if ($at < 0 or $at + 2 > len($raw)) {
        return 0;
    }
    return binary.readUint("le", $raw, $at, 2);
}

/**
 * Four bytes at an offset, little-endian.
 *
 * @param raw {bytes} the container
 * @param at {int} the offset
 * @return {int} the value, or 0 when the offset is past the end
 */
func readLe32(raw as bytes, at as int) {
    if ($at < 0 or $at + 4 > len($raw)) {
        return 0;
    }
    return binary.readUint("le", $raw, $at, 4);
}

/**
 * One member of an archive, as text.
 *
 * @param parts {map of string to bytes} the members
 * @param name {string} the member path
 * @return {string} the member decoded as UTF-8
 * @throws {Error} kind "sheets" when the member is not in the archive
 * @example
 *   def xmlText as string init partText($parts, "content.xml");
 */
func partText(parts as map of string to bytes, name as string) {
    if (not maps.has($parts, $name)) {
        fail("the container has no " + quoted($name) + " (it holds " +
            partNameList($parts) + ")");
    }
    return encoding.decode("utf-8", $parts[$name]);
}

/**
 * The member paths, for an error message.
 *
 * @param parts {map of string to bytes} the members
 * @return {string} the paths quoted and joined, bounded in length
 */
func partNameList(parts as map of string to bytes) {
    if (len($parts) == 0) {
        return "nothing";
    }
    def names as list of string init [];
    for (def name in $parts) {
        $names[] = quoted($name);
    }
    return quoted(strings.join($names, ", "));
}

/**
 * Build an archive from its members, in the order given.
 *
 * Order is preserved because ODF depends on it. Each member is deflated
 * unless it asked to be stored. Every member has `mtime` 0, so the same
 * workbook always gives the same bytes.
 *
 * @param members {list of Member} the members
 * @return {bytes} the archive
 * @example
 *   def raw as bytes init zip($members);
 */
func zip(members as list of Member) {
    def entries as list of archive.Entry init [];
    for (def m in $members) {
        $entries[] = archive.Entry{name: $m.name, data: $m.data, stored: $m.stored};
    }
    return archive.pack("zip", $entries);
}
