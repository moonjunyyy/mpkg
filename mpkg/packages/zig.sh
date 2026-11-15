# Zig, the newest release from ziglang.org, checked against the SHA-256 its
# download index publishes before it is unpacked.
#
# The toolchain is one self-contained tree: the zig executable and lib/, which
# it finds from its own real location. The tree goes into the package's
# private .mpkg/zig, which is not linked into the prefix (some 400 MB in 20000
# files nothing else reads); bin/zig is a link into it.
#
# Besides Zig it compiles C and C++ (zig cc, zig c++), with libc headers of
# its own for Linux, macOS and the BSDs: packages/zig-cc.sh puts that on PATH
# as cc where the machine has no compiler.
#
# The archive is .tar.xz. Where tar does not read that by itself the xz
# package is built first -- by a C compiler. A machine with neither a compiler
# nor xz has nothing to start from, and mpkg reports the dependency cycle
# (zig-cc -> zig -> xz -> zig-cc): there xz has to come from the system.

mpkg_inherit tarcommon

MPKG_TITLE="Zig"
MPKG_DESC="The Zig toolchain: zig, and in it a C/C++ compiler with libc headers of its own"
MPKG_HOMEPAGE="https://ziglang.org/"
MPKG_PROBE_CMD="zig"
MPKG_DEPENDS=(jq)
MPKG_DESTDIR='zig-${version}'

MPKG_ZIG_INDEX="https://ziglang.org/download/index.json"
# zig names a platform the way mpkg does: x86_64-linux, aarch64-macos,
# x86_64-freebsd.
MPKG_ZIG_PLATFORM='${_UARCH}-${_OS}'
# The archive's name, as the index gives it. Declared here so that what
# unpacks it is known before the index is read (lib/util.sh, "Archives").
MPKG_ASSET='zig-${_UARCH}-${_OS}-${version}.tar.xz'
# Where the archive is downloaded from, when not from ziglang.org: one of the
# community mirrors it asks automated downloads to use
# (https://ziglang.org/download/community-mirrors/). The index, and with it
# the checksum the archive is held to, always comes from ziglang.org.
: "${MPKG_ZIG_MIRROR:=}"

mpkg_discover() {
    local index="zig-index.json" plat row
    MPKG_TMPFILES+=("${index}")
    command -v jq >/dev/null 2>&1 || { mpkg::err "jq is required to read the Zig download index"; return 1; }
    mpkg::download "${MPKG_ZIG_INDEX}" "${index}" || return 1

    # Releases only (the index also lists master), the newest one that has
    # an archive for this platform.
    plat="$(mpkg::render "${MPKG_ZIG_PLATFORM}")"
    row="$(jq -r --arg p "${plat}" '
        [to_entries[] | select(.key | test("^[0-9]+(\\.[0-9]+)+$")) | select(.value[$p] != null)]
        | sort_by(.key | split(".") | map(tonumber)) | last
        | select(. != null) | [.key, .value[$p].tarball, .value[$p].shasum] | @tsv' "${index}")"
    [[ -n "${row}" ]] || { mpkg::err "zig: no release for ${plat}"; return 1; }
    IFS=$'\t' read -r MPKG_VERSION MPKG_ASSET_URL MPKG_ZIG_SHA256 <<< "${row}"

    MPKG_TAG="${MPKG_VERSION}"
    MPKG_ASSET_FILE="${MPKG_ASSET_URL##*/}"
    MPKG_ASSET_STEM="${MPKG_ASSET_FILE%.tar.*}"
    [[ -n "${MPKG_ZIG_MIRROR}" ]] && MPKG_ASSET_URL="${MPKG_ZIG_MIRROR%/}/${MPKG_ASSET_FILE}"
    return 0
}

mpkg_fetch() {
    MPKG_DEST_NAME="$(mpkg::render "${MPKG_DESTDIR}")"
    MPKG_TMPFILES+=("${MPKG_ASSET_FILE}" "${MPKG_ASSET_STEM}")
    rm -rf "${MPKG_ASSET_STEM}"
    mpkg::download "${MPKG_ASSET_URL}" "${MPKG_ASSET_FILE}" || return 1
    mpkg::sha256_verify "${MPKG_ASSET_FILE}" "${MPKG_ZIG_SHA256}" || return 1

    mpkg::step "extracting ${MPKG_ASSET_FILE}"
    mpkg::run tar -xf "${MPKG_ASSET_FILE}" \
        || mpkg::stage_failed "zig: could not extract ${MPKG_ASSET_FILE}"
}

mpkg_install() {
    local dest="${MPKG_SOFT}/${MPKG_DEST_NAME}"
    [[ -x "${MPKG_ASSET_STEM}/zig" ]] || { mpkg::err "archive did not contain ${MPKG_ASSET_STEM}/zig"; return 1; }
    rm -rf "${dest}"
    mkdir -p "${dest}/bin" "${dest}/.mpkg" || return 1
    # Moved, not copied: the work directory is in the prefix, and 20000 files
    # are a rename away.
    mv "${MPKG_ASSET_STEM}" "${dest}/.mpkg/zig" || return 1
    ln -s ../.mpkg/zig/zig "${dest}/bin/zig" || return 1
    mpkg::step "installed into ${dest}"
}

mpkg_verify() {
    local out
    out="$("${MPKG_SOFT}/${MPKG_DEST_NAME}/bin/zig" version 2>&1)" \
        || { mpkg::err "the new zig does not run: ${out}"; return 1; }
    [[ "${out}" == "${MPKG_VERSION}" ]] \
        || { mpkg::err "unexpected 'zig version' output: ${out}"; return 1; }
}
