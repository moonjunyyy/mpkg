# mpkg / lib/seed.sh — what stage 0 and the engine both have to know.
#
# POSIX sh: mpkg/stage0 reads this before there is a bash to run anything
# else, and the engine (mpkg/mpkg) and the packages read the same lines, so
# each thing is declared once. Assignments only; every one of them can be set
# in the environment instead.

# The oldest bash the engine runs on (associative arrays, mapfile).
: "${MPKG_BASH_MIN:=4}"

# Where a bash is looked for besides the prefix and PATH: the package managers
# whose bin directory a bare PATH does not carry (Homebrew on Apple silicon
# and on Intel, MacPorts).
: "${MPKG_BASH_PLACES:=/opt/homebrew/bin /usr/local/bin /opt/local/bin}"

# GNU sources: packages/gnucommon.sh, and stage 0, which builds bash -- and
# make, where there is none -- from the same place. Set it to a closer mirror.
: "${MPKG_GNU_MIRROR:=https://ftp.kaist.ac.kr/gnu}"

# How bash is configured, by stage 0 and by packages/bash.sh alike. The
# system's malloc, as distributions build it: bash's own does not get along
# with every C library.
: "${MPKG_BASH_CONFIGURE:=--without-bash-malloc}"
