#!/bin/bash
# Intel PL1/PL2 control via /sys/class/powercap (no MSR / /dev/mem access,
# so it works with kernel lockdown enabled).
#
# Usage:
#   powerlimit.sh apply        apply the saved limit (used by the systemd units)
#   powerlimit.sh check        like apply, but silent unless a value had to be
#                              corrected (used by the periodic watcher)
#   powerlimit.sh set <watts>  save + apply a limit
#   powerlimit.sh 1..9         legacy menu choices from the GNOME extension
#   powerlimit.sh 10 | 11      enable / disable Turbo Boost
#   powerlimit.sh status       show current limits

set -u

POWERCAP="${POWERCAP:-/sys/class/powercap}"
CONF="${CONF:-/etc/powerlimit.conf}"
KDIALOG_BIN="${KDIALOG_BIN:-kdialog}"
NO_TURBO_PATH="${NO_TURBO_PATH:-/sys/devices/system/cpu/intel_pstate/no_turbo}"

DEFAULT_LIMIT_W=25

cfg_get() { # key default
  local v=""
  [[ -r "$CONF" ]] && v=$(sed -n "s/^[[:space:]]*$1[[:space:]]*=[[:space:]]*\([0-9][0-9]*\)[[:space:]]*\(#.*\)\{0,1\}$/\1/p" "$CONF" | tail -n1)
  echo "${v:-$2}"
}

notify() {
  [[ -n "$KDIALOG_BIN" ]] && command -v "$KDIALOG_BIN" >/dev/null 2>&1 || return 0
  "$KDIALOG_BIN" --passivepopup "$1" 2 || true
}

# Package-level RAPL domains: the MSR one (intel-rapl:0) and the MMIO one
# (intel-rapl-mmio:0). Both must be set, the lower one wins.
domains() {
  local d
  for d in "$POWERCAP"/intel-rapl*:0; do
    [[ -r "$d/name" ]] || continue
    [[ "$(<"$d/name")" == package-* ]] && echo "$d"
  done
}

# Find constraint file index by its name (long_term = PL1, short_term = PL2)
constraint_file() { # domain name
  local f
  for f in "$1"/constraint_*_name; do
    [[ -r "$f" ]] || continue
    if [[ "$(<"$f")" == "$2" ]]; then
      f="${f%_name}_power_limit_uw"
      echo "$f"
      return 0
    fi
  done
  return 1
}

CHANGED=0
write_limit() { # file watts -> 0 if value read back matches
  local uw=$(( $2 * 1000000 ))
  [[ "$(<"$1")" == "$uw" ]] && return 0   # already correct, don't rewrite
  CHANGED=1
  { printf '%s\n' "$uw" > "$1"; } 2>/dev/null || return 1
  [[ "$(<"$1")" == "$uw" ]]
}

apply_limits() { # pl1_w pl2_w [quiet]
  local pl1="$1" pl2="$2" quiet="${3:-0}" d f ok=0 any=0 out="" warn=""
  CHANGED=0
  while read -r d; do
    [[ -n "$d" ]] || continue
    any=1
    if f=$(constraint_file "$d" short_term); then
      write_limit "$f" "$pl2" || warn+="warn: could not set PL2 on $d (locked by firmware?)"$'\n'
    fi
    if f=$(constraint_file "$d" long_term); then
      if write_limit "$f" "$pl1"; then
        out+="$(basename "$d"): PL1=${pl1}W PL2=${pl2}W"$'\n'
        ok=1
      else
        warn+="warn: could not set PL1 on $d (locked by firmware?)"$'\n'
      fi
    fi
  done < <(domains)
  if (( !any )); then echo "No RAPL package domain found in $POWERCAP" >&2; return 1; fi

  if (( quiet )); then
    # Only speak up when something was corrected, or on the first failure
    local marker="${RUNDIR:-/run}/powerlimit.fail"
    if [[ -n "$warn" ]]; then
      [[ -e "$marker" ]] || { : > "$marker" 2>/dev/null; printf '%s' "$warn" >&2; }
    else
      rm -f "$marker" 2>/dev/null
      (( CHANGED )) && printf 'limit had been changed externally (EC/firmware?), re-applied: %s' "$out"
    fi
  else
    printf '%s' "$out"; printf '%s' "$warn" >&2
  fi
  (( ok ))
}

apply_saved() { # [quiet]
  local pl1 pl2
  pl1=$(cfg_get LIMIT_W "$DEFAULT_LIMIT_W")
  pl2=$(cfg_get PL2_W "$pl1")
  apply_limits "$pl1" "$pl2" "${1:-0}"
}

save_limit() { # watts
  local tmp="$CONF.tmp"
  mkdir -p "$(dirname "$CONF")"
  { [[ -f "$CONF" ]] && grep -v '^[[:space:]]*LIMIT_W[[:space:]]*=' "$CONF"; echo "LIMIT_W=$1"; } > "$tmp" \
    && mv "$tmp" "$CONF"
}

set_turbo() { # no_turbo_value message
  if [[ ! -w "$NO_TURBO_PATH" ]]; then
    echo "Turbo Boost control is not writable: $NO_TURBO_PATH" >&2
    exit 1
  fi
  printf '%s\n' "$1" > "$NO_TURBO_PATH"
  notify "$2"
}

show_status() {
  local d f name
  while read -r d; do
    for f in "$d"/constraint_*_name; do
      name=$(<"$f")
      echo "$(basename "$d") $name: $(( $(<"${f%_name}_power_limit_uw") / 1000000 ))W"
    done
  done < <(domains)
  echo "saved LIMIT_W=$(cfg_get LIMIT_W "$DEFAULT_LIMIT_W") PL2_W=$(cfg_get PL2_W "(=LIMIT_W)")"
}

case "${1:-}" in
  apply)  apply_saved; exit $? ;;
  check)  apply_saved 1; exit $? ;;
  status) show_status; exit 0 ;;
  10) set_turbo 0 "Turbo Boost enabled"; exit 0 ;;
  11) set_turbo 1 "Turbo Boost disabled"; exit 0 ;;
  1) LIMIT=3 ;;  2) LIMIT=6 ;;  3) LIMIT=12 ;; 4) LIMIT=15 ;; 5) LIMIT=20 ;;
  6) LIMIT=25 ;; 7) LIMIT=30 ;; 8) LIMIT=35 ;; 9) LIMIT=40 ;;
  set)
    LIMIT="${2:-}"
    if ! [[ "$LIMIT" =~ ^[0-9]+$ ]] || (( LIMIT < 1 || LIMIT > 80 )); then
      echo "Usage: $0 set <1-80>" >&2; exit 1
    fi
    ;;
  *) echo "Usage: $0 {apply|check|status|set <watts>|1-11}" >&2; exit 1 ;;
esac

save_limit "$LIMIT" || { echo "Could not write $CONF" >&2; exit 1; }
# A PL2_W override in the config would no longer match a new limit; drop it.
sed -i '/^[[:space:]]*PL2_W[[:space:]]*=/d' "$CONF" 2>/dev/null
if apply_limits "$LIMIT" "$LIMIT"; then
  notify "PL1/PL2 applied (${LIMIT}W)"
else
  exit 1
fi
