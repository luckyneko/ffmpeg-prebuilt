#!/usr/bin/env bash
# Install the pinned nv-codec-headers into a prefix, so a target that asks for --enable-nvenc has
# something to configure against. No-op for targets that do not.
#
# HEADERS ONLY. Nothing of NVIDIA's is linked into an artifact and nothing of NVIDIA's is
# redistributed: FFmpeg's nvenc wrapper dlopen()s the driver's encode library at RUN time. That is
# what lets one artifact carry the encoder and still run on a machine with no NVIDIA hardware —
# the encoder reports itself unavailable instead of the binary failing to load. The headers carry
# NVIDIA's own MIT notice, so they add no licence obligation and belong to no tier; plain NVENC
# needs no --enable-nonfree (that is for libnpp and the CUDA SDK filters, which this repo does
# not build).
#
# Pinned by COMMIT, not by tag or by archive hash. A tag can be moved and GitHub's generated
# tarballs have changed bytes under a stable tag before, whereas a commit sha is the content. The
# tag name is recorded beside it for readability only — the sha is what is checked.
#
# Usage: scripts/fetch-headers.sh <prefix>

set -euo pipefail

PREFIX="${1:?usage: fetch-headers.sh <prefix>}"
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

NVCODEC_TAG="n13.1.15.0"
NVCODEC_COMMIT="0a6fba9a2820628b8103464f4c8753ee05838baa"
NVCODEC_URL="https://github.com/FFmpeg/nv-codec-headers.git"

src="${ROOT}/src/nv-codec-headers"

echo "==> nv-codec-headers ${NVCODEC_TAG} (${NVCODEC_COMMIT:0:12})"
rm -rf "${src}"
git clone -q -c advice.detachedHead=false --branch "${NVCODEC_TAG}" --depth 1 "${NVCODEC_URL}" "${src}"

# The clone asked for a tag; this proves it got the commit that tag named when this file was
# written. Cloning a tag and trusting the name is exactly the check being skipped otherwise.
got="$(git -C "${src}" rev-parse HEAD)"
if [[ "${got}" != "${NVCODEC_COMMIT}" ]]; then
	echo "nv-codec-headers ${NVCODEC_TAG} is ${got}, not the pinned ${NVCODEC_COMMIT}" >&2
	exit 1
fi
echo "  commit ok"

# Installs include/ffnvcodec/*.h and lib/pkgconfig/ffnvcodec.pc, the latter with PREFIX baked in —
# which is why it goes to a build-tree prefix that only configure ever reads, never into the
# artifact.
make -C "${src}" PREFIX="${PREFIX}" install >/dev/null
echo "==> installed to ${PREFIX}"
