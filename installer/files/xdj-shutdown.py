#!/usr/bin/env python3
"""
XDJ100SX power switch service.

Closes Mixxx properly, so it saves its settings, and powers the Pi off when the
switch on a GPIO pin says so. Which pin and what kind of switch:
/etc/xdj100sx.conf. Runs as root (xdj-shutdown.service).

On GPIO 3 the same switch also turns the Pi back on.
"""

import os
import pwd
import sys
import time

sys.path.insert(0, "/usr/local/lib/xdj100sx")
from xdj_common import number, read_config, run, x_env  # noqa: E402

# Tells mixxx-supervisor.sh not to start Mixxx again
STOP_FILE = "/tmp/mixxx-stop"
CLOSE_SECONDS = 20
POLL_SECONDS = 0.1
# A switch has to stay open this long: contacts bounce, and wires pick up noise
SWITCH_SETTLE_SECONDS = 0.5


def log(*what):
    print("[shutdown]", *what, flush=True)


class PowerSwitch:
    """Decides when to power off from the pin's state over time."""

    def __init__(self, kind, seconds):
        self.kind = kind
        self.seconds = SWITCH_SETTLE_SECONDS if kind == "switch" else seconds
        # Nothing happens until the pin has been seen at rest once. Otherwise a
        # deck with nothing wired to the pin, or the wrong kind of switch set,
        # would power itself off at every start.
        self.armed = False
        self.since = None

    def update(self, closed, now):
        """True once it is time to power off."""
        wants_off = not closed if self.kind == "switch" else closed
        if not wants_off:
            self.armed = True
            self.since = None
            return False
        if not self.armed:
            return False
        if self.since is None:
            self.since = now
        return now - self.since >= self.seconds


def mixxx_running():
    return run("pgrep", "-x", "mixxx")[0]


def power_off(config):
    log("Powering off.")
    user = config.get("XDJ_USER", "")
    open(STOP_FILE, "w").close()
    try:
        owner = pwd.getpwnam(user)
        os.chown(STOP_FILE, owner.pw_uid, owner.pw_gid)
    except (KeyError, OSError):
        pass
    if mixxx_running():
        run("wmctrl", "-c", "Mixxx", env=x_env(config))
        deadline = time.monotonic() + CLOSE_SECONDS
        while mixxx_running() and time.monotonic() < deadline:
            time.sleep(0.5)
    run("vcgencmd", "display_power", "0")
    os.sync()
    ok, out = run("systemctl", "poweroff")
    if not ok:
        log("Could not power off:", out)


def main():
    from gpiozero import Button

    config = read_config()
    pin = number(config, "SHUTDOWN_GPIO", 3)
    kind = config.get("SHUTDOWN_TYPE", "switch")
    if kind not in ("switch", "button"):
        log(f"SHUTDOWN_TYPE={kind!r} is neither switch nor button.")
        sys.exit(1)
    power = PowerSwitch(kind, number(config, "SHUTDOWN_SECONDS", 2.0))
    contact = Button(pin, pull_up=True)
    log(f"Watching a {kind} on GPIO {pin}.")
    while not power.update(contact.is_pressed, time.monotonic()):
        time.sleep(POLL_SECONDS)
    power_off(config)


if __name__ == "__main__":
    main()
