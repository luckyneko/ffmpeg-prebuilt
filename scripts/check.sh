#!/usr/bin/env bash
# Prove a built tree is what its profile claims, BEFORE it is packaged or published.
#
# A licence tier is a claim, and a filename cannot keep a promise. The failure this guards
# against is not "the build broke" — that is loud — but "a GPL-configured build shipped under an
# lgpl name", which is silent, and which relicenses every consumer's combined work. So the tier's
# assertions are checked against the linked library, via its own API.
#
# Usage: scripts/check.sh <prefix> <profile>

set -euo pipefail

PREFIX="${1:?usage: check.sh <prefix> <profile>}"
PROFILE="${2:?usage: check.sh <prefix> <profile>}"
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

# shellcheck source=/dev/null
source "${ROOT}/profiles/${PROFILE}.conf"

CC="${CC:-cc}"
probe="${PREFIX}/ffconfig"
libdir="${PREFIX}/lib"

echo "==> building probe against ${PREFIX}"
"${CC}" -std=c11 -O0 "${ROOT}/tools/ffconfig.c" \
	-I"${PREFIX}/include" -L"${libdir}" \
	-lavcodec -lavformat -lavutil -lswscale -lswresample \
	-Wl,-rpath,"${libdir}" -o "${probe}"

# Running the probe needs the runtime loader pointed at the freshly built libraries, and each
# platform wants a different lever:
#
#   Linux   the executable's RUNPATH is not enough. ffconfig.c calls no swresample function, so
#           --as-needed (default) drops -lswresample from DT_NEEDED; libavcodec then needs it
#           TRANSITIVELY, and --enable-new-dtags (also default) emits RUNPATH, which — unlike
#           RPATH — is not consulted when resolving a dependency's own dependencies.
#   Windows MinGW installs the DLLs into bin/, not lib/, so they must be on PATH.
#   macOS   the @rpath install names already resolve; setting the variable changes nothing.
#
# Set unconditionally: each is inert on the platforms that ignore it, which beats branching on
# `uname` and getting one branch subtly wrong.
runprobe() {
	LD_LIBRARY_PATH="${libdir}${LD_LIBRARY_PATH:+:${LD_LIBRARY_PATH}}" \
		PATH="${PREFIX}/bin:${PATH}" \
		"${probe}" "$@"
}

config="$(runprobe config)"
license="$(runprobe license)"
failures=0

fail() { echo "  *** FAIL: $*"; failures=$((failures + 1)); }
pass() { echo "  ok: $*"; }

echo "==> licence tier '${PROFILE}'"
echo "  license: ${license}"

for flag in "${PROFILE_REQUIRE_ABSENT[@]:-}"; do
	[[ -z "${flag}" ]] && continue
	if [[ "${config}" == *"${flag}"* ]]; then
		fail "${flag} present, but tier '${PROFILE}' forbids it"
	else
		pass "${flag} absent"
	fi
done

for flag in "${PROFILE_REQUIRE_PRESENT[@]:-}"; do
	[[ -z "${flag}" ]] && continue
	if [[ "${config}" == *"${flag}"* ]]; then
		pass "${flag} present"
	else
		fail "${flag} missing, but tier '${PROFILE}' requires it"
	fi
done

# An independent second opinion: the configure string and the actual encoder table have to agree
# before this passes. Two ways of being wrong must coincide for a bad artifact to escape.
for enc in "${PROFILE_FORBID_ENCODERS[@]:-}"; do
	[[ -z "${enc}" ]] && continue
	if runprobe has-encoder "${enc}"; then
		fail "encoder ${enc} present, but tier '${PROFILE}' forbids it"
	else
		pass "encoder ${enc} absent"
	fi
done

if [[ -n "${PROFILE_LICENSE_MATCH:-}" && "${license}" != *"${PROFILE_LICENSE_MATCH}"* ]]; then
	fail "reported license '${license}' does not contain '${PROFILE_LICENSE_MATCH}'"
fi

# The shipped tools. Run with NO environment help at all — no LD_LIBRARY_PATH, no PATH additions
# — because that is the only way to prove the executables carry a working rpath. Helped along,
# a binary with a broken rpath passes here and then fails on the first machine that extracts the
# archive somewhere else, which is every machine but this one.
echo "==> shipped tools"
for tool in ffmpeg ffprobe; do
	exe="${PREFIX}/bin/${tool}"
	[[ -f "${exe}" ]] || exe="${PREFIX}/bin/${tool}.exe"
	if [[ ! -f "${exe}" ]]; then
		fail "${tool} was not built"
		continue
	fi
	if out="$(env -u LD_LIBRARY_PATH -u DYLD_LIBRARY_PATH "${exe}" -hide_banner -version 2>&1)"; then
		pass "${tool} runs unaided: $(printf '%s' "${out}" | head -1)"
	else
		fail "${tool} will not run without help — its rpath is wrong: $(printf '%s' "${out}" | head -2 | tr '\n' ' ')"
	fi
done

# The CLI and the library must report the SAME configuration. They are separate binaries linked
# from one build, so a mismatch would mean the tools shipped are not the ones these libraries
# came from — and the licence tier was only ever checked against the library.
toolexe="${PREFIX}/bin/ffmpeg"
[[ -f "${toolexe}" ]] || toolexe="${PREFIX}/bin/ffmpeg.exe"
if [[ -f "${toolexe}" ]]; then
	if env -u LD_LIBRARY_PATH -u DYLD_LIBRARY_PATH "${toolexe}" -hide_banner -buildconf 2>&1 |
		grep -q -- "--enable-gpl"; then
		toolgpl=yes
	else
		toolgpl=no
	fi
	case "${PROFILE}:${toolgpl}" in
	lgpl:no | gpl:yes) pass "ffmpeg -buildconf agrees with tier '${PROFILE}'" ;;
	*) fail "ffmpeg -buildconf disagrees with tier '${PROFILE}' (--enable-gpl: ${toolgpl})" ;;
	esac
fi

# Relocatability, on the platforms where an archive can silently bake in an absolute path. A
# non-relocatable archive extracts fine and then fails to load from anywhere but the build
# machine's directory layout — which CI would never notice, because CI builds in that layout.
case "$(uname -s)" in
Darwin)
	echo "==> relocatability"
	while IFS= read -r dylib; do
		id="$(otool -D "${dylib}" | tail -1)"
		if [[ "${id}" == @rpath/* ]]; then
			pass "$(basename "${dylib}") id=${id}"
		else
			fail "$(basename "${dylib}") has non-relocatable install name: ${id}"
		fi
	done < <(find "${libdir}" -name '*.dylib' -type f)
	;;
Linux)
	# The Linux equivalent, and it was missing while macOS had one — which is why a broken
	# $ORIGIN rpath got as far as CI. Report the recorded value whatever it is: a wrong rpath is
	# far easier to fix when the log says what actually arrived than when it only says "failed".
	echo "==> relocatability"
	reader=""
	command -v readelf >/dev/null && reader="readelf -d"
	command -v objdump >/dev/null && [[ -z "${reader}" ]] && reader="objdump -p"
	if [[ -z "${reader}" ]]; then
		echo "  (no readelf/objdump; skipping rpath inspection)"
	else
		for f in "${PREFIX}/bin/ffmpeg" "${libdir}/libavcodec.so"; do
			[[ -e "${f}" ]] || continue
			line="$(${reader} "${f}" 2>/dev/null | grep -E "RPATH|RUNPATH" | head -1 | sed 's/^ *//')"
			if [[ "${line}" == *'$ORIGIN'* ]]; then
				pass "$(basename "${f}"): ${line}"
			else
				fail "$(basename "${f}") has no \$ORIGIN rpath — recorded: ${line:-<none>}"
			fi
		done
	fi
	;;
esac

# The probe stays: package.sh reuses it for the manifest and inventory, and it lives beside the
# build tree rather than inside the archive, so it never ships.

echo
if ((failures)); then
	echo "FAILED (${failures} failure(s))"
	exit 1
fi
echo "PASSED — artifact matches profile '${PROFILE}'"
