# ffmpeg-prebuilt

Prebuilt FFmpeg shared libraries and headers for macOS, Linux and Windows, built to a **declared
licence tier** and verified against it before publication.

It exists because no maintained public source offers an **LGPL-configured shared** FFmpeg across
all three platforms. [BtbN/FFmpeg-Builds](https://github.com/BtbN/FFmpeg-Builds) covers Windows and
Linux well but does not build macOS at all; ConanCenter's prebuilt binaries enable x264/x265 by
default, so requesting an LGPL configuration changes the package id and silently falls back to a
source build; Homebrew and most Linux distribution packages are GPL-configured. The remaining macOS
options are either stale or ship only the `ffmpeg` executable rather than the libraries.

## The point: a tier is earned, not asserted

A filename cannot keep a promise. An FFmpeg configured `--enable-gpl` relicenses whatever links it,
whether or not a GPL codec is ever called — so the failure that matters here is not a broken build,
which is loud, but a GPL-configured binary published under an `lgpl` name, which is silent.

Every artifact is therefore interrogated through its own API before packaging
([`tools/ffconfig.c`](tools/ffconfig.c), [`scripts/check.sh`](scripts/check.sh)):

| tier | asserted of the built library |
| --- | --- |
| `lgpl` | no `--enable-gpl`, no `--enable-nonfree`, and no `libx264` / `libx265` / `libfdk_aac` encoder |
| `gpl` | `--enable-gpl` **present**, no `--enable-nonfree` |
| `nonfree` | defined for completeness; **never published** — such binaries are not redistributable |

The configure string and the actual encoder table are checked independently, so two different
things have to be wrong at once for a mislabelled artifact to escape. On macOS the check also
proves every dylib carries an `@rpath` install name, since an archive that bakes in an absolute
path extracts fine and then fails to load anywhere but the build machine's directory layout —
which CI would otherwise never notice, because CI builds in that layout.

## Artifacts

```
ffmpeg-<version>-<tier>-shared-<target>.tar.xz     (.zip on Windows)
```

for `macos-arm64`, `macos-x86_64`, `linux-x86_64`, `linux-arm64`, `windows-x86_64`.

Linkage is in the name alongside the tier because under LGPL they are different products: shared
linking satisfies the relinking requirement by itself, while a static build additionally owes
consumers relinkable object files. Only shared is published.

Each archive contains `include/`, `lib/`, `bin/` (the **`ffmpeg` and `ffprobe` executables**, and
on Windows the DLLs), upstream's licence texts, `MANIFEST.txt` (tier, full configure string,
verified source hash, build commit) and `INVENTORY.txt` (every codec, muxer and demuxer). The
manifest is what lets a consumer establish the tier **without executing anything**, which is the
only option when cross-compiling.

The tools are relocatable: they carry an rpath of `@executable_path/../lib` (macOS) or
`$ORIGIN/../lib` (Linux), so `bin/ffmpeg` works from wherever the archive is extracted, with no
`LD_LIBRARY_PATH` and no install step. `check.sh` proves this by running them with a **cleared
environment** — helped along, a binary with a broken rpath passes on the build machine and fails
on every other one.

### macOS: Gatekeeper and browser downloads

The binaries are ad-hoc signed (the Apple Silicon linker default) but **not notarized**, because
notarization needs a paid Apple Developer identity. Downloading the archive **in a browser** sets
`com.apple.quarantine`, and macOS then refuses to run it:

> Apple could not verify "ffmpeg" is free of malware that may harm your Mac or compromise your
> privacy.

Clear the attribute after extracting:

```sh
xattr -dr com.apple.quarantine ffmpeg-8.1.2-lgpl-shared-macos-arm64
```

**Downloads by tooling are unaffected.** `curl`, `wget`, CMake's `file(DOWNLOAD)` and therefore
`FetchContent` do not set the quarantine attribute — only browsers and a few GUI apps do. So a
build system consuming these archives never sees this, which is also why it went unnoticed: the
archives were verified with `curl`, and the failure only appears on the browser path.

Two consequences of the configuration, both deliberate and both one flag to change:

- **No network.** The tools read local files only, not `http(s)://` inputs. This keeps a TLS
  stack and its licensing surface out of the archive.
- **No `libavdevice`**, so there is no capture-device input and **no `-f lavfi`** virtual source
  (`testsrc`, `color`, …). Ordinary filtering with `-vf` is unaffected — `libavfilter` is
  included, since the `ffmpeg` CLI cannot be built without it.

  This is a deliberate hold rather than a limitation of the build: nothing consumes device
  capture today, so it is off until something asks. To enable it, drop `--disable-avdevice` from
  `COMMON_ARGS` in `scripts/build.sh`; the archives then carry `libavdevice` as well, and
  `-f lavfi` starts working. Expect per-platform variance if you do — device backends differ
  (AVFoundation, V4L2/ALSA, dshow) and are the most likely source of a build that succeeds on one
  runner and fails on another.

Builds configure with a neutral `--prefix=/ffmpeg-prebuilt` and install through `DESTDIR`, so no
build machine's paths appear in the published configure string or in `lib/pkgconfig/*.pc` — two
artifacts of the same version are then byte-comparable rather than differing by whichever runner
produced them. The consequence is that the shipped `.pc` files carry that placeholder prefix:
point `PKG_CONFIG_SYSROOT_DIR` at the extracted directory, or link against `include/` and `lib/`
directly, which is what a CMake consumer does anyway.

## Provenance

`scripts/fetch-source.sh` verifies the upstream tarball's **GPG signature** against FFmpeg's
published release signing key (`FCF986EA15E6E293A5644F10B4322F04D67658D8`) and requires the
signature to come from that specific key — importing a key proves nothing on its own. The signature
is the gate rather than a checksum, partly because a hash pinned here would only prove the tarball
matches what some maintainer once downloaded, and partly because upstream publishes a `.asc` for
every release and no `.sha256` at all. The observed hash is recorded afterwards, in the manifest.

No patches are applied. If one ever becomes necessary it will live in this repository as a `.patch`
and be published with the release, which is what the LGPL modification obligation asks for.

## Building

```sh
scripts/fetch-source.sh 8.1.2
FFMPEG_VERSION=8.1.2 PROFILE=lgpl TARGET=macos-arm64 PREFIX=$PWD/out scripts/build.sh
scripts/check.sh $PWD/out lgpl
```

The configure line is composed from exactly three parts — a fixed common set, the licence
[profile](profiles/), and the [target](targets/) — and nothing else may add flags. That is what
makes the published configure string a function of the artifact's name, and therefore checkable.

Releases are **manual dispatch only**: a release is a redistribution with obligations attached, so
it should be a decision someone makes, not something a push triggers.

## Using these binaries

You are redistributing FFmpeg if you ship them. LGPL artifacts require preserving the notices,
identifying the corresponding source (the manifest names it), and permitting relinking — which
dynamic linking satisfies on its own. GPL artifacts additionally impose GPL terms on your combined
work. Verify for yourself rather than trusting this README: `ffconfig config` on the shipped
libraries reports exactly what was enabled.

The build scripts in this repository are MIT-licensed. FFmpeg itself is not, and its own licence
terms govern the binaries.
