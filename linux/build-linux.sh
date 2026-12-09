#!/bin/sh
# Builds libmsquic.so.2 for the machine it runs on, with OpenSSL linked in, into <output dir>/<runtime>/. It runs in one
# of two systems, as root, in a container of that image or a chroot of its base:
#   ubuntu:18.04 - glibc 2.27, the oldest glibc .NET 11 runs on, so the library loads wherever the app does:
#                  linux-x64, linux-arm64
#   alpine:3.22  - musl 1.2.5, OpenWrt 25.12's: linux-musl-x64, linux-musl-arm64
# Usage: build-linux.sh <msquic source dir, with submodules/openssl> <output dir>
set -eu

fail() {
	echo "build-linux: $*" >&2
	exit 1
}

[ "$#" = 2 ] || fail 'Usage: build-linux.sh <msquic source dir> <output dir>'
out=$2

case "$(uname -m)" in
	x86_64) arch=x64 ;;
	aarch64) arch=arm64 ;;
	*) fail "unsupported machine: $(uname -m)" ;;
esac
if [ -f /etc/alpine-release ]; then
	libc=musl
	rid=linux-musl-$arch
else
	libc=glibc
	rid=linux-$arch
fi
# The output goes first, so a run that fails at any step, its checks and downloads among them, leaves nothing there
# that a later pack would take
rm -f "$out/$rid/libmsquic.so.2"

src=$(cd "$1" && pwd)
[ -f "$src/submodules/openssl/Configure" ] || fail "no OpenSSL source in $src/submodules/openssl (git submodule update --init submodules/openssl)"

c_flags=
newest=
if [ "$libc" = musl ]; then
	# OpenWrt 25.12's musl: a newer Alpine's could give the library a symbol the routers lack
	case "$(cat /etc/alpine-release)" in
		3.22.*) ;;
		*) fail "a musl build runs on Alpine 3.22, for musl 1.2.5, not on Alpine $(cat /etc/alpine-release)" ;;
	esac
	apk add --no-progress -q build-base cmake ninja perl linux-headers binutils file
else
	. /etc/os-release
	[ "$VERSION_ID" = 18.04 ] || fail "a glibc build runs on Ubuntu 18.04, for glibc 2.27, not on $PRETTY_NAME"
	export DEBIAN_FRONTEND=noninteractive
	apt-get update -qq
	apt-get install -y -qq --no-install-recommends gcc-8 g++-8 make ninja-build perl binutils file curl \
		ca-certificates >/dev/null
	# Ubuntu 18.04's CMake (3.10) is older than MsQuic's minimum: Kitware's own build, which runs on glibc 2.17
	cmake_version=3.31.12
	case "$arch" in
		x64) cmake_arch=x86_64 cmake_sha256=0dc2e9a6860f06bf10bd8fadc03e35d9eeb4df46e33763a7e480e987758f385c ;;
		arm64) cmake_arch=aarch64 cmake_sha256=83f8fd91d2038a56556e1400390fcfe42f79602940c494f6c6f1cdae7f9e7f40 ;;
	esac
	cmake_tar=/tmp/cmake-$cmake_version-linux-$cmake_arch.tar.gz
	curl -fsSL -o "$cmake_tar" \
		"https://github.com/Kitware/CMake/releases/download/v$cmake_version/cmake-$cmake_version-linux-$cmake_arch.tar.gz"
	echo "$cmake_sha256  $cmake_tar" | sha256sum -c - >/dev/null || fail "CMake's download does not match its hash"
	rm -rf /opt/cmake && mkdir -p /opt/cmake && tar -xzf "$cmake_tar" -C /opt/cmake --strip-components=1
	export PATH="/opt/cmake/bin:$PATH" CC=gcc-8 CXX=g++-8
	# glibc 2.27's netinet/udp.h predates UDP_SEGMENT (Linux 4.18) and UDP_GRO (5.0), and without them MsQuic leaves
	# out its send segmentation and receive coalescing, its fastest paths. The values are the kernel's ABI, and MsQuic
	# tries both on the running kernel before it uses either, so an older kernel only goes without.
	c_flags='-DUDP_SEGMENT=103 -DUDP_GRO=104'
fi

build=$src/build-linux-$rid
rm -rf "$build"
cmake -S "$src" -B "$build" -G Ninja \
	-DCMAKE_BUILD_TYPE=Release \
	-DCMAKE_C_FLAGS="$c_flags" \
	-DQUIC_TLS_LIB=openssl \
	-DQUIC_OUTPUT_DIR="$build/out" \
	-DQUIC_ENABLE_LOGGING=off \
	-DQUIC_BUILD_TOOLS=off \
	-DQUIC_BUILD_TEST=off \
	-DQUIC_BUILD_PERF=off \
	-DQUIC_SKIP_CI_CHECKS=ON \
	-DQUIC_LIBRARY_NAME=msquic >"$build.configure.log" 2>&1 || {
	tail -n 40 "$build.configure.log"
	fail 'CMake could not configure the build'
}
# MsQuic's own warnings, for a system whose headers would make a slow library
if grep -E '(UDP_SEGMENT|SO_ATTACH_REUSEPORT_CBPF|sendmmsg) is missing' "$build.configure.log"; then
	fail 'the build would leave out a fast path'
fi
# UDP_GRO, which MsQuic's configure does not check: its receive coalescing is left out without it
printf '#include <netinet/udp.h>\n#ifndef UDP_GRO\n#error no UDP_GRO\n#endif\n' |
	${CC:-cc} $c_flags -x c -c -o /dev/null - || fail 'the headers have no UDP_GRO: the build would leave out receive coalescing'
cmake --build "$build" --parallel

so=$(find "$build/out" -type f -name 'libmsquic.so.*.*.*' | head -n 1)
[ -n "$so" ] || fail "no libmsquic.so.<version> in $build/out"
# checked where it was built, and put in the output folder only once it passes
lib=$build/libmsquic.so.2
cp "$so" "$lib"
strip --strip-unneeded "$lib"

# What .NET's System.Net.Quic loads first: libmsquic.so.2 in the app's folder
readelf -d "$lib" | grep -q 'Library soname: \[libmsquic.so.2\]' || fail "$lib is not libmsquic.so.2"
case "$arch" in
	x64) machine='Advanced Micro Devices X86-64' ;;
	arm64) machine='AArch64' ;;
esac
readelf -h "$lib" | grep -q "Machine: *$machine" || fail "$lib is not for $machine"
# The system's C library alone: OpenSSL is linked in, and NUMA left out
needed=$(readelf -d "$lib" | sed -n 's/.*(NEEDED).*\[\(.*\)\]/\1/p')
for name in $needed; do
	case "$libc:$name" in
		glibc:libc.so.6 | glibc:libm.so.6 | glibc:libpthread.so.0 | glibc:libdl.so.2 | glibc:librt.so.1 | glibc:ld-linux-*) ;;
		musl:libc.musl-*.so.1) ;;
		*) fail "$lib needs $name, which a $libc system may not have" ;;
	esac
done
if [ "$libc" = glibc ]; then
	newest=$(readelf -V -W "$lib" | grep -oE 'GLIBC_[0-9]+(\.[0-9]+)+' | sed 's/GLIBC_//' | sort -t. -k1,1n -k2,2n -k3,3n -u |
		tail -n 1)
	[ "$(printf '%s\n2.27\n' "$newest" | sort -t. -k1,1n -k2,2n -k3,3n | tail -n 1)" = 2.27 ] ||
		fail "$lib needs glibc $newest, newer than .NET 11's 2.27"
fi
# MsQuic's two entry points alone: OpenSSL's symbols stay inside, apart from any OpenSSL the process loads
exports=$(readelf --dyn-syms -W "$lib" |
	awk '($5 == "GLOBAL" || $5 == "WEAK") && $7 != "UND" && $8 !~ /^msquic$/ { sub(/@.*/, "", $8); print $8 }' |
	sort | tr '\n' ' ')
[ "$exports" = 'MsQuicClose MsQuicOpenVersion ' ] || fail "$lib exports more than MsQuic: $exports"

# by a rename, so a copy cut short never stands under the name a pack takes
mkdir -p "$out/$rid"
cp "$lib" "$out/$rid/libmsquic.so.2.$$.tmp"
mv -f "$out/$rid/libmsquic.so.2.$$.tmp" "$out/$rid/libmsquic.so.2"
echo "$rid: $(wc -c <"$lib") bytes, needs: $(echo $needed)${newest:+, glibc $newest}"
