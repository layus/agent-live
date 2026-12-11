# agent-live prelude: sourced by the command the hook rewrites.
#   . prelude.zsh <id> [<logdir>]
# Defines the helpers the rewritten command uses; the agent's command itself
# stays inline in the rewritten command, so permission checks still see it.

export AGENT_LIVE_ID=$1
export AGENT_LIVE_LOGDIR=${2:-${AGENT_LIVE_DIR:-$HOME/.local/state/agent-live}}
__al_log=$AGENT_LIVE_LOGDIR/$AGENT_LIVE_ID.log
__al_all=$AGENT_LIVE_LOGDIR/all.log
__al_shims=$AGENT_LIVE_LOGDIR/shims
__al_t0=$(date +%s%N)
__al_done=

# Watchdog in its own session, polling every second:
# - if this command's log passes 1 GB (runaway output, or a command reading
#   the log it is logged to), empty it and all.log: that also ends such a loop,
#   since the reader finds itself past the end of the file;
# - if this shell dies without writing its footer (interrupt, SIGKILL), write
#   an "interrupted" footer for it.
setsid -f sh -c '
  while kill -0 "$1" 2>/dev/null; do
    sleep 1
    if [ "$(stat -c %s "$2" 2>/dev/null || echo 0)" -gt "$5" ]; then
      : > "$2"; : > "$3"
      printf "\033[1;31m[agent-live: log passed %s bytes, emptied it and all.log]\033[0m\n" "$5" | tee -a "$2" >> "$3"
    fi
  done
  if [ -e "$2.done" ]; then rm -f "$2.done"; exit; fi
  s=$(( ($(date +%s%N) - $4) / 1000000000 ))
  printf "\033[1;31m└─ interrupted: shell killed after %ss\033[0m\n" "$s" | tee -a "$2" >> "$3"
' _ $$ "$__al_log" "$__al_all" "$__al_t0" "${AGENT_LIVE_MAX_LOG:-1073741824}" </dev/null >/dev/null 2>&1

__al_note() { printf '\e[2m%s\e[0m\n' "$1" | tee -a "$__al_log" >> "$__al_all"; }

# Copy of the whole command's stdout/stderr into the logs.
__al_tee() { tee -a "$__al_log" "$__al_all"; }

# Inserted before trailing filters: `cmd | __al_cap | tail -20`.
# -p: keep logging after `head` stops reading. __al_cap_np for endless producers.
__al_cap()    { tee -p -a "$__al_log" "$__al_all"; }
__al_cap_np() { tee -a "$__al_log" "$__al_all"; }

# Replaces `> F` / `>> F`: F gets the same bytes, the log a capped text copy.
__al_sink() {
  grep --line-buffered -I '' |
    awk -v cap=10485760 '{ n += length($0) + 1
                           if (n > cap) { print "[agent-live: output capped at 10 MB]"; exit }
                           print; fflush() }' |
    tee -a "$__al_log" >> "$__al_all"
}
__al_to() {
  if [[ $1 == -a ]]; then tee -p >(__al_sink) >> "$2"
  else tee -p >(__al_sink) > "$1"; fi
}

__al_tapped() { local s=$1; __al_note "── agent saw: … | $2"; return $s; }

__al_end() {
  local s=$1 ms
  [[ -n $__al_done ]] && return $s
  __al_done=1; : > "$__al_log.done"
  ms=$(( ($(date +%s%N) - __al_t0) / 1000000 ))
  printf '\e[1;36m└─ exit=%s · %d.%ds\e[0m\n' $s $((ms/1000)) $((ms%1000/100)) |
    tee -a "$__al_log" >> "$__al_all"
  return $s
}

# Inside the command, `rtk` finds the shims first, so the raw output of the
# programs it runs is logged before RTK filters it. When rtk writes straight
# to the agent, its summary bypasses the log (the raw output is already
# there); if no shim fired, the summary is logged instead.
rtk() {
  if [[ -n ${__al_p:-} && /dev/fd/1 -ef /dev/fd/$__al_p ]]; then
    local m=$__al_log.tap.$RANDOM a=$__al_log.agent.$RANDOM s
    AGENT_LIVE_TAPMARK=$m AGENT_LIVE_TAP=1 PATH=$__al_shims:$PATH \
      command rtk "$@" > >(tee "$a" >&$__al_o); s=$?
    if [[ -e $m ]]; then __al_note "── agent saw: RTK summary, $(wc -l < "$a") lines (rtk ${1:-})"
    else tee -a "$__al_log" < "$a" >> "$__al_all"; fi
    rm -f "$m" "$a"; return $s
  fi
  AGENT_LIVE_TAP=1 PATH=$__al_shims:$PATH command rtk "$@"
}

# __al_p: the pipe to __al_tee, to tell "rtk writes to the agent" from
# "rtk writes into a pipe/substitution". Closed at the end or tee never ends.
__al_begin() { exec {__al_p}>&1; }
__al_close() { local s=$1; exec {__al_p}>&-; return $s; }

exec {__al_o}>&1                  # the agent's real stdout
trap '__al_end $?' EXIT
