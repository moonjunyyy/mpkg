# TeX Live, installed by its own installer (install-tl) and from then on kept
# by its own package manager (tlmgr install / update), so this is a script
# package: nothing is linked into the prefix and mpkg compares no versions.
#
# Layout. install-tl puts release YYYY in <root>/YYYY, and the tree for local
# additions in <root>/texmf-local, beside the releases, which all read it.
# <root> is install-tl's TEXLIVE_INSTALL_PREFIX; its own default,
# /usr/local/texlive, needs root, so here the default is texlive/ in the
# prefix. The programs are in <root>/YYYY/bin/<platform>/: when a shell starts,
# mpkg_shell_env puts the newest release that runs on this machine on PATH.
# A release stops changing when the next year's comes out; `mpkg install
# --force texlive` then installs the new one beside the old.
#
# install-tl is not one script but a small archive (the script and the Perl
# modules it loads), so the fetch stage unpacks it and names the script inside.

mpkg_inherit scriptcommon

MPKG_TITLE="TeX Live"
MPKG_DESC="TeX distribution (pdflatex, xelatex, lualatex, latexmk, biber, ...), kept up to date by tlmgr"
MPKG_HOMEPAGE="https://tug.org/texlive/"
MPKG_PROBE_CMD="tlmgr"
MPKG_DEPENDS=(curl)
# install-tl and tlmgr are Perl, and so are latexmk and many other scripts.
MPKG_REQUIRES_CMD=(perl)

# What to install: full (everything; install-tl's default, and what upstream
# recommends), medium, small, basic, minimal, ... What a smaller scheme lacks,
# `tlmgr install <package>` adds later. Set it in the environment or here.
: "${MPKG_TEXLIVE_SCHEME:=full}"
# The package repository, which is also where the installer comes from.
# mirror.ctan.org redirects to a CTAN mirror nearby; name one to pin it.
: "${MPKG_TEXLIVE_REPO:=https://mirror.ctan.org/systems/texlive/tlnet}"
# <root>, as a template expanded when a shell starts and when installing.
MPKG_TEXLIVE_ROOT='${TEXLIVE_INSTALL_PREFIX:-${MPKG_PREFIX}/texlive}'

MPKG_GUARD_CMD="tlmgr"
MPKG_VERSION_CMD="tlmgr --version | sed -n 's/^TeX Live .*version //p'"
MPKG_SCRIPT_URL="${MPKG_TEXLIVE_REPO}/install-tl-unx.tar.gz"
MPKG_SCRIPT_RUNNER=(perl)
MPKG_SCRIPT_ARGS=(--no-interaction --scheme '${MPKG_TEXLIVE_SCHEME}' --repository '${MPKG_TEXLIVE_REPO}')
# NO_WELCOME: install-tl's closing message asks for PATH to be edited by hand,
# which is this package's job.
MPKG_SCRIPT_ENV=("TEXLIVE_INSTALL_PREFIX=${MPKG_TEXLIVE_ROOT}" TEXLIVE_INSTALL_NO_WELCOME=1)

mpkg_fetch() {
    local archive="${MPKG_SCRIPT_URL##*/}" dir
    MPKG_TMPFILES+=("${archive}")
    mpkg::download "${MPKG_SCRIPT_URL}" "${archive}" || return 1
    # One top-level directory, named after the day the archive was made.
    dir="$(tar -tf "${archive}" 2>/dev/null | sed -n '1s,/.*,,p')"
    [[ -n "${dir}" && "${dir}" != .* ]] \
        || { mpkg::err "${MPKG_NAME}: ${archive} is not the installer archive"; return 1; }
    MPKG_TMPFILES+=("${dir}")
    rm -rf "${dir}"
    mpkg::step "extracting ${archive}"
    mpkg::run tar -xf "${archive}" \
        || mpkg::stage_failed "${MPKG_NAME}: could not extract ${archive}"
    MPKG_SCRIPT_FILE="${dir}/install-tl"
    [[ -r "${MPKG_SCRIPT_FILE}" ]] \
        || { mpkg::err "${MPKG_NAME}: ${archive} has no install-tl"; return 1; }
}

# The installer, then its programs on PATH for the rest of this run (the
# version probe); every shell gets them from mpkg_shell_env.
mpkg_install() {
    local root bin
    root="$(mpkg::render "${MPKG_TEXLIVE_ROOT}")"
    mpkg::step "scheme ${MPKG_TEXLIVE_SCHEME} into ${root}; a large scheme takes a while (progress: ${MPKG_LOG})"
    mpkg_super install || return 1
    bin="$(mpkg::texlive_bin)"
    [[ -n "${bin}" ]] || { mpkg::err "install-tl left no TeX Live that runs under ${root}"; return 1; }
    environment_prepend PATH "${bin}"; hash -r
}

# POSIX sh, for a shell's start-up and (through mpkg::texlive_bin) for this
# process: leaves in _mpkg_tl_bin the bin/<platform> of the newest release
# under <root> whose programs run on this machine, or nothing. Later years
# replace earlier ones, as ls lists them in order. (ls, not a glob: zsh aborts
# on a glob that matches nothing.)
mpkg::texlive_locate() {
    printf '_mpkg_tl="%s"\n' "${MPKG_TEXLIVE_ROOT}"
    cat <<'SH'
_mpkg_tl_bin=""
for _mpkg_tl_y in $(ls "${_mpkg_tl}" 2>/dev/null); do
    case "${_mpkg_tl_y}" in [0-9][0-9][0-9][0-9]) ;; *) continue ;; esac
    for _mpkg_tl_p in $(ls "${_mpkg_tl}/${_mpkg_tl_y}/bin" 2>/dev/null); do
        if "${_mpkg_tl}/${_mpkg_tl_y}/bin/${_mpkg_tl_p}/kpsewhich" --version >/dev/null 2>&1; then
            _mpkg_tl_bin="${_mpkg_tl}/${_mpkg_tl_y}/bin/${_mpkg_tl_p}"
            break
        fi
    done
done
unset _mpkg_tl _mpkg_tl_y _mpkg_tl_p
SH
}

# That directory, for this process.
mpkg::texlive_bin() {
    ( eval "$(mpkg::texlive_locate)"; printf '%s' "${_mpkg_tl_bin}" )
}

mpkg_shell_env() {
    mpkg::texlive_locate
    cat <<'SH'
[ -n "${_mpkg_tl_bin}" ] && mpkg_path PATH "${_mpkg_tl_bin}"
unset _mpkg_tl_bin
SH
}

# install-tl finishes even when building the formats failed, and the result
# is a pdflatex that cannot start; a document is the test.
mpkg_verify() {
    local bin dir ok=0
    bin="$(mpkg::texlive_bin)"
    [[ -n "${bin}" ]] || { mpkg::err "no TeX Live that runs under $(mpkg::render "${MPKG_TEXLIVE_ROOT}")"; return 1; }
    mpkg::step "TeX Live $("${bin}/tlmgr" --version 2>/dev/null | sed -n 's/^TeX Live .*version //p') in ${bin}"
    # A scheme without LaTeX (minimal) has nothing to build a document with.
    [[ -x "${bin}/pdflatex" ]] || return 0

    dir="${MPKG_WORK}/${MPKG_NAME}-verify"
    rm -rf "${dir}"
    mkdir -p "${dir}" || return 1
    printf '%s\n' '\documentclass{article}' '\begin{document}' 'mpkg' '\end{document}' > "${dir}/verify.tex"
    ( cd "${dir}" && mpkg::run "${bin}/pdflatex" -interaction=nonstopmode -halt-on-error verify.tex )
    [[ -s "${dir}/verify.pdf" ]] && ok=1
    rm -rf "${dir}"
    (( ok )) || { mpkg::stage_failed "pdflatex did not produce a PDF"; return 1; }
    mpkg::step "pdflatex builds a PDF"
}

mpkg_remove() {
    mpkg::warn "leaving $(mpkg::render "${MPKG_TEXLIVE_ROOT}") in place; delete it by hand to remove TeX Live"
}
