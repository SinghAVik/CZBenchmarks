#!/usr/bin/env bash
# =============================================================================
# filemap.sh  -  print a structural summary of a text file (plain or gzip).
#
# It answers four questions about an unknown file:
#   1. What is the file?          (size, compression, text or binary)
#   2. How are fields separated?  (tab, comma or space; line endings)
#   3. What kinds of rows exist?  (ROW TYPES: marker + number of fields)
#   4. How are the rows grouped?  (BLOCKS: runs of the same row type)
#
# Usage:
#   filemap.sh [-d tab|comma|space] [-b MAX_BLOCKS] [-p BLOCK] [-f BLOCK] FILE
#
#   -d   force the field separator (default: guess from the first 1000 lines)
#   -b   print at most this many blocks (default: 50)
#   -p   list every first-field pattern of block number BLOCK, with an example
#   -f   list every field of block number BLOCK: its number, its value in the
#        block's first and second line, and in how many rows it is filled
#
# Needs only bash, gzip, awk and coreutils. Reads the file once for the
# main summary, so a 500 MB .gz file takes about a minute.
# =============================================================================

set -euo pipefail

# -----------------------------------------------------------------------------
# Part 0. Read the options.
# -----------------------------------------------------------------------------
delim=""          # empty = guess it
max_blocks=50     # stop printing blocks after this many
pattern_block=0   # 0 = do not list all patterns of any block
field_block=0     # 0 = do not list all fields of any block

while getopts "d:b:p:f:h" opt; do
    case "$opt" in
        d) delim="$OPTARG" ;;
        b) max_blocks="$OPTARG" ;;
        p) pattern_block="$OPTARG" ;;
        f) field_block="$OPTARG" ;;
        h) sed -n '2,23p' "$0"; exit 0 ;;   # print the header comment as help
        *) echo "Usage: $0 [-d tab|comma|space] [-b MAX_BLOCKS] [-p BLOCK] [-f BLOCK] FILE" >&2; exit 1 ;;
    esac
done
shift $((OPTIND - 1))

if [ $# -ne 1 ] || [ ! -f "$1" ]; then
    echo "Usage: $0 [-d tab|comma|space] [-b MAX_BLOCKS] [-p BLOCK] [-f BLOCK] FILE" >&2
    exit 1
fi
file="$1"

# A helper that prints the file as text, whether it is gzip or not.
# 'gzip -dc -f' decompresses gzip files and passes other files through.
# '|| true' hides the "broken pipe" error when 'head' stops reading early.
read_file() { gzip -dc -f -- "$file" 2>/dev/null || true; }

# -----------------------------------------------------------------------------
# Part 1. What is the file?
# -----------------------------------------------------------------------------
echo "== FILE"
echo "path         $file"

# Size in bytes, and in human units (for example 542M).
bytes=$(stat -c %s -- "$file")
echo "size         $bytes bytes ($(numfmt --to=iec "$bytes"))"

# Compression: gzip files start with the two bytes 1f 8b.
magic=$(head -c 2 -- "$file" | od -An -tx1 | tr -d ' \n')
if [ "$magic" = "1f8b" ]; then
    echo "compression  gzip"
else
    echo "compression  none"
fi

# The 'file' command gives a second opinion, if it is installed.
if command -v file >/dev/null 2>&1; then
    echo "file says    $(file -b -- "$file" | cut -c1-70)"
fi

# Text or binary: text files have no NUL (zero) bytes. We look at the first
# 64 KB after decompression. BAM, .cz, bigWig and h5ad files fail this test.
sample_bytes=$(read_file | head -c 65536 | wc -c)
text_bytes=$(read_file | head -c 65536 | tr -d '\000' | wc -c)
if [ "$sample_bytes" -ne "$text_bytes" ]; then
    echo "content      BINARY (NUL bytes found). Use a format tool, e.g. samtools or czip."
    exit 0
fi
echo "content      text"

# -----------------------------------------------------------------------------
# Part 2. How are fields separated? (looks at the first 1000 lines only)
# -----------------------------------------------------------------------------
echo
echo "== SEPARATOR (from the first 1000 lines)"

# Windows files end lines with \r\n. Count lines that end with \r.
crlf=$(read_file | head -n 1000 | grep -c $'\r$' || true)
if [ "$crlf" -gt 0 ]; then
    echo "line ends    Windows (\\r\\n) in $crlf of the first 1000 lines"
else
    echo "line ends    Unix (\\n)"
fi

# Guess the separator: for tab, comma and space, count in how many lines it
# appears. The one found in the most lines wins (ties go to tab, then comma).
if [ -z "$delim" ]; then
    delim=$(read_file | head -n 1000 | awk '
        index($0, "\t") { t++ }
        index($0, ",")  { c++ }
        index($0, " ")  { s++ }
        END {
            best = "tab"; n = t + 0
            if (c > n) { best = "comma"; n = c }
            if (s > n) { best = "space"; n = s }
            if (n == 0) best = "none"
            print best
        }')
    echo "separator    $delim (guessed; use -d to change)"
else
    echo "separator    $delim (set with -d)"
fi

# Turn the separator name into an awk field separator.
case "$delim" in
    tab|none) fs=$'\t' ;;
    comma)    fs="," ;;
    space)    fs=" " ;;        # in awk, " " means "runs of spaces or tabs"
    *) echo "Unknown separator: $delim (use tab, comma or space)" >&2; exit 1 ;;
esac

# Quotes in a comma file can hide commas inside a field ("Smith, J").
# Then the field counts below can be wrong.
if [ "$delim" = "comma" ] && read_file | head -n 1000 | grep -q '"'; then
    echo "WARNING      quotes found: commas inside quotes are counted as separators"
fi

# -----------------------------------------------------------------------------
# Part 3 and 4. Row types and blocks (one pass over the whole file).
#
# Definitions used below:
#   marker    the class of the first character of a line:
#               ! # [ > @ "  are kept as they are (common header markers)
#               A = a letter, 0 = a digit, blank = an empty line,
#               any other first character is kept as it is.
#   fields    the number of fields on the line (empty fields count too).
#   filled    the number of fields that are not empty.
#   row type  marker + fields. Example: '"' with 146 fields.
#   block     a run of consecutive lines with the same row type.
#   pattern   the first field with every digit changed to 9, cut to 15
#             characters. Example: cg00000029 -> cg99999999.
#             It shows the naming style of the rows without listing all IDs.
# -----------------------------------------------------------------------------
# Show a progress counter only when the output goes to a terminal
# ('-t 2' is true when stderr is a screen, false when it is a file).
progress=0
[ -t 2 ] && progress=1
echo
echo "Reading the whole file (large files take a minute)..."

read_file | sed 's/\r$//' | awk -F "$fs" -v max_blocks="$max_blocks" -v sep="$delim" -v progress="$progress" -v pblock="$pattern_block" -v fblock="$field_block" '

# ---- Small helper functions --------------------------------------------------

# marker_of(line): the class of the first character.
function marker_of(line,    c) {
    if (line == "") return "blank"
    c = substr(line, 1, 1)
    if (c ~ /[A-Za-z]/) return "A"
    if (c ~ /[0-9]/)    return "0"
    return c
}

# pattern_of(field): digits -> 9, at most 15 characters.
function pattern_of(f) {
    gsub(/[0-9]/, "9", f)
    if (f == "") return "(empty)"
    return substr(f, 1, 15)
}

# short(line): one line made short and readable, for the "first" line.
function short(line) {
    gsub(/\t/, " | ", line)          # show tabs as " | "
    if (length(line) > 70) line = substr(line, 1, 67) "..."
    return line
}

# top3(): the three most common patterns of the current block, with counts.
# Ties are broken alphabetically, so every awk version gives the same output.
# It also says how many different patterns the block had.
function top3(    p, best, bestn, out, used, k) {
    out = ""
    delete used
    for (k = 1; k <= 3; k++) {
        best = ""; bestn = 0
        for (p in bpat) {
            if (p in used) continue
            if (bpat[p] > bestn || (bpat[p] == bestn && p < best)) { best = p; bestn = bpat[p] }
        }
        if (bestn == 0) break
        used[best] = 1
        out = out (out == "" ? "" : ", ") best " (" bestn ")"
    }
    if (bnpat > 3) out = out ", ..."
    return bnpat (bnpat >= 1000 ? "+" : "") " distinct: " out
}

# all_patterns(): every pattern of the current block, most common first
# (ties alphabetical), with one real first field as an example.
# Used only for the block chosen with -p.
function all_patterns(    p, n, i, j, tmp, list) {
    n = 0
    for (p in bpat) list[++n] = p
    # Simple selection sort: at most 1000 patterns, so this is fast enough.
    for (i = 1; i < n; i++)
        for (j = i + 1; j <= n; j++)
            if (bpat[list[j]] > bpat[list[i]] || \
                (bpat[list[j]] == bpat[list[i]] && list[j] < list[i])) {
                tmp = list[i]; list[i] = list[j]; list[j] = tmp
            }
    printf "  all patterns (%d%s):\n", n, (n >= 1000 ? ", list stopped at 1000" : "")
    printf "    %10s  %-17s %s\n", "COUNT", "PATTERN", "EXAMPLE"
    for (i = 1; i <= n; i++)
        printf "    %10d  %-17s %s\n", bpat[list[i]], list[i], substr(bex[list[i]], 1, 40)
}

# all_fields(): every field of the current block, one per line.
# Shows the field number, its value in the first and second line of the
# block, and in how many rows of the block it is not empty.
# If the first line is a header row, column 2 shows the column names.
# Used only for the block chosen with -f.
function all_fields(    i, nrows) {
    nrows = bend - bstart + 1
    printf "  all fields (%d):\n", bnf
    printf "    %-4s %-30s %-30s %s\n", "#", "FIRST LINE", "SECOND LINE", "FILLED ROWS"
    for (i = 1; i <= bnf; i++)
        printf "    %-4d %-30s %-30s %d of %d\n", i, cut30(ffirst[i]), \
            (nrows > 1 ? cut30(fsecond[i]) : "-"), ffill[i], nrows
}

# cut30(s): at most 30 characters; an empty value is shown as (empty).
function cut30(s) {
    if (s == "") return "(empty)"
    return (length(s) > 30 ? substr(s, 1, 27) "..." : s)
}

# clear_progress(): remove the progress counter from the screen.
function clear_progress() {
    if (progress) printf "\r%60s\r", "" > "/dev/stderr"
}

# close_block(): print the block that just ended (if we still print blocks).
# Layout: one paragraph per block. A blank-line block gets only its first line.
function close_block() {
    nblocks++
    if (nblocks <= max_blocks) {
        clear_progress()
        printf "BLOCK %-4d lines %-17s (%d %s)\n", nblocks, \
            (bstart == bend ? bstart : bstart "-" bend), bend - bstart + 1, \
            (bend == bstart ? "row" : "rows")
        if (bmark != "blank") {
            printf "  marker    %-6s fields %d\n", bmark, bnf
            printf "  patterns  %s\n", top3()
            printf "  first     %s\n", bexample
            if (nblocks == pblock) all_patterns()
            if (nblocks == fblock) all_fields()
        } else {
            printf "  marker    blank (empty line)\n"
        }
        print ""
    }
    delete bpat
    delete bex
    bnpat = 0
}

# ---- Before the first line: print the BLOCKS title -------------------------
BEGIN {
    print ""
    print "== BLOCKS (runs of consecutive lines with the same marker and field count)"
    print ""
}

# ---- For every line --------------------------------------------------------
{
    # Progress counter on the screen, every 100,000 lines.
    if (progress && NR % 100000 == 0) printf "\r  ... read %d lines", NR > "/dev/stderr"

    # Blank lines have 0 fields. "none" means one field per line.
    nf = ($0 == "") ? 0 : (sep == "none" ? 1 : NF)
    mark = marker_of($0)
    key = mark SUBSEP nf                  # the row type of this line

    # Count filled (not empty) fields. This loop is the slowest part.
    filled = 0
    for (i = 1; i <= nf; i++) if ($i != "") filled++

    # Row type totals for the whole file.
    if (!(key in tcount)) { torder[++ntypes] = key; tfirst[key] = NR; tmin[key] = filled; tmax[key] = filled }
    tcount[key]++
    if (filled < tmin[key]) tmin[key] = filled
    if (filled > tmax[key]) tmax[key] = filled

    # A new row type starts a new block.
    if (NR > 1 && key != bkey) close_block()
    if (NR == 1 || key != bkey) {
        bkey = key; bstart = NR; bmark = mark; bnf = nf
        bexample = short($0)
        if (key in tblocks) tblocks[key]++; else tblocks[key] = 1
    }
    bend = NR

    # For the block chosen with -f only: keep the fields of its first and
    # second line, and count in how many rows each field is filled.
    # (nblocks counts closed blocks, so the current block is nblocks + 1.)
    if (fblock > 0 && nblocks + 1 == fblock) {
        if (NR == bstart)     for (i = 1; i <= nf; i++) ffirst[i] = $i
        if (NR == bstart + 1) for (i = 1; i <= nf; i++) fsecond[i] = $i
        for (i = 1; i <= nf; i++) if ($i != "") ffill[i]++
    }

    # Count the first-field pattern in this block. Stop adding new patterns
    # after 1000 different ones, so memory stays small (e.g. DNA sequences).
    p = pattern_of(nf > 0 ? $1 : "")
    if (p in bpat) bpat[p]++
    else if (bnpat < 1000) { bpat[p] = 1; bex[p] = (nf > 0 ? $1 : ""); bnpat++ }
}

# ---- After the last line: close the last block, print ROW TYPES ------------
END {
    if (NR > 0) close_block()
    clear_progress()
    if (nblocks > max_blocks)
        printf "... %d more blocks not shown (use -b to show more)\n\n", nblocks - max_blocks
    if (pblock > nblocks || (pblock > max_blocks && pblock > 0))
        printf "NOTE: block %d was not printed, so -p %d listed nothing.\n\n", pblock, pblock
    if (fblock > nblocks || (fblock > max_blocks && fblock > 0))
        printf "NOTE: block %d was not printed, so -f %d listed nothing.\n\n", fblock, fblock

    print "== ROW TYPES (all lines with the same marker and field count)"
    printf "%-6s %-7s %-10s %-8s %-11s %s\n", "MARKER", "FIELDS", "ROWS", "BLOCKS", "FILLED", "FIRST AT LINE"
    for (i = 1; i <= ntypes; i++) {
        k = torder[i]
        split(k, part, SUBSEP)
        printf "%-6s %-7d %-10d %-8d %-11s %d\n", part[1], part[2], tcount[k], tblocks[k], \
            (tmin[k] == tmax[k] ? tmin[k] : tmin[k] "-" tmax[k]), tfirst[k]
    }

    print ""
    print "== TOTAL"
    printf "lines        %d\n", NR
    printf "row types    %d\n", ntypes
    printf "blocks       %d\n", nblocks
}'
