#!/bin/bash
# Set up a Krausencamera Pi from a freshly written Raspberry Pi OS Lite card.
#
# Run from a clone of this repository, on a computer with ssh and rsync:
#
#   setup/install.sh [--check] [--mqtt FILE] [--nas //HOST/SHARE] [HOST]
#
# HOST is the ssh alias, krausencamera by default. setup/README.md says how to
# write the card and what to do before and after.
#
# Safe to run again: every step looks before it acts, nothing on the Pi is
# overwritten that this script did not put there, and the services restart
# only if something changed. --check only reports what it would do.
set -euo pipefail
cd "$(dirname "$0")/.."

# The calibration of the unit this card is for. It belongs to one camera
# module in one housing: another unit needs its own, and its own plate sensor
# id and temperature coefficient in systemd/krausencamera.service.
MODEL=calib/af-model-20261013.csv

PACKAGES="python3-picamera2 python3-paho-mqtt python3-pil cifs-utils rsync"
UNITS="krausencamera.service krausencamera-arkiv.service krausencamera-arkiv.timer
       krausencamera-minne.service krausencamera-wifivakt.service"
ENABLE="krausencamera.service krausencamera-arkiv.timer
        krausencamera-minne.service krausencamera-wifivakt.service"
# Each of these pushed the camera service into swap, and a camera thread in
# swap is a frontend timeout. See systemd/README.md.
MASK="man-db.timer apt-daily.timer apt-daily-upgrade.timer"
W1='dtoverlay=w1-gpio,gpiopin=24'
SENSOR=$(grep -o -- '--lid-sensor [^ ]*' systemd/krausencamera.service | cut -d' ' -f2)

CHECK=0 MQTT='' NAS='' HOST=krausencamera
while [ $# -gt 0 ]; do
  case $1 in
    --check) CHECK=1 ;;
    --mqtt) MQTT=$2; shift ;;
    --nas) NAS=$2; shift ;;
    -h|--help) sed -n '2,13p' "$0"; exit 0 ;;
    -*) echo "unknown option $1" >&2; exit 2 ;;
    *) HOST=$1 ;;
  esac
  shift
done

CHANGED=0 REBOOT=0 RELOAD=0
say() { printf '%s\n' "$*"; }
die() { printf 'stopped: %s\n' "$*" >&2; exit 1; }
r() { ssh "$HOST" "$@"; }
# act DESCRIPTION COMMAND...: run it, or in --check only say it would.
act() {
  local what=$1; shift
  if ((CHECK)); then say "  would $what"; else say "  $what"; "$@"; fi
  CHANGED=1
}
# put LOCAL REMOTE MODE [sudo]: copy a file by stdin, so secrets never reach
# a command line, and never readable by others before its mode is set.
put() { r "${4:+sudo }sh -c 'umask 077; cat > $2 && chmod $3 $2'" < "$1"; }
J=/etc/systemd/journald.conf.d/50-persistent.conf
journal() {
  r "sudo mkdir -p ${J%/*}"
  put systemd/journald-50-persistent.conf $J 644 sudo
  r 'sudo systemctl restart systemd-journald && sudo journalctl --flush'
}
same() { r "cat $2 2>/dev/null" | cmp -s - "$1"; }

say "== $HOST"
r true || die "cannot reach $HOST over ssh"
[ "$(r whoami)" = pi ] || die "log in as pi: the services run as pi from /home/pi"
r 'sudo -n true' 2>/dev/null || die "no passwordless sudo for pi (CLAUDE.md, Access)"
[ "$(r uname -m)" = aarch64 ] || die "this needs the 64-bit Raspberry Pi OS"
r 'grep -q trixie /etc/os-release' || say "  warning: not Debian 13 Trixie, the only release tested"

say "== packages"
missing=$(r "for p in $PACKAGES; do dpkg -s \$p >/dev/null 2>&1 || echo \$p; done" | xargs)
# apt reading its lists is what swaps the camera out, so only when needed.
[ -z "$missing" ] || act "install $missing" r "sudo apt-get update -q \
  && sudo DEBIAN_FRONTEND=noninteractive apt-get install -y -q $missing"

say "== 1-Wire on GPIO24"
r "grep -qx '$W1' /boot/firmware/config.txt" \
  || { act "add $W1 to config.txt" r "printf '\n[all]\n%s\n' '$W1' \
         | sudo tee -a /boot/firmware/config.txt >/dev/null"; REBOOT=1; }

say "== code"
SYNC=(rsync -rlpt --exclude __pycache__ src/ "$HOST:krausencamera/")
# Never --delete: the folder also holds what exists only there.
[ -z "$("${SYNC[@]}" -n -i --checksum | grep -E '^(>f|cd)' || true)" ] \
  || act "copy src/ to ~/krausencamera" "${SYNC[@]}" --checksum

say "== calibration"
if ! r 'test -e krausencamera/af-model.csv'; then
  act "install $MODEL as af-model.csv" scp -q "$MODEL" "$HOST:krausencamera/af-model.csv"
elif ! same "$MODEL" krausencamera/af-model.csv; then
  say "  af-model.csv on the Pi is not $MODEL -- left alone"
fi

say "== MQTT"
if [ -n "$MQTT" ]; then
  [ -r "$MQTT" ] || die "cannot read $MQTT"
  same "$MQTT" krausencamera/mqtt.json \
    || act "install $MQTT as mqtt.json" put "$MQTT" krausencamera/mqtt.json 600
elif ! r 'test -e krausencamera/mqtt.json'; then
  # Without it the service exits at start, and five exits in ten minutes
  # reboot the Pi -- over and over.
  ((CHECK)) && say "  no mqtt.json: run again with --mqtt FILE" \
    || die "no mqtt.json on the Pi: run again with --mqtt FILE (src/mqtt.example.json)"
fi

say "== NAS"
if [ -n "$NAS" ]; then
  line=$(grep '^//' systemd/fstab-nas.txt | sed "s#^//[^ ]*#$NAS#")
  have=$(r "grep ' /mnt/krausen_cam ' /etc/fstab" || true)
  if [ -z "$have" ]; then
    act "mount $NAS at /mnt/krausen_cam" r "sudo mkdir -p /mnt/krausen_cam \
      && echo '$line' | sudo tee -a /etc/fstab >/dev/null"
    RELOAD=1
  elif [ "$have" != "$line" ]; then
    say "  /etc/fstab already mounts something else at /mnt/krausen_cam -- left alone"
  fi
  if ! r 'sudo test -e /etc/krausencamera-smb.cred'; then
    if ((CHECK)); then
      say "  would ask for the NAS user and password"
    else
      read -rp "  NAS user: " user
      read -rsp "  NAS password: " pass; echo
      act "store the NAS credentials" put <(printf 'username=%s\npassword=%s\n' "$user" "$pass") \
        /etc/krausencamera-smb.cred 600 sudo
    fi
  fi
elif ! r "grep -q ' /mnt/krausen_cam ' /etc/fstab"; then
  say "  no NAS given: the archive stays on the card and is never pruned"
fi

say "== services"
for u in $UNITS; do
  same "systemd/$u" "/etc/systemd/system/$u" \
    || { act "install $u" put "systemd/$u" "/etc/systemd/system/$u" 644 sudo; RELOAD=1; }
done
same systemd/journald-50-persistent.conf $J || act "keep the journal on the card" journal
((RELOAD)) && act "reload systemd" r "sudo systemctl daemon-reload \
  && sudo systemctl restart remote-fs.target"
for u in $ENABLE; do
  r "systemctl is-enabled -q $u" 2>/dev/null || act "enable $u" r "sudo systemctl enable -q $u"
done
tomask=''
for t in $MASK; do
  [ "$(r "systemctl is-enabled $t" 2>/dev/null || true)" = masked ] || tomask="$tomask $t"
done
[ -z "$tomask" ] || act "mask$tomask" r "sudo systemctl disable -q --now$tomask \
  && sudo systemctl mask -q$tomask"

say "== avahi"
# The gateway's device identification flooded the journal through this.
r "grep -qx 'publish-workstation=no' /etc/avahi/avahi-daemon.conf" \
  || act "stop publishing the workstation record" r "sudo sed -i \
       's/^#*publish-workstation=.*/publish-workstation=no/' /etc/avahi/avahi-daemon.conf \
       && sudo systemctl restart avahi-daemon"

if ((CHECK)); then
  ((CHANGED)) && say "== --check: the above would change" || say "== nothing to change"
elif ((REBOOT)); then
  say "== rebooting for the 1-Wire bus. Run this again afterwards: it should"
  say "   change nothing and check that everything works."
  r 'sudo systemctl reboot' || true
  exit 0
elif ((CHANGED)); then
  say "== restarting the services"
  r 'sudo systemctl restart krausencamera krausencamera-minne krausencamera-wifivakt \
     && sudo systemctl start krausencamera-arkiv.timer'
  sleep 20
fi

say "== checks"
ok=1
r "test -r /sys/bus/w1/devices/$SENSOR/temperature" \
  && say "  plate sensor $SENSOR: $(r "cat /sys/bus/w1/devices/$SENSOR/temperature") m°C" \
  || { say "  plate sensor $SENSOR NOT FOUND -- the temperature correction needs it"; ok=0; }
r 'systemctl is-active -q krausencamera' \
  && say "  service running" || { say "  service NOT running: journalctl -u krausencamera"; ok=0; }
r "python3 -c \"import urllib.request; urllib.request.urlopen('http://localhost/healthz', timeout=10)\"" \
  2>/dev/null && say "  live view answers on http://$HOST/" \
  || { say "  live view does not answer yet (it can take a minute after a start)"; ok=0; }
if r "grep -q ' /mnt/krausen_cam ' /etc/fstab"; then
  r 'timeout 45 ls /mnt/krausen_cam >/dev/null 2>&1' \
    && say "  NAS mounted" || { say "  NAS NOT reachable: check the share and credentials"; ok=0; }
fi
((ok)) && say "== ready. Next: setup/README.md, 'In Home Assistant'." || exit 1
