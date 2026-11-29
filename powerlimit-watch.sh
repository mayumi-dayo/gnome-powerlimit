#!/bin/bash
set -u

APPLY="${APPLY:-/usr/local/bin/powerlimit.sh}"
CONF="${CONF:-/etc/powerlimit.conf}"

cfg() { # key default
  local v=""
  [[ -r "$CONF" ]] && v=$(sed -n "s/^[[:space:]]*$1[[:space:]]*=[[:space:]]*\([0-9][0-9]*\).*/\1/p" "$CONF" | tail -n1)
  echo "${v:-$2}"
}
delay() { cfg APPLY_DELAY 2; }

pending=""
trigger() {
  [[ -n "$pending" ]] && kill "$pending" 2>/dev/null
  ( sleep "$(delay)"; "$APPLY" apply ) &
  pending=$!
}

# the ec/firmware may rewrite the limit on its own; this periodically overwrites it
(
  while :; do
    i=$(cfg CHECK_INTERVAL 60); (( i < 5 )) && i=5
    sleep "$i"
    "$APPLY" check
  done
) &
periodic=$!
trap 'kill "$periodic" 2>/dev/null' EXIT

# re-apply at startup
trigger

# watch:
#  - properties changed on the PPD API (power profiles daemon, ppd-tuned)
#  - tuned's own profile_changed signal
exec 3< <(busctl --system monitor \
  --match="type='signal',path='/net/hadess/PowerProfiles',member='PropertiesChanged'" \
  --match="type='signal',path='/org/freedesktop/UPower/PowerProfiles',member='PropertiesChanged'" \
  --match="type='signal',interface='com.redhat.tuned.control',member='profile_changed'" 2>/dev/null)

while read -r -u 3 line; do
  [[ "$line" == *Member=PropertiesChanged* || "$line" == *Member=profile_changed* ]] && trigger
done

exit 1
