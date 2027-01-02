# Machine-specific env (loaded before interactive check so tools like
# VSCode CMake extension see these variables in non-interactive shells)
[[ -f ~/.bashrc.local ]] && . ~/.bashrc.local

# Rust (rustup)
[[ -f ~/.cargo/env ]] && . ~/.cargo/env

# Local scripts. Moved to the front even when inherited, since a parent shell may
# have ~/.cargo/bin ahead and the cargo wrapper in here must win over rustup's.
if [[ -d ~/.local/bin ]]; then
    _path=":$PATH:"
    # Adjacent duplicates share a colon, so one pass can leave an entry behind.
    while [[ $_path == *":$HOME/.local/bin:"* ]]; do
        _path=${_path//":$HOME/.local/bin:"/:}
    done
    _path=${_path#:}
    _path=${_path%:}
    PATH="$HOME/.local/bin${_path:+:$_path}"
    unset _path
fi

# Editor
export EDITOR=micro
export VISUAL=micro

# If not running interactively, don't do anything
case $- in
    *i*) ;;
      *) return;;
esac

# History
HISTCONTROL=ignoreboth
shopt -s histappend
HISTSIZE=1000
HISTFILESIZE=2000

# Check window size after each command
shopt -s checkwinsize

# Make less more friendly for non-text input files
[ -x /usr/bin/lesspipe ] && eval "$(SHELL=/bin/sh lesspipe)"

# Enable color support of ls and add handy aliases
if [ -x /usr/bin/dircolors ]; then
    test -r ~/.dircolors && eval "$(dircolors -b ~/.dircolors)" || eval "$(dircolors -b)"
    alias ls='ls -A --color=auto'
    alias grep='grep --color=auto'
    alias fgrep='fgrep --color=auto'
    alias egrep='egrep --color=auto'
fi

alias ll='ls -alF'
alias la='ls -A'
alias l='ls -CF'
alias python='python3'

# Enable programmable completion
if ! shopt -oq posix; then
  if [ -f /usr/share/bash-completion/bash_completion ]; then
    . /usr/share/bash-completion/bash_completion
  elif [ -f /etc/bash_completion ]; then
    . /etc/bash_completion
  fi
fi

# just recipe-name completion (dynamic; clap_complete engine)
command -v just >/dev/null 2>&1 && eval "$(just --completions bash)"

# Auto-start tmux to manage the terminal's panes and windows.
# Skipped inside coder workspaces and containers — the host's tmux is
# already the multiplexer there. Also skipped without a usable TERM: WSL's
# systemd boot runs a hidden login shell that can never attach, so its session
# would run autogo unseen.
if [[ $- == *i* ]] && [[ ${TERM:-dumb} != dumb ]] && command -v tmux &>/dev/null && [[ -z "$TMUX" ]] && [[ -z "$IN_CONTAINER" ]] && [[ -z "$VSCODE_RESOLVING_ENVIRONMENT" ]] && [[ -z "$CODER_AGENT_TOKEN" ]]; then
    _tmux_cleanup() {
        trap '' EXIT HUP TERM
        local ordinary
        if ordinary=$(tmux list-sessions -F '#{?@lab_hidden,,#{session_name}}' 2>/dev/null) &&
            ! grep -Eqv '^($|'"$$"')$' <<< "$ordinary"; then
            tmux kill-server 2>/dev/null
        else
            tmux kill-session -t "=$$" 2>/dev/null
        fi
        # A popup's client may still be detaching after the main session closes.
        local attempt sessions
        for attempt in {1..10}; do
            sessions=$(tmux -L popup display-message -p '#{server_sessions}' 2>/dev/null) || return 0
            [[ "$sessions" == 0 ]] && break
            sleep 0.1
        done
        tmux -L popup if-shell -F '#{==:#{server_sessions},0}' kill-server 2>/dev/null
    }
    trap _tmux_cleanup EXIT HUP

    # MSYS2: find and kill orphaned ConPTY processes (conhost.exe --headless,
    # cygwin-console-helper) whose parent no longer exists — leftover from tmux
    # pane teardown. PowerShell avoids wmic/taskkill parsing issues in MSYS2 bash.
    if [[ "$OSTYPE" == "msys" || "$OSTYPE" == "mingw"* ]]; then
        _kill_conpty_orphans() {
            local _s=/tmp/_conpty_cleanup_$$.ps1
            cat > "$_s" << 'PS'
$d = { -not (Get-Process -Id $_.ParentProcessId -ErrorAction SilentlyContinue) }
Get-CimInstance Win32_Process -Filter "Name='conhost.exe' AND CommandLine LIKE '%--headless%'" |
    Where-Object $d | ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
Get-CimInstance Win32_Process -Filter "Name='cygwin-console-helper.exe'" |
    Where-Object $d | ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
PS
            powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$(cygpath -w "$_s")" 2>/dev/null
            rm -f "$_s"
        }
        # Startup: clean orphans from previous crashed sessions (background)
        _kill_conpty_orphans &
    fi

    # Tag consumed by the autogo countdown at the end of this file.
    tmux new-session -d -s "$$" -e DOTFILES_AUTOGO=1 2>/dev/null
    # base-index race: a tab racing the server's config load lands its first
    # window at 0 (slow MSYS config eval makes this Windows-only). Bump 0->1.
    tmux move-window -d -s "$$:0" -t "$$:1" 2>/dev/null
    tmux attach-session -t "$$" 2>/dev/null
    while tmux has-session -t "$$" 2>/dev/null; do
        sleep 0.3
        tmux attach-session -t "$$" 2>/dev/null
    done

    # Post-loop: outer shell healthy here — reliable cleanup point
    [[ "$OSTYPE" == "msys" || "$OSTYPE" == "mingw"* ]] && _kill_conpty_orphans
    _tmux_cleanup
    exit 0
fi

shopt -s no_empty_cmd_completion

PROMPT_KEEP=1  # full dirs to keep before basename

__fish_pwd() {
	local p="${PWD/#$HOME/\~}"
	if [[ "$p" == "~" || "$p" == "/" ]]; then
		printf '%s' "$p"
		return
	fi
	local IFS='/'
	local -a parts
	read -ra parts <<< "$p"
	local n=${#parts[@]} keep=$((PROMPT_KEEP + 1))
	if (( n <= keep )); then
		printf '%s' "$p"
		return
	fi
	local r="${parts[0]}"
	for (( i=1; i < n-keep; i++ )); do
		r+="/${parts[i]:0:2}"
	done
	for (( i=n-keep; i < n; i++ )); do
		r+="/${parts[i]}"
	done
	printf '%s' "$r"
}

PS1='\[\033[6 q\]'             # steady-bar cursor; TUIs/tmux otherwise leave a block
PS1="$PS1"'\[\033]0;$TITLEPREFIX:$PWD\007\]' # set window title
PS1="$PS1"'\[\033[33m\]'       # change to brownish yellow
PS1="$PS1"'$(__fish_pwd)'      # fish-style abbreviated path

# Git prompt integration (platform-specific paths)
if test -z "$WINELOADERNOEXEC"; then
	if [[ "$OSTYPE" == "msys" || "$OSTYPE" == "mingw"* ]]; then
		# Git for Windows
		GIT_EXEC_PATH="$(git --exec-path 2>/dev/null)"
		COMPLETION_PATH="${GIT_EXEC_PATH%/libexec/git-core}"
		COMPLETION_PATH="${COMPLETION_PATH%/lib/git-core}"
		COMPLETION_PATH="$COMPLETION_PATH/share/git/completion"
	else
		# Linux
		COMPLETION_PATH="/usr/share/git-core/contrib/completion"
		[ -d "$COMPLETION_PATH" ] || COMPLETION_PATH="/usr/share/bash-completion/completions"
	fi

	if test -f "$COMPLETION_PATH/git-completion.bash"; then
		. "$COMPLETION_PATH/git-completion.bash" 2>/dev/null
	fi
	__git_branch() {
		local b
		b="$(git symbolic-ref --short HEAD 2>/dev/null)" \
			|| b="$(git rev-parse --short HEAD 2>/dev/null)" \
			|| return
		printf ' (%s)' "$b"
	}
	PS1="$PS1"'\[\033[36m\]'  # change color to cyan
	PS1="$PS1"'$(__git_branch)'
fi

PS1="$PS1"'\[\033[0m\]'        # change color
PS1="$PS1"'$ '                 # prompt: always $

export PS1

# direnv: load per-directory .envrc (e.g. a per-worktree ccache env). After PS1
# so its PROMPT_COMMAND hook installs after the prompt is built. The
# interactive pane shell loads .envrc before launching claude, so claude's
# (non-interactive) shells inherit the env too.
command -v direnv >/dev/null 2>&1 && eval "$(direnv hook bash)"

# A shell cd changes the replay cwd without a tmux event.
if [[ -n ${TMUX:-} && -r /proc/$$/stat && -x ~/.local/bin/tmux-state.sh ]]; then
    __tmux_state_pwd=$PWD
    __tmux_state_on_cd() {
        if [[ $PWD != "$__tmux_state_pwd" ]]; then
            __tmux_state_pwd=$PWD
            ( TMUX_STATE_COALESCE=1 ~/.local/bin/tmux-state.sh snapshot </dev/null >/dev/null 2>&1 & )
        fi
    }
    PROMPT_COMMAND+=(__tmux_state_on_cd)

    # Up-arrow in a pane replayed by `just go` recalls that pane's own commands:
    # each pane logs them to a file, which its next shell loads on top of the
    # shared history. The replay names the old pane's file in TMUX_PANE_HISTORY.
    __pane_history_init() {
        local from=${TMUX_PANE_HISTORY:-} pid=${TMUX%,*} stat fields file
        unset TMUX_PANE_HISTORY
        [[ ${TMUX%%,*} != */popup && -n ${TMUX_PANE:-} ]] || return
        pid=${pid##*,}
        read -r stat 2>/dev/null < "/proc/$pid/stat" || return
        read -ra fields <<< "${stat##*) }"
        file=${XDG_STATE_HOME:-$HOME/.local/state}/tmux-state/history/$pid-${fields[19]}/$TMUX_PANE
        ( umask 077; mkdir -p "${file%/*}" ) || return
        [[ -f $file ]] || cp -- "${from:-/dev/null}" "$file" 2>/dev/null
        if [[ -s $file ]]; then
            # just.sh prefixes the caller's pane id, which another server reuses.
            ( umask 077
              sed "s/JUST_CALLER_PANE='%[0-9]*' //" "$file" | uniq | tail -n 200 > "$file.$$" &&
                  mv -f -- "$file.$$" "$file" )
            __pane_history_load=1
        fi
        __pane_history=$file
    }
    # Bash reads the shared history after this file, so wait for the first prompt.
    __pane_history_on_prompt() {
        [[ -n ${__pane_history_load:-} ]] || return
        unset __pane_history_load
        history -r "$__pane_history"
    }
    # Log before the command runs: one still running when WSL stops counts too.
    __pane_history_log() {
        local entry
        umask 077
        entry=$(history 1)
        [[ ! $entry =~ ^\ *[0-9]+[*\ ]\ (.*)$ ]] || printf '%s\n' "${BASH_REMATCH[1]}" >> "$__pane_history"
    }
    __pane_history_init
    if [[ -n ${__pane_history:-} ]]; then
        PROMPT_COMMAND+=(__pane_history_on_prompt)
        PS0='$(__pane_history_log 2>/dev/null)'
    fi
fi

# Autogo: a terminal launch runs `just go` unless a key or Ctrl-C cancels within
# 2s. The tag lives in the session environment, so clear it first or every later
# pane in the session would count down too. Last in the file: Ctrl-C aborts the
# rest of the rc.
if [[ -n "${DOTFILES_AUTOGO:-}" ]]; then
    unset DOTFILES_AUTOGO
    tmux set-environment -u DOTFILES_AUTOGO 2>/dev/null
    printf 'just go in 2s — any key cancels'
    read -rsn1 -t 2
    _autogo_rc=$?
    printf '\r\e[K'
    (( _autogo_rc > 128 )) && just go
    unset _autogo_rc
fi

