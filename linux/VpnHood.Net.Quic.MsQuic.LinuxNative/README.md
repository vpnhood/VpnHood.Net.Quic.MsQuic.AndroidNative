# VpnHood.Net.Quic.MsQuic.LinuxNative

Prebuilt [MsQuic](https://github.com/microsoft/msquic) for Linux, as `libmsquic.so.2` per runtime, with OpenSSL
linked in. It gives .NET's `System.Net.Quic` a QUIC library on any Linux the app runs on, so nothing has to be
installed on the machine: no package feed, no distribution's package, no root.

| Runtime | C library | Built on |
|---------|-----------|----------|
| `linux-x64`, `linux-arm64` | glibc 2.27 and later, the oldest .NET 11 runs on | Ubuntu 18.04 |
| `linux-musl-x64`, `linux-musl-arm64` | musl 1.2.5, as OpenWrt 25.12 | Alpine 3.22 |

```shell
dotnet add package VpnHood.Net.Quic.MsQuic.LinuxNative
```

A publish for one of these runtimes (`dotnet publish -r linux-musl-arm64`) puts `libmsquic.so.2` in the app's folder,
and `System.Net.Quic` loads it from there before any copy the system has, so the app needs no MsQuic of the system's.
A build with no runtime puts it under `runtimes/<runtime>/native/`, where .NET finds it too. Publish for the runtime of
the system's C library: a `linux-x64` publish on a musl system gets the glibc build.

- The library needs only the system's C library. OpenSSL is inside it, apart from any OpenSSL the process loads, as
  only MsQuic's two entry points are exported; .NET's own TLS and certificate checks go on using the system's OpenSSL.
- UDP send segmentation and receive coalescing are built in. MsQuic tries both on the running kernel and uses them
  where it has them.
- A fix to MsQuic or OpenSSL comes as a new version, not with the system's updates: consumers pin the version they
  tested and move it forward.
- Each build is checked before it is packed, on x64 and arm64 machines alike: .NET's `System.Net.Quic` makes a
  connection to itself over loopback with it, on the system it was built on and in the containers of Ubuntu 20.04,
  22.04, 24.04 and 26.04, Debian 12 and 13, Fedora 45, AlmaLinux 8, 9 and 10, Amazon Linux 2023, openSUSE Leap 15.6
  and 16.0, Arch Linux (x64) and Alpine 3.21, 3.23 and 3.24.
- NUMA awareness is left out, so libnuma is not a dependency.

The package is built from [vpnhood/VpnHood.Net.Quic.MsQuic.AndroidNative](https://github.com/vpnhood/VpnHood.Net.Quic.MsQuic.AndroidNative),
a fork of microsoft/msquic, whose `linux/` folder says how. It has no VpnHood dependencies. VpnHood's
`VpnHood.Net.Quic.MsQuic` references it.
