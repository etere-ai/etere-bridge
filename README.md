<p align="center"><a href="https://etereai.com/resources/#bridge"><img src="https://raw.githubusercontent.com/etere-ai/etere-bridge/main/docs/banner.png" alt="Etere Bridge: your USB receiver, on every device at home"></a></p>

# Etere Bridge

**[Download the beta](https://github.com/etere-ai/etere-bridge/releases)** ·
**[Tell us how it went](https://github.com/etere-ai/etere-bridge/issues/new?template=test.yml)** ·
**[Website](https://etereai.com/resources/#bridge)**

A small Mac app that puts a USB radio receiver on your home network. Plug the
receiver into the Mac, press Start, and listen from Etere.AI on iPhone, iPad and
Mac, or from any program that speaks the rtl_tcp protocol (SDR++, SDRangel and
others). No Terminal, no Homebrew.

- macOS 15 or later, Apple silicon and Intel
- Receivers: RTL-SDR sticks (RTL2832U) and Airspy HF+
- Italian and English
- No ads, no data collected, no calls to the internet

**This is a beta.** It has been tested with simulated receivers only, not yet with
real ones, and we are looking for testers: https://etereai.com/beta/

Version 0.1. By Andrea Piani, info@etereai.com.

## Start

1. Open the disk image and drag Etere Bridge to Applications.
2. Plug the receiver into the Mac and press **Start**.
3. In the program you listen with, type the address and the port shown in the window. Any program that speaks rtl_tcp will
   do. In Etere.AI this comes with the next version.

<img src="docs/window.png" width="380" alt="The window: address, port, frequency, sample rate, antenna power">

## What to know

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
`ThirdParty`.

```sh
scripts/build-app.sh            # build.noindex/app/Etere Bridge.app
swift test --scratch-path build.noindex
scripts/snapshots.sh            # pictures of the window, drawn off screen
scripts/verify-thirdparty.sh    # ThirdParty against the published archives
scripts/release.sh              # signed and notarized disk image
```

`release.sh` needs your own Developer ID certificate and App Store Connect key,
as explained at the top of the file.

| Folder | What is in it |
|---|---|
| `Sources/BridgeCore` | Receivers, protocol, server, and `Bridge`, which holds them together |
| `Sources/BridgeUI` | The window and the menu |
| `Sources/EtereBridge` | The app |
| `Tests/SimulatedReceiver` | A receiver made of nothing, behind the same protocol as the real ones |

A new family of receivers is one more `ReceiverSource`.

## Licence

GPL-2.0-or-later, see `LICENSE`. Every disk image contains the source code it was
built from.

| Part | Licence | Version |
|---|---|---|
| [librtlsdr, RTL-SDR Blog](https://github.com/rtlsdrblog/rtl-sdr-blog) | GPL-2.0-or-later | commit 81c394da |
| [libusb](https://github.com/libusb/libusb) | LGPL-2.1-or-later | 1.0.30 |
| [libairspyhf](https://github.com/airspy/airspyhf) | BSD-3-Clause | commit 2e2bf92e |

Addresses and SHA-256 are in `ThirdParty/SOURCES`. Files are unmodified copies.
Two headers of librtlsdr (`reg_field.h`, `rtlsdr_i2c.h`) have no notice of their
own and come under the project's `COPYING`.

Etere Bridge is not made, sponsored or endorsed by the makers of the receivers
it works with. Product names belong to their owners.
