mpkg_inherit srccommon

MPKG_TITLE="XZ Utils"
MPKG_DESC="xz, which GNU tar runs to unpack .tar.xz sources"
MPKG_HOMEPAGE="https://tukaani.org/xz/"
MPKG_PROBE_CMD="xz"
MPKG_PROVIDES_CMD=(xz)
MPKG_REQUIRES_CMD=(cc make)

# The .tar.gz: the .tar.xz would need the xz this package is there to provide.
MPKG_GITHUB_REPO="tukaani-project/xz"
MPKG_TARBALL_URL='https://github.com/${MPKG_GITHUB_REPO}/releases/download/${tag}/xz-${version}.tar.gz'
MPKG_TARBALL='xz-${version}.tar.gz'
MPKG_SRCDIR='xz-${version}'
MPKG_DESTDIR='xz-${version}'

# Static, like zlib: a liblzma.so in the prefix would sit on LD_LIBRARY_PATH
# in front of the system's, which half of what runs on the machine loads.
# Position-independent, so that liblzma.a can go into shared objects.
MPKG_CONFIGURE_FLAGS=(--disable-shared --with-pic --disable-nls --disable-doc)

mpkg_verify() {
    local bin="${MPKG_SOFT}/${MPKG_DEST_NAME}/bin/xz"
    [[ "$(printf mpkg | "${bin}" -c 2>/dev/null | "${bin}" -dc 2>/dev/null)" == mpkg ]] && return 0
    mpkg::err "the new xz does not compress and decompress"
    return 1
}
