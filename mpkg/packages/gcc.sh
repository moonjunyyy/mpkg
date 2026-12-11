# GCC, built by the compiler the machine has and then by itself: GCC's own
# three-stage bootstrap, in which the compiler that is installed was compiled
# by an earlier build of the same sources and the last two stages are
# compared. gmp, mpfr, mpc and isl are built along with it, from the source
# tree (contrib/download_prerequisites), so the result needs no library of
# theirs.
#
# It claims no plain name (MPKG_CLAIM=none). In the base prefix a second
# compiler would be cc for every build after it, and its libstdc++ and
# libgcc_s would stand in lib/ in front of the system's for everything that
# runs. So there it is gcc-<version>-gcc, gcc-<version>-g++ and so on, and
# nothing else of it is linked. Under its plain names it is where it is
# wanted:
#
#   mpkg venv create gcc gcc        # or: mpkg venv add <env> gcc
#   mpkg_activate gcc               # gcc, g++, cc and c++ are this GCC now
#
# (or, on purpose, in the base prefix: mpkg link gcc). What it builds finds
# its libstdc++ while that environment is active.
#
# What cannot be built: the C library. GCC compiles against the system's, and
# needs its headers (libc6-dev, glibc-devel; the SDK on macOS).

mpkg_inherit gnucommon

MPKG_TITLE="GCC"
MPKG_DESC="The GNU Compiler Collection, bootstrapped from the machine's compiler; gcc-<version>-gcc in the prefix"
MPKG_HOMEPAGE="https://gcc.gnu.org/"
MPKG_PROBE_CMD="gcc"
MPKG_REQUIRES_CMD=(cc c++ make bzip2)
MPKG_CLAIM="none"

# The front ends to build, as --enable-languages takes them.
: "${MPKG_GCC_LANGUAGES:=c,c++}"
# yes: the three-stage bootstrap. no: built once, by the machine's compiler --
# a third of the time, and a compiler nothing has checked against itself.
: "${MPKG_GCC_BOOTSTRAP:=yes}"

# Releases are directories of the listing: gcc-16.2.0/gcc-16.2.0.tar.gz.
MPKG_TAG_PATTERN='gcc-[0-9]+\.[0-9]+\.[0-9]+'
MPKG_TARBALL_URL="${MPKG_GNU_MIRROR}/gcc/"'${tag}/${tag}.tar.gz'
MPKG_CONFIGURE_FLAGS=(
    '--enable-languages=${MPKG_GCC_LANGUAGES}'
    --disable-multilib
    --disable-nls
)
[[ "${MPKG_GCC_BOOTSTRAP}" == yes ]] || MPKG_CONFIGURE_FLAGS+=(--disable-bootstrap)

mpkg_prepare() {
    mpkg::have_header stdio.h || {
        mpkg::err "gcc compiles against the system's C library and found no headers for it (${MPKG_SYSINC})"
        mpkg::err "  $(mpkg::system_hint cc)"
        return 1
    }
    mpkg_super prepare || return 1
    mpkg::step "fetching gmp, mpfr, mpc and isl into the source tree"
    ( cd "../${MPKG_SRC_DIR}" && mpkg::run ./contrib/download_prerequisites ) \
        || mpkg::stage_failed "gcc: contrib/download_prerequisites failed"
}

# GCC is built from its own tree and the system, and nothing of the prefix:
# its configure links what it finds (zstd, for one), and the libraries of the
# new compiler have to be compiled against the system alone. So the prefix's
# search paths are out of view for every stage, and configure is given no
# CFLAGS -- given any, it drops its own -g -O2, and a single-stage build would
# be a compiler compiled without optimization.
MPKG_GCC_HIDE=(CFLAGS CXXFLAGS LDFLAGS CPATH CXXPATH LIBRARY_PATH)

mpkg_configure() {
    local -a flags=()
    local f
    for f in "${MPKG_CONFIGURE_FLAGS[@]}"; do flags+=("$(mpkg::render "${f}")"); done
    mpkg::step "configuring"
    ( unset "${MPKG_GCC_HIDE[@]}"
      mpkg::run "../${MPKG_SRC_DIR}/configure" --prefix="${MPKG_SOFT}/${MPKG_DEST_NAME}" "${flags[@]}" ) \
        || mpkg::stage_failed "gcc: configure failed"
}

mpkg_build() {
    ( unset "${MPKG_GCC_HIDE[@]}"; mpkg_super build )
}

# cc and c++ beside gcc and g++, so that an environment holding this tree
# compiles with it whichever name a build uses.
mpkg_install() {
    ( unset "${MPKG_GCC_HIDE[@]}"; mpkg_super install ) || return 1
    local bin="${MPKG_SOFT}/${MPKG_DEST_NAME}/bin"
    [[ -e "${bin}/cc" ]] || ln -s gcc "${bin}/cc" || return 1
    [[ -e "${bin}/c++" || ! -e "${bin}/g++" ]] || ln -s g++ "${bin}/c++" || return 1
}

# A C program, and a C++ one where that front end was built: each has to
# compile and to run, with the libraries of this tree in view as an
# environment would have them.
mpkg_verify() {
    local tree="${MPKG_SOFT}/${MPKG_DEST_NAME}" t="${MPKG_WORK}/gcc-check" rc=0
    rm -rf "${t}" && mkdir -p "${t}" || return 1
    (
        cd "${t}" || exit 1
        export LD_LIBRARY_PATH="${tree}/lib64:${tree}/lib${LD_LIBRARY_PATH:+:${LD_LIBRARY_PATH}}"
        printf '#include <stdio.h>\nint main(void) { printf("%%d\\n", 42); return 0; }\n' > main.c
        printf '#include <iostream>\nint main() { std::cout << 42 << std::endl; return 0; }\n' > main.cc
        "${tree}/bin/gcc" -o c main.c && [[ "$(./c)" == 42 ]] || exit 1
        [[ -x "${tree}/bin/g++" ]] || exit 0
        "${tree}/bin/g++" -o cxx main.cc && [[ "$(./cxx)" == 42 ]]
    ) >>"${MPKG_LOG}" 2>&1 || rc=1
    rm -rf "${t}"
    (( rc == 0 )) && return 0
    mpkg::err "the new gcc does not build a program that runs (mpkg log ${MPKG_NAME})"
    return 1
}
