#!/usr/bin/env bash
# Shared pane and window helpers for the tmux scripts and bindings. Source, don't execute.
#
# Two kinds of pane, told apart by mechanism rather than by what they run:
#
#   dispatch pane — runs one command and nothing else. Closes itself when the
#     command succeeds, holds when it fails so the error stays readable.
#   split pane — interactive, lives until its shell exits. Never holds: bash
#     exits with the last command's status, so `false` then Ctrl-D would leave
#     a corpse behind every ordinary close.
#
# A dispatch pane is split empty, told to hold, and only then handed its
# command. Handing it to split-window instead is a race a fast failure wins:
# the pane self-destructs before set-option lands, taking the error with it.

# next_window_name <base> — the first of <base>, <base>2, <base>3, … not open in
# the current session.
next_window_name() {
  local base=$1 name=$1 n=1 open
  open=$(tmux list-windows -F '#{window_name}') || return 1
  while grep -qxF -- "$name" <<< "$open"; do
    n=$((n + 1))
    name=$base$n
  done
  printf '%s\n' "$name"
}

# pane_layout_cell — "<w> <h> <x> <y> <window-w> <window-h>" of the active pane.
# A zoomed pane spans the window and reports itself at all four edges; the layout
# string keeps the unzoomed cells.
pane_layout_cell() {
  local reply id layout root rh cell
  reply=$(tmux display-message -p '#{pane_id} #{window_layout}') || return 1
  read -r id layout <<< "$reply"
  root=${layout#*,}   # drop the checksum: <window-w>x<window-h>,0,0<cells>
  rh=${root#*x}
  # Cells are WxH,X,Y for containers, WxH,X,Y,pane-id for panes.
  cell=$(grep -oE '[0-9]+x[0-9]+,[0-9]+,[0-9]+,[0-9]+' <<< "$layout" | grep -m1 -- ",${id#%}$") || return 1
  cell=${cell%,*}
  printf '%s %s %s\n' "${cell//[x,]/ }" "${root%%x*}" "${rh%%,*}"
}

# pane_split_before <anchor> — "-b" to open above the anchor, "" for below.
# The anchor's @split-dir tag decides; untagged, a small pane in the upper half
# grows upward so the new pane doesn't land off the bottom of the window.
# Advisory: a caller that owns a fixed layout passes its own side instead.
pane_split_before() {
  local anchor=$1 dir pos ptop pheight wheight
  dir=$(tmux show-options -pvt "$anchor" @split-dir 2>/dev/null)
  if [ "$dir" = up ]; then
    printf '%s' -b
  elif [ "$dir" != down ]; then
    pos=$(tmux display-message -t "$anchor" -p '#{pane_top} #{pane_height} #{window_height}' 2>/dev/null)
    read -r ptop pheight wheight <<< "$pos"
    if [ -n "$wheight" ] && (( ptop < wheight / 2 && pheight <= wheight / 2 )); then
      printf '%s' -b
    fi
  fi
  return 0
}

# pane_split [-h|-v] [-c <dir>] [-l <rows>] [-d] [--caller <pane>]
#            [--lab <lab> --checkout <path> --backend <backend>] <anchor> [cmd] [-- <split args>]
# An interactive split of <anchor>; prints the new pane id. Vertical splits pick
# their side with pane_split_before.
#
# Every axis is an option because the call sites agree on none of them: M-= is
# horizontal, the bindings hand the new pane focus while recipe dispatch detaches
# it, and only dispatch wants the pane tagged. Tagging is opt-in for a reason —
# @just_caller is what makes a pane an idle-reuse target for the next recipe, so
# a hand-made split must ask before it becomes a landing spot.
pane_split() {
  local dir_flag=-v start_dir="" rows="" detach="" caller="" lab="" checkout="" backend=""
  while [ $# -gt 0 ]; do
    case "$1" in
      -h|-v) dir_flag=$1; shift ;;
      -c) start_dir=$2; shift 2 ;;
      -l) rows=$2; shift 2 ;;
      -d) detach=-d; shift ;;
      --caller) caller=$2; shift 2 ;;
      --lab) lab=$2; shift 2 ;;
      --checkout) checkout=$2; shift 2 ;;
      --backend) backend=$2; shift 2 ;;
      *) break ;;
    esac
  done

  local anchor=$1 cmd=""
  shift
  if [ $# -gt 0 ] && [ "$1" != -- ]; then cmd=$1; shift; fi
  [ "${1:-}" = -- ] && shift

  local before=""
  [ "$dir_flag" = -v ] && before=$(pane_split_before "$anchor")

  local args=(split-window "$dir_flag" -P -F '#{pane_id}' -t "$anchor")
  [ -n "$before" ] && args+=("$before")
  [ -n "$detach" ] && args+=("$detach")
  [ -n "$rows" ] && args+=(-l "$rows")
  [ -n "$start_dir" ] && args+=(-c "$start_dir")
  # Caller extras before the command: split-window takes the command last.
  args+=("$@")
  [ -n "$cmd" ] && args+=("$cmd")

  local pane
  pane=$(tmux "${args[@]}") || return 1
  if [ -n "$lab" ]; then
    tmux set-option -pt "$pane" @lab "$lab"
    tmux set-option -pt "$pane" @lab_checkout "$checkout"
  fi
  [ -n "$backend" ] && tmux set-option -pt "$pane" @backend "$backend"
  [ -n "$caller" ] && tmux set-option -pt "$pane" @just_caller "$caller"
  printf '%s' "$pane"
}

# pane_dispatch_anchor <caller> — bottom-right pane in the caller's window,
# skipping dispatch panes so they don't split each other's rows, and panes under
# five rows, which can't give up three plus a border. No match: the caller.
# The window layout preserves unzoomed pane bounds as widthxheight,x,y,pane.
pane_dispatch_anchor() {
  local caller=$1 window anchor=""
  if window=$(tmux display-message -pt "$caller" '#{window_layout}' \; \
      list-panes -t "$caller" -f '#{!=:#{remain-on-exit},failed}' -F '#{pane_id}' 2>/dev/null); then
    anchor=$(awk '
      NR == 1 { layout = $0; next }
      { eligible[$1] = 1 }
      END {
        while (match(layout, /[0-9]+x[0-9]+,[0-9]+,[0-9]+,[0-9]+/)) {
          split(substr(layout, RSTART, RLENGTH), cell, /[x,]/)
          layout = substr(layout, RSTART + RLENGTH)
          id = "%" cell[5]
          if (!(id in eligible) || cell[2] < 5) continue
          right = cell[3] + cell[1]
          bottom = cell[4] + cell[2]
          if (!pane || right > best_right || (right == best_right && bottom > best_bottom)) {
            pane = id
            best_right = right
            best_bottom = bottom
          }
        }
        if (pane) print pane
      }
    ' <<< "$window")
  fi
  printf '%s\n' "${anchor:-$caller}"
}

# pane_dispatch <anchor> <cmd> [rows] [side] [dir] — open a dispatch pane,
# three rows by default. A split below releases its rows upward on close.
# Pass -b for a fixed layout that needs the pane above the anchor.
#
# dir reaches both the split and the respawn because each sets its own cwd.
pane_dispatch() {
  local anchor=$1 cmd=$2 rows=${3:-3} side=${4:-} dir=${5:-} pane
  local args=(split-window -v -d -P -F '#{pane_id}' -l "$rows" -t "$anchor")
  [ -n "$side" ] && args+=("$side")
  [ -n "$dir" ] && args+=(-c "$dir")
  pane=$(tmux "${args[@]}") || return 1
  pane_into_dispatch "$pane" "$cmd" "$dir"
}

# pane_into_dispatch <pane> <cmd> [dir] — turn an existing pane into a dispatch
# pane. The order is the whole point: hold first, run second.
pane_into_dispatch() {
  local pane=$1 cmd=$2 dir=${3:-}
  tmux set-option -pt "$pane" remain-on-exit failed
  local args=(respawn-pane -k -t "$pane")
  [ -n "$dir" ] && args+=(-c "$dir")
  args+=("$cmd")
  tmux "${args[@]}"
}
