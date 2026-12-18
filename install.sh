#!/usr/bin/env bash
# install.sh — makes earthdesk run on its own:
#   • every 10 minutes, at hh:02, hh:12, hh:22, hh:32, hh:42 and hh:52;
#   • whenever you log in.
#
# Usage:
#   ./install.sh               # install
#   ./install.sh --uninstall   # uninstall
#
# Uses a systemd user timer (no sudo needed) and a graphical-session
# autostart entry.

set -euo pipefail

NAME="earthdesk"
SCRIPT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/earthdesk.sh"
UNIT_DIR="${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user"
AUTOSTART_DIR="${XDG_CONFIG_HOME:-$HOME/.config}/autostart"

uninstall() {
  systemctl --user disable --now "$NAME.timer" 2>/dev/null || true
  rm -f "$UNIT_DIR/$NAME.service" "$UNIT_DIR/$NAME.timer" "$AUTOSTART_DIR/$NAME.desktop"
  systemctl --user daemon-reload
  rm -rf "${XDG_CACHE_HOME:-$HOME/.cache}/$NAME"
  echo "earthdesk removido."
}

if [[ "${1:-}" == "--uninstall" ]]; then uninstall; exit 0; fi

[[ -f "$SCRIPT" ]] || { echo "não encontrei $SCRIPT" >&2; exit 1; }
chmod +x "$SCRIPT"
mkdir -p "$UNIT_DIR" "$AUTOSTART_DIR"

# Service: runs the script once. If it fails (e.g. network not up yet right
# after boot), it retries after 1 minute.
cat > "$UNIT_DIR/$NAME.service" <<EOF
[Unit]
Description=earthdesk — satellite imagery wallpaper
After=graphical-session.target network-online.target
StartLimitIntervalSec=600
StartLimitBurst=5

[Service]
Type=oneshot
ExecStart=$SCRIPT
Restart=on-failure
RestartSec=60
EOF

# Timer: hh:02, hh:12, hh:22, hh:32, hh:42, hh:52.
cat > "$UNIT_DIR/$NAME.timer" <<EOF
[Unit]
Description=earthdesk every 10 minutes (hh:02, hh:12, ...)

[Timer]
OnCalendar=*-*-* *:02/10:00
AccuracySec=1s
Persistent=true

[Install]
WantedBy=timers.target
EOF

# On graphical login: pass the session variables to systemd (so the script
# knows which desktop environment is running) and run the script right away.
cat > "$AUTOSTART_DIR/$NAME.desktop" <<EOF
[Desktop Entry]
Type=Application
Name=earthdesk
Comment=Updates the wallpaper with satellite images
Exec=sh -c 'systemctl --user import-environment DISPLAY WAYLAND_DISPLAY XDG_CURRENT_DESKTOP DESKTOP_SESSION DBUS_SESSION_BUS_ADDRESS XAUTHORITY 2>/dev/null; systemctl --user start $NAME.service'
X-GNOME-Autostart-enabled=true
NoDisplay=true
EOF

systemctl --user import-environment DISPLAY WAYLAND_DISPLAY XDG_CURRENT_DESKTOP \
  DESKTOP_SESSION DBUS_SESSION_BUS_ADDRESS XAUTHORITY 2>/dev/null || true
systemctl --user daemon-reload
systemctl --user enable --now "$NAME.timer"
systemctl --user start --no-block "$NAME.service"

echo
echo "earthdesk instalado ✔"
echo "  script:            $SCRIPT"
echo "  próximas execuções: systemctl --user list-timers $NAME.timer"
echo "  ver o que aconteceu: journalctl --user -u $NAME.service -n 30"
echo "  remover:           ./install.sh --uninstall"