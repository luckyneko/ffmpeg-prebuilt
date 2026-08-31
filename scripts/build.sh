#!/usr/bin/env bash
# Build one FFmpeg for one (profile x target) pair, as shared libraries.
#
# The configure line is composed from exactly three parts: a fixed common set, the licence
# PROFILE, and the TARGET. Nothing else may add flags — that is what makes the published
# configure string a function of the artifact's name, and therefore checkable (see check.sh).
#
# Usage: FFMPEG_VERSION=8.1.2 PROFILE=lgpl TARGET=macos-arm64 PREFIX=/path/out scripts/build.sh

set -euo pipefail

FFMPEG_VERSION="${FFMPEG_VERSION:?set FFMPEG_VERSION}"
PROFILE="${PROFILE:?set PROFILE (see profiles/)}"
TARGET="${TARGET:?set TARGET (see targets/)}"
PREFIX="${PREFIX:?set PREFIX}"

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SRC_DIR="${SRC_DIR:-${ROOT}/src/ffmpeg-${FFMPEG_VERSION}}"
JOBS="${JOBS:-$( (command -v nproc >/dev/null && nproc) || sysctl -n hw.ncpu || echo 4)}"

[[ -f "${ROOT}/profiles/${PROFILE}.conf" ]] || { echo "no such profile: ${PROFILE}" >&2; exit 2; }
[[ -f "${ROOT}/targets/${TARGET}.conf" ]] || { echo "no such target: ${TARGET}" >&2; exit 2; }

# shellcheck source=/dev/null
source "${ROOT}/profiles/${PROFILE}.conf"
# shellcheck source=/dev/null
source "${ROOT}/targets/${TARGET}.conf"

# A NEUTRAL prefix, staged into place with DESTDIR. Configuring with the real output directory
# would bake this machine's absolute path into two places that ship: the configure string the
# manifest publishes, and lib/pkgconfig/*.pc. Both would then differ per build machine, so two
# artifacts of the same version could not be compared, and a consumer's pkg-config would point at
# a directory that exists only on a CI runner.
INSTALL_PREFIX="/ffmpeg-prebuilt"

# Common to every artifact this repo publishes, regardless of tier or platform.
COMMON_ARGS=(
	--prefix="${INSTALL_PREFIX}"
	--enable-shared      # LGPL's relinking requirement is satisfied by dynamic linking alone;
	--disable-static     # a static tier would additionally owe relinkable object files.
	--disable-doc
	--disable-network    # no TLS stack, and no licensing surface from one. Note the consequence
	                     # for the shipped tools: ffmpeg/ffprobe read LOCAL files only, not
	                     # http(s):// inputs. One flag to change if that is ever wanted.
	--disable-autodetect # HERMETIC BUILDS. Without this, configure links whatever happens to be
	                     # installed on the build machine: the first published macOS artifact
	                     # picked up Homebrew's libX11 by absolute path and would not start on a
	                     # clean machine, and CI could not see it because that path existed on the
	                     # runner. It also means artifact contents drift with the runner image.
	                     # Everything wanted is now enabled explicitly, and configure FAILS loudly
	                     # if it is missing rather than quietly dropping it.
	--enable-zlib        # wanted, not incidental: no zlib means no PNG encoder, so
	                     # `ffmpeg -i in.mp4 out%04d.png` would stop working.
	--disable-avdevice   # no capture devices; a live source is a separate concern.
	                     # (libpostproc needs no flag: it was GPL-only and is gone in 8.x.)
	--disable-debug
	--enable-pic
)

# ffmpeg/ffprobe ship alongside the libraries, so programs are ENABLED — which drags in avfilter,
# because the ffmpeg CLI is built on filtergraphs and will not configure without it. That is the
# real cost of shipping the tools: one more library in every archive. ffplay is skipped
# automatically wherever SDL2 is absent, which is every runner here.

# A target asking for --enable-nvenc needs nv-codec-headers on the pkg-config path. They are
# installed into a BUILD-TREE prefix by fetch-headers.sh and read only by configure, so they
# never reach an artifact — nvenc links no NVIDIA library, it dlopen()s the driver at run time.
# This is a search path, not a configure flag: the three-part rule above still holds.
if [[ "${TARGET_NEEDS_FFNVCODEC:-no}" == "yes" ]]; then
	nvprefix="${ROOT}/deps/${TARGET}"
	[[ -f "${nvprefix}/lib/pkgconfig/ffnvcodec.pc" ]] || {
		echo "${TARGET} needs nv-codec-headers; run scripts/fetch-headers.sh ${nvprefix} first" >&2
		exit 1
	}
	export PKG_CONFIG_PATH="${nvprefix}/lib/pkgconfig${PKG_CONFIG_PATH:+:${PKG_CONFIG_PATH}}"
fi

cd "${SRC_DIR}"
echo "==> configure  ffmpeg ${FFMPEG_VERSION}  profile=${PROFILE}  target=${TARGET}"

# The ${a[@]+"${a[@]}"} dance is required, not decoration: macOS ships bash 3.2, where an EMPTY
# array expanded under `set -u` is an unbound-variable error. The lgpl profile adds no flags at
# all — it is defined by what it refuses — so the default tier is exactly the empty case.
./configure "${COMMON_ARGS[@]}" \
	${PROFILE_ARGS[@]+"${PROFILE_ARGS[@]}"} \
	${TARGET_ARGS[@]+"${TARGET_ARGS[@]}"}

echo "==> build -j${JOBS}"
make -j"${JOBS}"

# Stage through DESTDIR, then lift the tree so ${PREFIX}/{include,lib} is the layout every later
# step and the published archive expect.
staging="${PREFIX}.destdir"
rm -rf "${staging}" "${PREFIX}"
make install DESTDIR="${staging}"
mkdir -p "${PREFIX}"
cp -R "${staging}${INSTALL_PREFIX}/." "${PREFIX}/"
rm -rf "${staging}"

# ELF targets get their $ORIGIN rpath here, after linking, rather than through --extra-ldflags.
# patchelf takes the string as one bash-quoted argument, so there is no configure/make/shell
# expansion chain to survive — which is what defeated the flag-based attempts.
#
# Applied to the libraries as well as the executables: RUNPATH is not inherited by a dependency,
# so libavcodec must be able to find libswresample through its OWN rpath. From bin/ the path
# resolves to ../lib, and from a library already in lib/ it resolves to lib/../lib — the same
# directory either way.
if [[ "${TARGET_NEEDS_ORIGIN_RPATH:-no}" == "yes" ]]; then
	command -v patchelf >/dev/null || {
		echo "patchelf is required for ${TARGET} but was not found" >&2
		exit 1
	}
	echo "==> setting \$ORIGIN rpath"
	while IFS= read -r f; do
		patchelf --set-rpath '$ORIGIN/../lib' "${f}"
	done < <(find "${PREFIX}/bin" "${PREFIX}/lib" -type f \( -name '*.so' -o -name '*.so.*' -o -perm -u+x \) 2>/dev/null)
fi

# Windows resolves DLLs by NAME, not by path, so a missing import is invisible until the binary
# is run on a machine that lacks it. The first published archive imported libgcc_s_seh-1.dll and
# zlib1.dll from MSYS2 and shipped neither. -static-libgcc removes the first; the rest are copied
# in here, to closure, so the archive stands alone.
#
# The rule for "is this a system DLL?" is simply whether MSYS2 provides it: anything present in
# ${MINGW_PREFIX}/bin came from the build environment and must travel, and anything absent is a
# Windows DLL that will be on the user's machine.
if [[ "${TARGET_BUNDLE_DLLS:-no}" == "yes" ]]; then
	echo "==> bundling non-system DLLs"
	mingw_bin="${MINGW_PREFIX:-/ucrt64}/bin"
	for _pass in 1 2 3; do
		added=0
		while IFS= read -r bin; do
			while IFS= read -r dll; do
				[[ -f "${PREFIX}/bin/${dll}" ]] && continue
				[[ -f "${mingw_bin}/${dll}" ]] || continue # not from MSYS2 => a system DLL
				cp "${mingw_bin}/${dll}" "${PREFIX}/bin/"
				echo "   + ${dll}"
				added=1
			done < <(objdump -p "${bin}" 2>/dev/null | awk '/DLL Name:/{print $3}')
		done < <(find "${PREFIX}/bin" -type f \( -name '*.exe' -o -name '*.dll' \))
		((added)) || break
	done
fi

# Recorded here rather than recomposed later: the manifest must state what was ACTUALLY used.
mkdir -p "${PREFIX}/share/ffmpeg-prebuilt"
printf '%s\n' "${COMMON_ARGS[@]}" \
	${PROFILE_ARGS[@]+"${PROFILE_ARGS[@]}"} \
	${TARGET_ARGS[@]+"${TARGET_ARGS[@]}"} \
	> "${PREFIX}/share/ffmpeg-prebuilt/configure-args.txt"

echo "==> installed to ${PREFIX}"
