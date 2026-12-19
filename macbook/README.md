# MacBook Pro -- the quirks this machine needs

Five small, hardware-specific fixes for a MacBook Pro running Ubuntu. They are
independent, all are inert on other hardware, and the first two are here for the
same reason: the symptom looked nothing like the cause. The fifth is
**temporary** -- a workaround for one kernel regression, built to say when it
can be removed.

Tested on a **MacBookPro14,1** (2017 13-inch, Kaby Lake), but none is tied to
that model -- one matches on an audio codec id, one on an input device name,
the Bluetooth one on the driver the controller is bound to, and the Wi-Fi one
on the card's PCI id.

```bash
./install.sh                        # audio fix, this user only, no sudo
sudo ./install.sh --system          # all five, system-wide
sudo ./install.sh --system --remove # undo
sudo ./install.sh --system --power  # only the named ones (--audio --input --power --bluetooth --wifi)
```

The top-level `setup.sh` runs all five on its own when the DMI vendor is
`Apple Inc.`, so a fresh install needs no extra step.

Only the audio fix can be per-user. libinput reads exactly one local file,
`/etc/libinput/local-overrides.quirks`, and systemd and modprobe configuration
are system-wide, so the other four always need root.

---

# 1. Palm rejection does nothing, because the keyboard has no vendor ID

The trackpad clicks and jumps constantly while you type. Every desktop reports
"disable while typing" as **on**. Turning it off and on again changes nothing,
because it was never running.

## Why

libinput only suppresses a touchpad while you type when it can **pair** that
touchpad with a keyboard tagged *internal*. An external keyboard should not
silence your trackpad, so the pairing is deliberate and the tag is the gate.

libinput ships a rule for precisely this keyboard:

```
[Apple Internal Keyboard (SPI)]
MatchUdevType=keyboard
MatchBus=spi
MatchVendor=0x05AC
AttrKeyboardIntegration=internal
```

But the `applespi` driver does not report Apple's vendor id. It reports no
vendor at all:

```
$ grep -B4 'applespi/input0' /proc/bus/input/devices | grep -E '^I:|^N:'
I: Bus=001c Vendor=0000 Product=0000 Version=0000
N: Name="Apple SPI Keyboard"
```

`0x0000` is not `0x05AC`, so the rule never matches, the keyboard is never
tagged internal, no pairing happens, and disable-while-typing silently does
nothing. Nothing logs a warning; the feature simply has no keyboard to watch.

The same driver's *other* half was already worked around upstream. The touchpad
reports the **Synaptics** vendor `0x06cb`, and libinput carries a second quirk
for it with a comment saying so:

```
# The Linux applespi driver currently uses the Synaptics vendor for some reason
[Apple Laptop Touchpad (SPI) applespi driver]
MatchVendor=0x06CB
...
```

The keyboard half was missed. This is worth reporting upstream -- it affects
every applespi MacBook.

## It is not a tuning problem

Worth ruling out, because the obvious next move is to start moving thresholds.
The touchpad's shipped tuning is fine:

| | |
|---|---|
| contact size axis (`ABS_MT_TOUCH_MAJOR`) | 0 – 5000 |
| `AttrPalmSizeThreshold` from the shipped quirk | 1600, about a third of scale |
| geometry libinput derives | 135 x 84 mm, correct |

Nothing there needed changing. The palm-size machinery was correct and simply
never got the chance to run.

## The fix

`libinput/applespi-keyboard-integration.quirks` matches the keyboard **by
name**, which is stable and unique to this driver, and tags it internal:

```
[Apple SPI Keyboard (applespi, reports vendor 0000)]
MatchUdevType=keyboard
MatchBus=spi
MatchName=Apple SPI Keyboard
AttrKeyboardIntegration=internal
```

`install.sh --input` merges that into `/etc/libinput/local-overrides.quirks` as
a marked block, so it coexists with anything already in the file and `--remove`
takes back exactly what it added.

**Log out and back in afterwards.** There is no reload path: libinput reads
quirks when a device joins its context, and the compositor built its context at
login.

## Verifying

```bash
sudo libinput quirks list /dev/input/event4   # the Apple SPI Keyboard
```

Before the fix this prints nothing. After it:

```
AttrKeyboardIntegration=internal
```

Check the event number first, since it is not fixed:

```bash
grep -B6 'applespi/input0' /proc/bus/input/devices | grep -E '^N:|Handlers'
```

The touchpad, for contrast, was always getting its quirks:

```bash
sudo libinput quirks list /dev/input/event5
ModelAppleTouchpad=1
AttrSizeHint=104x75
AttrPalmSizeThreshold=1600
AttrTouchSizeRange=150:130
```

## Worth pairing with

This trackpad is large and your palms rest on it. Even with disable-while-typing
working, a tap that lands during a pause is still a click. Two settings make the
damage smaller:

- **`tap-and-drag`** turns a stray tap into a *drag*, which scrambles text rather
  than just moving the cursor. `configs/hypr/hyprland.lua` enables it in the
  `touchpad` block; set it to `false` on this hardware.
- **`tap-to-click`** off entirely is the belt-and-braces answer. The Force Touch
  trackpad has an excellent physical click, and a resting palm cannot trigger it.

---

# 2. Keep the sound card awake, or the microphone dies

On the MacBook Pro 14,1 (Cirrus **CS8409** HDA codec with the CS42L83
companion, `snd_hda_intel` with `power_save=1`), **closing the playback side of
the card freezes the capture side.** Whatever was recording keeps its stream:
ALSA still says it is running, PipeWire still reports the source `RUNNING`, no
xrun, no error. The samples just stop.

PipeWire suspends an idle sink 5 s after its last stream closes, so the
failure looks like this from any app that records without also playing:

```
t= 1s callbacks= 28  sink=IDLE       source=RUNNING     <- a 1 s chime just finished
t= 4s callbacks= 17  sink=IDLE       source=RUNNING
t= 5s callbacks= 13  sink=SUSPENDED  source=RUNNING     <- WirePlumber suspends the sink
t= 6s callbacks=  0  sink=SUSPENDED  source=RUNNING     <- capture is dead
t=18s callbacks=  0  sink=SUSPENDED  source=RUNNING
```

(Bare PortAudio capture stream, measured 2026-09-06. It reproduced to the
second every time; with a silent output stream held open, or with the rule
below, the callbacks never stop and the sink stays `IDLE`.)

A voice call is immune because its playback stream is always open. A voice
assistant, a dictation tool, or anything else that listens in silence is not:
its first long recording after any sound ends loses everything past the
five-second mark, and the stream never recovers on its own.

## The fix

`wireplumber/51-cs8409-no-suspend.conf` tells WirePlumber never to suspend the
analog nodes of this codec:

```
session.suspend-timeout-seconds = 0
```

It matches on `alsa.components` containing the codec id `HDA:10138409`, not on
a PCI path, so it does nothing on any other machine. The sink then idles
instead of suspending, which keeps the playback PCM open and the codec
powered. The cost is the runtime power saving on the codec while nothing is
playing; the DKMS driver this machine needs was never good at that anyway.

WirePlumber runs per user and reads its configuration at start, so the
installer restarts it; audio hiccups for a second.

## Verifying

Start something recording, play a short sound, and watch the sink for ten
seconds:

```bash
pw-play /usr/share/sounds/freedesktop/stereo/bell.oga
watch -n1 'pactl list sinks short | grep analog'
```

Without the rule it goes `IDLE` -> `SUSPENDED` at five seconds and the recorder
falls silent. With it, it stays `IDLE`.


---

# 3. Nothing resumes, so the lid powers off

Every sleep mode on this hardware is broken. Tested on MacBookPro14,1, Ubuntu
26.04, kernel 7.0, root on LUKS -> LVM -> ext4:

| mode | result |
|---|---|
| `deep` (S3) | journal ends at `PM: suspend entry (deep)` and never resumes. Four attempts, four failures. |
| `s2idle` | same, ends at `PM: suspend entry (s2idle)`. Keyboard and power button both dead afterwards; only a long power hold and a cold boot recovers it. |
| hibernate, `platform` | firmware bounces it. `Preparing to enter system sleep state S4` is followed immediately by `Waking up from system sleep state S4`. |
| hibernate, `shutdown` | powers down, and on the way back the LUKS passphrase is accepted and then the screen goes black. Never restores. |

A trap worth knowing: writing `/sys/power/disk` by hand does nothing, because
`systemd-sleep` writes its own `HibernateMode=` into that file immediately
before hibernating. Test by setting `HibernateMode=` in
`/etc/systemd/sleep.conf`, not by poking sysfs.

So the machine is on, or it is off. The lid does a clean shutdown. That turns
out to be better for battery and for security anyway, and on a machine that
boots to a LUKS prompt in a few seconds it is a small loss.

## The fix

Two drop-ins and a mask:

- `systemd/10-lid-poweroff.conf` -> `/etc/systemd/logind.conf.d/`. Powers off on
  lid close in **all three** variants, because "docked" and "on external power"
  are separate settings and a default in either means the lid still suspends
  there. `LidSwitchIgnoreInhibited=yes` is what stops the desktop taking the lid
  event for itself and suspending anyway.
- `systemd/10-fast-shutdown.conf` -> `/etc/systemd/system.conf.d/`. Bounds
  `DefaultTimeoutStopSec` to 10s, down from Ubuntu's 90s. Once the lid means a
  real shutdown, one stuck unit can otherwise leave the machine half-off in a
  bag with the fans running.
- The five sleep targets are **masked**, not disabled: `sleep.target`,
  `suspend.target`, `hibernate.target`, `hybrid-sleep.target`,
  `suspend-then-hibernate.target`. A mask cannot be pulled in as a dependency,
  so nothing -- the desktop, upower, a stray script -- can start a suspend.
- On GNOME, `lid-close-ac-action` and `lid-close-battery-action` are set to
  `shutdown` and both `sleep-inactive-*-type` keys to `nothing`, because the
  desktop has its own lid and idle handling that runs ahead of logind's.

`DefaultTimeoutStopSec` takes effect on a `daemon-reexec`, which the installer
does. **The logind change needs a reboot:** logind reads its configuration at
start, and restarting it would take your session down with it.

## Verifying

```bash
systemctl is-enabled sleep.target suspend.target hibernate.target \
  hybrid-sleep.target suspend-then-hibernate.target      # five x masked
systemd-analyze cat-config systemd/logind.conf | grep -A6 lid-poweroff
gsettings get org.gnome.settings-daemon.plugins.power lid-close-battery-action
```

Then close the lid. It should power off, not sleep.

## If suspend works on your Mac

Some models are fine. `sudo ./install.sh --power --remove` unmasks the targets,
removes both drop-ins, and resets the GNOME keys to their defaults.

## Leftovers on a machine that tried hibernation first

Harmless, but worth recognising. A swap file grown to hold a hibernation image
stays oversized; nothing needs to shrink it, and swap is worth keeping on for
paging regardless. A dracut `resume` module drop-in in `/etc/dracut.conf.d/` is
inert once `resume=` is off the kernel command line. Ubuntu's default command
line carries no `resume=`, so a fresh install has nothing to strip.

---

# 4. Bluetooth is missing on one boot in four

Some boots there is simply no Bluetooth controller: `bluetoothctl list` is
empty and every desktop says "no adapter found". A reboot usually brings it
back, which makes it look like flaky hardware. It is a race.

## Why

Wi-Fi and Bluetooth here are two halves of one Broadcom chip (BCM4350), each
with its own driver, and udev loads the two at the same moment:

- `brcmfmac` (Wi-Fi, PCIe) begins by resetting the chip through its watchdog
  and sleeping 100 ms (`brcmf_pcie_reset_device`).
- `hci_uart_bcm` (Bluetooth, serial) begins by cutting power to the Bluetooth
  half, restoring it through the ACPI `BTPD`/`BTPU` methods, and then sending
  its first command.

When the reset lands inside that power cycle the Bluetooth half never answers:

```
Bluetooth: hci0: command 0xfc18 tx timeout
Bluetooth: hci0: BCM: failed to write update baudrate (-110)
Bluetooth: hci0: command 0xfc18 tx timeout
Bluetooth: hci0: BCM: Reset failed (-110)
```

The driver tries once. After that there is a dead `hci0` until the next boot.
A good boot shows `failed to write update baudrate (-16)` instead -- the
controller answering, and refusing a command it does not need -- followed by
`BCM: chip id 92` and `BCM4350C0`.

Sixty-two boots of this machine's journal, sorted by where brcmfmac's
`brcmf_fw_alloc_request` line (printed just after the reset) fell relative to
hci_uart_bcm's probe line:

| Wi-Fi line, relative to the Bluetooth probe | Boots | Bluetooth failed |
|---|---|---|
| 50 to 120 ms after (reset inside the power cycle) | 19 | 11 |
| any other time | 41 | 1 |
| Wi-Fi itself dead on PCI (`MMIO read failed`), both warm reboots | 2 | 2 |

That is a correlation, measured, with a mechanism that fits the two drivers'
source; nobody has put a logic analyser on it. The messages `Unexpected number
of ACPI GPIOs` and `No reset resource` appear on every boot, good or bad, and
are not part of this: on a Mac the driver uses the ACPI methods instead.

## The fix

Two parts, because the first removes the common case and the second covers
what is left.

**Load Wi-Fi first.** [`bluetooth/50-bluetooth-after-wifi.conf`](bluetooth/50-bluetooth-after-wifi.conf)
is one modprobe line, `softdep hci_uart pre: brcmfmac`. The reset is
synchronous inside brcmfmac's module init, so it is over before the Bluetooth
driver is loaded at all.

**Try again when it still fails.** [`bluetooth/macbook-bluetooth-retry`](bluetooth/macbook-bluetooth-retry)
runs once per boot from a systemd unit. It reads the kernel's verdict; on
`Reset failed` it unbinds and binds the serial device, up to three times,
which runs the driver's whole start again, power cycle included. It does not
hold up boot and does nothing on a machine without this driver.

## Verifying

```bash
/sbin/modprobe --show-depends hci_uart | tail -2   # brcmfmac, then hci_uart
macbook-bluetooth-retry status                     # ok | failed | pending | absent
journalctl -b -u macbook-bluetooth-retry           # what it did this boot
```

Over the following boots, `journalctl -k -b | grep 'Reset failed'` should stay
empty; if the retry ever had to step in, its journal says so.

---

# 5. Wi-Fi dead after a kernel update (temporary)

> **This one is a workaround, not a fix, and it is meant to be removed.** It
> exists for a regression in Ubuntu kernel 7.0.0-48. See "Knowing when to
> remove it" below.

After `apt full-upgrade` on 2026-12-14 took the kernel from 7.0.0-44 to
7.0.0-48, Wi-Fi never connected again. The card is listed, the driver loads,
the network is found, and the connection attempt times out -- "association
took too long" -- on every boot.

## Why

The card (BCM4350, `14e4:43a3`, driver `brcmfmac`) gets as far as associating.
Within the same second the IOMMU refuses three of its reads, and its firmware
never answers another command that boot:

```
wpa_supplicant: wlp2s0: Associated with 8e:c1:f0:45:52:8a
DMAR: [DMA Read NO_PASID] Request device [02:00.0] fault addr 0xfff6f000 [fault reason 0x06] PTE Read access is not set
DMAR: [DMA Read NO_PASID] Request device [02:00.0] fault addr 0xfff6c000 [fault reason 0x06] PTE Read access is not set
DMAR: [DMA Read NO_PASID] Request device [02:00.0] fault addr 0xfff6b000 [fault reason 0x06] PTE Read access is not set
ieee80211 phy0: brcmf_msgbuf_query_dcmd: Timeout on response for query command
ieee80211 phy0: brcmf_msgbuf_tx_ioctl: Failed to reserve space in commonring
```

| Kernel | Boots | Boots with these faults | Wi-Fi connected |
|---|---|---|---|
| 7.0.0-44 | 8 | 0 | every boot |
| 7.0.0-48 | 3 | 3 | never |

Taking the IOMMU out of the path for this one card ended it, and putting it
back brought the fault back within seconds on the same boot -- that is what
`macbook-wifi-iommu test` does. So the trigger is known.
Which change between -44 and -48 causes it is not: no bug report was found
when this was written, and nobody here has bisected it.

## The workaround

[`wifi/macbook-wifi-iommu`](wifi/macbook-wifi-iommu) sets the card's IOMMU
group to `identity` (direct memory access) through
`/sys/kernel/iommu_groups/<n>/type`. The kernel only allows that while no
driver holds the card, so the unit runs before udev loads `brcmfmac`; if the
driver is already there -- as when you install this on a running machine -- it
unbinds, switches and binds again, which also revives a card that has hung.

Only this card is affected; every other device stays behind the IOMMU. The
cost is that the Wi-Fi chip is trusted with memory the way it would be with
`intel_iommu=off`, which is the reason not to keep this longer than needed.
It refuses to act if the card shares its IOMMU group with anything else.

## Knowing when to remove it

The script keeps a record of which kernels have been tried without it
(`/var/lib/macbook-wifi-iommu/kernels`, on top of the two measured above).

- **On a kernel it has no record for**, it still applies the workaround, logs
  a warning, and a desktop notification at login says the kernel is untested.
- **`sudo macbook-wifi-iommu test`** then settles it: the card goes back
  behind the IOMMU, and the script waits for it to connect and pass traffic.
  Faults mean *still needed* -- the workaround goes back on and Wi-Fi returns
  in a few seconds. A clean connection means *not needed*. Either way the
  answer is recorded for that kernel. Wi-Fi drops for up to a minute, and it
  needs a known network in range; without one the result is "inconclusive"
  and nothing is recorded.
- **Once a kernel is recorded as not needing it**, the boot unit leaves the
  card alone and the notification changes to "no longer needed" at every
  login until you run:

```bash
sudo ./install.sh --system --remove --wifi
```

When that day comes, also delete this section, the `wifi/` directory and the
`wifi` function in `install.sh`.

## Verifying

```bash
/usr/local/sbin/macbook-wifi-iommu status    # verdict for this kernel, card state, fault count
journalctl -b -u macbook-wifi-iommu          # what it did this boot
journalctl -k -b | grep 'DMAR.*02:00.0'      # should be empty
```

---

## Related

The voice assistant ([fursman/Assistant](https://github.com/fursman/Assistant))
also protects itself from the audio quirk, by holding its playback stream open
for as long as it is listening. Both are worth having: the assistant works on a
machine without this rule, and this rule protects every other recorder on this
machine.
