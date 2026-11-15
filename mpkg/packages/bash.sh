mpkg_inherit gnucommon

MPKG_TITLE="GNU Bash"
MPKG_DESC="Bash 5: mpkg itself needs bash 4 or newer, and macOS ships 3.2"
MPKG_PROVIDES_CMD=(bash)
MPKG_REQUIRES_CMD=(cc make)
# The system's malloc, as distributions build it: bash's own does not get
# along with every C library.
MPKG_CONFIGURE_FLAGS=(--without-bash-malloc)

mpkg_verify() {
    "${MPKG_SOFT}/${MPKG_DEST_NAME}/bin/bash" -c '(( BASH_VERSINFO[0] >= 4 ))' 2>/dev/null && return 0
    mpkg::err "the new bash does not run, or is older than mpkg needs"
    return 1
}
