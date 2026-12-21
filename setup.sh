#!/bin/sh
# Adds the XDJ100SX apt repository to a deck:
#
#   curl -fsSL https://marcmonka.github.io/XDJ100SX/setup.sh | sudo sh
#
# and then:  sudo apt install xdj100sx
# From then on, updates come with:  sudo apt update && sudo apt upgrade
set -e

URL="${XDJ100SX_REPO:-https://marcmonka.github.io/XDJ100SX}"
RELEASE=trixie

fail() {
    echo "XDJ100SX: $*" >&2
    exit 1
}

[ "$(id -u)" = 0 ] || fail "run it as root:  curl -fsSL $URL/setup.sh | sudo sh"
ARCH=$(dpkg --print-architecture)
CODENAME=$(. /etc/os-release && echo "${VERSION_CODENAME:-}")
NAME=$(. /etc/os-release && echo "${PRETTY_NAME:-this system}")
[ "$ARCH" = arm64 ] ||
    fail "this needs 64-bit Raspberry Pi OS ($RELEASE); this deck runs $ARCH. Nothing was changed."
[ "$CODENAME" = "$RELEASE" ] ||
    fail "this needs Raspberry Pi OS $RELEASE (64-bit); this deck runs $NAME. Nothing was changed."

echo "Adding the XDJ100SX repository ($URL)"
# The key that signs the repository, fingerprint C47A00C7CF368CDF7B6C77A1140CF78D03796045
mkdir -p /usr/share/keyrings
cat > /usr/share/keyrings/xdj100sx.asc <<'KEY'
-----BEGIN PGP PUBLIC KEY BLOCK-----

mDMEayjyexYJKwYBBAHaRw8BAQdAoAq3ExmXpk0qajTKbixMgPaWTCGnt+e59oyU
OE22Eje0RVhESjEwMFNYIGFwdCByZXBvc2l0b3J5IDw3NzM4NzAwOSttYXJjbW9u
a2FAdXNlcnMubm9yZXBseS5naXRodWIuY29tPoivBBMWCgBXFiEExHoAx882jN97
bHehFAz3jQN5YEUFAmso8nsbFIAAAAAABAAObWFudTIsMi41KzEuMTIsMCwzAhsD
BQsJCAcCAiICBhUKCQgLAgQWAgMBAh4HAheAAAoJEBQM940DeWBFjTEBAIp+A4jf
+aXDOUpukT1dOiROrzat1HHPBRzJhm6SWqrkAQDcqUZeFmsQx8vPF7BVdWeiOP6/
hwlBm8gsLZ7+RMNkBA==
=Bz/M
-----END PGP PUBLIC KEY BLOCK-----
KEY
chmod 644 /usr/share/keyrings/xdj100sx.asc
cat > /etc/apt/sources.list.d/xdj100sx.sources <<EOF
Types: deb
URIs: $URL
Suites: $RELEASE
Components: main
Signed-By: /usr/share/keyrings/xdj100sx.asc
EOF

apt-get update -q || fail "apt-get update failed: is the deck on the internet?"
echo
echo "Done. Now install it:"
echo "  sudo apt install xdj100sx"
