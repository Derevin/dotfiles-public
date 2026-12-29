#!/usr/bin/env bash

if [[ ${1:-} == --help || ${1:-} == -h ]]; then
    echo 'Run a shell command at idle CPU priority where supported.'
    echo 'Usage: idle-run.sh <quoted-command>'
    exit 0
fi

# Claude puts its shell setup ahead of the command in this argument.
if [[ $1 != *'IDLE_RUN=0 '* ]]; then
    chrt -i -p 0 "$$" >/dev/null 2>&1 || true
fi
exec bash -c "$1"
