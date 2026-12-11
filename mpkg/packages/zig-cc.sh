# A C compiler for a machine that has none: zig cc, under the names a C
# toolchain is called by.
#
#   soft/zig-cc-<digest>/bin/{cc,c++,gcc,g++,ar,ranlib,ld}  sh wrappers
#
# zig (packages/zig.sh) is a pre-built clang that carries libc headers of its
# own, so it compiles and links where there is neither a compiler nor the C
# library's development files; what it builds runs on the system's C library,
# like anything else. That makes it the seed: with it as cc, make, bash and
# the rest are ordinary packages again.
#
# It provides cc, so the resolver brings it in where a package requires cc and
# the machine has none -- and only there. Not on macOS, where the compiler is
# the Command Line Tools' (the SDK's frameworks are nothing zig carries). And
# not for c++ alone: a machine with a C compiler and no C++ compiler would end
# up building with two toolchains.
#
# Its names are a stand-in's (MPKG_CLAIM=yield): a package that has the real
# thing -- binutils' ar, ranlib and ld -- takes them, and gets them back to
# these when it goes.

mpkg_inherit pkgcommon

MPKG_TITLE="zig cc"
MPKG_DESC="zig as the C toolchain (cc, c++, gcc, g++, ar, ranlib, ld), for a machine without a compiler"
MPKG_HOMEPAGE="https://ziglang.org/"
MPKG_KIND="binary"
MPKG_PROBE_CMD="zig"
MPKG_DEPENDS=(zig)
MPKG_DESTDIR='zig-cc-${version}'
[[ "${_OS}" == macos ]] || MPKG_PROVIDES_CMD=(cc)
MPKG_CLAIM="yield"

# zig cc traps on undefined behaviour unless an optimization level is given;
# no cc does that unasked.
: "${MPKG_ZIG_CC_FLAGS:=-fno-sanitize=undefined}"
# The linker zig has for this platform's object files. Linking goes through
# cc; this is for what asks for an ld by name (the configure scripts of GNU
# packages stop without one).
case "${_OS}" in
    macos) MPKG_ZIG_LD="ld64.lld" ;;
    *)     MPKG_ZIG_LD="ld.lld" ;;
esac
# <command> <zig subcommand> [what every call is given]
# gcc and g++ as well, as on macOS, where they are clang: more than one build
# calls the compiler by that name (OpenSSL's Configure on Linux, for one).
MPKG_ZIG_CC_TOOLS=(
    'cc      cc   ${MPKG_ZIG_CC_FLAGS}'
    'c++     c++  ${MPKG_ZIG_CC_FLAGS}'
    'gcc     cc   ${MPKG_ZIG_CC_FLAGS}'
    'g++     c++  ${MPKG_ZIG_CC_FLAGS}'
    'ar      ar'
    'ranlib  ranlib'
    'ld      ${MPKG_ZIG_LD}'
)
# zig searches its own libc headers and the system's include directories
# before the ones given with -isystem; a compiler searches them after. A
# build that names the prefix's headers that way (curl's configure turns every
# -I into -isystem for clang) would get the system's copy of a library where
# there is one, and link the prefix's. The compiler drivers are given them as
# -I, which is searched first: what the build meant.
MPKG_ZIG_CC_DRIVERS="cc c++"
MPKG_ZIG_CC_ARGS='n=$#
while [ "$n" -gt 0 ]; do
    case "$1" in
        -isystem)   set -- "$@" -I ;;
        -isystem?*) set -- "$@" "-I${1#-isystem}" ;;
        *)          set -- "$@" "$1" ;;
    esac
    shift; n=$((n - 1))
done
'

mpkg_run() {
    mpkg_discover || return 1
    mpkg::report_versions
    if mpkg::is_current; then
        MPKG_STATUS="current"
        mpkg_cleanup
        return 0
    fi
    mpkg_install || return 1
    mpkg_link    || return 1
    mpkg::drop_old_tree
    mpkg_cleanup
    MPKG_STATUS="installed"
}

# The wrappers are written out first: the version is their digest, so a change
# to the table, the flags or the prefix installs a new tree. They name zig by
# the prefix's link to it, which stays where it is when zig is upgraded.
mpkg_discover() {
    local stage="${MPKG_WORK}/zig-cc-stage" row cmd sub args
    MPKG_TMPFILES+=(zig-cc-stage)
    rm -rf "${stage}" && mkdir -p "${stage}/bin" || return 1
    for row in "${MPKG_ZIG_CC_TOOLS[@]}"; do
        read -r cmd sub args <<< "$(mpkg::render "${row}")"
        {
            printf '#!/bin/sh\n'
            [[ " ${MPKG_ZIG_CC_DRIVERS} " != *" ${sub} "* ]] || printf '%s' "${MPKG_ZIG_CC_ARGS}"
            printf 'exec "%s/bin/zig" %s %s"$@"\n' "${MPKG_PREFIX}" "${sub}" "${args:+${args} }"
        } > "${stage}/bin/${cmd}" || return 1
        chmod +x "${stage}/bin/${cmd}" || return 1
    done
    MPKG_VERSION="$(mpkg::path_digest "${stage}")"
    MPKG_TAG="${MPKG_VERSION}"
    MPKG_DEST_NAME="$(mpkg::render "${MPKG_DESTDIR}")"
}

mpkg_install() {
    local tree="${MPKG_SOFT}/${MPKG_DEST_NAME}"
    rm -rf "${tree:?}" && mkdir -p "${tree}" || return 1
    cp -R "${MPKG_WORK}/zig-cc-stage/." "${tree}/" || return 1
    mpkg::step "installed ${tree}"
}

# A C program linked against a library made with ar and ranlib, and a C++
# program: each has to build and to run. ld has to answer. And -isystem has
# to mean what it means to a compiler.
mpkg_verify() {
    local bin="${MPKG_SOFT}/${MPKG_DEST_NAME}/bin" t="${MPKG_WORK}/zig-cc-check" rc=0
    rm -rf "${t}" && mkdir -p "${t}" || return 1
    (
        cd "${t}" || exit 1
        printf 'int twice(int n) { return 2 * n; }\n' > lib.c
        printf '#include <stdio.h>\nint twice(int);\nint main(void) { printf("%%d\\n", twice(21)); return 0; }\n' > main.c
        printf '#include <iostream>\nint main() { std::cout << 42 << std::endl; return 0; }\n' > main.cc
        "${bin}/cc" -c lib.c && "${bin}/ar" rc libtwice.a lib.o && "${bin}/ranlib" libtwice.a \
            && "${bin}/cc" -o c main.c -L. -ltwice && [[ "$(./c)" == 42 ]] \
            && "${bin}/c++" -o cxx main.cc && [[ "$(./cxx)" == 42 ]] \
            && "${bin}/ld" --version || exit 1
        # A header named with -isystem is found in front of the system's own.
        mkdir sys && printf '#define MPKG_ZIG_CC_CHECK 1\n' > sys/stdlib.h \
            && printf '#include <stdlib.h>\n#ifndef MPKG_ZIG_CC_CHECK\n#error the system header came first\n#endif\n' > order.c \
            && "${bin}/cc" -isystem sys -c order.c -o order.o
    ) >>"${MPKG_LOG}" 2>&1 || rc=1
    rm -rf "${t}"
    (( rc == 0 )) && return 0
    mpkg::err "zig cc does not build a C and a C++ program that run, or has no ld (mpkg log ${MPKG_NAME})"
    return 1
}
