# Setting up a unit

From a blank SD card to krausen height in Home Assistant, for a unit that
arrives built and calibrated: the housing with the camera, the Pi and the
lamp, on its own lid and sight glass.

**The calibration belongs to this camera module as it sits against the
aluminium plate**, so that stack must not move. Taking it apart means a new
calibration on the stage, which only the original rig can do. The lid and
sight glass come with the unit, so nothing in the optical path changes.

The housing does have to be opened once, to put the SD card in the Pi. It is
two halves, and opening it is safe as long as nothing in the camera's stack
moves:

- **Lift off the half with the ventilation grille.** The Pi, the aluminium
  plate, the camera, the insulation between camera and Pi, and the camera
  ribbon all stay in the other half. The plate and the insulation are glued
  there so that they cannot come with the lid half.
- **Leave the ribbon alone.** It runs inside the half that stays, so it never
  needs handling. Mind it while the card goes in, so it is not pushed or
  pulled out of place.
- **Do not touch the camera module or the plate**, and do not loosen anything
  that holds the module against the plate.
- **Close it the same way.** Put the grille half back without force, and do
  not tighten the screws harder than they were.

After a first power-up the camera may hang a few times in the first days while
connectors settle through a thermal cycle. Each recovers by itself.

## What you need

- A microSD card, 16 GB or more.
- A computer with `ssh`, `rsync` and `git`: macOS or Linux, or WSL on Windows.
- [Raspberry Pi Imager](https://www.raspberrypi.com/software/).
- Home Assistant with an MQTT broker (the Mosquitto add-on will do) and an
  MQTT user for the camera.
- Optional but recommended: an SMB share on a NAS for the archive.
- A 12 V DC supply, the unit's only input. The lamp runs on 12 V directly,
  and a Pimoroni Wide Input SHIM steps it down for the Pi. 1 A is plenty.

## 1. Write the card

In Raspberry Pi Imager, choose **Raspberry Pi Zero 2 W** and **Raspberry Pi OS
Lite (64-bit)**, Debian 13 Trixie. Then edit the settings:

| setting | value |
|---|---|
| hostname | `krausencamera` |
| username | **`pi`**: the services run as pi from `/home/pi` |
| password | anything; you will log in with a key |
| WiFi | your network, **2.4 GHz** (the Zero 2 W has no 5 GHz) |
| locale | your time zone; batch folders are named in local time |
| SSH | enabled, **public-key authentication only**, with your public key |

Nothing else goes on the card by hand. Everything the camera needs is copied
over SSH by the install script in step 3.

Put the card in the Pi and power it up. The first boot takes a few minutes.

## 2. Reach it

Every command goes through an SSH alias. In `~/.ssh/config`:

```
Host krausencamera
    HostName krausencamera.local
    User pi
    IdentityFile ~/.ssh/id_ed25519
```

Use the Pi's IP address instead if `.local` names do not resolve on your
network, and give it a fixed address in the router. Then:

```bash
ssh krausencamera 'sudo -n true && echo OK'
```

`OK` means passwordless sudo is in place, which the install needs. If it asks
for a password, see *Access* in [`CLAUDE.md`](../CLAUDE.md).

## 3. Install

```bash
git clone https://github.com/lovekull76/krausencamera.git
cd krausencamera
cp src/mqtt.example.json ~/krausencamera-mqtt.json   # outside the repository
# edit it: the broker's address, the camera's MQTT user and password
setup/install.sh --mqtt ~/krausencamera-mqtt.json --nas //<nas-address>/<share>
```

It installs the packages (10-20 minutes, mostly picamera2), copies the code,
the calibration and the services, and asks for the NAS user and password.
It then reboots once, to switch on the temperature sensor's bus. **Run the
same command again after the reboot.** It should then change nothing and only
check that the plate sensor answers, the service runs, the live view answers
and the NAS is mounted.

The script can be run again at any time. It only changes what differs from
the repository, and it never overwrites the calibration or the measurements.
`--check` reports what it would do without doing it.

> **Leave out `--nas` only if you mean to.** Without a NAS the archive stays
> on the card and is never pruned. That is ~250 MB a day while the service
> runs (~270 MB measured, frames and their half-size copies), so a 32 GB
> card is full in under three months.

## 4. In Home Assistant

The camera appears by itself under **Settings → Devices → MQTT** as
*Krausencamera*:

| entity | what it is |
|---|---|
| *Krausen height* | mm above the fill level; empty unless the point is valid |
| *Distance to surface* | mm from the lid's underside to whatever it sees |
| *Status* | `ok`, `warming up`, `in the neck`, `beyond calibration`, `no focus`, `lamp off` |
| *Last measurement* | when the last point was taken. **Watch this one** to see that it is alive |
| *Measurement stalled*, *In the neck* | problems worth an automation |
| *Start new batch*, *Set zero at fill level* | buttons |
| *Recording* | five minutes of video into the batch |
| *Measurement interval* | 2–60 min, 5 by default |

The live view is at `http://krausencamera/`, from any browser on the network.

## 5. A batch

1. **Fit the lid and power up well before you need a reading.** After every
   start the camera warms up for up to 75 minutes, and *Status* says
   `warming up`. A cold camera reads up to 10 mm wrong, so a zero taken during
   the warm-up is off by that much. If you can, put the camera on the lid
   several hours ahead: after the housing had been lifted and set back on the
   sight glass, the reading crept 1.4 mm over eleven hours before it settled.
2. **Press *Start new batch*.** It opens a new folder, and it clears the zero.
3. **Fill.** The zero has to lie inside the calibration, which runs to
   158 mm below the lid's underside. **105 to 130 mm is best**: the model fits
   best there, and it leaves ~80-100 mm of room for foam. Beyond 130 mm the
   reading leans on tabulated corrections. The calibration was taken on an
   F80, and the F40 has the same diameter and lid, so a litre is 5 mm of
   level in both. Check *Distance to surface* before you zero. `beyond
   calibration` means the fill is too low, and the zero will be refused.
4. **Press *Set zero at fill level* once *Status* is `ok`.** The zero needs a
   few bubbles or a little foam to focus on. A glassy surface reads `no focus`
   and gives no value, so wait for the first bubbles. You can zero again later,
   for example after pitching, or a few hours on if the camera went on the lid
   just before filling. Every zero is logged.
5. **Watch.** Krausen is measured from the zero up to about 25 mm below the lid,
   so ~95 mm of foam. Nearer than that the lens runs into its end stop, and
   *In the neck* switches on: it means a blow-off is close, and that warning
   needs no calibration.

Each batch ends up on the NAS as `<share>/krausencamera/<date_time>/`, with
every frame, every measurement, every zero and the recordings. It also gets a
`timelapse.html` that plays the frames above the krausen curve and can export
a film.

## Keep it running

- **Do not touch the USB port while the service runs.** A replugged cable once
  hung the camera.
- **Do not knock the housing during a batch.** It rests on the sight glass
  under its own weight, unclamped, and once moved it takes hours to settle
  again (see *A batch*, step 1).
- **Stop the service before updating**, then update by hand:
  `sudo systemctl stop krausencamera && sudo apt update && sudo apt full-upgrade`.
  Automatic updates are off on purpose: the package lists push the camera
  into swap, and a camera in swap hangs.
- **A camera hang recovers by itself** in about 30 s, and five in ten minutes
  reboot the Pi. If *Measurement stalled* stays on, look at
  `ssh krausencamera 'journalctl -u krausencamera --since -1h'`.
- **To update the code**, pull the repository and run `setup/install.sh`
  again. Never `rsync --delete` into `~/krausencamera`: the zero, the
  credentials and the measurements live there and nowhere else.

The rest is in [`systemd/README.md`](../systemd/README.md). What was measured
along the way, and why the instrument works as it does, is in
[`CLAUDE.md`](../CLAUDE.md).
