"""What the XDJ100SX deck services share: their settings, and Mixxx's screen."""

import glob
import os
import pwd
import subprocess

CONFIG = "/etc/xdj100sx.conf"


def read_config(path=CONFIG):
    """KEY=value lines as a dict; missing or unreadable means empty."""
    values = {}
    try:
        with open(path) as f:
            for line in f:
                line = line.strip()
                if line and not line.startswith("#") and "=" in line:
                    key, value = line.split("=", 1)
                    values[key.strip()] = value.strip().strip("\"'")
    except OSError as e:
        print(f"[xdj] {path}: {e}; using the defaults", flush=True)
    return values


def number(config, key, default):
    try:
        return type(default)(config.get(key, default))
    except ValueError:
        print(f"[xdj] {key}={config[key]!r} is not a number; using {default}", flush=True)
        return default


def run(*command, env=None):
    """Run a command; never raises. Returns (worked, what it printed)."""
    try:
        r = subprocess.run(command, capture_output=True, text=True, env=env)
        return r.returncode == 0, (r.stdout + r.stderr).strip()
    except OSError as e:
        return False, str(e)


def x_env(config):
    """The environment to reach the X screen Mixxx is on. Where its key is
    depends on how X was started: startx, or a display manager."""
    home = "/root"
    try:
        home = pwd.getpwnam(config.get("XDJ_USER", "")).pw_dir
    except KeyError:
        pass
    env = dict(os.environ, DISPLAY=":0")
    keys = [
        *sorted(glob.glob("/tmp/serverauth.*"), key=os.path.getmtime, reverse=True),
        os.path.join(home, ".Xauthority"),
        "/var/run/lightdm/root/:0",
    ]
    keys = [key for key in keys if os.path.exists(key)]
    if keys:
        env["XAUTHORITY"] = keys[0]
    for key in keys:
        if run("xset", "q", env=dict(env, XAUTHORITY=key))[0]:
            env["XAUTHORITY"] = key
            break
    return env
