#!/usr/bin/env bash
# MacBook Pro hardware quirks. Five independent fixes, see README.md for the
# evidence behind each:
#
#   audio  Cirrus CS8409 codec: never let PipeWire suspend the analog device,
#          because closing the playback side freezes the capture side.
#   input  The applespi keyboard reports vendor 0000, so libinput never tags it
#          internal, never pairs it with the touchpad, and disable-while-typing
#          silently does nothing. Palm rejection looks absent rather than weak.
#   power  No sleep mode on this hardware resumes. The lid does a clean
#          shutdown instead, and the sleep targets are masked so nothing else
#          can try.
#   bluetooth  Wi-Fi and Bluetooth share one Broadcom chip and their drivers
#          start at the same moment; when the Wi-Fi driver's chip reset lands
#          inside Bluetooth's power-up, Bluetooth is gone until a reboot. Wi-Fi
#          loads first, and a boot-time check restarts Bluetooth if it still
#          got no answer.
#   wifi   TEMPORARY, for a kernel regression: Ubuntu kernel 7.0.0-48 lets the
#          IOMMU refuse the Broadcom Wi-Fi card's reads, which hangs the card
#          for the rest of the boot. The card gets direct memory access until
#          a kernel is fixed; `sudo macbook-wifi-iommu test` says when that is.
#
# Only the audio fix can be per-user. libinput reads exactly one local file and
# systemd and modprobe config are system-wide, so the others always need root.
#
#     ./install.sh                 audio fix for this user (~/.config/wireplumber)
#     sudo ./install.sh --system   all five, system-wide
#     ./install.sh --remove        undo (same scope rules)
#     --audio / --input / --power / --bluetooth / --wifi   do only the named ones
set -euo pipefail

DIR="$(cd "$(dirname "$0")" && pwd)"
RULE="51-cs8409-no-suspend.conf"
QUIRK_SRC="$DIR/libinput/applespi-keyboard-integration.quirks"
QUIRK_DEST=/etc/libinput/local-overrides.quirks
MARK_BEGIN="# >>> fursman/Ubuntu macbook: applespi keyboard integration >>>"
MARK_END="# <<< fursman/Ubuntu macbook: applespi keyboard integration <<<"

SCOPE=user; REMOVE=0; PICKED=0
DO_AUDIO=0; DO_INPUT=0; DO_POWER=0; DO_BLUETOOTH=0; DO_WIFI=0
for a in "$@"; do
  case "$a" in
    --system) SCOPE=system ;;
    --user)   SCOPE=user ;;
    --remove) REMOVE=1 ;;
    --audio)  DO_AUDIO=1; PICKED=1 ;;
    --input)  DO_INPUT=1; PICKED=1 ;;
    --power)  DO_POWER=1; PICKED=1 ;;
    --bluetooth) DO_BLUETOOTH=1; PICKED=1 ;;
    --wifi)   DO_WIFI=1; PICKED=1 ;;
    -h|--help) sed -n '2,30p' "$0"; exit 0 ;;
    *) echo "unknown option: $a" >&2; exit 2 ;;
  esac
done
# Naming none of them means all of them.
if [ "$PICKED" = 0 ]; then DO_AUDIO=1; DO_INPUT=1; DO_POWER=1; DO_BLUETOOTH=1; DO_WIFI=1; fi

if [ "$SCOPE" = system ]; then
  [ "$EUID" -eq 0 ] || { echo "--system needs root: sudo ./install.sh --system" >&2; exit 1; }
  DEST=/etc/wireplumber/wireplumber.conf.d
  RESTART_AS="${SUDO_USER:-}"
else
  [ "$EUID" -ne 0 ] || { echo "run without sudo for a per-user install (or pass --system)" >&2; exit 1; }
  DEST="${XDG_CONFIG_HOME:-$HOME/.config}/wireplumber/wireplumber.conf.d"
  RESTART_AS=""
fi

# ---------------------------------------------------------------- audio ----
audio() {
  # Only meaningful on this codec. The rule itself also matches on it, so an
  # install elsewhere is harmless, just pointless.
  if ! grep -qs 'Vendor Id: 0x10138409' /proc/asound/card*/codec#* 2>/dev/null; then
    echo "!! no Cirrus CS8409 codec found; installing anyway (the rule matches on the codec id)"
  fi

  if [ "$REMOVE" = 1 ]; then
    if [ -f "$DEST/$RULE" ]; then
      rm -f "$DEST/$RULE"; echo ">> removed $DEST/$RULE"
    else
      echo ">> $DEST/$RULE was not installed"
    fi
  else
    install -d -m 0755 "$DEST"
    if cmp -s "$DIR/wireplumber/$RULE" "$DEST/$RULE"; then
      echo ">> $DEST/$RULE already up to date"
    else
      install -m 0644 "$DIR/wireplumber/$RULE" "$DEST/$RULE"
      echo ">> installed $DEST/$RULE"
    fi
  fi

  # WirePlumber reads its configuration at start, so restart the user's
  # instance. Anything playing at that moment hiccups for a second.
  restart() {
    if [ -n "$RESTART_AS" ]; then
      uid=$(id -u "$RESTART_AS")
      runuser -u "$RESTART_AS" -- env "XDG_RUNTIME_DIR=/run/user/$uid" \
        "DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/$uid/bus" \
        systemctl --user restart wireplumber.service
    else
      systemctl --user restart wireplumber.service
    fi
  }
  if restart 2>/dev/null; then
    echo ">> wireplumber restarted"
  else
    echo "!! could not restart wireplumber; log out and in, or run: systemctl --user restart wireplumber"
  fi
}

# ---------------------------------------------------------------- input ----
# libinput reads one local file, so this merges a marked block into it rather
# than dropping a file of its own. Idempotent, and --remove takes back exactly
# what was added.
# Drops our marked block, and also any earlier unmarked copy of the section
# (a hand-installed one, from before this installer existed). A quirks section
# runs from its [Header] line to the next [ or to EOF.
SECTION="$(grep -m1 '^\[' "$QUIRK_SRC")"
strip_block() {
  awk -v b="$MARK_BEGIN" -v e="$MARK_END" -v s="$SECTION" '
    $0==b {skip=1; next}
    $0==e {skip=0; next}
    skip  {next}
    $0==s {insec=1; next}
    insec && /^\[/ {insec=0}
    !insec {print}
  ' "$1"
}

input() {
  if [ "$EUID" -ne 0 ]; then
    echo "!! the input fix needs root (libinput only reads $QUIRK_DEST)"
    echo "   run: sudo $0 --input"
    return 0
  fi
  if ! grep -qs 'Apple SPI Keyboard' /proc/bus/input/devices; then
    echo "!! no 'Apple SPI Keyboard' on this machine; installing anyway (the rule matches on that name)"
  fi

  local tmp; tmp=$(mktemp)
  [ -f "$QUIRK_DEST" ] && strip_block "$QUIRK_DEST" > "$tmp"

  if [ "$REMOVE" = 1 ]; then
    if [ ! -f "$QUIRK_DEST" ] || ! grep -qsF "$MARK_BEGIN" "$QUIRK_DEST"; then
      echo ">> the libinput block was not installed"
    elif [ -s "$tmp" ] && grep -qv '^[[:space:]]*$' "$tmp"; then
      install -m 0644 "$tmp" "$QUIRK_DEST"; echo ">> removed the block from $QUIRK_DEST"
    else
      rm -f "$QUIRK_DEST"; echo ">> removed $QUIRK_DEST (nothing else was in it)"
    fi
  else
    { cat "$tmp"; echo "$MARK_BEGIN"; cat "$QUIRK_SRC"; echo "$MARK_END"; } > "$tmp.new"
    install -d -m 0755 /etc/libinput
    if cmp -s "$tmp.new" "$QUIRK_DEST"; then
      echo ">> $QUIRK_DEST already up to date"
    else
      install -m 0644 "$tmp.new" "$QUIRK_DEST"
      echo ">> installed the block into $QUIRK_DEST"
    fi
    rm -f "$tmp.new"
    # There is no reload: libinput reads quirks when a device joins its
    # context, and the compositor's context was built at login.
    echo ">> log out and back in for this to take effect"
  fi
  rm -f "$tmp"
}

# ---------------------------------------------------------------- power ----
SLEEP_TARGETS="sleep.target suspend.target hibernate.target hybrid-sleep.target suspend-then-hibernate.target"
GS_POWER=org.gnome.settings-daemon.plugins.power

# gsettings needs the user's session bus, not root's.
as_user() {
  local u="${SUDO_USER:-}" uid
  [ -n "$u" ] || return 0
  uid=$(id -u "$u")
  runuser -u "$u" -- env "XDG_RUNTIME_DIR=/run/user/$uid" \
    "DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/$uid/bus" "$@" 2>/dev/null || true
}

power() {
  if [ "$EUID" -ne 0 ]; then
    echo "!! the power fix needs root (systemd config is system-wide)"
    echo "   run: sudo $0 --power"
    return 0
  fi

  if [ "$REMOVE" = 1 ]; then
    systemctl unmask $SLEEP_TARGETS >/dev/null 2>&1 || true
    rm -f /etc/systemd/logind.conf.d/10-lid-poweroff.conf \
          /etc/systemd/system.conf.d/10-fast-shutdown.conf
    echo ">> unmasked the sleep targets and removed both drop-ins"
    if command -v gnome-shell >/dev/null 2>&1; then
      for k in lid-close-ac-action lid-close-battery-action \
               sleep-inactive-ac-type sleep-inactive-battery-type; do
        as_user gsettings reset "$GS_POWER" "$k"
      done
      echo ">> reset the GNOME lid and idle actions to their defaults"
    fi
  else
    install -d -m 0755 /etc/systemd/logind.conf.d /etc/systemd/system.conf.d
    install -m 0644 "$DIR/systemd/10-lid-poweroff.conf"  /etc/systemd/logind.conf.d/
    install -m 0644 "$DIR/systemd/10-fast-shutdown.conf" /etc/systemd/system.conf.d/
    echo ">> installed the logind and shutdown-timeout drop-ins"

    # Masked, not just disabled: a mask cannot be pulled in as a dependency,
    # so nothing -- desktop, upower, a stray script -- can start a suspend.
    systemctl mask $SLEEP_TARGETS >/dev/null 2>&1 || true
    echo ">> masked: $SLEEP_TARGETS"

    # The desktop has its own lid and idle handling that runs before logind's.
    if command -v gnome-shell >/dev/null 2>&1; then
      as_user gsettings set "$GS_POWER" lid-close-ac-action      shutdown
      as_user gsettings set "$GS_POWER" lid-close-battery-action shutdown
      as_user gsettings set "$GS_POWER" sleep-inactive-ac-type   nothing
      as_user gsettings set "$GS_POWER" sleep-inactive-battery-type nothing
      echo ">> GNOME lid actions set to shutdown, idle sleep off"
    fi
  fi

  # DefaultTimeoutStopSec needs a re-exec of pid 1. logind config is only read
  # at start, and restarting logind would take the session down with it, so
  # that half lands on the next boot.
  systemctl daemon-reexec 2>/dev/null || true
  echo ">> reboot for the logind change to take effect"
}

# ------------------------------------------------------------ bluetooth ----
BT_MODPROBE=/etc/modprobe.d/50-bluetooth-after-wifi.conf
BT_SCRIPT=/usr/local/sbin/macbook-bluetooth-retry
BT_UNIT=macbook-bluetooth-retry.service

bluetooth() {
  if [ "$EUID" -ne 0 ]; then
    echo "!! the bluetooth fix needs root (modprobe and systemd config are system-wide)"
    echo "   run: sudo $0 --system --bluetooth"
    return 0
  fi

  if [ "$REMOVE" = 1 ]; then
    systemctl disable --now "$BT_UNIT" >/dev/null 2>&1 || true
    rm -f "$BT_MODPROBE" "$BT_SCRIPT" "/etc/systemd/system/$BT_UNIT"
    systemctl daemon-reload
    echo ">> removed the load-order rule, the retry script and its unit"
    return 0
  fi

  if [ ! -d /sys/bus/serial/drivers/hci_uart_bcm ]; then
    echo "!! no hci_uart_bcm Bluetooth here; installing anyway (the check does nothing without one)"
  fi
  install -m 0644 "$DIR/bluetooth/50-bluetooth-after-wifi.conf" "$BT_MODPROBE"
  install -m 0755 "$DIR/bluetooth/macbook-bluetooth-retry" "$BT_SCRIPT"
  install -m 0644 "$DIR/bluetooth/$BT_UNIT" "/etc/systemd/system/$BT_UNIT"
  systemctl daemon-reload
  # Enabled, not started: the drivers are already loaded, so both halves of
  # this only mean something from the next boot. Neither module is in the
  # initramfs, so there is nothing to rebuild.
  systemctl enable "$BT_UNIT" >/dev/null 2>&1
  echo ">> installed the load-order rule, the retry script and its unit"
  echo ">> takes effect from the next boot"
}

# ----------------------------------------------------------------- wifi ----
# TEMPORARY. Exists for one kernel regression and is meant to be removed:
# `macbook-wifi-iommu status` says whether the running kernel still needs it.
WIFI_SCRIPT=/usr/local/sbin/macbook-wifi-iommu
WIFI_UNIT=macbook-wifi-iommu.service
WIFI_NOTICE=macbook-wifi-iommu-notice.service
WIFI_STATE=/var/lib/macbook-wifi-iommu

wifi() {
  if [ "$EUID" -ne 0 ]; then
    echo "!! the wifi fix needs root (it changes the card's IOMMU mode at boot)"
    echo "   run: sudo $0 --system --wifi"
    return 0
  fi

  if [ "$REMOVE" = 1 ]; then
    systemctl disable "$WIFI_UNIT" >/dev/null 2>&1 || true
    systemctl --global disable "$WIFI_NOTICE" >/dev/null 2>&1 || true
    rm -f "$WIFI_SCRIPT" "/etc/systemd/system/$WIFI_UNIT" "/etc/systemd/user/$WIFI_NOTICE"
    rm -rf "$WIFI_STATE"
    systemctl daemon-reload
    echo ">> removed the Wi-Fi IOMMU workaround, its units and its test record"
    echo ">> the card goes back behind the IOMMU at the next boot"
    return 0
  fi

  if ! grep -qs '^0x43a3$' /sys/bus/pci/devices/*/device; then
    echo "!! no BCM4350 Wi-Fi card here; installing anyway (the script does nothing without one)"
  fi
  install -m 0755 "$DIR/wifi/macbook-wifi-iommu" "$WIFI_SCRIPT"
  install -m 0644 "$DIR/wifi/$WIFI_UNIT" "/etc/systemd/system/$WIFI_UNIT"
  install -d -m 0755 /etc/systemd/user
  install -m 0644 "$DIR/wifi/$WIFI_NOTICE" "/etc/systemd/user/$WIFI_NOTICE"
  systemctl daemon-reload
  systemctl enable "$WIFI_UNIT" >/dev/null 2>&1
  systemctl --global enable "$WIFI_NOTICE" >/dev/null 2>&1
  # The unit only gets its turn before the driver at boot. Run the script now
  # as well, so a card that is already hung does not wait for a reboot; this
  # restarts the Wi-Fi driver unless the card is already switched over.
  "$WIFI_SCRIPT" | sed 's/^<[0-9]>//; s/^/>> /' || true
  echo ">> installed the Wi-Fi IOMMU workaround (temporary): $("$WIFI_SCRIPT" status | sed -n 1p)"
}

[ "$DO_AUDIO" = 1 ] && audio
[ "$DO_INPUT" = 1 ] && input
[ "$DO_POWER" = 1 ] && power
[ "$DO_BLUETOOTH" = 1 ] && bluetooth
[ "$DO_WIFI" = 1 ] && wifi
exit 0
