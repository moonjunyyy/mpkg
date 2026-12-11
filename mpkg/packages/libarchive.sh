# libarchive, for its bsdunzip: the unzip that .zip release assets (ninja,
# tree-sitter) and Mason's installers ask for, where the machine has none.
# Info-ZIP's own unzip has had no release since 2009; bsdunzip, the unzip of
# FreeBSD, is maintained.

mpkg_inherit srccommon

MPKG_TITLE="libarchive"
MPKG_DESC="bsdtar and bsdunzip; the unzip for machines that have none"
MPKG_HOMEPAGE="https://www.libarchive.org/"
MPKG_PROBE_CMD="bsdtar"
MPKG_PROVIDES_CMD=(unzip bsdunzip bsdtar)
MPKG_REQUIRES_CMD=(cc make)
# The members of a .zip are deflated.
mpkg::have_header zlib.h || MPKG_DEPENDS+=(zlib)

MPKG_GITHUB_REPO="libarchive/libarchive"
MPKG_TARBALL_URL='https://github.com/${MPKG_GITHUB_REPO}/releases/download/${tag}/libarchive-${version}.tar.gz'
MPKG_TARBALL='libarchive-${version}.tar.gz'
MPKG_SRCDIR='libarchive-${version}'
MPKG_DESTDIR='libarchive-${version}'

# Static, and with zlib alone. configure would otherwise link in whatever
# else is around when it runs (liblzma, bz2, zstd, openssl, libxml2, ...), and
# the programs would differ from one machine to the next.
MPKG_CONFIGURE_FLAGS=(
    --disable-shared
    --with-zlib
    --without-bz2lib --without-libb2 --without-lz4 --without-lzma --without-lzo2 --without-zstd
    --without-iconv --without-xml2 --without-expat
    --without-openssl --without-nettle --without-mbedtls --without-cng
    --disable-acl --disable-xattr
)

# Tools and installers ask for unzip by that name. The programs are all this
# package is for, so its library and headers do not stay in the tree, nor get
# into the prefix: include/archive.h there stands in front of the archive.h of
# git's own sources (git's Makefile has its -I. after CFLAGS), and git does
# not build.
mpkg_install() {
    mpkg_super install || return 1
    local dest="${MPKG_SOFT}/${MPKG_DEST_NAME}"
    ln -sf bsdunzip "${dest}/bin/unzip" || return 1
    rm -rf "${dest}/include" "${dest}/lib"
}

mpkg_verify() {
    local bin="${MPKG_SOFT}/${MPKG_DEST_NAME}/bin" dir="${MPKG_WORK}/${MPKG_NAME}-verify" ok=0
    [[ "$("${bin}/bsdtar" --version 2>/dev/null)" == *zlib/* ]] \
        || { mpkg::err "libarchive was built without zlib: its unzip cannot unpack a deflated .zip"; return 1; }
    rm -rf "${dir}"
    mkdir -p "${dir}/in" || return 1
    printf 'mpkg\n' > "${dir}/in/file"
    ( cd "${dir}" && "${bin}/bsdtar" -c --format zip -f t.zip in && "${bin}/unzip" -q t.zip -d out ) >/dev/null 2>&1 \
        && cmp -s "${dir}/in/file" "${dir}/out/in/file" && ok=1
    rm -rf "${dir}"
    (( ok )) && return 0
    mpkg::err "the new unzip does not unpack a .zip"
    return 1
}
