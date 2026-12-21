# XDJ100SX
An Open Source Standalone DJ Deck

This project is another experimental project that combines hardware, MIDI and open source software to convert an old Pioneer CDJ-100S to a standalone player using all modern features.

> **This branch (`rp2040-mod`)** adds an RP2040 alternative to the Teensy LC
> build that leaves the front panel intact: the CDJ-100S already scans its
> buttons as a matrix, so nothing needs cutting or desoldering. Same MIDI
> numbers, same device name, so the existing Mixxx mapping works unchanged.
> See [`docs/rp2040-mod/`](docs/rp2040-mod/).


![XDJ100SX](images/XDJ100SX-1.jpg)


## Main Requirements:

- Raspberri Pi 3b+
- Arduino/Teensy with MIDI libraries


## Content:

- /arduino/ -> firmware code
- /datasheets/ -> Original CDJ, Teensy and Raspberry datasheets
- /images/ -> Process and result pics
- /mixxx/ -> Custom skin and MIDI mapping for this project
- /installer/ -> The installer: Mixxx build, skin, MIDI mapping, USB eject, power switch and network
- /screenshots/ -> Screens of the deck
- /print-assets/ -> STL file to 3D print + adhesive custom skin to print
- /docs/ -> Documentation of this project


## Install and update (December 2026)

The XDJ100SX software now comes from an apt repository, like any other Linux package. On the deck, over SSH (see below how to connect):

```
curl -fsSL https://marcmonka.github.io/XDJ100SX/setup.sh | sudo sh
sudo apt install xdj100sx
```

The first command adds the repository; the second installs everything and asks a few questions:

- **USB eject**: which button ejects the USB stick (EJECT by default) and for how many seconds it is held.
- **Power switch**: whether there is one, on which GPIO pin, and whether it is an on/off switch or a push button.
- **Pro DJ Link**: which network it uses: Wi-Fi, Ethernet, or both (Ethernet while a cable is connected, otherwise Wi-Fi).

It works on any XDJ100SX, whatever it had before: an old Mixxx, the eject, shutdown or USB share scripts, or none of them. It saves a backup first, and the deck needs a reboot at the end (`sudo reboot`).

**Updates**, from then on:

```
sudo apt update && sudo apt upgrade
```

Your answers are kept. Do not update in the middle of a set: when Mixxx changes, it is closed and started again.

**Other commands:**

| | |
|---|---|
| Change the answers | `sudo xdj100sx-setup` |
| Only see what is on the deck | `sudo xdj100sx-setup --check` |
| Go back to how the deck was before | `sudo xdj100sx-setup --restore` and then `sudo apt remove xdj100sx xdj100sx-mixxx` |

Needs 64-bit Raspberry Pi OS "trixie", as on the image below. For a deck without internet, each [release](https://github.com/marcmonka/XDJ100SX/releases) also has the installer as a file to copy to the deck: see [installer/README.md](installer/README.md).

### What's new

- **Library like the CDJ-3000**: USB, LINK, COMPUTER and HISTORY as touch buttons.
- **Pro DJ Link**: the USB sticks of other XDJ100SX decks and of Pioneer CDJs/XDJs show up under LINK, over Wi-Fi or Ethernet. It replaces the old USB share.
- **"USB Ejected"** on the screen once the stick can be pulled out.
- Mixxx starts again by itself if it ever closes.

All changes, version by version: [CHANGELOG.md](CHANGELOG.md).

### Screenshots

The 800x480 touch screen of the deck:

| | |
|---|---|
| ![Deck](screenshots/deck.png) | ![USB Ejected](screenshots/usb-ejected.png) |
| **Deck**: waveform, overview, time, tempo, BPM and key | **USB Ejected**: the stick can be pulled out |
| ![Library: USB](screenshots/library-usb.png) | ![Library: playlist](screenshots/library-playlist.png) |
| **Library**: USB, LINK, COMPUTER and HISTORY, like the CDJ-3000 | **A playlist** from the rekordbox USB |
| ![Hot cues](screenshots/hot-cue.png) | ![Beat loop](screenshots/beat-loop.png) |
| **HOT CUE**: eight pads | **BEAT LOOP**: from 1/4 to 32 beats |
| ![Key shift](screenshots/key-shift.png) | ![Beat jump](screenshots/beat-jump.png) |
| **KEY SHIFT**: semitones up and down | **BEAT JUMP**: 4, 8, 16 and 32 beats |
| ![Config](screenshots/config.png) | |
| **Config**: beat grid, Ableton Link, Pro DJ Link and Mixxx preferences | |


## Raspberry Pi 3B+ Image file

Note it only works with the Raspberry Pi 3B+

[Image File (update June 2026](https://drive.google.com/file/d/12VGHPIK-dUKwpeFkzCrLtSqvwtZfTJgV/view?usp=sharing).

After applying the image, install the latest version with the two commands above.

### User & Password:
> The device has the same user and password for admin / ssh purposes: xdj100sx

### HOW TO APPLY THE IMAGE:
> Use Raspberry Pi Imager form a Mac or Windows computer. Choose Raspberry 3b+ and then "Use a custom image". Select the IMG.GZ file.

### HOW TO CONNECT TO WIFI NETWORK:
> Plug a keyboard to the USB slot. Hold Control+Alt+F2.
> 
> Then type the user xdj100sx and password xdj100sx.
> 
> Then type:
> sudo raspi-config
> 
> You will enter to the Raspi config. Find the Wireless configuration, and add you SSID (Wifi name) and password manually

### HOW TO CONNECT THROUGH SSH:
> From a computer (Mac/Win/Linux) on the same network, open a command terminal and type:
> 
> ssh xdj100sx@ip
> 
> It will ask for the password which is xdj100sx

### HOW TO KNOW XDJ100SX IP:
> From the XDJ100SX, connect a keyboard and hold Control + Alt + F2, login with both xdj100sx user and password.
> 
> Then type the following:
> ifconfig
> 
> It will show you all Pi network devices, find the wlan0 or similar and you should see something similar to ip address XXX.XXX.X.XXX (for example 192.168.1.132)

### Power switch wiring:
> The power switch goes between a GPIO pin and GND. The default is GPIO 3 (header pin 5), next to GND on header pin 6: as an on/off switch, closed while the deck is on. GPIO 3 also turns the Pi back on.


## The June 2026 version

The scripts of June 2026 (USB share, USB eject, shutdown) are in the [v2026.06](https://github.com/marcmonka/XDJ100SX/tree/v2026.06) tag. The new install replaces them, so there is no need to remove them first.


[![Discord](https://img.shields.io/badge/Discord-Join_the_community-5865F2?logo=discord&logoColor=white)](https://discord.gg/4D3xxvuDTy)

### 📜 License
- All code in this repository is released under the [GNU GPL v3 License](https://www.gnu.org/licenses/gpl-3.0.html).
- All documentation, 3D models, and visual materials are released under the [Creative Commons BY-SA 4.0 License](https://creativecommons.org/licenses/by-sa/4.0/).
- The Mixxx build is Mixxx (GPL v2 or later) with the XDJ100SX changes; the source of each build is attached to its release.

2026 Marc Monka
