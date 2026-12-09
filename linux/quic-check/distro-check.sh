#!/bin/sh
# quic-check in a distribution's own container: the program, published self-contained with the library beside it, is
# mounted at /check. A minimal image can lack what .NET itself needs, which the library does not: libstdc++ and libgcc,
# and OpenSSL's libssl, which .NET's own cryptography loads (the library carries an OpenSSL of its own). They come from
# the distribution's own packages; then the program runs, and its exit is this script's.
set -e
if command -v apk >/dev/null 2>&1; then
	apk add --no-progress -q libstdc++ libgcc
elif command -v apt-get >/dev/null 2>&1; then
	export DEBIAN_FRONTEND=noninteractive
	apt-get update -qq
	apt-get install -y -qq --no-install-recommends libstdc++6 >/dev/null
	# OpenSSL's package by release: libssl3t64 (Ubuntu 24.04, Debian 13), libssl3, libssl1.1 (Ubuntu 18.04, 20.04)
	apt-get install -y -qq --no-install-recommends libssl3t64 >/dev/null 2>&1 ||
		apt-get install -y -qq --no-install-recommends libssl3 >/dev/null 2>&1 ||
		apt-get install -y -qq --no-install-recommends libssl1.1 >/dev/null
elif command -v dnf >/dev/null 2>&1; then
	dnf install -y -q libstdc++ openssl-libs >/dev/null
elif command -v zypper >/dev/null 2>&1; then
	zypper -n -q install libstdc++6 >/dev/null
	zypper -n -q install libopenssl3 >/dev/null 2>&1 || zypper -n -q install libopenssl1_1 >/dev/null
elif command -v pacman >/dev/null 2>&1; then
	pacman -Sy --noconfirm --needed openssl gcc-libs >/dev/null
fi
. /etc/os-release
echo "== $PRETTY_NAME, $(uname -m)"
exec /check/quic-check
