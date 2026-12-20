#!/usr/bin/env bash
# Usage: test-cpu-usage.sh
set -uo pipefail

if [[ "${1:-}" == "--help" || "${1:-}" == "-h" ]]; then
    echo "Test the CPU usage report against canned sadf records."
    echo "Usage: test-cpu-usage.sh"
    exit 0
fi

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
source "$SCRIPT_DIR/test-lib.sh"
REPORT="$SCRIPT_DIR/../scripts/cpu-usage.sh"

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
export CPU_USAGE_SA_DIR="$TMP/sa files" CPU_USAGE_TODAY=2026-12-03
mkdir -p "$CPU_USAGE_SA_DIR" "$TMP/bin" "$TMP/without-sadf"
ln -s "$(command -v bash)" "$(command -v python3)" "$TMP/without-sadf/"
export PATH="$TMP/bin:$PATH"

cat > "$TMP/bin/sadf" <<'STUB'
#!/usr/bin/env bash
[[ $# == 5 && $1 == -d && $2 == -t && $4 == -- && $5 == -u && "${LC_ALL:-}" == C ]] || exit 99
cat -- "$3"
if [[ ${3##*/} == sa10 ]]; then
    echo "unreadable file" >&2
    exit 1
fi
STUB
chmod +x "$TMP/bin/sadf"

cat > "$CPU_USAGE_SA_DIR/sa09" <<'DATA'
# hostname;interval;timestamp;CPU;%user;%nice;%system;%iowait;%steal;%idle
host;120;2026-12-01 08:59:59;-1;90.00;0.00;0.00;0.00;0.00;10.00
host;60;2026-12-01 07:59:59;-1;100.00;0.00;0.00;0.00;0.00;0.00
host;60;2026-12-01 18:00:00;-1;100.00;0.00;0.00;0.00;0.00;0.00
host;181;2026-12-01 11:00:00;-1;100.00;0.00;0.00;0.00;0.00;0.00
host;-1;2026-12-01 12:00:00;LINUX-RESTART
host;-1;2026-12-01 12:01:00;COM sleepy
# hostname;interval;timestamp;CPU;%user;%nice;%system;%iowait;%steal;%idle
host;60;2026-11-09 12:00:00;-1;100.00;0.00;0.00;0.00;0.00;0.00
host;60;2026-12-04 12:00:00;-1;100.00;0.00;0.00;0.00;0.00;0.00
DATA
cat > "$CPU_USAGE_SA_DIR/sa30" <<'DATA'
host;60;2026-11-30 08:00:00;-1;40.00;0.00;0.00;10.00;0.00;50.00
host;180;2026-11-30 08:02:00;-1;50.00;0.00;0.00;24.85;0.00;25.15
DATA
printf '%s\n' 'host;60;2026-11-29 12:00:00;-1;100.00;0.00;0.00;0.00;0.00;0.00' > "$CPU_USAGE_SA_DIR/sa29"
printf '%s\n' 'host;60;2026-12-03 23:59:59;-1;40.00;0.00;0.00;0.00;0.00;60.00' > "$CPU_USAGE_SA_DIR/sa03"
printf '%s\n' 'host;60;2026-12-03 08:00:00;-1;100.00;0.00;0.00;0.00;0.00;0.00' > "$CPU_USAGE_SA_DIR/sa10"
cp "$CPU_USAGE_SA_DIR/sa10" "$CPU_USAGE_SA_DIR/sa20261203"
printf '%s\n' 'host;60;2026-11-26 12:00:00;-1;100.00;0.00;0.00;0.00;0.00;0.00' > "$CPU_USAGE_SA_DIR/sa26"
printf '%s\n' 'host;60;2026-11-28 12:00:00;-1;20.00;0.00;0.00;0.00;0.00;80.00' > "$CPU_USAGE_SA_DIR/sa28"

run_report() {
    local rc=0
    "$REPORT" "$@" > "$TMP/out" 2> "$TMP/err" || rc=$?
    printf '%s\n' "$rc"
    awk '{$1 = $1; print}' "$TMP/out"
}

for flag in --help -h; do
    rc=0
    PATH="$TMP/without-sadf" "$REPORT" "$flag" > "$TMP/out" 2> "$TMP/err" || rc=$?
    ok "$flag works without sadf" "$rc|$(grep '^Usage:' "$TMP/out")|$(cat "$TMP/err")" \
        '0|Usage: cpu-usage.sh [--days N] [--from HH:MM] [--to HH:MM] [--threshold PCT] [--all-days]|'
done

ok "default report filters timestamps and weights busy and building time" "$(run_report)" \
    $'0\nday sampled avg >=50%\nMon 11-30 0h04m 48% 75%\nTue 12-01 0h02m 90% 100%\ntotal 0h06m 62% 83%'
ok "weekends can count too" "$(run_report --all-days)" \
    $'0\nday sampled avg >=50%\nSat 11-28 0h01m 20% 0%\nSun 11-29 0h01m 100% 100%\nMon 11-30 0h04m 48% 75%\nTue 12-01 0h02m 90% 100%\ntotal 0h08m 61% 75%'
ok "custom dates, inclusive start, exclusive end and threshold" \
    "$(run_report --days 4 --from 08:02 --to 18:00 --threshold 51)" \
    $'0\nday sampled avg >=51%\nMon 11-30 0h03m 50% 0%\nTue 12-01 0h02m 90% 100%\ntotal 0h05m 66% 40%'
ok "today counts and 24:00 includes the end of day" \
    "$(run_report --days 1 --from 00:00 --to 24:00 --threshold 0)" \
    $'0\nday sampled avg >=0%\nThu 12-03 0h01m 40% 100%\ntotal 0h01m 40% 100%'

mkdir "$TMP/hour"
for minute in $(seq 0 60); do
    printf 'host;60;2026-12-02 %02d:%02d:00;-1;10.00;0.00;0.00;0.00;0.00;90.00\n' $((10 + minute / 60)) $((minute % 60))
done > "$TMP/hour/sa02"
ok "sampled time carries minutes into hours" "$(CPU_USAGE_SA_DIR="$TMP/hour" run_report)" \
    $'0\nday sampled avg >=50%\nWed 12-02 1h01m 10% 0%\ntotal 1h01m 10% 0%'

result=$(run_report --days 2)
ok "failed reads are silent and an empty range exits 1 with the sync hint" \
    "$result|$(grep -c 'sync.sh' "$TMP/err")|$(grep -c 'unreadable file' "$TMP/err")" '1|1|0'

rc=0
PATH="$TMP/without-sadf" "$REPORT" > "$TMP/out" 2> "$TMP/err" || rc=$?
ok "missing sadf exits 1 and identifies the dependency" "$rc|$(grep -c 'sadf.*sysstat' "$TMP/err")|$(cat "$TMP/out")" '1|1|'

bad_usage() {
    local result
    result=$(run_report "$@")
    ok "rejects $*" "$result|$(grep -ic '^usage:' "$TMP/err")" '2|1'
}

bad_usage --unknown
bad_usage --days
bad_usage --days 0
bad_usage --days 1.5
bad_usage --from 0:00
bad_usage --from 24:00
bad_usage --to 18:60
bad_usage --to 24:01
bad_usage --from 18:00 --to 08:00
bad_usage --from 08:00 --to 08:00
bad_usage --threshold 50.5
bad_usage --threshold 101

report
