#!/usr/bin/env bash
# Package a verified build into the release archive, with the manifest and licence texts that
# make it redistributable.
#
# Naming: ffmpeg-<version>-<tier>-<linkage>-<target>.<ext>
#
# The tier and linkage are in the NAME because they are what a consumer must choose between, and
# because under LGPL they are genuinely different products: shared linking satisfies the relinking
# requirement on its own, while a static build additionally owes relinkable object files. Tier
# leads the variant so every tier's assets sort together in a release listing.
#
# Usage: scripts/package.sh <ffmpeg-version> <profile> <target>

set -euo pipefail

VERSION="${1:?usage: package.sh <version> <profile> <target>}"
PROFILE="${2:?}"
TARGET="${3:?}"
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PREFIX="${ROOT}/out/${PROFILE}/${TARGET}"
DIST="${ROOT}/dist"
LINKAGE="shared"

# MinGW appends .exe, so the probe check.sh left behind has a platform-dependent name. Resolving
# it once here keeps the manifest and inventory from being silently skipped on Windows.
probe="${PREFIX}/ffconfig"
[[ -f "${probe}" ]] || probe="${PREFIX}/ffconfig.exe"
runprobe() {
	LD_LIBRARY_PATH="${PREFIX}/lib${LD_LIBRARY_PATH:+:${LD_LIBRARY_PATH}}" \
		PATH="${PREFIX}/bin:${PATH}" "${probe}" "$@"
}

name="ffmpeg-${VERSION}-${PROFILE}-${LINKAGE}-${TARGET}"
stage="${ROOT}/stage/${name}"

rm -rf "${stage}"
mkdir -p "${stage}" "${DIST}"
cp -R "${PREFIX}/include" "${PREFIX}/lib" "${stage}/"
# MinGW installs the DLLs into bin/, not lib/. Omitting it ships an archive with nothing
# loadable in it — headers and import libraries only.
[[ -d "${PREFIX}/bin" ]] && cp -R "${PREFIX}/bin" "${stage}/"

# Upstream's own licence texts travel with the binaries — required for redistribution, and the
# thing most prebuilt-binary sites omit.
src="${ROOT}/src/ffmpeg-${VERSION}"
for f in COPYING.LGPLv2.1 COPYING.LGPLv3 COPYING.GPLv2 COPYING.GPLv3 LICENSE.md CREDITS; do
	[[ -f "${src}/${f}" ]] && cp "${src}/${f}" "${stage}/"
done

# The manifest is what makes the archive self-describing: a consumer can establish the tier, the
# exact configure line and the corresponding-source location WITHOUT executing anything, which is
# the only option when cross-compiling.
cat > "${stage}/MANIFEST.txt" <<EOF
ffmpeg-prebuilt
  ffmpeg version   ${VERSION}
  licence tier     ${PROFILE}
  linkage          ${LINKAGE}
  target           ${TARGET}
  built            $(date -u +%Y-%m-%dT%H:%M:%SZ)
  build repo       ${BUILD_REPO_URL:-https://github.com/luckyneko/ffmpeg-prebuilt}
  build commit     ${BUILD_COMMIT:-unknown}

corresponding source
  https://ffmpeg.org/releases/ffmpeg-${VERSION}.tar.xz
  sha256 $(cat "${ROOT}/src/ffmpeg-${VERSION}.tar.xz.sha256" 2>/dev/null || echo unknown)
  GPG-verified against FFmpeg's release signing key at fetch time.
  No patches are applied to upstream sources. Build scripts are in the build repo above,
  at the commit named here.

configure
$(sed 's/^/  /' "${PREFIX}/share/ffmpeg-prebuilt/configure-args.txt")

full configure string as reported by the built libavutil
  $(runprobe config 2>/dev/null || echo "(see check step output)")
EOF

# The codec inventory, so a consumer can see exactly what an artifact can open before downloading
# it a second time to find out.
if [[ -f "${probe}" ]]; then
	runprobe inventory > "${stage}/INVENTORY.txt"
fi

# Both forms unpack to ONE top-level ${name}/ directory. The zip used to be made from inside the
# staged directory, so it had no top level at all and extracting it scattered bin/, include/,
# lib/ and the licence texts into whatever directory the user happened to be in. FetchContent
# hides that — it strips a single leading component either way — but file(ARCHIVE_EXTRACT) and
# every human does not.
cd "${ROOT}/stage"
case "${TARGET}" in
windows-*) zip -qr "${DIST}/${name}.zip" "${name}" ;;
*) tar -cJf "${DIST}/${name}.tar.xz" "${name}" ;;
esac

echo "==> packaged $(ls -lh "${DIST}/${name}".* | awk '{print $9, $5}')"
