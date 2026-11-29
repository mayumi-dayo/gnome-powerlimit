#!/bin/bash
# pls run as root!!
set -e
cd "$(dirname "$0")"
[[ $EUID -eq 0 ]] || { echo "Run with sudo" >&2; exit 1; }

install -m 755 powerlimit.sh powerlimit-watch.sh /usr/local/bin/
[[ -f /etc/powerlimit.conf ]] || install -m 644 powerlimit.conf /etc/powerlimit.conf
install -m 644 systemd/powerlimit.service systemd/powerlimit-watch.service /etc/systemd/system/

systemctl daemon-reload
systemctl enable --now powerlimit.service powerlimit-watch.service

if [[ -n "${SUDO_USER:-}" ]]; then
  dest="$(getent passwd "$SUDO_USER" | cut -d: -f6)/.local/share/gnome-shell/extensions/powerlimit@mei"
  mkdir -p "$dest"
  cp -r powerlimit@mei/. "$dest/"
  chown -R "$SUDO_USER": "$dest"
  echo "extension installed! pls re login, then: gnome-extensions enable powerlimit@mei or use the gui or whatever"
fi

/usr/local/bin/powerlimit.sh status
