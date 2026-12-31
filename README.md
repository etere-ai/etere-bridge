<p align="center"><a href="https://etereai.com/resources/#bridge"><img src="https://raw.githubusercontent.com/etere-ai/etere-bridge/main/docs/banner.png" alt="Etere Bridge: your USB receiver, on every device at home"></a></p>

# Etere Bridge

**[Download the beta](https://github.com/etere-ai/etere-bridge/releases)** ·
**[Tell us how it went](https://github.com/etere-ai/etere-bridge/issues/new?template=test.yml)** ·
**[Website](https://etereai.com/resources/#bridge)**

A small Mac app that puts your radio within reach of other programs. No Terminal,
no Homebrew. It does two things:

- **USB receiver.** Plug it into the Mac, press Start, and listen from Etere.AI on
  iPhone, iPad and Mac, or from any program that speaks the rtl_tcp protocol
  (SDR++, SDRangel and others).
- **Your radio.** Choose the model of your transceiver or receiver, its serial
  port, press Start, and tune it from Etere.AI, WSJT-X, fldigi or any program that
  speaks to rigctld. Inside is rigctld of [Hamlib](https://hamlib.github.io), with
  some three hundred models.

What it runs on, and with:

- macOS 15 or later, Apple silicon and Intel
- Receivers: RTL-SDR sticks (RTL2832U), Airspy HF+, Airspy Mini and R2
- Radios: those Hamlib 4.7.2 reaches through a serial port or the network
- Italian and English
- No ads, no accounts, and nothing leaves the Mac by itself. If the app closes badly it asks whether to send us the report,
  and shows it to you first

**This is a beta.** It has been tested with simulated receivers and with Hamlib's
make-believe radio only. No real receiver and no real radio has been tried yet, and
we are looking for testers: https://etereai.com/beta/

Version 0.2. By Andrea Piani, info@etereai.com.

## Start with a USB receiver

1. Open the disk image and drag Etere Bridge to Applications.
2. Plug the receiver into the Mac and, under **USB receiver**, press **Start**.
3. In the program you listen with, type the address and the port shown in the window. Any program that speaks rtl_tcp will
   do. From Etere.AI 3.3.4 there is nothing to type: the receiver shows up by itself in Settings, under Receiver on
   the network, on every device at home.

<img src="docs/window.png" width="380" alt="The window: address, port, frequency, sample rate, antenna power">

## On a Raspberry Pi

No Mac to leave on? An RTL-SDR stick on a Raspberry Pi does the same job, with a script instead of the app:

```sh
curl -fsSLO https://raw.githubusercontent.com/etere-ai/etere-bridge/main/raspberry/setup.sh
less setup.sh            # it asks for administrator rights: have a look first
sudo sh setup.sh
```

It installs the system's own `rtl_tcp` (or builds version 2.0.3 in `/usr/local/lib/etere-bridge` where the system's is older and does not
know the RTL-SDR Blog V4 or V4L, which takes a few minutes the first time), starts it at every boot and whenever the stick is plugged back in, and
announces it on the network, so Etere.AI 3.3.4 finds it by itself. Other programs take the address and the port it
prints at the end. Only private addresses get in, one program at a time. `sudo sh setup.sh --remove` takes it away.

Two differences from the app: only RTL-SDR sticks, and `rtl_tcp` obeys the order to switch the antenna power on, which
Etere Bridge refuses. Etere.AI never sends it. The script is tried at every change on Ubuntu, Intel and ARM, without a
stick. On a real Raspberry Pi with a real stick nobody has tried it yet: [tell us how it went](https://github.com/etere-ai/etere-bridge/issues/new?template=test.yml).

## Start with your radio

1. Connect the radio to the Mac, with its USB cable or a serial adapter, and turn it on.
2. Under **Your radio** choose the model. Next to each is how far Hamlib says its driver has been tried.
3. Choose the port. Leave the speed alone unless you changed it in the radio's menu. Radios on the network take an address
   instead of a port.
4. Press **Start**. When the light is green, the window shows the frequency the radio is on.
5. In your program type the address and the port, 4532 unless you change it. In WSJT-X the rig is "Hamlib NET rigctl".

<img src="docs/radio.png" width="380" alt="The window: model, address, port, frequency, mode, who may come in">

## What to know about your radio

**Who can connect.** rigctld has no password, so the app keeps it on this Mac
(127.0.0.1) until you open it to the devices at home. Then it takes connections from
the same private addresses as the receiver, eight programs at a time.

**Transmitting.** Programs on this Mac can key the radio, as with any rigctld.
Devices on the network cannot, until you allow it under "Let them transmit", which is
for people with a licence and goes off at every Stop. Until then the app passes on
only the orders it knows to be harmless: frequency, mode, VFO, memories, levels and
functions of reception, and letting go of the key. All the others get rigctld's own
"not available" (`RPRT -11`): PTT, Morse, voice memories, tuner, transmit power, raw
commands and anything not on the list. Each order is rewritten before it goes on, so
nothing can hide in a badly formed line. If a device goes away with the key down,
the app lets go of it.

This is a filter in a beta, not a safety device. Stay near a radio that can transmit.

**When the app goes, so does rigctld**, even if the app crashes: a small program,
`RigKeeper`, stops it as soon as the app is no longer there.

**Left out.** Hamlib is built without libusb, so the few receivers it drives
straight over USB are not in the list. Radios with a USB socket show up as a
serial port and are not affected; some need a driver from the maker of the chip.

## If it closes by itself

At the next start the app looks for the report macOS wrote about it, and asks
whether to send it. **Show** opens the exact text: version, system, model of the
Mac, state of the app, kind of error, and where in the program it happened. Your
name, the name of the Mac, folders, addresses and serial numbers are taken out.
**Send** posts it to etereai.com, which passes it on to us by mail. **No** and it does
not ask again about that one. "Send the diagnostics", which shows up after an error,
works the same way. These are the only two times the app uses the internet, and
only after you press Send.

## What to know about receivers

**Who can connect.** rtl_tcp has no password. The app takes connections only from
private IPv4 addresses (10/8, 172.16/12, 192.168/16, 169.254/16 and the Mac
itself), one program at a time. VPN addresses in 100.64/10 are turned away too.

**Antenna power (bias tee).** Off every time a receiver is opened, and only the
person at the Mac can switch it: the network command for it is ignored. So is
"offset tuning", which the RTL-SDR Blog driver uses as a second bias tee switch
on R820T and R828D tuners. Some sticks are programmed to keep it always on: the
app says so.

**Tuners.** E4000, FC0012, FC0013, R820T/R820T2/R860 and R828D. FC2580 is left
out: its driver has no licence notice.

**Airspy Mini and R2.** They cover 24 to 1700 MHz: no shortwave without a
converter in front. The app runs them at their lowest rate and converts to the one
asked for. Their samples come with the band upside down, and the app turns it over:
if yours is mirrored, tell us. The bias tee is never switched on. The eight bits
below cost them less than the HF+, but the same advice holds.

**Airspy HF+ loses something on the way.** The protocol carries eight bits per
sample. The HF+ is worth about eighteen, so of what it hears only some 50 dB
between the strongest and the weakest signal in the stretch being sent get
through. The app keeps that window as high as the strongest signal allows:

- the receiver always runs at 768 kS/s, and its samples are converted to the rate
  the program asks for. Above 768 kS/s the edges of the picture are empty;
- gain is applied before going down to eight bits. It moves in rare, big steps,
  so signal meters read relative values, not dBm;
- it introduces itself as an R820T, because programs know six tuners and none is
  an HF+. Their gain slider moves the HF+ attenuator; on automatic, the receiver's
  own AGC is on.

If a strong local station covers the weak ones, move the centre away from it or
ask for a lower sample rate.

**Commands ignored on purpose**: test mode (0x07), offset tuning (0x0A), crystal
frequencies (0x0B, 0x0C), bias tee (0x0E), and any number out of range.

## Building

Xcode 27 or its command line tools. Nothing else to install: the libraries are in
`ThirdParty`, and Hamlib is fetched when it is first needed. The tests want
`build-hamlib.sh` first, and are optimized because some of them keep time.

```sh
scripts/build-hamlib.sh         # rigctld, once; downloads Hamlib and checks its sum
scripts/build-app.sh            # build.noindex/app/Etere Bridge.app
swift test -c release -Xswiftc -enable-testing --no-parallel --scratch-path build.noindex
scripts/snapshots.sh            # pictures of the window, drawn off screen
scripts/verify-thirdparty.sh    # ThirdParty against the published archives
scripts/symbolicate.sh report   # line numbers for a crash report
scripts/try-crash.sh            # real crashes of test copies, nothing is sent
scripts/release.sh              # signed and notarized disk image
```

`release.sh` needs your own Developer ID certificate and App Store Connect key,
as explained at the top of the file.

| Folder | What is in it |
|---|---|
| `Sources/BridgeCore` | Receivers, protocol, server, and `Bridge`, which holds them together. For the radio, `RigDesk`, with `RigGate` and `RigOrders` between the network and rigctld |
| `Sources/RigKeeper` | Runs rigctld and stops it when the app goes away |
| `Sources/BridgeUI` | The window and the menu |
| `Sources/EtereBridge` | The app |
| `Tests/SimulatedReceiver` | A receiver made of nothing, behind the same protocol as the real ones |

A new family of receivers is one more `ReceiverSource`.

## Licence

GPL-2.0-or-later, see `LICENSE`. Every disk image contains the source code it was
built from, Hamlib's included.

| Part | Licence | Version |
|---|---|---|
| [librtlsdr, RTL-SDR Blog](https://github.com/rtlsdrblog/rtl-sdr-blog) | GPL-2.0-or-later | commit 81c394da |
| [libusb](https://github.com/libusb/libusb) | LGPL-2.1-or-later | 1.0.30 |
| [libairspyhf](https://github.com/airspy/airspyhf) | BSD-3-Clause | commit 2e2bf92e |
| [Hamlib](https://github.com/Hamlib/Hamlib), rigctld | GPL-2.0-or-later | 4.7.2 |
| Hamlib, library | LGPL-2.1-or-later | 4.7.2 |
| [libairspy](https://github.com/airspy/airspyone_host), requests rewritten in Swift | BSD-3-Clause | |

Addresses and SHA-256 are in `ThirdParty/SOURCES`. Files are unmodified copies.
Two headers of librtlsdr (`reg_field.h`, `rtlsdr_i2c.h`) have no notice of their
own and come under the project's `COPYING`.

Etere Bridge is not made, sponsored or endorsed by the makers of the receivers
and radios it works with, nor by the Hamlib project. Product names belong to their owners.
