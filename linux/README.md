# VpnHood — msquic for Linux (native)

This folder builds msquic for Linux as `libmsquic.so.2`, with OpenSSL linked in, for four runtimes, and packs them as
the NuGet package **`VpnHood.Net.Quic.MsQuic.LinuxNative`**, which .NET's `System.Net.Quic` loads from the app's
folder. Like `android/`, everything VpnHood-specific stays in this folder, so merges from upstream msquic stay
conflict-free.

| Runtime | System | Why |
|---------|--------|-----|
| `linux-x64`, `linux-arm64` | `ubuntu:18.04` (glibc 2.27, gcc 8) | the oldest glibc .NET 11 runs on, so the library loads wherever the app does |
| `linux-musl-x64`, `linux-musl-arm64` | `alpine:3.22` (musl 1.2.5) | OpenWrt 25.12's musl |

These are every Linux runtime VpnHood releases: its Linux packages and Docker image for x64 and arm64, and its OpenWrt
packages for x86_64 and the four aarch64 ones (generic, Cortex-A53, A72, A76), which take one arm64 build.

## Why VpnHood builds it

Microsoft's MsQuic for Linux comes as system packages, from Microsoft's own package feed, for some versions of Ubuntu,
Debian, Fedora, the Red Hat family and openSUSE; its NuGet packages hold Windows' alone. VpnHood's Linux installers
used to add that feed to the system and install the package, as root: QUIC was missing wherever that could not happen,
on OpenWrt and Alpine (musl, which Microsoft does not build for), on other distributions such as Arch (where the
installer took a copy out of the Red Hat 9 feed, which needs glibc 2.34), on servers installed without root, and
wherever the feed had no package for the release.

A build of our own, in the app's own folder, makes QUIC work wherever the app does, on any glibc 2.27 or later and on
musl, with nothing installed on the system and no package source added to it, root or not; every machine runs the
MsQuic and OpenSSL that VpnHood tested. What it costs is under "What the design gives up" below.

## Where it runs

Wherever .NET 11 runs on x64 or arm64: glibc 2.27 and later (Ubuntu 18.04, Debian 10, RHEL 8 and their successors),
and musl 1.2.5 (OpenWrt 25.12, Alpine 3.21 and later). Each push proves it in containers of the distributions people
run, on both architectures (`linux-distros` below). Not built: 32-bit ARM, x86 and other architectures, for which
VpnHood releases nothing.

## How it's built & published

The same workflow as the Android package,
[`.github/workflows/android-publish.yml`](../.github/workflows/android-publish.yml), on every push to `main`: one job
per runtime runs [`build-linux.sh`](build-linux.sh) in that runtime's container, each architecture on a runner of its
own (`ubuntu-24.04`, `ubuntu-24.04-arm`), so nothing is emulated, then runs [`quic-check`](quic-check/Program.cs) on
the build in the same container: .NET's own `System.Net.Quic`, a listener and a client over loopback, a 4 MB echo, and
the library loaded from the program's folder. `linux-distros` then runs the same check
([`distro-check.sh`](quic-check/distro-check.sh)) in containers of Ubuntu 20.04, 22.04, 24.04 and 26.04, Debian 12 and
13, Fedora 45, AlmaLinux 8, 9 and 10, Amazon Linux 2023, openSUSE Leap 15.6 and 16.0 and Arch Linux (x64 only, as it
has no arm64 image) for the glibc builds, and Alpine 3.21, 3.23 and 3.24 for the musl ones. A last job, once all of
them passed, packs the four and pushes the package to nuget.org as **`9.0.<run-number>`**, the Android package's
version. The workflow's file name is what nuget.org's
Trusted Publishing policy names: renaming it breaks publishing.

`build-linux.sh` checks what it makes and fails rather than ship a library that would let an app down quietly: the
name `libmsquic.so.2`, the architecture, no dependency past the C library (OpenSSL linked in, NUMA left out), glibc
2.27 at most, and only MsQuic's two entry points exported. It also fails where msquic's configure step reports a fast
path missing, or the headers have no `UDP_GRO`, and runs only on the system it names (Ubuntu 18.04, Alpine 3.22).

### What the design gives up

- **OpenSSL comes inside the library.** A fix to OpenSSL or msquic reaches the apps only through a new build of this
  package, a VpnHood release that references it, and its installs: a system update of OpenSSL changes nothing in them.
  Dependabot's bumps of `submodules/openssl` start the first step.
- **No NUMA awareness.** msquic links libnuma where the build finds it; this one leaves it out, as it would make
  libnuma a dependency every machine must have. A server with more than one processor socket places its work without
  it; single-socket machines, every VPS among them, lose nothing.

### glibc 2.27 and UDP offloads

glibc 2.27's `netinet/udp.h` predates `UDP_SEGMENT` (Linux 4.18) and `UDP_GRO` (Linux 5.0), and msquic leaves out its
send segmentation and receive coalescing without them. The glibc builds define both to the kernel's values; msquic
tries each on the running kernel before it uses it, so an older kernel only goes without.

## Building locally (optional)

In a container of the runtime's system, from the repository's root, with OpenSSL's source in place:

```shell
git submodule update --init submodules/openssl
docker run --rm -v "$PWD:/src" ubuntu:18.04 sh /src/linux/build-linux.sh /src /src/linux/VpnHood.Net.Quic.MsQuic.LinuxNative/native
docker run --rm -v "$PWD:/src" alpine:3.22  sh /src/linux/build-linux.sh /src /src/linux/VpnHood.Net.Quic.MsQuic.LinuxNative/native
```

Each run builds for the machine's own architecture into `native/<runtime>/libmsquic.so.2` (git-ignored); an arm64
machine, or an arm64 chroot under QEMU, makes the other two. With all four in place, from this folder:

```shell
dotnet pack VpnHood.Net.Quic.MsQuic.LinuxNative/VpnHood.Net.Quic.MsQuic.LinuxNative.csproj -c Release -o ../nupkg
```

QEMU's user mode is no place to test an arm64 build: under it, Microsoft's own arm64 MsQuic fails its TLS handshake as
ours does (2026-12-09); CI's arm64 runners check them.
