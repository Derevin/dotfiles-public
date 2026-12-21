#!/usr/bin/env bash
set -uo pipefail

usage() {
    echo 'Usage: quiet-run.sh [-l <label>] -- <command> [args...] | --excerpt [--prek] <logfile>'
}

if [[ "${1:-}" == "--help" || "${1:-}" == "-h" ]]; then
    echo "Capture a command's full output and print its failures, summary and log path."
    usage
    exit 0
fi

filter_log() {
    python3 - "$@" <<'PY'
from collections import Counter, namedtuple
import re
import sys

Row = namedtuple("Row", "text important weight", defaults=(False, 1))

ANSI = re.compile(r"\x1b\[[0-?]*[ -/]*[@-~]")
LIBTEST = re.compile(r"test result: (?:ok|FAILED)\. (\d+) passed; (\d+) failed; (\d+) ignored\b")
LIBTEST_OUTPUT = re.compile(r"---- .+ (?:stdout|stderr) ----$")
DIAGNOSTIC = re.compile(r"(error|warning)(?:\[[^]]+\])?:")
TRAILER = re.compile(
    r"error: (?:could not compile\b|aborting due to\b|test (?:failed|run failed)\b|\d+ targets? failed:)"
    r"|warning: (?:`.*`(?: \([^)]*\))? generated \d+ warnings?\b|\d+ warnings? emitted\b"
    r"|build failed, waiting for other jobs)"
)
CARGO_PROGRESS = re.compile(r"(?:Compiling|Checking|Finished|Running|Downloading)\s+")
NEXTEST_STATUS = re.compile(
    r"(?:(?:TRY \d+ )?(FAIL(?: \+ LEAK)?|XFAIL|LEAK-FAIL|FL\+LK|LKFAIL|TMT|TIMEOUT|ABORT|SIG[A-Z0-9]+)"
    r"|(?:TRY \d+ )?(?:PASS|LEAK|SKIP|SLOW(?: \+ LEAK)?|TIMEOUT-PASS|SLOW\+TMPASS)"
    r"|(?:FLAKY|FLKY-FL) \d+/\d+)\s+\[\s*[\d.]+s\]"
)
NEXTEST_OUTPUT = re.compile(r"(?:[-─]+ )?(?:stdout|stderr|output|execfail)(?::.*| [-─]+(?: .*)?)$", re.I)
NEXTEST_SUMMARY = re.compile(r"Summary \[\s*[\d.]+s\] .+")
CTEST_STATUS = re.compile(r"\d+/\d+\s+Test\s+#\d+:.*?(?:\s+|\.+)(\*{3}.*?|Passed)\s+[\d.]+ sec$")
CTEST_SUMMARY = re.compile(r"\d+% tests passed, \d+ tests failed out of \d+\b")
CTEST_NAMES = "The following tests FAILED:"
CTEST_NAME = re.compile(r"\d+\s+-\s+\S")
CTEST_BOUNDARY = re.compile(r"Start \d+:|Total Test time\b|Errors while running CTest\b|Test project\b")
HOOK_STATUS = re.compile(r"^( *)\S.*\.{3,}(?:\([^)]*\))?(Passed|Failed|Skipped)$")
PROJECT_HEAD = re.compile(r"^[✓×] \S")


def cap(rows, limit, suffix=""):
    kept, excess = rows[:limit], rows[limit:]
    # A hidden inner truncation marker represents all the lines it counted.
    omitted = sum(row.weight for row in excess if not row.important)
    if omitted:
        kept.append(Row(f"… {omitted} more lines{suffix}", weight=omitted))
    kept.extend(row for row in excess if row.important)
    return kept


def trim(lines):
    start, end = 0, len(lines)
    while start < end and not lines[start].strip():
        start += 1
    while end > start and not lines[end - 1].strip():
        end -= 1
    return lines[start:end]


def libtest_failures(lines):
    rows = [Row(lines[0])]
    i = 1
    while i < len(lines) and not lines[i].strip():
        i += 1
    while i < len(lines) and LIBTEST_OUTPUT.fullmatch(lines[i].strip()):
        end = i + 1
        while end < len(lines):
            text = lines[end].strip()
            if text == "failures:" or LIBTEST_OUTPUT.fullmatch(text):
                break
            end += 1
        block = trim(lines[i:end])
        rows.extend(cap([Row(line) for line in block], 50))
        i = end
    rows.extend(Row(line, important=True) for line in lines[i:] if line.strip())
    return rows


class Report:
    def __init__(self):
        self.parts = []
        self.libtest_counts = Counter()
        self.diagnostic_counts = Counter()

    def summary(self):
        def count(counts, unit):
            n = counts[unit]
            return f"{n} {unit}" + ("s" if n != 1 else "")

        parts = {
            "libtest": "; ".join(f"{self.libtest_counts[key]} {key}" for key in ("passed", "failed", "ignored")),
            "rust": "; ".join(count(self.diagnostic_counts, key) for key in ("error", "warning")),
        }
        return "; ".join(parts.get(part, part) for part in self.parts)

    def parse(self, lines):
        rows = []
        recognized = False
        text = [line.strip() for line in lines]
        i = 0
        while i < len(lines):
            line = text[i]
            if line == "failures:":
                end = i + 1
                while end < len(lines) and not (
                    LIBTEST.match(text[end]) or CARGO_PROGRESS.match(text[end])
                    or NEXTEST_SUMMARY.match(text[end]) or CTEST_SUMMARY.match(text[end])
                ):
                    end += 1
                if end < len(lines) and LIBTEST.match(text[end]):
                    rows.extend(libtest_failures(lines[i:end]))
                    i = end
                    continue
            if match := LIBTEST.match(line):
                if not self.libtest_counts:
                    self.parts.append("libtest")
                self.libtest_counts.update(dict(zip(("passed", "failed", "ignored"), map(int, match.groups()))))
                if int(match[2]):
                    rows.append(Row(lines[i]))
            elif NEXTEST_SUMMARY.match(line) or CTEST_SUMMARY.match(line):
                self.parts.append(line)
            elif match := NEXTEST_STATUS.match(line):
                end = i + 1
                while end < len(lines) and text[end].startswith("- "):
                    end += 1
                if end < len(lines) and NEXTEST_OUTPUT.fullmatch(text[end]):
                    end += 1
                    while end < len(lines) and not (
                        NEXTEST_STATUS.match(text[end]) or NEXTEST_SUMMARY.match(text[end])
                        or re.fullmatch(r"[-─]{4,}", text[end]) or CARGO_PROGRESS.match(text[end])
                        or TRAILER.match(text[end]) or CTEST_STATUS.match(text[end])
                    ):
                        end += 1
                if match[1]:
                    block = [Row(lines[i], important=True)] + [Row(item) for item in trim(lines[i + 1:end])]
                    rows.extend(cap(block, 50))
                i = end
                recognized = True
                continue
            elif match := CTEST_STATUS.match(line):
                if match[1].startswith("***") and not match[1].startswith("***Skipped"):
                    end = i + 1
                    while end < len(lines) and not (
                        CTEST_STATUS.match(text[end]) or CTEST_SUMMARY.match(text[end])
                        or CTEST_BOUNDARY.match(text[end]) or text[end] == CTEST_NAMES
                    ):
                        end += 1
                    block = [Row(lines[i], important=True)] + [Row(item) for item in trim(lines[i + 1:end])]
                    rows.extend(cap(block, 50))
                    i = end
                    recognized = True
                    continue
            elif line == CTEST_NAMES:
                rows.append(Row(lines[i], important=True))
                i += 1
                while i < len(lines) and CTEST_NAME.match(text[i]):
                    rows.append(Row(lines[i], important=True))
                    i += 1
                recognized = True
                continue
            elif TRAILER.match(line):
                pass
            elif match := DIAGNOSTIC.match(line):
                if not self.diagnostic_counts:
                    self.parts.append("rust")
                self.diagnostic_counts[match[1]] += 1
                end = i + 1
                while end < len(lines) and text[end] and not (
                    DIAGNOSTIC.match(text[end]) or CARGO_PROGRESS.match(text[end])
                    or LIBTEST.match(text[end]) or NEXTEST_STATUS.match(text[end])
                    or NEXTEST_SUMMARY.match(text[end]) or CTEST_SUMMARY.match(text[end])
                ):
                    end += 1
                if end < len(lines) and not text[end]:
                    end += 1
                rows.extend(cap([Row(item) for item in lines[i:end]], 50))
                i = end
                recognized = True
                continue
            else:
                i += 1
                continue
            recognized = True
            i += 1
        return rows, recognized


def hook_status(line, following):
    match = HOOK_STATUS.fullmatch(line)
    if match and (match[2] == "Skipped" or following.startswith(match[1] + "- hook id: ")):
        return match[2], match[1]
    return None


def filter_excerpt(lines, report, prek_only):
    boundaries = []
    for i, line in enumerate(lines):
        following = lines[i + 1] if i + 1 < len(lines) else ""
        if PROJECT_HEAD.match(line):
            boundaries.append((i, "project", ""))
        elif status := hook_status(line, following):
            boundaries.append((i, *status))

    if not any(status != "project" for _, status, _ in boundaries):
        # A runner error before prek starts can look like a compiler diagnostic.
        if not prek_only:
            rows, recognized = report.parse(lines)
            if recognized:
                return rows
        return None

    rows = []
    if not prek_only:
        before, _ = report.parse(lines[:boundaries[0][0]])
        rows.extend(before)
    boundaries.append((len(lines), "", ""))
    for (start, status, indent), (end, _, _) in zip(boundaries, boundaries[1:]):
        if status in ("project", "Skipped"):
            continue
        body = start + 1
        while body < end and lines[body].startswith(indent + "- "):
            body += 1
        output = trim(lines[body:end])
        excerpt, recognized = report.parse(output)
        if status == "Failed":
            rows.append(Row(lines[start], important=True))
            rows.extend(Row(line) for line in lines[start + 1:body])
            if not excerpt:
                excerpt = [Row(line) for line in output]
            rows.extend(cap(excerpt, 50))
    return rows


path, mode, *run = sys.argv[1:]
with open(path, encoding="utf-8", errors="replace") as log:
    lines = [line.rstrip("\n") for line in log]
report = Report()
excerpt = filter_excerpt([ANSI.sub("", line) for line in lines], report, mode == "prek")
if not run or run[0] != "0":
    # Rows that explain nothing (green test counts, cargo trailers) leave the cause unshown.
    if not excerpt:
        excerpt = [Row(line) for line in lines[-40:]]
    for row in cap(excerpt, 200, ", see log"):
        print(row.text)
if run:
    code, seconds = run
    status = "ok" if code == "0" else f"FAILED exit {code}"
    summary = report.summary()
    detail = f" — {summary}" if summary else ""
    print(f">> quiet-run: {status}{detail} ({seconds}s) log: {path}")
PY
}

if [[ "${1:-}" == "--excerpt" ]]; then
    shift
    mode=auto
    if [[ "${1:-}" == "--prek" ]]; then
        shift
        mode=prek
    fi
    [ "$#" -eq 1 ] || { usage >&2; exit 2; }
    filter_log "$1" "$mode"
    exit "$?"
fi

label=
if [[ "${1:-}" == "-l" ]]; then
    [ "$#" -ge 2 ] && [ -n "$2" ] || { usage >&2; exit 2; }
    label=$2
    shift 2
fi
[[ "${1:-}" == "--" && "$#" -ge 2 && -n "$2" ]] || { usage >&2; exit 2; }
shift

if [ "$#" -eq 1 ]; then
    if [ -z "$label" ]; then
        IFS=$' \t\n' read -r label _ <<< "$1"
    fi
    command=(bash -c "$1")
else
    label=${label:-$1}
    command=("$@")
fi

log_dir=${TMPDIR:-/tmp}/quiet-run
mkdir -p -- "$log_dir" || exit 125
find "$log_dir" -maxdepth 1 -type f -name '*.log' ! -newermt '7 days ago' -delete
safe_label=$(printf '%s' "${label:-command}" | LC_ALL=C tr -c 'A-Za-z0-9_-' '_')
stamp=$(date +%Y%m%dT%H%M%S)
log=$(mktemp --suffix=.log -- "$log_dir/${safe_label:0:180}-$stamp.XXXXXX") || exit 125

start=$SECONDS
"${command[@]}" >"$log" 2>&1
rc=$?
elapsed=$((SECONDS - start))
if ! filter_log "$log" auto "$rc" "$elapsed"; then
    if [ "$rc" -eq 0 ]; then
        status=ok
    else
        tail -n40 -- "$log"
        status="FAILED exit $rc"
    fi
    printf '>> quiet-run: %s (%ss) log: %s\n' "$status" "$elapsed" "$log"
fi
exit "$rc"
