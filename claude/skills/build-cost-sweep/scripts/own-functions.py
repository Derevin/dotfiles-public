#!/usr/bin/env python3
"""Sum cargo llvm-lines rows into one row per function of the given crates.

Usage: cargo llvm-lines ... | own-functions.py CRATE...

Each instantiation of a generic function has its own name, so llvm-lines prints
one row for each. Rows here are added up under the function's path without
generic arguments and crate hashes; a closure counts into its function. A
function is a crate's own when its path, its type or its trait is in that crate.

Prints tab-separated lines, share of the whole table, copies and name, largest
first, after the (TOTAL) row.
"""

import re
import signal
import sys
from collections import Counter

ROW = re.compile(r"\s*(\d+) \(.*?\)\s+(\d+) \(.*?\)\s+(.+)")
TOTAL = re.compile(r"\s*(\d+)\s+(\d+)\s+\(TOTAL\)")
CRATE_HASH = re.compile(r"(?<=\w)\[[0-9a-f]+\]")
CLOSURE = re.compile(r"::(\{closure#\d+\}|\{\{closure\}\})")


def function_name(row_name):
    kept = []
    depth = 0
    previous = ""
    for char in CRATE_HASH.sub("", row_name):
        # After a name or `::`, `<` opens arguments; elsewhere it opens `<Type as Trait>`.
        if char == "<" and (depth or previous == ":" or previous == "_" or previous.isalnum()):
            depth += 1
        elif char == ">" and depth and previous != "-":
            depth -= 1
        elif not depth:
            kept.append(char)
        previous = char
    path = re.sub(r":{3,}", "::", CLOSURE.sub("", "".join(kept)))
    return re.sub(r"::(?=$|[ >,)])", "", path)


def main():
    signal.signal(signal.SIGPIPE, signal.SIG_DFL)  # `| head` ends it quietly
    crates = sys.argv[1:]
    if crates and crates[0] in ("--help", "-h"):
        print(__doc__.strip())
        return
    if not crates:
        print("Usage: cargo llvm-lines ... | own-functions.py CRATE...", file=sys.stderr)
        sys.exit(2)

    lines, copies, total = Counter(), Counter(), None
    for line in sys.stdin:
        if row := ROW.fullmatch(line.rstrip("\n")):
            name = function_name(row[3])
            lines[name] += int(row[1])
            copies[name] += int(row[2])
        elif row := TOTAL.fullmatch(line.rstrip("\n")):
            total = int(row[1]), int(row[2])
    if total is None:
        sys.exit("own-functions: no (TOTAL) row on stdin")
    if lines.total() != total[0]:
        sys.exit(f"own-functions: rows add up to {lines.total()} lines, (TOTAL) says {total[0]}")

    any_crate = "|".join(map(re.escape, crates))
    own = re.compile(rf"<*(?:&(?:mut )?)*(?:{any_crate})::|.* as (?:{any_crate})::")
    own_names = [name for name in lines if own.match(name)]
    if not own_names:
        sys.exit(f"own-functions: no function of {', '.join(crates)} in the table")
    print(f"{total[0]}\t100.00%\t{total[1]}\t(TOTAL)")
    for name in sorted(own_names, key=lambda name: (-lines[name], name)):
        print(f"{lines[name]}\t{lines[name] / total[0]:.2%}\t{copies[name]}\t{name}")


main()
