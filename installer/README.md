# XDJ100SX installer

Puts the XDJ100SX build of Mixxx on a deck, whatever was on it before: the new
CDJ-like library (USB / LINK / COMPUTER / HISTORY), Pro DJ Link, the skin and
the MIDI mapping.

It looks at the deck first, asks a few questions, shows a summary, and only
then changes anything. The whole thing takes a few minutes.

**A deck with internet is better off with the apt repository**, which installs
the same thing and brings every later update with `sudo apt upgrade`:

```
curl -fsSL https://marcmonka.github.io/XDJ100SX/setup.sh | sudo sh
sudo apt install xdj100sx
```

Installed that way, this installer is the command `sudo xdj100sx-setup`, with
the same options. The rest of this page is for the file you copy to the deck.

## What you need

- A deck running **64-bit Raspberry Pi OS "trixie"** (Debian 13). The installer
  stops, with nothing changed, on any other system.
- An internet connection on the deck, for the packages that are missing.
- 700 MB free on the SD card.

## Install

Copy the file to the deck and run it there. From another computer:

```
scp XDJ100SX-installer-*.tar.gz USER@DECK-ADDRESS:
ssh USER@DECK-ADDRESS
tar -xzf XDJ100SX-installer-*.tar.gz
cd XDJ100SX-installer
./install.sh
```

`USER` is the user Mixxx runs as on the deck. Stop any track that is playing:
Mixxx is closed during the install. The deck needs a reboot at the end, and the
installer offers to do it.

To only see what it finds, with nothing changed: `./install.sh --check`

## What it asks

| Question | Default |
|---|---|
| USB eject button: install, update, leave or remove it; which button; how many seconds | EJECT (the BACK button of the mapping), 3 seconds |
| Power switch: which GPIO pin, and whether it is an on/off switch or a push button | Do nothing |
| Network for Pro DJ Link: Wi-Fi, Ethernet, both, or off | What is set now, otherwise Wi-Fi |
| The old USB share between two decks (only if it is there) | Remove it |
| Mount USB sticks automatically (only if nothing does) | Yes |
| Start Mixxx again if it closes (only if nothing does) | Yes |

"Both" networks means Ethernet while a cable is connected, and Wi-Fi otherwise.
A deck is on one of them at a time.

The old USB share is replaced by Pro DJ Link: the other deck's stick shows up
under LINK. Both decks need this build for that.

## What it keeps

Your music library, playlists, hot cues, history and sound settings. A changed
XDJ100SX skin or MIDI mapping is replaced, with a copy in the backup.

## Going back

Every install saves what it replaces in `~/xdj100sx-backups`. To return to it:

```
./install.sh --restore
```

If a step fails, the installer offers this itself.

## Afterwards

- The eject button, its seconds and the GPIO pin are in `/etc/xdj100sx.conf`.
  After a change: `sudo systemctl restart xdj-eject xdj-shutdown` (only the ones
  you installed).
- If something goes wrong, the log is `~/xdj100sx-install.log`. The services say
  what they do in `journalctl -u xdj-eject` and `journalctl -u xdj-shutdown`.

## Options

| Option | |
|---|---|
| `--check` | Only look and report |
| `--yes` | No questions: what is configured now, otherwise the defaults |
| `--restore` | Go back to how the deck was |
| `--user NAME` | The user Mixxx runs as, if it is not the one running this |
