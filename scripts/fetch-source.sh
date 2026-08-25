#!/usr/bin/env bash
# Download an upstream FFmpeg release and verify its GPG signature before anything is built.
#
# The SIGNATURE is the gate, not a checksum. A hash pinned in this repository only proves the
# tarball matches what some maintainer once downloaded; the signature proves it is what FFmpeg
# published. Upstream serves a .asc for every release and no .sha256 at all, so the signature is
# also the only integrity artifact that actually exists.
#
# The observed SHA-256 is recorded afterwards and travels in the release manifest, so a consumer
# can pin it — but it is a record of a verified download, never the thing being trusted.
#
# Usage: scripts/fetch-source.sh <ffmpeg-version>

set -euo pipefail

VERSION="${1:?usage: fetch-source.sh <ffmpeg-version>}"
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SRC="${ROOT}/src"

# FFmpeg release signing key, as published on https://ffmpeg.org/download.html
# ("FFmpeg release signing key <ffmpeg-devel@ffmpeg.org>", RSA 2048, created 2011-04-26).
KEY_FINGERPRINT="FCF986EA15E6E293A5644F10B4322F04D67658D8"
KEY_URL="https://ffmpeg.org/ffmpeg-devel.asc"

tarball="ffmpeg-${VERSION}.tar.xz"
base="https://ffmpeg.org/releases"

mkdir -p "${SRC}"
cd "${SRC}"

echo "==> downloading ${tarball} and signature"
curl -fsSL -O "${base}/${tarball}"
curl -fsSL -O "${base}/${tarball}.asc"

echo "==> verifying signature against ${KEY_FINGERPRINT}"
export GNUPGHOME="${SRC}/.gnupg"
rm -rf "${GNUPGHOME}"
mkdir -p "${GNUPGHOME}"
chmod 700 "${GNUPGHOME}"

curl -fsSL "${KEY_URL}" | gpg --batch --import

# Importing the key is not verification: anything can be imported. The fingerprint is what is
# actually pinned, so require the signature to come from THAT key rather than from whichever key
# happened to be imported.
#
# The status goes to a FILE, not through a pipe into grep: `gpg | grep -q` makes grep exit at the
# first match, gpg takes SIGPIPE, and `set -o pipefail` then fails the script on a signature that
# actually verified.
status="${SRC}/verify.status"
if ! gpg --batch --status-file "${status}" --verify "${tarball}.asc" "${tarball}"; then
	echo "gpg rejected the signature for ${tarball}" >&2
	[[ -f "${status}" ]] && cat "${status}" >&2
	exit 1
fi

# VALIDSIG's FIRST field is the fingerprint of the key that actually signed, which for many
# projects is a signing SUBKEY; the primary key's fingerprint is the LAST field. Matching the pin
# anywhere on that line accepts both arrangements while still refusing a signature from some other
# key that happens to be in the keyring.
if ! grep -q "^\[GNUPG:\] VALIDSIG .*${KEY_FINGERPRINT}" "${status}"; then
	echo "signature is valid but not from the pinned FFmpeg release key ${KEY_FINGERPRINT}" >&2
	cat "${status}" >&2
	exit 1
fi
echo "  signature ok (pinned key ${KEY_FINGERPRINT})"

sha256="$( (command -v sha256sum >/dev/null && sha256sum "${tarball}" || shasum -a 256 "${tarball}") | cut -d' ' -f1)"
echo "  sha256: ${sha256}"
echo "${sha256}" > "${SRC}/${tarball}.sha256"

echo "==> extracting"
rm -rf "ffmpeg-${VERSION}"
tar -xf "${tarball}"
echo "==> ${SRC}/ffmpeg-${VERSION}"
