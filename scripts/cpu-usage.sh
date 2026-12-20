#!/usr/bin/env bash
# Report interval-weighted CPU busy and building time from local sysstat history.
# Usage: cpu-usage.sh [--days N] [--from HH:MM] [--to HH:MM] [--threshold PCT] [--all-days]
set -uo pipefail

usage='cpu-usage.sh [--days N] [--from HH:MM] [--to HH:MM] [--threshold PCT] [--all-days]'
if [[ "${1:-}" == "--help" || "${1:-}" == "-h" ]]; then
    echo "Report average CPU busy and time at or above a building threshold."
    echo "Usage: $usage"
    exit 0
fi

exec python3 - "$usage" "$@" <<'PY'
import argparse
from collections import defaultdict
from datetime import date, datetime
from decimal import Decimal, InvalidOperation, ROUND_HALF_UP
from itertools import chain
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys


def whole_number(value):
    if not re.fullmatch(r"[0-9]+", value):
        raise argparse.ArgumentTypeError("expected a whole number")
    return int(value)


def samples(file, sadf, env):
    result = subprocess.run(
        [sadf, "-d", "-t", str(file), "--", "-u"],
        text=True, errors="replace", stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, env=env,
    )
    if result.returncode:
        return
    for line in result.stdout.splitlines():
        fields = line.split(";")
        if line.startswith("#") or len(fields) != 10 or fields[3] != "-1":
            continue
        try:
            interval = int(fields[1])
            if not 0 < interval <= 180:
                continue
            timestamp = datetime.fromisoformat(fields[2])
            busy = 100 - Decimal(fields[9]) - Decimal(fields[7])
        except (ValueError, InvalidOperation):
            continue
        if busy.is_finite():
            yield timestamp, interval, busy


def percent(value):
    return f"{value.quantize(Decimal(1), rounding=ROUND_HALF_UP)}%"


row = "{:<10} {:>8} {:>5} {:>7}"


def print_row(label, records, threshold):
    seconds = sum(interval for interval, _ in records)
    weighted_busy = sum(interval * busy for interval, busy in records)
    building = sum(interval for interval, busy in records if busy >= threshold)
    hours, minutes = divmod(seconds // 60, 60)
    print(row.format(label, f"{hours}h{minutes:02}m",
                     percent(weighted_busy / seconds), percent(Decimal(100 * building) / seconds)))


def main():
    parser = argparse.ArgumentParser(prog="cpu-usage.sh", usage=sys.argv[1], allow_abbrev=False)
    parser.add_argument("--days", type=whole_number, default=7)
    parser.add_argument("--from", dest="start", default="08:00")
    parser.add_argument("--to", dest="end", default="18:00")
    parser.add_argument("--threshold", type=whole_number, default=50)
    parser.add_argument("--all-days", action="store_true")
    args = parser.parse_args(sys.argv[2:])
    if args.days == 0:
        parser.error("--days must be positive")
    if args.threshold > 100:
        parser.error("--threshold must be between 0 and 100")
    clock = re.compile(r"(?:[01][0-9]|2[0-3]):[0-5][0-9]")
    if not clock.fullmatch(args.start) or not (clock.fullmatch(args.end) or args.end == "24:00"):
        parser.error("--from and --to must be HH:MM times")
    if args.start >= args.end:
        parser.error("--from must be earlier than --to")

    sadf = shutil.which("sadf")
    if not sadf:
        print("cpu-usage.sh: sadf not found on PATH (install sysstat)", file=sys.stderr)
        return 1

    today_override = os.environ.get("CPU_USAGE_TODAY")
    try:
        today = date.fromisoformat(today_override) if today_override else date.today()
    except ValueError:
        parser.error("CPU_USAGE_TODAY must be a date in YYYY-MM-DD format")

    source = Path(os.environ.get("CPU_USAGE_SA_DIR") or "/var/log/sysstat").absolute()
    env = dict(os.environ, LC_ALL="C")
    by_day = defaultdict(list)
    for file in source.glob("sa[0-9][0-9]"):
        if not file.is_file():
            continue
        for timestamp, interval, busy in samples(file, sadf, env):
            day = timestamp.date()
            if not 0 <= (today - day).days < args.days or (not args.all_days and day.weekday() >= 5):
                continue
            if args.start <= timestamp.strftime("%H:%M") < args.end:
                by_day[day].append((interval, busy))

    if not by_day:
        print("cpu-usage.sh: No CPU samples recorded in this range. The installer (sync.sh) enables collection.",
              file=sys.stderr)
        return 1

    print(row.format("day", "sampled", "avg", f">={args.threshold}%"))
    for day, records in sorted(by_day.items()):
        print_row(day.strftime("%a %m-%d"), records, args.threshold)
    print_row("total", list(chain.from_iterable(by_day.values())), args.threshold)
    return 0


sys.exit(main())
PY
