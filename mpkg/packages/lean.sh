# Lean 4, through elan, its toolchain manager. elan's bin/ holds elan itself
# and proxies named lean, lake, ...; each runs the toolchain the project at
# hand pins (its lean-toolchain file), or else the default one, and fetches a
# toolchain the first time something asks for it. The installer only records
# which toolchain is the default, so that one is fetched here: otherwise the
# first `lean`, or the editor's `lake serve`, would sit downloading it.

mpkg_inherit scriptcommon

MPKG_TITLE="Lean"
MPKG_DESC="Lean 4 theorem prover and language (lean, lake), installed through elan"
MPKG_HOMEPAGE="https://lean-lang.org/"
MPKG_PROBE_CMD="lean"
# git: lake fetches a project's dependencies with it.
MPKG_DEPENDS=(curl git)

# The default toolchain: a release channel (stable, nightly) or one release
# (leanprover/lean4:v4.35.0). Set it in the environment or here.
: "${MPKG_LEAN_TOOLCHAIN:=stable}"
# elan's executables, as a template expanded when a shell starts and when
# installing; ELAN_HOME is elan's own variable for where it lives.
MPKG_ELAN_BIN='${ELAN_HOME:-${HOME}/.elan}/bin'

MPKG_GUARD_CMD="elan"
MPKG_VERSION_CMD="lean --version | grep -oE '[0-9]+\.[0-9]+\.[0-9]+[^,) ]*'"
MPKG_SCRIPT_URL="https://elan.lean-lang.org/elan-init.sh"
MPKG_SCRIPT_RUNNER=(sh)
MPKG_SCRIPT_ARGS=(-y --no-modify-path --default-toolchain '${MPKG_LEAN_TOOLCHAIN}')

MPKG_ENV=("path PATH ${MPKG_ELAN_BIN}")

# The installer, then the toolchain it only recorded. elan's bin/ goes on PATH
# for the rest of this run (the version probe); every shell gets it from
# MPKG_ENV.
mpkg_install() {
    mpkg_super install || return 1
    local bin; bin="$(mpkg::render "${MPKG_ELAN_BIN}")"
    [[ -x "${bin}/elan" ]] || { mpkg::err "elan did not install into ${bin}"; return 1; }
    environment_prepend PATH "${bin}"; hash -r
    mpkg::step "installing the ${MPKG_LEAN_TOOLCHAIN} toolchain"
    mpkg::run "${bin}/elan" toolchain install "${MPKG_LEAN_TOOLCHAIN}" \
        || mpkg::stage_failed "${MPKG_NAME}: could not install the ${MPKG_LEAN_TOOLCHAIN} toolchain"
}

mpkg_verify() {
    local out
    out="$("$(mpkg::render "${MPKG_ELAN_BIN}")/lean" --version 2>&1)" \
        || { mpkg::err "the new lean does not run: ${out}"; return 1; }
    mpkg::step "${out}"
}

mpkg_remove() {
    mpkg::warn "run 'elan self uninstall' to remove elan and the toolchains it fetched"
}
