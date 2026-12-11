mpkg_inherit gnucommon

MPKG_TITLE="GNU Bash"
MPKG_DESC="Bash 5: mpkg itself needs bash ${MPKG_BASH_MIN} or newer, and macOS ships 3.2"
MPKG_PROVIDES_CMD=(bash)
MPKG_REQUIRES_CMD=(cc make)
# Configured as stage 0 configures its throwaway one: lib/seed.sh says how,
# and why.
# shellcheck disable=SC2206  # the flags are words
MPKG_CONFIGURE_FLAGS=(${MPKG_BASH_CONFIGURE})

mpkg_verify() {
    "${MPKG_SOFT}/${MPKG_DEST_NAME}/bin/bash" -c "(( BASH_VERSINFO[0] >= ${MPKG_BASH_MIN} ))" 2>/dev/null && return 0
    mpkg::err "the new bash does not run, or is older than mpkg needs"
    return 1
}
