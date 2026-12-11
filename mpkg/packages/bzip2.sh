mpkg_inherit srccommon

MPKG_TITLE="bzip2"
MPKG_DESC="bzip2, which GNU tar runs to unpack .tar.bz2 sources"
MPKG_HOMEPAGE="https://sourceware.org/bzip2/"
MPKG_PROBE_CMD="bzip2"
MPKG_PROVIDES_CMD=(bzip2)
MPKG_REQUIRES_CMD=(cc make)

MPKG_LISTING_URL="https://sourceware.org/pub/bzip2/"
MPKG_TAG_PATTERN='bzip2-[0-9]+\.[0-9]+\.[0-9]+\.tar\.gz'
MPKG_TARBALL_URL='https://sourceware.org/pub/bzip2/${tag}.tar.gz'
MPKG_INTREE=1

# bzip2 has no configure script: one Makefile, with the install prefix a make
# variable rendered once the version is known. Its library is static (the
# shared one is a second Makefile, not used here) and, like zlib's, built
# position-independent. CFLAGS replaces the Makefile's own, so the large-file
# define it carries is repeated. The Makefile names gcc; what this package
# requires, and every machine with a compiler has, is cc.
MPKG_CONFIGURE=""
MPKG_MAKE_VARS=(
    CC=cc
    'CFLAGS=${_CFLAGS} -O2 -fPIC -D_FILE_OFFSET_BITS=64'
    'LDFLAGS=${_LDFLAGS}'
    'PREFIX=${MPKG_SOFT}/${tag}'
)

# The Makefile puts the manual pages in ${PREFIX}/man; they go to share/man
# like every other package's.
mpkg_install() {
    mpkg_super install || return 1
    local dest="${MPKG_SOFT}/${MPKG_DEST_NAME}"
    [[ -d "${dest}/man" ]] || return 0
    mkdir -p "${dest}/share" && mv "${dest}/man" "${dest}/share/man"
}

mpkg_verify() {
    local bin="${MPKG_SOFT}/${MPKG_DEST_NAME}/bin/bzip2"
    [[ "$(printf mpkg | "${bin}" -c 2>/dev/null | "${bin}" -dc 2>/dev/null)" == mpkg ]] && return 0
    mpkg::err "the new bzip2 does not compress and decompress"
    return 1
}
