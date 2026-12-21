#!/bin/bash
# XDJ100SX installer: puts this build of Mixxx on a deck, whatever was on it.
#
#   ./install.sh              look at the deck, ask, install
#   ./install.sh --check      only look and report, change nothing
#   ./install.sh --yes        no questions: keep what is configured, else defaults
#   ./install.sh --restore    go back to how the deck was before an install
#   ./install.sh --user NAME  the user Mixxx runs as, if it is not you
#
# Installed from the apt repository, this is /usr/lib/xdj100sx/install.sh and
# runs as  sudo xdj100sx-setup  with the same options.
#
# Nothing on the deck changes before the summary has been confirmed, and Mixxx
# is only replaced once the new build has been seen to run on this system.
#
# The package runs it as  install.sh --package first|upgrade  from its
# postinst: questions on the terminal the first time (if there is one), and
# on an upgrade none: what the deck has is kept and brought up to date.
#
# With pipefail, "... | grep -q" can fail on a match: grep stops reading, and
# what feeds it dies of that. Hence grep without -q after a pipe.
set -uo pipefail

HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
PAYLOAD=$HERE/payload
FILES=$HERE/files
CONF=/etc/xdj100sx.conf
LIBDIR=/usr/local/lib/xdj100sx
STAMP=/usr/local/share/xdj100sx/build
NM_PROFILE=xdj-prolink
NM_FILE=/etc/NetworkManager/system-connections/$NM_PROFILE.nmconnection

MODE=install
ASSUME_YES=0
PACKAGE_STAGE=  # first|upgrade, when the package runs it
REFRESH=0       # keep what the deck has, ask nothing
XDJ_USER=
RESTORE_FROM=

# ---------------------------------------------------------------------------
# Talking to the person at the keyboard
# ---------------------------------------------------------------------------

if [ -t 1 ]; then
    TTY=1
    B=$'\e[1m' DIM=$'\e[2m' RED=$'\e[31m' GRN=$'\e[32m' YEL=$'\e[33m' CYN=$'\e[36m' R=$'\e[0m'
else
    TTY=0
    B='' DIM='' RED='' GRN='' YEL='' CYN='' R=''
fi

say() { printf '%s\n' "$*"; }
section() { printf '\n%s== %s ==%s\n\n' "$B$CYN" "$*" "$R"; }
row() { printf '  %-20s %s\n' "$1" "$2"; }
warn() { printf '  %s! %s%s\n' "$YEL" "$*" "$R"; }
die() {
    printf '\n%sError:%s %s\n' "$RED$B" "$R" "$*" >&2
    exit 1
}

# read_answer PROMPT: the answer in REPLY. No more input ends the installer
# rather than answering for the person.
read_answer() {
    printf '%s' "$1"
    if ! IFS= read -r REPLY; then
        echo
        die "No answer. Run this from a terminal, or with --yes for the defaults."
    fi
    REPLY=${REPLY#"${REPLY%%[![:space:]]*}"}
    REPLY=${REPLY%"${REPLY##*[![:space:]]}"}
}

# ask_yes_no QUESTION y|n
ask_yes_no() {
    local hint='[y/N]'
    [ "$2" = y ] && hint='[Y/n]'
    if [ "$ASSUME_YES" = 1 ]; then
        [ "$2" = y ]
        return
    fi
    while true; do
        read_answer "${B}$1${R} $hint "
        case "${REPLY:-$2}" in
            [Yy]*) return 0 ;;
            [Nn]*) return 1 ;;
        esac
        say "  Please answer y or n."
    done
}

# ask_choice QUESTION DEFAULT key "text" key "text"...  -> the key in CHOICE
ask_choice() {
    local question=$1 default=$2 i n=0 default_n=1
    shift 2
    local keys=()
    say "${B}$question${R}"
    while [ $# -gt 0 ]; do
        n=$((n + 1))
        keys+=("$1")
        local mark=' '
        if [ "$1" = "$default" ]; then
            default_n=$n
            mark='*'
        fi
        printf '  %s %d) %s\n' "$mark" "$n" "$2"
        shift 2
    done
    if [ "$ASSUME_YES" = 1 ]; then
        CHOICE=$default
        return
    fi
    while true; do
        read_answer "  Choose 1-$n [$default_n]: "
        i=${REPLY:-$default_n}
        if [[ $i =~ ^[0-9]+$ ]] && [ "$((10#$i))" -ge 1 ] && [ "$((10#$i))" -le "$n" ]; then
            CHOICE=${keys[$((10#$i - 1))]}
            return
        fi
        say "  Please type a number from 1 to $n."
    done
}

# ask_number QUESTION DEFAULT MIN MAX whole|decimal  -> NUMBER
ask_number() {
    if [ "$ASSUME_YES" = 1 ]; then
        NUMBER=$2
        return
    fi
    local pattern='^[0-9]+$'
    [ "$5" = decimal ] && pattern='^[0-9]+(\.[0-9]+)?$'
    while true; do
        read_answer "${B}$1${R} [$2]: "
        NUMBER=${REPLY:-$2}
        NUMBER=${NUMBER/,/.}
        if [[ $NUMBER =~ $pattern ]] &&
            awk -v n="$NUMBER" -v a="$3" -v b="$4" 'BEGIN { exit !(n >= a && n <= b) }'; then
            return
        fi
        say "  Please type a number from $3 to $4."
    done
}

# ---------------------------------------------------------------------------
# Running the steps, with a progress bar
# ---------------------------------------------------------------------------

STEP_TITLES=()
STEP_FUNCS=()
STEP_WEIGHTS=()
NEXT_STEP=0
DONE_WEIGHT=0
add_step() { # WEIGHT TITLE FUNCTION
    STEP_WEIGHTS+=("$1")
    STEP_TITLES+=("$2")
    STEP_FUNCS+=("$3")
}

# For the steps: how far this one is, 0-100, and what it is doing
progress() { printf '%s %s\n' "$1" "${2:-}" >"$WORK/progress.new" && mv -f "$WORK/progress.new" "$WORK/progress"; }

draw_bar() { # PERCENT TEXT
    [ "$TTY" = 1 ] || return 0
    local width=28 filled bar='' i columns
    filled=$(($1 * width / 100))
    for ((i = 0; i < width; i++)); do
        if [ "$i" -lt "$filled" ]; then bar+='#'; else bar+='-'; fi
    done
    columns=$(tput cols 2>/dev/null || echo 80)
    [ "$columns" -ge 60 ] || columns=60
    printf '\r\e[K%s[%s]%s %3d%%  %s' "$GRN" "$bar" "$R" "$1" "${2:0:$((columns - width - 10))}"
}

# Runs the steps added and not run yet, up to number $1 or all of them
run_steps() {
    local total=0 i last=${1:-${#STEP_FUNCS[@]}} w
    for w in "${STEP_WEIGHTS[@]}"; do total=$((total + w)); done
    for ((i = NEXT_STEP; i < last; i++)); do
        local title=${STEP_TITLES[$i]} started=$SECONDS spin='|/-\' tick=0
        w=${STEP_WEIGHTS[$i]}
        printf '\n### %s %s\n' "$(date '+%T')" "$title" >>"$LOG"
        progress 0
        (
            trap - INT TERM EXIT
            set -eE
            trap 'echo "failed at line $LINENO: $BASH_COMMAND"' ERR
            "${STEP_FUNCS[$i]}"
        ) >>"$LOG" 2>&1 </dev/null &
        STEP_PID=$!
        while kill -0 "$STEP_PID" 2>/dev/null; do
            local part=0 what=''
            read -r part what <"$WORK/progress" || true
            draw_bar $(((DONE_WEIGHT * 100 + w * ${part:-0}) / total)) \
                "${spin:$((tick % 4)):1} $title $((SECONDS - started))s ${what:+- $what}"
            tick=$((tick + 1))
            sleep 0.2
        done
        local code=0
        wait "$STEP_PID" || code=$?
        STEP_PID=
        [ "$TTY" = 1 ] && printf '\r\e[K'
        if [ "$code" != 0 ]; then
            printf '  %s[failed]%s %s\n' "$RED" "$R" "$title"
            step_failed
        fi
        DONE_WEIGHT=$((DONE_WEIGHT + w))
        NEXT_STEP=$((i + 1))
        printf '  %s[ok]%s %3d%%  %s\n' "$GRN" "$R" $((DONE_WEIGHT * 100 / total)) "$title"
    done
}

step_failed() {
    say
    say "The last lines of the log ($LOG):"
    tail -n 12 "$LOG" | sed 's/^/    /'
    say
    offer_rollback
    exit 1
}

offer_rollback() {
    if [ -e "$WORK/changing" ]; then
        rm -f "$WORK/changing"
        if ask_yes_no "The deck is half way. Put everything back as it was?" y; then
            restore_backup "$BACKUP"
        else
            say "Later:  $(self_command --restore)"
        fi
    else
        say "Nothing on the deck was replaced (packages may have been added)."
    fi
}

STEP_PID=
on_interrupt() {
    trap - INT TERM
    [ "$TTY" = 1 ] && printf '\r\e[K'
    if [ -n "$STEP_PID" ]; then
        # Let a package manager finish what it is writing
        say "Stopping..."
        pkill -TERM -P "$STEP_PID" 2>/dev/null
        wait "$STEP_PID" 2>/dev/null
    fi
    say
    say "Interrupted."
    offer_rollback
    exit 130
}

on_exit() {
    resume_supervisor
    [ -n "${WORK:-}" ] && rm -rf "$WORK"
}

# ---------------------------------------------------------------------------
# Looking at the deck
# ---------------------------------------------------------------------------

as_user() { runuser -u "$XDJ_USER" -- env HOME="$XDJ_HOME" "$@"; }

# Inside an apt run a package can be installed with its triggers still to run
has_package() {
    case "$(dpkg-query -W -f='${db:Status-Status}' "$1" 2>/dev/null)" in
        installed | triggers-pending | triggers-awaited) return 0 ;;
    esac
    return 1
}

# Not pgrep: while the supervisor is held still, a closed Mixxx stays in the
# process list as a zombie
mixxx_running() { ps -C mixxx -o stat= | awk '!/^Z/ { n = 1 } END { exit !n }'; }

unit_exists() { systemctl cat "$1" >/dev/null 2>&1; }

# Whether the deck has this very build already: then it is not unpacked again
build_installed() {
    [ -x /usr/local/bin/mixxx ] && [ -r "$STAMP" ] && cmp -s "$STAMP" "$PAYLOAD/BUILD"
}

# How to run this again, as the person at the keyboard would type it
self_command() {
    if [ "$HERE" = /usr/lib/xdj100sx ]; then
        echo "sudo xdj100sx-setup${1:+ $1}"
    else
        echo "$HERE/install.sh${1:+ $1}"
    fi
}

conf_get() { # KEY DEFAULT
    local value=
    [ -r "$CONF" ] && value=$(sed -n "s/^$1=//p" "$CONF" | tail -n1)
    printf '%s' "${value:-$2}"
}

cfg_get() { # GROUP KEY, from mixxx.cfg
    [ -r "$MIXXX_CFG" ] || return 0
    awk -v g="[$1]" -v k="$2" '
        /^\[/ { on = ($0 == g) }
        on && index($0, k " ") == 1 { print substr($0, length(k) + 2); exit }' "$MIXXX_CFG"
}

# Whether a binary has this text in it, as ASCII or as Qt's UTF-16
binary_has() { # FILE TEXT
    LC_ALL=C grep -qaF "$2" "$1" && return 0
    local wide
    wide=$(printf '%s' "$2" | sed 's/./&\\x00/g')
    LC_ALL=C grep -qaP "$wide" "$1"
}

detect_mixxx() {
    MIXXX_BIN='' MIXXX_VERSION='' MIXXX_FLAVOUR='' MIXXX_PACKAGE=''
    local path
    for path in /usr/local/bin/mixxx /usr/bin/mixxx; do
        [ -x "$path" ] && { MIXXX_BIN=$path; break; }
    done
    if has_package mixxx; then
        MIXXX_PACKAGE=$(dpkg-query -W -f='${Version}' mixxx)
    fi
    [ -n "$MIXXX_BIN" ] || return 0
    MIXXX_VERSION=$(QT_QPA_PLATFORM=offscreen timeout 30 "$MIXXX_BIN" --version \
        --settings-path "$WORK/version" 2>/dev/null | sed -n 's/^Mixxx //p' | tail -n1)
    if [ -r "$STAMP" ]; then
        MIXXX_FLAVOUR="XDJ100SX build $(sed -n 's/^VERSION=//p' "$STAMP")"
    elif binary_has "$MIXXX_BIN" source_history; then
        MIXXX_FLAVOUR="XDJ100SX build, December 2026"
    elif binary_has "$MIXXX_BIN" prolink; then
        MIXXX_FLAVOUR="XDJ100SX build with Pro DJ Link, November 2026"
    elif binary_has "$MIXXX_BIN" goto_rekordbox; then
        MIXXX_FLAVOUR="XDJ100SX build with Ableton Link, no Pro DJ Link"
    else
        MIXXX_FLAVOUR="standard Mixxx"
    fi
}

# How Mixxx is started on this deck, and in which file
detect_launcher() {
    LAUNCH=unknown LAUNCH_FILE=''
    local file
    for file in "$XDJ_HOME"/.xinitrc "$XDJ_HOME"/.xsession \
        "$XDJ_HOME"/.config/openbox/autostart "$XDJ_HOME"/.config/labwc/autostart \
        "$XDJ_HOME"/.config/lxsession/*/autostart "$XDJ_HOME"/.config/autostart/*.desktop \
        "$XDJ_HOME"/.bash_profile "$XDJ_HOME"/.profile /etc/systemd/system/*.service; do
        [ -f "$file" ] || continue
        if grep -qE '^[^#]*mixxx-supervisor\.sh' "$file"; then
            LAUNCH=supervisor LAUNCH_FILE=$file
            return
        fi
        if grep -qE '^[^#]*(^|[[:space:]/=@])mixxx([[:space:]&;]|$)' "$file"; then
            LAUNCH=direct LAUNCH_FILE=$file
            return
        fi
    done
}

# Services that run a script of their own for the eject or the power switch,
# under whatever name their author gave them.
detect_services() {
    EJECT_UNITS=() EJECT_SCRIPT='' SHUTDOWN_UNITS=() SHUTDOWN_SCRIPT=''
    local unit_file unit script
    for unit_file in /etc/systemd/system/*.service /lib/systemd/system/xdj*.service; do
        [ -f "$unit_file" ] && [ ! -L "$unit_file" ] || continue
        unit=$(basename "$unit_file")
        script=$(sed -n 's/^ExecStart=//p' "$unit_file" | grep -oE '/[^ ]+\.(py|sh)' | tail -n1)
        [ -n "$script" ] && [ -r "$script" ] || continue
        if grep -qiE 'poweroff|shutdown' "$script" && grep -qi gpio "$script"; then
            SHUTDOWN_UNITS+=("$unit")
            SHUTDOWN_SCRIPT=$script
        elif grep -qiE 'umount|udisksctl' "$script" && grep -qiE 'mido|rtmidi|aseqdump' "$script"; then
            EJECT_UNITS+=("$unit")
            EJECT_SCRIPT=$script
        fi
    done

    EJECT_NOTE=$(conf_get EJECT_NOTE '')
    EJECT_SECONDS=$(conf_get EJECT_SECONDS '')
    MENU_SECONDS=$(conf_get MENU_SECONDS 3)
    if [ -n "$EJECT_SCRIPT" ]; then
        # The script from before there was a settings file
        local old
        old=$(sed -nE 's/^NOTE_(BACK|EJECT)[ ]*=[ ]*(0x[0-9A-Fa-f]+|[0-9]+).*/\2/p' "$EJECT_SCRIPT" | head -n1)
        : "${EJECT_NOTE:=${old:+$((old))}}"
        old=$(sed -nE 's/^HOLD_SECONDS[ ]*=[ ]*([0-9.]+).*/\1/p' "$EJECT_SCRIPT" | head -n1)
        : "${EJECT_SECONDS:=${old%.0}}"
    fi
    : "${EJECT_NOTE:=63}" "${EJECT_SECONDS:=3}"

    SHUTDOWN_GPIO=$(conf_get SHUTDOWN_GPIO '')
    SHUTDOWN_TYPE=$(conf_get SHUTDOWN_TYPE switch)
    SHUTDOWN_SECONDS=$(conf_get SHUTDOWN_SECONDS 2)
    if [ -z "$SHUTDOWN_GPIO" ] && [ -n "$SHUTDOWN_SCRIPT" ]; then
        SHUTDOWN_GPIO=$(grep -oE 'Button\([ ]*[0-9]+' "$SHUTDOWN_SCRIPT" | grep -oE '[0-9]+' | head -n1)
    fi
    : "${SHUTDOWN_GPIO:=3}"
    SHUTDOWN_OVERLAY=$(grep -hE '^dtoverlay=gpio-shutdown' /boot/firmware/config.txt /boot/config.txt 2>/dev/null | head -n1)
}

detect_usb() {
    local rules
    SHARE_FILES=()
    local file
    for file in /usr/local/bin/xdj-usb-share-start.sh /usr/local/bin/xdj-usb-share-stop.sh \
        /usr/local/bin/xdj-usb-client-watch.sh /etc/avahi/services/xdj-usb.xml \
        /etc/usbmount/mount.d/00_xdj_share /etc/usbmount/umount.d/00_xdj_unshare \
        /etc/systemd/system/xdj-usb-client.service; do
        [ -e "$file" ] && SHARE_FILES+=("$file")
    done
    rules=$(grep -lsE 'xdj-usb-share' /etc/udev/rules.d/*.rules)
    while read -r file; do
        [ -n "$file" ] && SHARE_FILES+=("$file")
    done <<<"$rules"

    if [ -e /etc/udev/rules.d/99-xdj-usb-mount.rules ]; then
        AUTOMOUNT=ours
    elif has_package usbmount || [ -e /lib/udev/rules.d/90-usbmount.rules ]; then
        AUTOMOUNT=usbmount
    elif [ -n "$rules" ]; then
        AUTOMOUNT=share # the share script itself mounts the stick
    else
        AUTOMOUNT=none
    fi
}

describe_interface() { # NAME
    local state address extra=
    state=$(cat "/sys/class/net/$1/operstate" 2>/dev/null)
    address=$(ip -4 -o addr show dev "$1" 2>/dev/null | awk '{print $4; exit}')
    if [ -n "$address" ]; then
        if [ -d "/sys/class/net/$1/wireless" ]; then
            extra=$(nmcli -t -f DEVICE,CONNECTION device 2>/dev/null | sed -n "s/^$1://p")
        fi
        printf 'connected, %s%s' "${address%/*}" "${extra:+, network \"$extra\"}"
    elif [ "$state" = up ]; then
        printf 'up, no address'
    else
        printf 'not connected'
    fi
}

detect_network() {
    WIFI='' ETHERNET=''
    local path name
    for path in /sys/class/net/*; do
        name=$(basename "$path")
        # XDJ_TEST_NET: interfaces to take as real ones, for the tests
        [ -e "$path/device" ] || [[ " ${XDJ_TEST_NET:-} " == *" $name "* ]] || continue
        case "$name" in lo | docker* | veth* | br-* | p2p*) continue ;; esac
        if [ -d "$path/wireless" ] || [[ $name == wl* ]]; then
            : "${WIFI:=$name}"
        else
            : "${ETHERNET:=$name}"
        fi
    done
    PROLINK_ENABLED=$(cfg_get ProLink enabled)
    PROLINK_INTERFACE=$(cfg_get ProLink Interface)
}

detect_controller() {
    # "client:port" of the controller in ALSA, and the name Mixxx knows it by
    MIDI_PORT='' MIDI_NAME=''
    [ -r /proc/asound/seq/clients ] || return 0
    local line client=
    while IFS= read -r line; do
        if [[ $line =~ ^Client\ +([0-9]+) ]]; then
            client=${BASH_REMATCH[1]}
        elif [[ $line =~ ^\ +Port\ +([0-9]+)\ :\ \"([^\"]*XDJ[^\"]*)\" ]]; then
            MIDI_PORT=$client:${BASH_REMATCH[1]}
            MIDI_NAME=${BASH_REMATCH[2]}
            return
        fi
    done </proc/asound/seq/clients
}

# Packages this build and the chosen options need, from payload/packages.txt:
#   GROUP PACKAGE [MINIMUM-VERSION]
# Fills NEED (to install or upgrade) and the counts for the report.
check_packages() { # GROUP...
    NEED=() PACKAGES_TOTAL=0 PACKAGES_OK=0
    local group package minimum installed wanted=" $* "
    while read -r group package minimum; do
        [[ $wanted == *" $group "* ]] || continue
        PACKAGES_TOTAL=$((PACKAGES_TOTAL + 1))
        installed=
        has_package "$package" && installed=$(dpkg-query -W -f='${Version}' "$package")
        if [ -z "$installed" ]; then
            NEED+=("$package")
            printf 'missing  %s %s\n' "$package" "$minimum"
        elif [ -n "$minimum" ] && dpkg --compare-versions "$installed" lt "$minimum"; then
            NEED+=("$package")
            printf 'too old  %s %s, needs %s\n' "$package" "$installed" "$minimum"
        else
            PACKAGES_OK=$((PACKAGES_OK + 1))
        fi
    done <"$PAYLOAD/packages.txt"
}

detect_all() {
    OS_NAME=$(. /etc/os-release && echo "${PRETTY_NAME:-unknown}")
    OS_RELEASE=$(. /etc/os-release && echo "${VERSION_CODENAME:-}")
    ARCH=$(dpkg --print-architecture 2>/dev/null || uname -m)
    MODEL=$(cat /proc/device-tree/model 2>/dev/null | tr -d '\0')
    : "${MODEL:=not a Raspberry Pi?}"
    detect_mixxx
    detect_launcher
    detect_services
    detect_usb
    detect_network
    detect_controller
    HELVETICA=0
    fc-list 2>/dev/null | grep -i 'helvetica *neue' >/dev/null && HELVETICA=1
    local groups=(mixxx eject shutdown)
    [ "$HELVETICA" = 0 ] && groups+=(fonts)
    check_packages "${groups[@]}" >"$WORK/packages"
}

unit_state() {
    printf '%s, %s' "$(systemctl is-enabled "$1" 2>/dev/null || true)" \
        "$(systemctl is-active "$1" 2>/dev/null || true)"
}

note_name() {
    case "$1" in
        63) echo "EJECT / BACK" ;;
        72) echo "MODE" ;;
        62) echo "MASTER TEMPO" ;;
        68) echo "effect button 1" ;;
        69) echo "effect button 2" ;;
        70) echo "effect button 3" ;;
        71) echo "SHIFT" ;;
        60) echo "PLAY" ;;
        61) echo "CUE" ;;
        64) echo "LOOP HALF" ;;
        65) echo "LOOP DOUBLE" ;;
        66) echo "SEARCH BACKWARD" ;;
        67) echo "SEARCH FORWARD" ;;
        73) echo "LOAD" ;;
        *) echo "MIDI note $1" ;;
    esac
}

report() {
    section "What is on this deck"
    row "Model" "$MODEL"
    row "System" "$OS_NAME, $ARCH"
    row "User" "$XDJ_USER"
    if [ -n "$MIXXX_BIN" ]; then
        row "Mixxx" "${MIXXX_VERSION:-unknown version} in $MIXXX_BIN"
        row "" "$MIXXX_FLAVOUR"
        [ -n "$MIXXX_PACKAGE" ] && row "" "also as the package mixxx $MIXXX_PACKAGE"
    else
        row "Mixxx" "not installed"
    fi
    case "$LAUNCH" in
        supervisor) row "Starts with" "$LAUNCH_FILE, restarted if it closes" ;;
        direct) row "Starts with" "$LAUNCH_FILE" ;;
        *) row "Starts with" "not found: started by hand?" ;;
    esac
    if [ -d "$XDJ_HOME/.mixxx/skins/XDJ100SX" ]; then
        row "Skin" "XDJ100SX$([ "$(cfg_get Config ResizableSkin)" = XDJ100SX ] || echo ', not the one in use')"
    else
        row "Skin" "no XDJ100SX skin"
    fi
    row "Controller" "${MIDI_NAME:-not connected}$([ -f "$XDJ_HOME/.mixxx/controllers/XDJ100SX.midi.xml" ] && echo ', mapping installed')"
    say
    if [ ${#EJECT_UNITS[@]} -gt 0 ]; then
        row "USB eject" "${EJECT_UNITS[*]} ($(unit_state "${EJECT_UNITS[0]}"))"
        row "" "$(note_name "$EJECT_NOTE") held for $EJECT_SECONDS s"
    else
        row "USB eject" "none"
    fi
    if [ ${#SHUTDOWN_UNITS[@]} -gt 0 ]; then
        row "Shutdown" "${SHUTDOWN_UNITS[*]} ($(unit_state "${SHUTDOWN_UNITS[0]}"))"
        row "" "GPIO $SHUTDOWN_GPIO, $SHUTDOWN_SCRIPT"
    else
        row "Shutdown" "none"
    fi
    [ -n "$SHUTDOWN_OVERLAY" ] && row "" "config.txt: $SHUTDOWN_OVERLAY"
    if [ ${#SHARE_FILES[@]} -gt 0 ]; then
        row "USB share" "the old one between two decks (NFS)"
    else
        row "USB share" "none"
    fi
    case "$AUTOMOUNT" in
        ours) row "USB sticks" "mounted by xdj-usb-mount" ;;
        usbmount) row "USB sticks" "mounted by usbmount" ;;
        share) row "USB sticks" "mounted by the old USB share" ;;
        none) row "USB sticks" "nothing mounts them under /media/usbN" ;;
    esac
    say
    [ -n "$WIFI" ] && row "Wi-Fi ($WIFI)" "$(describe_interface "$WIFI")"
    [ -n "$ETHERNET" ] && row "Ethernet ($ETHERNET)" "$(describe_interface "$ETHERNET")"
    if [ "${PROLINK_ENABLED:-0}" = 1 ]; then
        row "Pro DJ Link" "on, ${PROLINK_INTERFACE:-any interface}"
    else
        row "Pro DJ Link" "off"
    fi
    say
    row "Packages" "$PACKAGES_OK of $PACKAGES_TOTAL ready"
    sed 's/^/                         /' "$WORK/packages" | head -n 12
    local more
    more=$(($(wc -l <"$WORK/packages") - 12))
    [ "$more" -gt 0 ] && row "" "... and $more more"
    return 0
}

check_supported() {
    [ "$ARCH" = arm64 ] || die "This build is for 64-bit Raspberry Pi OS (arm64); this deck runs $ARCH.
The SD card needs a 64-bit Raspberry Pi OS $BUILD_RELEASE first."
    [ "$OS_RELEASE" = "$BUILD_RELEASE" ] || die "This build is for Raspberry Pi OS $BUILD_RELEASE; this deck runs $OS_NAME.
Its libraries do not match, so nothing was changed. The SD card needs Raspberry Pi OS $BUILD_RELEASE first."
    command -v systemctl >/dev/null || die "This system does not use systemd."
    command -v python3 >/dev/null || die "python3 is missing:  sudo apt install python3"
    local free
    free=$(df -Pm /usr/local | awk 'NR == 2 { print $4 }')
    [ "$free" -ge 700 ] || die "Only $free MB free on the SD card; 700 MB are needed."
}

# ---------------------------------------------------------------------------
# The questions
# ---------------------------------------------------------------------------

learn_button() {
    local line
    say "  Press the button on the deck now (15 seconds)..."
    line=$(timeout 15 stdbuf -oL aseqdump -p "$MIDI_PORT" 2>/dev/null |
        grep -m1 -oE 'Note on +0, note [0-9]+, velocity [1-9][0-9]*')
    [[ $line =~ note\ ([0-9]+) ]] || return 1
    CHOICE=${BASH_REMATCH[1]}
    say "  ${GRN}Got it: $(note_name "$CHOICE") (note $CHOICE)${R}"
}

ask_eject() {
    section "USB eject button"
    say "Holding a button unmounts the USB stick safely, and the screen then shows"
    say "\"USB Ejected\"."
    say
    if [ ${#EJECT_UNITS[@]} -gt 0 ]; then
        ask_choice "An eject service is already installed. What to do?" install \
            install "Update it to the new one" \
            keep "Leave it as it is" \
            remove "Remove it"
        DO_EJECT=$CHOICE
    elif ask_yes_no "Install the USB eject button?" y; then
        DO_EJECT=install
    else
        DO_EJECT=keep
    fi
    [ "$DO_EJECT" = install ] || return 0

    say
    local options=(
        63 "EJECT (the BACK button of the XDJ100SX mapping)"
        72 "MODE"
        62 "MASTER TEMPO"
        68 "Effect button 1"
        69 "Effect button 2"
        70 "Effect button 3"
    )
    case "$EJECT_NOTE" in
        63 | 72 | 62 | 68 | 69 | 70) ;;
        *) options+=("$EJECT_NOTE" "$(note_name "$EJECT_NOTE"), as it is now") ;;
    esac
    if [ -n "$MIDI_PORT" ] && command -v aseqdump >/dev/null; then
        options+=(learn "Another one: I will press it on the deck")
    fi
    options+=(number "Another one: I know its MIDI note number")
    while true; do
        ask_choice "Which button ejects?" "$EJECT_NOTE" "${options[@]}"
        case "$CHOICE" in
            learn) learn_button && break || say "  No button was heard." ;;
            number)
                ask_number "  MIDI note (0-127)" "$EJECT_NOTE" 0 127 whole
                CHOICE=$NUMBER
                break
                ;;
            *) break ;;
        esac
    done
    EJECT_NOTE=$((10#$CHOICE))
    say "  ${DIM}The button keeps its normal function when it is just tapped.${R}"
    say
    ask_number "Seconds to hold it" "$EJECT_SECONDS" 0.5 15 decimal
    EJECT_SECONDS=$NUMBER
}

# The pin number on the 40-pin header of each GPIO
header_pin() {
    local map=(27 28 3 5 7 29 31 26 24 21 19 23 32 33 8 10 36 11 12 35 38 40 15 16 18 22 37 13)
    echo "${map[$1]}"
}

# What else uses a GPIO now, from pinctrl: empty if it is free
gpio_in_use() {
    command -v pinctrl >/dev/null || return 0
    pinctrl get "$1" 2>/dev/null | awk '$2 !~ /^(ip|no)$/ { sub(/.*= */, ""); print; exit }'
}

ask_shutdown() {
    section "Power switch"
    say "A switch or a button between a GPIO pin and GND can close Mixxx properly and"
    say "power the Pi off."
    say
    local options=(keep "Do nothing") now="Install the power switch service"
    if [ ${#SHUTDOWN_UNITS[@]} -gt 0 ]; then
        options=(keep "Leave the one installed as it is")
        now="Replace it with the new one"
    fi
    options+=(install "$now")
    [ ${#SHUTDOWN_UNITS[@]} -gt 0 ] && options+=(remove "Remove it")
    ask_choice "What to do?" keep "${options[@]}"
    DO_SHUTDOWN=$CHOICE
    [ "$DO_SHUTDOWN" = install ] || return 0

    say
    ask_choice "What is wired to the pin?" "$SHUTDOWN_TYPE" \
        switch "An on/off switch: closed while the deck is on, opening it powers off" \
        button "A push button: holding it powers off"
    SHUTDOWN_TYPE=$CHOICE
    say
    local in_use pin
    say "  Free GPIO pins, as GPIO(header pin):"
    printf '   '
    for pin in {2..27}; do
        [ -z "$(gpio_in_use "$pin")" ] && printf ' %d(%d)' "$pin" "$(header_pin "$pin")"
    done
    echo
    say "  ${DIM}GPIO 3 (pin 5, next to GND on pin 6) also turns the Pi back on.${R}"
    while true; do
        ask_number "GPIO number (BCM)" "$SHUTDOWN_GPIO" 2 27 whole
        in_use=$(gpio_in_use "$NUMBER")
        [ -z "$in_use" ] && break
        warn "GPIO $NUMBER is in use by ${in_use}, probably the sound card or the screen."
        if [ "$ASSUME_YES" = 1 ]; then
            die "Choose another GPIO for the power switch, without --yes."
        fi
    done
    SHUTDOWN_GPIO=$((10#$NUMBER))
    say "  ${DIM}Wire it between header pin $(header_pin "$SHUTDOWN_GPIO") and any GND pin.${R}"
    if [ "$SHUTDOWN_TYPE" = button ]; then
        ask_number "Seconds to hold it" "$SHUTDOWN_SECONDS" 0.5 15 decimal
        SHUTDOWN_SECONDS=$NUMBER
    fi
    [ -n "$SHUTDOWN_OVERLAY" ] &&
        warn "config.txt already has $SHUTDOWN_OVERLAY, which powers off without closing Mixxx."
    return 0
}

ask_network() {
    section "Pro DJ Link"
    say "Links this deck with CDJs, XDJs and other decks: their USB sticks under LINK,"
    say "and their tempo. Which network are they on?"
    say
    local default=auto options=()
    if [ -n "$WIFI" ]; then
        options+=("$WIFI" "Wi-Fi ($WIFI): $(describe_interface "$WIFI")")
        default=$WIFI
    fi
    if [ -n "$ETHERNET" ]; then
        options+=("$ETHERNET" "Ethernet ($ETHERNET): $(describe_interface "$ETHERNET")")
        [ -z "$WIFI" ] && default=$ETHERNET
    fi
    options+=(auto "Both: Ethernet while a cable is connected, otherwise Wi-Fi")
    options+=(off "None: leave Pro DJ Link off")
    if [ "${PROLINK_ENABLED:-0}" = 1 ]; then
        default=${PROLINK_INTERFACE:-auto}
        case "$default" in
            "$WIFI" | "$ETHERNET" | auto) ;;
            *) default=auto ;;
        esac
    fi
    ask_choice "Network for Pro DJ Link" "$default" "${options[@]}"
    LINK_ON=$CHOICE
    if [ "$LINK_ON" = auto ]; then
        say "  ${DIM}A deck is on one network at a time: the players on Wi-Fi are not seen while"
        say "  the cable is connected.${R}"
    fi
}

ask_usb() {
    DO_SHARE=none DO_AUTOMOUNT=keep
    if [ ${#SHARE_FILES[@]} -gt 0 ]; then
        section "Old USB share"
        say "This deck shares its USB stick with another XDJ100SX the old way (NFS). Pro DJ"
        say "Link does that now, with CDJs too, and the old share would keep its ports."
        say
        ask_choice "What to do with the old USB share?" remove \
            remove "Remove it (the other decks need this build too)" \
            keep "Keep it next to Pro DJ Link, for a deck that is not updated yet"
        DO_SHARE=$CHOICE
    fi
    if [ "$AUTOMOUNT" = share ] && [ "$DO_SHARE" = remove ]; then
        # It was also what mounted the stick
        DO_AUTOMOUNT=install
    elif [ "$AUTOMOUNT" = ours ]; then
        DO_AUTOMOUNT=install
    elif [ "$AUTOMOUNT" = none ]; then
        section "USB sticks"
        say "Mixxx and Pro DJ Link look for sticks in /media/usb0, /media/usb1... and nothing"
        say "on this deck mounts them there."
        say
        ask_yes_no "Mount USB sticks automatically?" y && DO_AUTOMOUNT=install
    fi
}

ask_launcher() {
    DO_SUPERVISOR=keep
    if [ "$LAUNCH" = supervisor ]; then
        DO_SUPERVISOR=update
    elif [ "$LAUNCH" = direct ] && [[ $LAUNCH_FILE == */.xinitrc || $LAUNCH_FILE == */.xsession || $LAUNCH_FILE == */autostart ]]; then
        section "Starting Mixxx"
        ask_yes_no "Start Mixxx again by itself if it ever closes or crashes?" y && DO_SUPERVISOR=install
    fi
    return 0
}

# An upgrade from the package: what the deck has stays, brought up to date
decide_refresh() {
    DO_EJECT=keep DO_SHUTDOWN=keep DO_SHARE=none DO_AUTOMOUNT=keep DO_SUPERVISOR=keep
    [ -f /etc/systemd/system/xdj-eject.service ] && DO_EJECT=install
    [ -f /etc/systemd/system/xdj-shutdown.service ] && DO_SHUTDOWN=install
    [ ${#SHARE_FILES[@]} -gt 0 ] && DO_SHARE=keep
    [ "$AUTOMOUNT" = ours ] && DO_AUTOMOUNT=install
    [ "$LAUNCH" = supervisor ] && DO_SUPERVISOR=update
    LINK_ON=off
    if [ "${PROLINK_ENABLED:-0}" = 1 ]; then
        LINK_ON=${PROLINK_INTERFACE:-auto}
    fi
    return 0
}

summary() {
    section "Summary"
    if [ "$NEW_BUILD" = 1 ]; then
        row "Mixxx" "XDJ100SX build $BUILD_VERSION, with its skin and MIDI mapping"
    else
        row "Mixxx" "build $BUILD_VERSION already there: skin and MIDI mapping brought up to date"
    fi
    case "$DO_EJECT" in
        install) row "USB eject" "$(note_name "$EJECT_NOTE"), held for $EJECT_SECONDS s" ;;
        remove) row "USB eject" "remove" ;;
        keep) row "USB eject" "not touched" ;;
    esac
    case "$DO_SHUTDOWN" in
        install) row "Power switch" "$SHUTDOWN_TYPE on GPIO $SHUTDOWN_GPIO (pin $(header_pin "$SHUTDOWN_GPIO"))$([ "$SHUTDOWN_TYPE" = button ] && echo ", held for $SHUTDOWN_SECONDS s")" ;;
        remove) row "Power switch" "remove" ;;
        keep) row "Power switch" "not touched" ;;
    esac
    case "$LINK_ON" in
        off) row "Pro DJ Link" "off" ;;
        auto) row "Pro DJ Link" "Ethernet, otherwise Wi-Fi" ;;
        *) row "Pro DJ Link" "$LINK_ON" ;;
    esac
    case "$DO_SHARE" in
        remove) row "Old USB share" "remove" ;;
        keep) row "Old USB share" "keep, over NFSv4" ;;
    esac
    [ "$DO_AUTOMOUNT" = install ] && row "USB sticks" "mounted automatically"
    [ "$DO_SUPERVISOR" = install ] && row "Mixxx restarts" "by itself, if it closes"
    if [ -n "$PACKAGE_STAGE" ]; then
        : # apt has seen to them
    elif [ ${#NEED[@]} -gt 0 ]; then
        row "Packages" "${#NEED[@]} to install or update"
    else
        row "Packages" "nothing to install"
    fi
    if [ "$DO_BACKUP" = 1 ]; then row "Backup" "$BACKUP"; fi
    say
    say "Your music library, playlists, hot cues and sound settings are kept."
    if [ "$CLOSE_MIXXX" = 1 ] && mixxx_running; then
        warn "Mixxx will be closed and started again. Stop any track that is playing."
    fi
    return 0
}

# ---------------------------------------------------------------------------
# The steps
# ---------------------------------------------------------------------------

step_packages() {
    export DEBIAN_FRONTEND=noninteractive
    local apt=(apt-get -y -q -o DPkg::Lock::Timeout=180 -o Dpkg::Options::=--force-confold)
    progress 2 "package lists"
    "${apt[@]}" update || echo "apt update failed, trying with the lists there are"
    # apt says how far it is as  dlstatus:N:PERCENT:TEXT  and  pmstatus:PKG:PERCENT:TEXT
    "${apt[@]}" -o APT::Status-Fd=3 install --no-install-recommends "${NEED[@]}" \
        3> >(while IFS=: read -r kind _ percent text; do
            percent=${percent%%.*}
            [[ $percent =~ ^[0-9]+$ ]] || continue
            case "$kind" in
                (dlstatus) progress $((10 + percent * 40 / 100)) "$text" ;;
                (pmstatus) progress $((50 + percent / 2)) "$text" ;;
            esac
        done)
    check_packages "${PACKAGE_GROUPS[@]}"
    if [ ${#NEED[@]} -gt 0 ]; then
        echo "still missing or too old: ${NEED[*]}"
        return 1
    fi
}

# The new build has to run on this very system before anything is replaced
step_try_build() {
    progress 5 "unpacking"
    mkdir -p "$STAGE"
    tar -C "$STAGE" -xzf "$TARBALL"
    progress 60 "checking its libraries"
    local missing
    missing=$(ldd "$STAGE/usr/local/bin/mixxx" | grep 'not found' || true)
    if [ -n "$missing" ]; then
        echo "libraries this system does not have:"
        echo "$missing"
        return 1
    fi
    progress 80 "starting it once"
    chmod 755 "$WORK" "$STAGE"
    mkdir -p "$WORK/try"
    chown "$XDJ_USER" "$WORK/try"
    local out
    out=$(as_user env QT_QPA_PLATFORM=offscreen timeout 90 "$STAGE/usr/local/bin/mixxx" \
        --version --settings-path "$WORK/try" 2>&1) || true
    echo "$out"
    grep -q '^Mixxx [0-9]' <<<"$out"
}

# Everything an install may touch. What is there is saved; what is not is
# noted, so that going back removes it.
backup_paths() {
    tar -tzf "$TARBALL" | grep -v '/$' | grep -v '^usr/local/share/mixxx/' | sed 's|^|/|'
    printf '%s\n' /usr/local/share/mixxx "$(dirname "$STAMP")" "$LIBDIR" "$CONF" \
        /usr/local/bin/xdj-eject.py /usr/local/bin/xdj-shutdown.py /usr/local/sbin/xdj-usb-mount \
        /etc/systemd/system/xdj-eject.service /etc/systemd/system/xdj-shutdown.service \
        /etc/systemd/system/xdj-usb-mount@.service /etc/udev/rules.d/99-xdj-usb-mount.rules \
        /etc/sysctl.d/99-xdj-prolink-ports.conf /etc/sysctl.d/99-prolink-ports.conf \
        /etc/NetworkManager/conf.d/99-xdj-wifi-powersave-off.conf \
        /etc/modprobe.d/brcmfmac-xdj.conf "$NM_FILE" /etc/nfs.conf.d/xdj-v4only.conf /etc/exports \
        /etc/fonts/conf.d/60-xdj100sx.conf \
        "$XDJ_HOME/.mixxx/skins/XDJ100SX" "$XDJ_HOME/.mixxx/controllers/XDJ100SX.js" \
        "$XDJ_HOME/.mixxx/controllers/XDJ100SX.midi.xml" "$MIXXX_CFG" \
        "$XDJ_HOME/.mixxx/mixxxdb.sqlite" "$XDJ_HOME/mixxx-supervisor.sh"
    [ -n "$LAUNCH_FILE" ] && echo "$LAUNCH_FILE"
    [ ${#SHARE_FILES[@]} -gt 0 ] && printf '%s\n' "${SHARE_FILES[@]}"
    local unit
    for unit in "${EJECT_UNITS[@]}" "${SHUTDOWN_UNITS[@]}"; do echo "/etc/systemd/system/$unit"; done
    [ -n "$EJECT_SCRIPT" ] && echo "$EJECT_SCRIPT"
    [ -n "$SHUTDOWN_SCRIPT" ] && echo "$SHUTDOWN_SCRIPT"
    return 0
}

step_backup() {
    local path unit enabled active
    mkdir -p "$BACKUP"
    : >"$BACKUP/existing.txt"
    : >"$BACKUP/absent.txt"
    backup_paths | sort -u | while read -r path; do
        if [ -e "$path" ] || [ -L "$path" ]; then
            echo "${path#/}" >>"$BACKUP/existing.txt"
        else
            echo "${path#/}" >>"$BACKUP/absent.txt"
        fi
    done
    for unit in "${EJECT_UNITS[@]}" "${SHUTDOWN_UNITS[@]}" xdj-eject.service xdj-shutdown.service \
        xdj-usb-client.service nfs-server.service rpcbind.socket rpcbind.service rpc-statd.service; do
        enabled=$(systemctl is-enabled "$unit" 2>/dev/null || true)
        active=$(systemctl is-active "$unit" 2>/dev/null || true)
        echo "$unit ${enabled:-not-found} ${active:-inactive}"
    done | sort -u >"$BACKUP/units.txt"
    { echo "XDJ_USER=$XDJ_USER"; echo "BEFORE=${MIXXX_VERSION:-none} (${MIXXX_FLAVOUR:-no Mixxx})"; } >"$BACKUP/info"
    progress 20 "copying"
    tar -C / -czf "$BACKUP/files.tar.gz" -T "$BACKUP/existing.txt"
    progress 80 "checking the copy"
    tar -tzf "$BACKUP/files.tar.gz" >/dev/null
    touch "$BACKUP/complete"
    chown -R "$XDJ_USER:" "$XDJ_HOME/xdj100sx-backups"
    # From here on the deck changes: a failure offers to go back
    touch "$WORK/changing"
}

step_mixxx() {
    # All of it, so that nothing of the old version is left in between
    rm -rf /usr/local/share/mixxx
    local total count=0
    total=$(tar -tzf "$TARBALL" | wc -l)
    tar -C / --no-same-owner --no-overwrite-dir -xzvf "$TARBALL" | while read -r _; do
        count=$((count + 1))
        [ $((count % 100)) = 0 ] && progress $((count * 100 / total)) "$count of $total files"
        true
    done
    cmp "$STAGE/usr/local/bin/mixxx" /usr/local/bin/mixxx
    ldconfig
    install -D -m 644 "$PAYLOAD/BUILD" "$STAMP"
    # A launcher with the full path of the packaged Mixxx would go on starting
    # that one
    if [ -n "$LAUNCH_FILE" ] && grep -q '/usr/bin/mixxx' "$LAUNCH_FILE"; then
        sed -i 's|/usr/bin/mixxx|/usr/local/bin/mixxx|g' "$LAUNCH_FILE"
    fi
}

# The skin and mapping of the package, newer than the ones in the build
overlay_res() {
    [ -d "$HERE/mixxx-res" ] || return 0
    rm -rf /usr/local/share/mixxx/skins/XDJ100SX
    cp -r "$HERE/mixxx-res/skins/XDJ100SX" /usr/local/share/mixxx/skins/
    cp "$HERE"/mixxx-res/controllers/XDJ100SX.* /usr/local/share/mixxx/controllers/
}

# Where the skin and mapping that go to the user come from
res_source() {
    if [ -d "$HERE/mixxx-res" ]; then
        echo "$HERE/mixxx-res"
    else
        echo /usr/local/share/mixxx
    fi
}

# Whether Mixxx has to be closed for this: a new build, another skin or
# mapping, or its settings to change. Only the services otherwise.
mixxx_needs_closing() {
    [ "$NEW_BUILD" = 1 ] && return 0
    local res mixxx=$XDJ_HOME/.mixxx
    res=$(res_source)
    diff -rq "$res/skins/XDJ100SX" "$mixxx/skins/XDJ100SX" >/dev/null 2>&1 || return 0
    cmp -s "$res/controllers/XDJ100SX.js" "$mixxx/controllers/XDJ100SX.js" || return 0
    cmp -s "$res/controllers/XDJ100SX.midi.xml" "$mixxx/controllers/XDJ100SX.midi.xml" || return 0
    [ -r "$MIXXX_CFG" ] || return 0
    cp "$MIXXX_CFG" "$WORK/cfg.try"
    apply_cfg "$WORK/cfg.try"
    ! cmp -s "$MIXXX_CFG" "$WORK/cfg.try"
}

# Sets the skin, the controller mapping and Pro DJ Link in a mixxx.cfg
apply_cfg() { # FILE
    [ -f "$WORK/cfg.py" ] || cat >"$WORK/cfg.py" <<'PY'
import sys

path, skin, mapping, midi_name, link = sys.argv[1:]
try:
    with open(path, encoding="utf-8", errors="surrogateescape") as f:
        lines = f.read().splitlines()
except FileNotFoundError:
    lines = []


def group(name):
    """The lines of a group, as a (start, end) range; added if missing."""
    header = f"[{name}]"
    if header not in lines:
        if lines and lines[-1].strip():
            lines.append("")
        lines.append(header)
    start = lines.index(header) + 1
    end = start
    while end < len(lines) and not lines[end].startswith("["):
        end += 1
    return start, end


def put(name, key, value):
    """Set a value; None removes it."""
    start, end = group(name)
    found = [i for i in range(start, end) if lines[i].split(" ", 1)[0] == key]
    for i in reversed(found):
        del lines[i]
    if value is not None:
        lines.insert(found[0] if found else start, f"{key} {value}")


put("Config", "ResizableSkin", skin)

# The controller goes by its port's name, with no spaces. One that is set up
# already keeps the name it has.
start, end = group("ControllerPreset")
names = [line.split(" ", 1)[0] for line in lines[start:end] if line.startswith("XDJ100SX")]
for name in names or [midi_name.replace(" ", "_")]:
    put("ControllerPreset", name, mapping)
    put("Controller", name, "1")

put("ProLink", "enabled", "0" if link == "off" else "1")
if link != "off":
    put("ProLink", "Interface", None if link == "auto" else link)

with open(path, "w", encoding="utf-8", errors="surrogateescape") as f:
    f.write("\n".join(lines) + "\n")
PY
    python3 "$WORK/cfg.py" "$1" XDJ100SX "$XDJ_HOME/.mixxx/controllers/XDJ100SX.midi.xml" \
        "${MIDI_NAME:-XDJ100SX Port 1}" "$LINK_ON"
}

step_skin_and_mapping() {
    local mixxx=$XDJ_HOME/.mixxx
    overlay_res
    as_user mkdir -p "$mixxx/skins" "$mixxx/controllers"
    rm -rf "$mixxx/skins/XDJ100SX"
    cp -r /usr/local/share/mixxx/skins/XDJ100SX "$mixxx/skins/"
    rm -f "$mixxx/controllers/XDJ100SX.js" "$mixxx/controllers/XDJ100SX.midi.xml"
    cp /usr/local/share/mixxx/controllers/XDJ100SX.{js,midi.xml} "$mixxx/controllers/"
    chown -R "$XDJ_USER:" "$mixxx/skins/XDJ100SX" "$mixxx"/controllers/XDJ100SX.*
    if [ "$HELVETICA" = 0 ]; then
        install -D -m 644 "$FILES/60-xdj100sx-fonts.conf" /etc/fonts/conf.d/60-xdj100sx.conf
        fc-cache -f >/dev/null 2>&1 || true
    fi
    apply_cfg "$MIXXX_CFG"
    chown "$XDJ_USER:" "$MIXXX_CFG"

    case "$DO_SUPERVISOR" in
        install)
            install -o "$XDJ_USER" -g "$(id -g "$XDJ_USER")" -m 755 "$FILES/mixxx-supervisor.sh" "$XDJ_HOME/mixxx-supervisor.sh"
            # "mixxx ...", "exec mixxx ..." or with its path, as a line of its own
            sed -i -E 's#^([[:space:]]*@?)(exec[[:space:]]+)?([^[:space:]]*/)?mixxx([[:space:]&;]|$)#\1\2'"$XDJ_HOME"'/mixxx-supervisor.sh\4#' "$LAUNCH_FILE"
            grep -q mixxx-supervisor.sh "$LAUNCH_FILE"
            ;;
        update)
            install -o "$XDJ_USER" -g "$(id -g "$XDJ_USER")" -m 755 "$FILES/mixxx-supervisor.sh" "$XDJ_HOME/mixxx-supervisor.sh"
            ;;
    esac
}

step_network() {
    [ "$LINK_ON" = off ] && return 0
    # Port 111: rpcbind is only there for old NFS versions
    local unit
    for unit in rpcbind.socket rpcbind.service; do
        if unit_exists "$unit"; then systemctl mask --now "$unit"; fi
    done
    rm -f /etc/sysctl.d/99-prolink-ports.conf # the name it had before
    install -m 644 "$FILES/99-xdj-prolink-ports.conf" /etc/sysctl.d/
    sysctl -q -p /etc/sysctl.d/99-xdj-prolink-ports.conf

    if [ "$LINK_ON" = auto ] || [ "$LINK_ON" = "$WIFI" ]; then
        if [ -d /etc/NetworkManager ]; then
            install -D -m 644 "$FILES/99-xdj-wifi-powersave-off.conf" \
                /etc/NetworkManager/conf.d/99-xdj-wifi-powersave-off.conf
        fi
        if [ -d /sys/module/brcmfmac ]; then
            install -m 644 "$FILES/brcmfmac-xdj.conf" /etc/modprobe.d/
        fi
    fi
    if [ -n "$ETHERNET" ] && { [ "$LINK_ON" = auto ] || [ "$LINK_ON" = "$ETHERNET" ]; }; then
        setup_ethernet
    fi
}

# CDJs wired straight to each other have no DHCP server: they give themselves
# 169.254.x.x addresses, and this deck has to as well. It goes on asking for a
# DHCP address for ever: giving up would fail the connection, and start it over
# every few seconds.
setup_ethernet() {
    if ! systemctl is-active -q NetworkManager; then
        echo "NetworkManager is not running; Ethernet is left as it is"
        return 0
    fi
    local name
    while IFS= read -r name; do
        if [ "$name" != "$NM_FILE" ] && grep -q '^type=ethernet' "$name" 2>/dev/null; then
            echo "Ethernet already has a connection of its own ($name), left as it is"
            return 0
        fi
    done < <(find /etc/NetworkManager/system-connections -type f 2>/dev/null)
    nmcli connection delete "$NM_PROFILE" >/dev/null 2>&1 || true
    nmcli connection add type ethernet con-name "$NM_PROFILE" ifname "$ETHERNET" \
        connection.autoconnect-priority 10 connection.autoconnect-retries 0 \
        ipv4.method auto ipv4.link-local fallback ipv4.dhcp-timeout infinity ipv4.may-fail yes \
        ipv6.method auto
}

step_share() {
    case "$DO_SHARE" in
        remove)
            local unit file
            for unit in xdj-usb-client.service xdj-avahi-publish.service; do
                systemctl disable --now "$unit" 2>/dev/null || true
            done
            while read -r file; do
                [[ $file == /media/* ]] && { umount -l "$file" || true; }
            done < <(findmnt -nro TARGET -t nfs,nfs4)
            rm -f "${SHARE_FILES[@]}"
            if [ -f /etc/exports ]; then
                sed -i '\#^/media/usb#d' /etc/exports
                exportfs -ra 2>/dev/null || true
                if ! grep -qE '^[[:space:]]*/' /etc/exports && unit_exists nfs-server.service; then
                    systemctl disable --now nfs-server.service
                fi
            fi
            udevadm control --reload
            ;;
        keep)
            install -D -m 644 "$FILES/xdj-nfs-v4only.conf" /etc/nfs.conf.d/xdj-v4only.conf
            if unit_exists rpc-statd.service; then systemctl mask --now rpc-statd.service; fi
            if [ -e /usr/local/bin/xdj-usb-client-watch.sh ]; then
                install -m 755 "$FILES/xdj-usb-client-watch.sh" /usr/local/bin/
            fi
            systemctl try-restart nfs-server.service xdj-usb-client.service || true
            ;;
    esac
    systemctl daemon-reload
}

step_automount() {
    install -D -m 755 "$FILES/xdj-usb-mount" /usr/local/sbin/xdj-usb-mount
    install -m 644 "$FILES/xdj-usb-mount@.service" /etc/systemd/system/
    install -m 644 "$FILES/99-xdj-usb-mount.rules" /etc/udev/rules.d/
    systemctl daemon-reload
    udevadm control --reload
    # A stick that is plugged in already
    udevadm trigger --action=add --subsystem-match=block || true
}

write_conf() {
    sed -e "s|@XDJ_USER@|$XDJ_USER|" -e "s|@EJECT_NOTE@|$EJECT_NOTE|" \
        -e "s|@EJECT_SECONDS@|$EJECT_SECONDS|" -e "s|@MENU_SECONDS@|$MENU_SECONDS|" \
        -e "s|@SHUTDOWN_GPIO@|$SHUTDOWN_GPIO|" -e "s|@SHUTDOWN_TYPE@|$SHUTDOWN_TYPE|" \
        -e "s|@SHUTDOWN_SECONDS@|$SHUTDOWN_SECONDS|" "$FILES/xdj100sx.conf" >"$CONF"
    chmod 644 "$CONF"
    install -D -m 644 "$FILES/xdj_common.py" "$LIBDIR/xdj_common.py"
}

# Replaces the units found with ours, or just removes them
change_service() { # install|remove NAME UNITS...
    local action=$1 name=$2 unit
    shift 2
    for unit in "$@"; do
        [ "$action" = install ] && [ "$unit" = "$name.service" ] && continue
        systemctl disable --now "$unit" || true
        rm -f "/etc/systemd/system/$unit"
    done
    if [ "$action" = install ]; then
        install -m 755 "$FILES/$name.py" "/usr/local/bin/$name.py"
        install -m 644 "$FILES/$name.service" "/etc/systemd/system/$name.service"
        systemctl daemon-reload
        systemctl enable "$name.service"
        systemctl restart "$name.service"
        sleep 3
        systemctl is-active "$name.service"
    else
        rm -f "/usr/local/bin/$name.py"
        systemctl daemon-reload
    fi
}

step_settings() { write_conf; }
step_eject() { change_service "$DO_EJECT" xdj-eject "${EJECT_UNITS[@]}"; }
step_shutdown() { change_service "$DO_SHUTDOWN" xdj-shutdown "${SHUTDOWN_UNITS[@]}"; }

# ---------------------------------------------------------------------------
# Closing and starting Mixxx
# ---------------------------------------------------------------------------

supervisor_pids() {
    pgrep -u "$XDJ_USER" -f '^(/usr)?(/bin/)?(ba)?sh [^ ]*mixxx-supervisor\.sh( |$)'
}

# The supervisor starts Mixxx again as soon as it closes: held still meanwhile
pause_supervisor() {
    PAUSED=$(supervisor_pids)
    # shellcheck disable=SC2086
    [ -n "$PAUSED" ] && kill -STOP $PAUSED
    return 0
}

resume_supervisor() {
    # shellcheck disable=SC2086
    [ -n "${PAUSED:-}" ] && kill -CONT $PAUSED 2>/dev/null
    PAUSED=
    return 0
}

x_command() {
    local key
    for key in /tmp/serverauth.* "$XDJ_HOME/.Xauthority" /var/run/lightdm/root/:0; do
        [ -e "$key" ] && DISPLAY=:0 XAUTHORITY=$key "$@" >/dev/null 2>&1 && return 0
    done
    return 1
}

close_mixxx() {
    mixxx_running || return 0
    say "  Closing Mixxx..."
    pause_supervisor
    local i
    while true; do
        if ! x_command wmctrl -c Mixxx; then
            # Not on a screen we can reach
            pkill -TERM -x mixxx
        fi
        for ((i = 0; i < 100; i++)); do
            mixxx_running || return 0
            sleep 0.2
        done
        say
        warn "Mixxx is still open: it is asking something on the deck's screen."
        say "  With a track playing, it asks whether to quit."
        if [ "$ASSUME_YES" = 1 ]; then
            # Nobody to ask: an upgrade closes it as the power switch would
            [ "${forced:-0}" = 1 ] && return 1
            local forced=1
            say "  Closing it anyway."
            pkill -TERM -x mixxx
            continue
        fi
        read_answer "  Answer it there and press Enter; or f to force it closed, q to quit: "
        case "$REPLY" in
            [Ff]*) pkill -TERM -x mixxx; sleep 2 ;;
            [Qq]*) return 1 ;;
        esac
    done
}

# ---------------------------------------------------------------------------
# Going back
# ---------------------------------------------------------------------------

restore_backup() { # DIRECTORY
    local from=$1 unit enabled active now path
    [ -e "$from/complete" ] || die "$from is not a complete backup."
    say "Putting back $from ..."
    close_mixxx || die "Mixxx has to be closed first."
    while read -r unit enabled active; do
        systemctl stop "$unit"
        # Or its start-up link would outlive the unit
        [ "$enabled" = not-found ] && systemctl disable "$unit"
    done <"$from/units.txt" >>"$LOG" 2>&1
    while read -r path; do
        [ -n "$path" ] && rm -rf "/${path:?}"
    done < <(cat "$from/absent.txt" "$from/existing.txt")
    tar -C / --no-overwrite-dir -xzpf "$from/files.tar.gz" || die "Could not unpack $from/files.tar.gz"
    systemctl daemon-reload
    while read -r unit enabled active; do
        now=$(systemctl is-enabled "$unit" 2>/dev/null)
        [ "$now" = masked ] && [ "$enabled" != masked ] && systemctl unmask "$unit"
        case "$enabled" in
            enabled) systemctl enable "$unit" ;;
            disabled) systemctl disable "$unit" ;;
        esac
        [ "$active" = active ] && systemctl start "$unit"
    done < <(grep '^rpc' "$from/units.txt"; grep -v '^rpc' "$from/units.txt") >>"$LOG" 2>&1 # NFS needs rpcbind up first
    udevadm control --reload 2>/dev/null
    nmcli connection reload 2>/dev/null
    ldconfig
    resume_supervisor
    say "${GRN}The deck is as it was before.${R} Reboot it to be sure:  sudo reboot"
    if [ "$HERE" = /usr/lib/xdj100sx ]; then
        say "So that apt does not install it again with the next upgrade:"
        say "  sudo apt remove xdj100sx xdj100sx-mixxx"
    fi
}

choose_backup() {
    local dirs=() dir options=()
    for dir in "$XDJ_HOME"/xdj100sx-backups/*/; do
        [ -e "$dir/complete" ] && dirs=("${dir%/}" "${dirs[@]}")
    done
    [ ${#dirs[@]} -gt 0 ] || die "There is no backup in $XDJ_HOME/xdj100sx-backups."
    for dir in "${dirs[@]}"; do
        options+=("$dir" "$(basename "$dir")  before: $(sed -n 's/^BEFORE=//p' "$dir/info")")
    done
    ask_choice "Which one?" "${dirs[0]}" "${options[@]}"
    RESTORE_FROM=$CHOICE
}

# Each new build saves one, of about 40 MB: the first one (how the deck was
# before any of this) and the last three are kept
prune_backups() {
    local dirs=() dir
    for dir in "$XDJ_HOME"/xdj100sx-backups/*/; do
        [ -e "$dir/complete" ] && dirs+=("${dir%/}")
    done
    [ ${#dirs[@]} -gt 4 ] || return 0
    for dir in "${dirs[@]:1:$((${#dirs[@]} - 4))}"; do
        rm -rf "${dir:?}"
    done
}

# ---------------------------------------------------------------------------
# After it
# ---------------------------------------------------------------------------

verify() {
    section "Check"
    local bad=0 i
    check() { # TEXT COMMAND...
        local text=$1
        shift
        if "$@" >/dev/null 2>&1; then
            printf '  %s[ok]%s %s\n' "$GRN" "$R" "$text"
        else
            printf '  %s[!!]%s %s\n' "$RED" "$R" "$text"
            bad=1
        fi
    }
    if [ "$NEW_BUILD" = 1 ]; then
        check "Mixxx build $BUILD_VERSION installed" cmp "$STAGE/usr/local/bin/mixxx" /usr/local/bin/mixxx
    else
        check "Mixxx build $BUILD_VERSION installed" build_installed
    fi
    check "skin and MIDI mapping installed" \
        cmp "$(res_source)/controllers/XDJ100SX.js" "$XDJ_HOME/.mixxx/controllers/XDJ100SX.js"
    [ "$DO_EJECT" = install ] && check "USB eject running" systemctl is-active xdj-eject.service
    [ "$DO_SHUTDOWN" = install ] && check "power switch running" systemctl is-active xdj-shutdown.service
    if [ "$LINK_ON" != off ]; then
        port_free() { ! ss -lunp 'sport = :111' | grep rpcbind; }
        check "Pro DJ Link ports free" port_free
    fi
    if [ "$WAS_SUPERVISED" = 1 ] && [ "$CLOSE_MIXXX" = 1 ]; then
        resume_supervisor
        for ((i = 0; i < 40; i++)); do
            mixxx_running && break
            sleep 0.5
        done
        sleep 5
        check "Mixxx is running" mixxx_running
    fi
    return $bad
}

usage() { sed -n '2,11p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; }

main() {
    while [ $# -gt 0 ]; do
        case "$1" in
            --check) MODE=check ;;
            --yes | -y) ASSUME_YES=1 ;;
            --restore)
                MODE=restore
                if [ $# -gt 1 ] && [[ $2 != --* ]]; then
                    RESTORE_FROM=${2%/}
                    shift
                fi
                ;;
            --package)
                [ $# -gt 1 ] || die "--package needs first or upgrade."
                PACKAGE_STAGE=$2
                shift
                ;;
            --user)
                [ $# -gt 1 ] || die "--user needs a name."
                XDJ_USER=$2
                shift
                ;;
            --help | -h)
                usage
                exit 0
                ;;
            *) die "Unknown option $1. See --help." ;;
        esac
        shift
    done

    if [ "$(id -u)" != 0 ]; then
        command -v sudo >/dev/null || die "Run this as root."
        local again=(--user "${XDJ_USER:-$(id -un)}")
        [ "$ASSUME_YES" = 1 ] && again+=(--yes)
        [ "$MODE" = check ] && again+=(--check)
        [ "$MODE" = restore ] && again+=(--restore ${RESTORE_FROM:+"$RESTORE_FROM"})
        exec sudo bash "${BASH_SOURCE[0]}" "${again[@]}"
    fi

    if [ -n "$PACKAGE_STAGE" ]; then
        # From the package's postinst, inside apt: its stdin is not the person's
        # terminal, /dev/tty is, if there is one
        if [ "$PACKAGE_STAGE" = upgrade ]; then
            REFRESH=1 ASSUME_YES=1
        elif [ "${DEBIAN_FRONTEND:-}" != noninteractive ] && { exec </dev/tty; } 2>/dev/null; then
            [ -t 1 ] || exec >/dev/tty
        else
            ASSUME_YES=1
        fi
    fi

    : "${XDJ_USER:=${SUDO_USER:-}}"
    if [ -z "$XDJ_USER" ] || [ "$XDJ_USER" = root ]; then
        XDJ_USER=$(ps -o user= -C mixxx | head -n1)
        [ -n "$XDJ_USER" ] && [ "$XDJ_USER" != root ] || XDJ_USER=$(id -nu 1000 2>/dev/null)
    fi
    id "$XDJ_USER" >/dev/null 2>&1 || die "Which user does Mixxx run as? Give it with --user NAME."
    XDJ_HOME=$(getent passwd "$XDJ_USER" | cut -d: -f6)
    MIXXX_CFG=$XDJ_HOME/.mixxx/mixxx.cfg
    BACKUP=$XDJ_HOME/xdj100sx-backups/$(date +%Y%m%d-%H%M%S)
    LOG=$XDJ_HOME/xdj100sx-install.log

    [ -f "$PAYLOAD/BUILD" ] || die "The payload folder is missing. Unpack the whole installer and run it from there."
    BUILD_VERSION=$(sed -n 's/^VERSION=//p' "$PAYLOAD/BUILD")
    BUILD_RELEASE=$(sed -n 's/^RELEASE=//p' "$PAYLOAD/BUILD")
    TARBALL=$PAYLOAD/mixxx-pi-$BUILD_RELEASE.tar.gz

    # One at a time
    exec 9>/run/xdj100sx-install.lock
    flock -n 9 || die "The installer is already running."

    WORK=$(mktemp -d /var/tmp/xdj100sx.XXXXXX)
    STAGE=$WORK/stage
    trap on_exit EXIT
    trap on_interrupt INT TERM
    # An SSH connection that drops must not leave the deck half way
    trap '' HUP

    say "${B}${CYN}XDJ100SX installer${R}${B} - build $BUILD_VERSION${R}"
    if [ "$MODE" != check ]; then
        : >"$LOG" && chown "$XDJ_USER:" "$LOG"
    fi

    if [ "$MODE" = restore ]; then
        [ -n "$RESTORE_FROM" ] || choose_backup
        ask_yes_no "Put the deck back as it was in $(basename "$RESTORE_FROM")?" y || exit 0
        restore_backup "$RESTORE_FROM"
        exit 0
    fi

    say "Looking at the deck..."
    (cd "$PAYLOAD" && sha256sum --quiet -c SHA256SUMS) >/dev/null 2>&1 ||
        die "The installer is damaged (a file does not match its checksum). Copy it again."
    detect_all
    [ "$REFRESH" = 1 ] || report
    check_supported
    if [ "$MODE" = check ]; then
        say
        say "${GRN}This build can be installed here.${R} Nothing was changed."
        exit 0
    fi

    if [ "$REFRESH" = 1 ]; then
        decide_refresh
    else
        ask_eject
        ask_shutdown
        ask_network
        ask_usb
        ask_launcher
    fi
    NEW_BUILD=1
    build_installed && NEW_BUILD=0
    # Every install keeps a way back; an upgrade only when Mixxx changes
    DO_BACKUP=1
    [ "$REFRESH" = 1 ] && [ "$NEW_BUILD" = 0 ] && DO_BACKUP=0
    CLOSE_MIXXX=0
    mixxx_needs_closing && CLOSE_MIXXX=1

    PACKAGE_GROUPS=(mixxx)
    [ "$DO_EJECT" = install ] && PACKAGE_GROUPS+=(eject)
    [ "$DO_SHUTDOWN" = install ] && PACKAGE_GROUPS+=(shutdown)
    [ "$HELVETICA" = 0 ] && PACKAGE_GROUPS+=(fonts)
    check_packages "${PACKAGE_GROUPS[@]}" >/dev/null

    summary
    say
    if ! ask_yes_no "Install now?" y; then
        say "Nothing was changed. When you want it:  $(self_command)"
        exit 0
    fi

    section "Installing"
    if [ ${#NEED[@]} -gt 0 ]; then
        # The package has them as dependencies, and apt is busy with it
        if [ -n "$PACKAGE_STAGE" ]; then
            echo "packages missing, left to apt: ${NEED[*]}" >>"$LOG"
        else
            add_step 30 "Installing ${#NEED[@]} packages" step_packages
        fi
    fi
    [ "$NEW_BUILD" = 1 ] && add_step 15 "Trying the new Mixxx on this system" step_try_build
    local before_closing=${#STEP_FUNCS[@]}
    [ "$DO_BACKUP" = 1 ] && add_step 15 "Saving a backup" step_backup
    [ "$NEW_BUILD" = 1 ] && add_step 25 "Installing Mixxx" step_mixxx
    add_step 4 "Skin, MIDI mapping and Mixxx settings" step_skin_and_mapping
    [ "$DO_SHARE" != none ] && add_step 3 "Old USB share" step_share
    add_step 3 "Network for Pro DJ Link" step_network
    if [ "$DO_EJECT" = install ] || [ "$DO_SHUTDOWN" = install ] || [ "$DO_AUTOMOUNT" = install ]; then
        add_step 1 "Deck settings" step_settings
    fi
    [ "$DO_AUTOMOUNT" = install ] && add_step 2 "USB sticks" step_automount
    [ "$DO_EJECT" != keep ] && add_step 3 "USB eject" step_eject
    [ "$DO_SHUTDOWN" != keep ] && add_step 3 "Power switch" step_shutdown

    run_steps "$before_closing"
    WAS_SUPERVISED=0
    [ -n "$(supervisor_pids)" ] && WAS_SUPERVISED=1
    if [ "$CLOSE_MIXXX" = 1 ]; then
        close_mixxx || { say "Nothing on the deck was replaced."; exit 1; }
    fi
    run_steps
    rm -f "$WORK/changing"
    prune_backups

    if verify; then
        printf '\n%sDone.%s\n' "$GRN$B" "$R"
    else
        printf '\n%sInstalled, but something above needs a look.%s Log: %s\n' "$YEL$B" "$R" "$LOG"
    fi
    if [ "$REFRESH" = 1 ]; then
        return 0
    fi
    say "  To change the answers later: $(self_command)"
    say "  To go back: $(self_command --restore)"
    [ -n "$MIXXX_PACKAGE" ] && say "  The old package (mixxx $MIXXX_PACKAGE) is still there, unused. To remove it: sudo apt remove mixxx"
    say
    if [ -n "$PACKAGE_STAGE" ]; then
        # Not from inside apt
        say "Reboot the deck to finish, once apt is done:  sudo reboot"
    elif [ "$ASSUME_YES" = 1 ]; then
        say "Reboot the deck to finish:  sudo reboot"
    elif ask_yes_no "The deck needs a reboot to finish. Reboot now?" y; then
        sync
        systemctl reboot
    else
        say "Reboot it when you can:  sudo reboot"
    fi
}

main "$@"
