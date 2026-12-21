#!/usr/bin/env python3
"""
XDJ100SX USB eject service.

Holding the eject button unmounts the USB stick and powers it off, so it can be
pulled out safely: the deck's LEDs blink meanwhile, and Mixxx then shows "USB
Ejected". Holding SHIFT opens Mixxx's hidden menu bar.

Which button and how long: /etc/xdj100sx.conf. Runs as root (xdj-eject.service).
"""

import json
import os
import re
import socket
import sys
import threading
import time

sys.path.insert(0, "/usr/local/lib/xdj100sx")
from xdj_common import number, read_config, run, x_env  # noqa: E402

# Where Mixxx takes messages to show on the deck's screen (WDeckNotice)
MIXXX_NOTICE_SOCKET = "/tmp/xdj-mixxx-notice"

# Buttons are on MIDI channel 1. The browse encoder uses some of the same notes
# on channel 3.
BUTTON_CHANNEL = 0
NOTE_SHIFT = 0x47

# PLAY, CUE, INTERN (beat), CD END OF TRACK. Real Note On / Note Off works for
# all four, whatever velocity each one lights up with in the mapping.
LED_NOTES = [0x3D, 0x3E, 0x3F, 0x40]
BLINK_INTERVAL = 0.12
BLINK_SECONDS = 3.0


def log(*what):
    print("[eject]", *what, flush=True)


# -- The stick ---------------------------------------------------------------


def flatten(devices, disk=None):
    """lsblk's devices as (whole disk, device) pairs. lsblk gives a tree only
    with the NAME column, and some versions never do: then a partition's disk
    is the one its PKNAME names."""
    devices = list(devices)
    by_name = {d.get("name"): d for d in devices if d.get("name")}
    for device in devices:
        top = disk or by_name.get(device.get("pkname")) or device
        yield top, device
        yield from flatten(device.get("children") or [], top)


def find_sticks(lsblk):
    """The USB disks mounted under /media or /run/media, as
    {disk path: [mount points]}. Never the disk the system runs from, which on
    some Pis is a USB one."""
    mounts = {}
    system = set()
    for disk, device in flatten(lsblk.get("blockdevices", [])):
        for point in device.get("mountpoints") or []:
            if not point:
                continue
            if re.match(r"/(run/)?media/", point):
                if disk.get("tran") == "usb":
                    mounts.setdefault(disk["path"], []).append(point)
            else:
                system.add(disk["path"])
    return {disk: points for disk, points in mounts.items() if disk not in system}


def connected_sticks():
    ok, out = run("lsblk", "--json", "-o", "NAME,PKNAME,PATH,TRAN,MOUNTPOINTS")
    try:
        return find_sticks(json.loads(out)) if ok else {}
    except ValueError:
        return {}


def stop_sharing(mount_point):
    """The old deck-to-deck USB share keeps the stick busy, if it is there."""
    try:
        with open("/etc/exports") as f:
            lines = f.readlines()
    except OSError:
        return
    kept = [line for line in lines if line.split()[:1] != [mount_point]]
    if kept == lines:
        return
    run("systemctl", "stop", "xdj-avahi-publish.service")
    with open("/etc/exports", "w") as f:
        f.writelines(kept)
    run("exportfs", "-ra")
    # nfsd can hold the file system for a moment after that
    run("exportfs", "-f")


def unmount(mount_point, attempts=4):
    """A real unmount, never a lazy one: that returns before everything is
    written, and leaves the stick marked as not cleanly removed."""
    out = ""
    for _ in range(attempts):
        ok, out = run("umount", mount_point)
        if ok:
            return True
        time.sleep(1)
    log("Could not unmount", mount_point, "-", out)
    return False


# -- The deck ----------------------------------------------------------------


def blink_leds(port):
    if port is None:
        time.sleep(1)
        return
    import mido

    def leds(on):
        for note in LED_NOTES:
            port.send(mido.Message("note_on" if on else "note_off",
                                   note=note, velocity=127 if on else 0))

    try:
        for i in range(int(BLINK_SECONDS / BLINK_INTERVAL)):
            leds(i % 2 == 0)
            time.sleep(BLINK_INTERVAL)
    finally:
        leds(False)


def send_key(config, key):
    ok, out = run("xdotool", "key", key, env=x_env(config))
    if not ok:
        log("Could not send", key, "to Mixxx:", out)


def show_usb_ejected():
    """Without a Mixxx listening, the LEDs are all there is."""
    try:
        with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as s:
            s.settimeout(2)
            s.connect(MIXXX_NOTICE_SOCKET)
            s.sendall(b"usb-ejected\n")
    except OSError as e:
        log("No on-screen message:", e)


def eject(config, port):
    sticks = connected_sticks()
    if not sticks:
        log("No USB stick is mounted.")
        return
    log("Ejecting", sticks)
    # Mixxx's own shortcut to unload deck 1: it would keep the file open
    send_key(config, "alt+shift+Left")
    os.sync()
    for points in sticks.values():
        for point in points:
            stop_sharing(point)
            if not unmount(point):
                return
    blink_leds(port)
    for disk in sticks:
        ok, out = run("udisksctl", "power-off", "--no-user-interaction", "-b", disk)
        if not ok:
            log("Could not power off", disk, "-", out)
            return
    log("Done, safe to unplug.")
    show_usb_ejected()


# -- The buttons -------------------------------------------------------------


class Hold:
    """Calls *action* once *note* has been held for *seconds*."""

    def __init__(self, note, seconds, action):
        self.note, self.seconds, self.action = note, seconds, action
        self.timer = None

    def message(self, message):
        if (message.type not in ("note_on", "note_off") or message.note != self.note
                or message.channel != BUTTON_CHANNEL):
            return
        if self.timer:
            self.timer.cancel()
            self.timer = None
        if message.type == "note_on" and message.velocity > 0:
            self.timer = threading.Timer(self.seconds, self.action)
            self.timer.daemon = True
            self.timer.start()


def find_port(list_names):
    """The controller among what list_names() gives, or None, also while there
    is no MIDI at all."""
    try:
        return next((name for name in list_names() if "XDJ" in name.upper()), None)
    except Exception:  # rtmidi has its own kinds, when there is no sequencer
        return None


def main():
    import mido

    config = read_config()
    eject_note = number(config, "EJECT_NOTE", 0x3F)
    eject_seconds = number(config, "EJECT_SECONDS", 3.0)
    menu_seconds = number(config, "MENU_SECONDS", 3.0)

    waiting = False
    while (name := find_port(mido.get_input_names)) is None:
        if not waiting:
            log("Waiting for the XDJ100SX controller...")
            waiting = True
        time.sleep(3)
    out_name = find_port(mido.get_output_names)
    out_port = mido.open_output(out_name) if out_name else None

    busy = threading.Lock()

    def eject_once():
        if busy.acquire(blocking=False):
            try:
                eject(config, out_port)
            finally:
                busy.release()

    holds = [Hold(eject_note, eject_seconds, eject_once)]
    if menu_seconds > 0 and eject_note != NOTE_SHIFT:
        holds.append(Hold(NOTE_SHIFT, menu_seconds, lambda: send_key(config, "alt")))

    def on_message(message):
        for hold in holds:
            hold.message(message)

    with mido.open_input(name, callback=on_message):
        log(f"Listening on {name}: hold note {eject_note} for {eject_seconds:g} s to eject")
        while find_port(mido.get_input_names) == name:
            time.sleep(5)
    # Unplugged or restarted: systemd starts this over, to wait for it
    log("The controller is gone.")
    sys.exit(1)


if __name__ == "__main__":
    main()
