# Android Build — Developer Guide

Everything in this directory is VpnHood-specific and intentionally isolated so
upstream msquic merges stay conflict-free.

> **The primary build/publish path is CI, not this guide.** GitHub Actions builds all three ABIs on Linux
> and publishes the NuGet on every push to `main` (see
> [`.github/workflows/android-publish.yml`](../.github/workflows/android-publish.yml) and
> [README.md](README.md)). This guide covers the **local Windows build**, needed only to iterate on the
> native `libmsquic.so` before pushing. Note the Linux/CI build needs **none** of the Windows
> workarounds below — they exist purely because cross-compiling on a Windows host is awkward.

---

## Repository layout (VpnHood additions only)

```
android/
  build-android.ps1          # main build script (Windows PowerShell 7.2+)
  android-gcc-wrappers/      # generated at build time — do not commit
  artifacts/                 # generated at build time — do not commit
  DEV-GUIDE.md               # this file

submodules/
  CMakeLists.txt                      # patched: wires OpenSSL into the msquic CMake build
  fix_openssl_makefile.cmake          # post-generate hook: replaces \ with / in the
                                      # OpenSSL Makefile so GNU make on Windows works
  apply_openssl_patches.cmake         # idempotent step: applies the patch below before Configure
  patches/
    openssl-15-android-windows.patch  # Windows-host fix to OpenSSL's Configurations/15-android.conf;
                                      # applied to the (otherwise stock) openssl submodule at build time
```

The `openssl` submodule itself is left **stock** — the Windows fix is applied as a build-time patch, not
committed into the submodule. All other files are from upstream microsoft/msquic and should be left
unmodified unless a new upstream patch is needed.

---

## Prerequisites

| Tool | Notes |
|------|-------|
| PowerShell 7.2+ | `winget install Microsoft.PowerShell` |
| CMake ≥ 3.21 | Install to `C:\Program Files\CMake` — must appear in PATH **before** `C:\Strawberry\c\bin` (which ships an older cmake) |
| Ninja | Bundled with CMake or install separately |
| Android NDK r23+ | r28c tested; path **must not contain spaces** (see below) |
| Strawberry Perl | Required for OpenSSL's `Configure` script — Git's minimal Perl is insufficient |

### NDK path and spaces

OpenSSL's Perl `Configure` script uses the NDK path inside regex patterns.
Backslashes are regex metacharacters in Perl, and spaces break `cmake -E env`
quoting inside cmd.exe. For this reason the build script:

1. Resolves the NDK location.
2. Creates a junction `C:\AndroidNDK` → real NDK path (skipped if already exists).
3. Sets `ANDROID_NDK_ROOT` / `ANDROID_NDK_HOME` to the junction path with forward
   slashes.

**If your NDK is already at a space-free path** (e.g. `C:\Android\ndk\28.2.13676358`)
set `ANDROID_NDK_HOME` to it and the junction is still created but is a no-op
pass-through. Future work: make junction creation conditional on spaces being present.

---

## Building

```powershell
# from repo root — Release, all arches (default)
./android/build-android.ps1

# specific configuration / arch
./android/build-android.ps1 -Config Debug -Arch arm64
./android/build-android.ps1 -Config Release -Arch x64
./android/build-android.ps1 -Config Release -Arch arm    # 32-bit armeabi-v7a

# explicit NDK path (overrides auto-detect)
./android/build-android.ps1 -NdkPath "C:\AndroidNDK"

# wipe previous build tree before compiling (required when source root path changes)
./android/build-android.ps1 -Clean
```

### NDK auto-detection order (inside `Find-AndroidNdk`)

1. `-NdkPath` parameter
2. Environment variables: `ANDROID_NDK_LATEST_HOME`, `ANDROID_NDK_HOME`,
   `ANDROID_NDK_ROOT`, `ANDROID_NDK`
3. SDK Manager directories: `%LOCALAPPDATA%\Android\Sdk\ndk\*`,
   `C:\Android\Sdk\ndk\*`, `C:\android-sdk\ndk\*`

### Target architectures

Three ABIs are built and shipped:

| Script `-Arch` | Android ABI   | Notes                                          |
|----------------|---------------|------------------------------------------------|
| `x64`          | `x86_64`      | Android emulator and x86-64 devices            |
| `arm64`        | `arm64-v8a`   | All modern Android phones/tablets              |
| `arm`          | `armeabi-v7a` | 32-bit ARM, mainly Android TV boxes and sticks |

`x86` (32-bit Intel) remains intentionally excluded — no meaningful device population.

### Outputs

```
android/artifacts/android/
  arm64_Release_openssl/libmsquic.so   ← arm64-v8a
  arm_Release_openssl/libmsquic.so     ← armeabi-v7a
  x64_Release_openssl/libmsquic.so     ← x86_64
```

All three directories are git-ignored and regenerated on every run.

---

## Consuming this from .NET (VpnHood QUIC on Android)

The .NET projects under `android/` build with the .NET 11 SDK that `android/global.json` names; the
root `global.json` is msquic's own (SDK 10), so run `dotnet` from `android/`.

`VpnHood.Net.Quic.Android` drives MsQuic on Android via **P/Invoke over the C# bindings in
`src/cs/lib`** — it does **NOT** use `System.Net.Quic`. So a .NET consumer needs exactly two things
from this repo:

1. **`libmsquic.so`** (per ABI) — bundled into the APK. msquic statically links its own OpenSSL, so
   no `libcrypto`/`libssl` or .NET OpenSSL crypto shim is required.
2. **`src/cs/lib/msquic*.cs`** — the generated C# P/Invoke bindings, compiled into the consumer
   assembly. TLS certificate validation is done in managed code by the consumer using the **Android**
   crypto backend (`X509Certificate2` / `X509Chain`).

> **Do NOT** try to reuse `System.Net.Quic` on Android. It loads (`QuicConnection.IsSupported`
> becomes true with a bundled `libmsquic.so`) but **crashes in cert validation** (`X509_up_ref` on an
> Android cert handle passed to OpenSSL): its validation is hard-wired to the OpenSSL crypto backend,
> which clashes with Android's. Shipping `libcrypto`/`libssl`/the OpenSSL shim does not fix it. This
> was tried and abandoned — see `VpnHood/src/libs/Net/VpnHood.Net.Quic.Android/README.md` for the full
> rationale and the working client design (`AndroidQuicClient`/`Connection`/`Stream`,
> `DEFER_CERTIFICATE_VALIDATION`, SNI handling).

> Incremental-build note (consumer side): changing `libmsquic.so` is often **not** picked up by an
> incremental app build — rebuild the **app** project (`dotnet build -t:Rebuild`, or Clean+Rebuild in
> the IDE) and redeploy, otherwise the APK keeps the previously-gathered native libs.

---

## Key patches and why they exist

### OpenSSL Configure on Windows — `submodules/patches/openssl-15-android-windows.patch`

**Problem:** OpenSSL's Perl `Configure` passes the NDK path to `which()` and then
matches the result against `$ndk` using a regex. On Windows, `which()` may return
8.3 short paths or backslash separators; `$ndk` uses forward slashes. The regex
never matches, so Configure reports "no NDK clang on $PATH" and aborts.

**Fix:** A `$which_f` helper is injected that:
- Calls `Win32::GetLongPathName` to expand 8.3 short paths.
- Replaces `\` with `/` in the returned path.

The NDK path stored in `$ndk` is also normalised to forward slashes early in
Configure via `$ndk =~ s|\\|/|g`.

This fix lives as a **build-time patch** — `submodules/patches/openssl-15-android-windows.patch` —
applied to the otherwise-stock `openssl` submodule by `submodules/apply_openssl_patches.cmake` just before
Configure runs (Windows host only; the Linux/CI build doesn't need it). The apply step is idempotent.
Because the submodule itself stays stock, `git submodule update` is **safe** and won't discard the fix.

### `submodules/fix_openssl_makefile.cmake`

**Problem:** OpenSSL's generated `Makefile` contains Windows backslash paths.
GNU make (from the NDK prebuilt) treats backslashes as line continuations or
escape characters, which corrupts the paths at compile time.

**Fix:** A CMake script invoked as a post-configure step replaces `\X` (where X
is a path character) with `/X` throughout the generated Makefile.

### `submodules/CMakeLists.txt`

Patched to wire the OpenSSL source tree (fetched via FetchContent pointing at
`submodules/openssl`) into the msquic build, and to invoke
`fix_openssl_makefile.cmake` after OpenSSL's configure step.

### `android/android-gcc-wrappers/`

Modern NDK (r18+) ships only API-level-suffixed clang binaries
(`aarch64-linux-android24-clang.cmd`) but OpenSSL's Configure looks for the
legacy GCC-triple names (`aarch64-linux-android-gcc`). The build script generates
thin `.cmd` shims here that forward calls to the correct clang binary. These are
regenerated every run and are git-ignored.

### Android 7.0 (API 24, Linux before 3.14) — `src/platform/`

The package's minimum is API 24, and both builds target it (`ANDROID_API_LEVEL` in CI,
`-ApiLevel` in `build-android.ps1`). From API 28 the NDK packs relocations in Android 9's
RELR format, which Android 7.0-8.1 cannot load: the app dies when it loads the library.
Both builds fail on a `libmsquic.so` with RELR relocations. Three upstream changes keep
API 24 working:

- `src/platform/CMakeLists.txt`: the Android build leaves out `selfsign_openssl.c`, the
  test certificates, which only the tools and tests use; its `glob()` came with Android 9.
- `src/platform/datapath_epoll.c`, sends: a packet carries the type of service (`IP_TOS`,
  `IPV6_TCLASS`) only when it has ECN or DSCP. Linux before 3.13 rejects `IP_TOS` as
  ancillary data with `EINVAL`, which failed every send.
- `src/platform/datapath_epoll.c`, receives: the socket also asks for `IP_PKTINFO`, and an
  IPv4 packet's local address comes from it. Linux before 3.14 gives a dual-stack socket's
  IPv4 packets no `IPV6_PKTINFO`, and msquic stops the process on a packet without a local
  address (`CXPLAT_FRE_ASSERT(FoundLocalAddr)`).

Android 7.0's emulator runs Linux 3.10: `quic-test-android` there tests all three.

Two upstream parts need no change but matter on these kernels:

- `src/platform/datapath_linux.c`: the GSO probe sets `UDP_GRO` before its send. Linux before
  5.0 refuses that option, so GSO stays off where the kernel ignores `UDP_SEGMENT` (before
  4.18) and would send each batch as one oversized datagram. Seen on Android 8.0's 3.18.
- `src/platform/datapath_iouring.c` has the same send and receive code, unpatched: the
  Android build leaves io_uring off (`QUIC_LINUX_IOURING_ENABLED`).

---

## Common errors and fixes

| Symptom | Cause | Fix |
|---------|-------|-----|
| `CMakeCache.txt … different … source directory` | Stale build tree from a different repo location | Run with `-Clean` |
| `no NDK clang on $PATH` | OpenSSL Windows patch not applied or NDK path mismatch | Confirm `submodules/patches/openssl-15-android-windows.patch` still applies cleanly and the NDK path is correct |
| `cmake not found` / old cmake picked up | Strawberry Perl puts an old cmake in `C:\Strawberry\c\bin` | Ensure `C:\Program Files\CMake\bin` comes first in PATH (script does this automatically) |
| OpenSSL Makefile build fails with path errors | `fix_openssl_makefile.cmake` not applied | Check `submodules/CMakeLists.txt` still calls it post-configure |
| NDK not found | No env var set, NDK under `Program Files` path not in search list | Pass `-NdkPath` explicitly or set `ANDROID_NDK_HOME` |

---

## Updating from upstream msquic

```bash
git fetch upstream
git merge upstream/main          # or a release tag, e.g. upstream/v2.6.0
git submodule update --init --recursive
```

For a security fix, merge up to the commit on `main` that holds the fixed release and no
further, as `main` also takes work that no release has yet (2026-12-16: `8db3e6411` for
2.6.5, before the range storage of #6391). Two commands show whether a commit holds it:

```bash
git cherry -v <commit> <fixed release> <previous release>            # "-": on main as it is; read each "+"
git diff <fixed release> <commit> -- src/core src/platform src/inc   # only what main has beyond the release
```

No alert tells this fork of a fix, as Dependabot cannot match a library built here: watch
[msquic's advisories](https://github.com/microsoft/msquic/security/advisories).

Conflicts can only occur on the files listed in the "Key patches" section above
(`CMakeLists.txt`, `submodules/CMakeLists.txt`, `submodules/fix_openssl_makefile.cmake`,
`src/platform/CMakeLists.txt`, `src/platform/datapath_epoll.c`) and on upstream's
`.github/workflows/`, which this fork deleted: `git rm` them again, all but `android-publish.yml`.
The `android/` directory is never touched by upstream. After resolving any conflicts,
verify the patch files under `submodules/patches/` still apply, then rebuild with `-Clean`.
A merge can also break Android 7.0 without a conflict: check that `QUIC_DEFAULT_ECN_ENABLED`
(`src/core/quicdef.h`) is still `FALSE`, since ECN puts the type of service on every send,
and that the GSO probe still sets `UDP_GRO` before its send; then run `quic-test-android` on
Android 7.0's emulator.

Microsoft's own tests cover the merged tree, our datapath changes included. On Ubuntu 24.04,
from a clone, build with `-DQUIC_BUILD_TEST=on`, then run `msquiccoretest`, `msquicplatformtest`
and `msquictest`, the last two with `-PfxPath:<file>` (`scripts/install-test-certificates.ps1`
makes the file) and `msquictest` with one test to a process, as `scripts/test.ps1` runs it.

---

## Updating the OpenSSL submodule

```bash
cd submodules/openssl
git fetch
git checkout <new-tag>           # e.g. openssl-3.6.0
cd ../..
git add submodules/openssl
```

After bumping, run with `-Clean` and confirm the build succeeds. The `15-android.conf` fix is re-applied
automatically at build time; if the upstream file changed enough that the patch no longer applies, update
`submodules/patches/openssl-15-android-windows.patch`.
