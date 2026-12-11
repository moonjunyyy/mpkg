# mpkg / lib/util.sh — downloads, version discovery, template rendering.

# ---------------------------------------------------------------------------
# Network
# ---------------------------------------------------------------------------

# Pick a downloader once. Prefer a curl that actually works over a freshly
# built one that may not have a CA bundle yet.
mpkg::fetcher() {
    if command -v curl >/dev/null 2>&1; then echo curl
    elif command -v wget >/dev/null 2>&1; then echo wget
    else echo ""
    fi
}

mpkg::download() {
    local url="$1" output="$2" tool
    tool="$(mpkg::fetcher)"
    mpkg::step "downloading $(basename "${output}")"
    mpkg::dbg "from ${url}"
    case "${tool}" in
        curl) mpkg::run curl -fsSL --retry 3 --retry-delay 1 -o "${output}" "${url}" ;;
        wget) mpkg::run wget -q --tries=3 -O "${output}" "${url}" ;;
        *)    mpkg::err "neither curl nor wget is available"; return 1 ;;
    esac || { mpkg::err "download failed: ${url}"; rm -f "${output}"; return 1; }
}

# Backwards-compatible name used by the package scripts.
download_url() { mpkg::download "$@"; }

# True when a URL is reachable. Used to skip release candidates and other
# tags that have no matching tarball.
mpkg::url_exists() {
    local url="$1" tool
    tool="$(mpkg::fetcher)"
    case "${tool}" in
        curl) curl -fsSL -I --retry 1 -o /dev/null "${url}" >/dev/null 2>&1 ;;
        wget) wget -q --spider --tries=1 "${url}" >/dev/null 2>&1 ;;
        *)    return 0 ;;
    esac
}

# The tag of a GitHub repository's latest release, read from the redirect of
# /releases/latest. No API call, so no rate limit; pre-releases are excluded.
mpkg::github_latest_tag() {
    local repo="$1" url
    case "$(mpkg::fetcher)" in
        curl) url="$(curl -fsSLI -o /dev/null -w '%{url_effective}' \
                        "https://github.com/${repo}/releases/latest" 2>/dev/null)" ;;
        wget) url="$(wget -S --spider "https://github.com/${repo}/releases/latest" 2>&1 \
                        | awk '/^ *Location: /{l=$2} END{print l}')" ;;
    esac
    [[ "${url}" == */releases/tag/* ]] || return 1
    printf '%s' "${url##*/releases/tag/}"
}

# ---------------------------------------------------------------------------
# Versions
# ---------------------------------------------------------------------------

# vsort [-r] [-u] — version-sort stdin. `sort -V` is GNU/FreeBSD/macOS only;
# elsewhere (OpenBSD, busybox builds without it) every run of digits is
# zero-padded into a sort key, which orders dotted versions the same way.
mpkg::vsort() {
    if [[ -z "${_MPKG_SORT_V:-}" ]]; then
        printf '1\n' | sort -V >/dev/null 2>&1 && _MPKG_SORT_V=1 || _MPKG_SORT_V=0
    fi
    if (( _MPKG_SORT_V )); then
        sort -V "$@"
        return
    fi
    awk '{ k = ""; s = $0
           while (match(s, /[0-9]+/)) {
               k = k substr(s, 1, RSTART - 1) sprintf("%020s", substr(s, RSTART, RLENGTH))
               s = substr(s, RSTART + RLENGTH)
           }
           gsub(/ /, "0", k)
           print k s "\t" $0 }' \
        | LC_ALL=C sort "$@" | cut -f2-
}

# All matches of <pattern> in <file>, newest first, deduplicated.
mpkg::match_versions() {
    local pattern="$1" file="$2"
    grep -oE "${pattern}" "${file}" | mpkg::vsort -r -u
}

# Single newest match. Kept for package scripts that only need one.
extract_version() {
    mpkg::match_versions "$1" "$2" | head -n1
}

# Strip an archive suffix from a tag: git-2.55.0.tar.gz -> git-2.55.0
mpkg::trim_tag() {
    printf '%s' "${1%%.tar.*}"
}

# Numeric dotted-version comparison. Echoes -1, 0 or 1 for a<b, a==b, a>b.
mpkg::vercmp() {
    local a="$1" b="$2"
    [[ "$a" == "$b" ]] && { echo 0; return; }
    local newest
    newest=$(printf '%s\n%s\n' "$a" "$b" | mpkg::vsort -r | head -n1)
    [[ "${newest}" == "$a" ]] && echo 1 || echo -1
}

# Probe an installed command for its version; 0.0.0 when absent.
mpkg::probe_version() {
    local cmd="$1" out
    command -v "${cmd}" >/dev/null 2>&1 || { echo "0.0.0"; return; }
    # </dev/null: a tool that ignores --version must not sit reading the tty.
    out=$( { "${cmd}" --version </dev/null 2>/dev/null || "${cmd}" -v </dev/null 2>/dev/null || true; } \
           | tr '[:upper:]' '[:lower:]' | head -n5 )
    if [[ "${out}" =~ ([0-9]+\.[0-9]+\.[0-9]+) ]]; then echo "${BASH_REMATCH[1]}"
    elif [[ "${out}" =~ ([0-9]+\.[0-9]+) ]];        then echo "${BASH_REMATCH[1]}"
    else echo "0.0.0"
    fi
}
get_installed_version() { mpkg::probe_version "$@"; }

# ---------------------------------------------------------------------------
# Archives
# ---------------------------------------------------------------------------

# What unpacks a download, beyond the tar and gzip every install needs
# (mpkg::base_check), by the archive's suffix. A package says nothing: the
# class loader reads it off what the package downloads (mpkg::archive_requires)
# and the command joins MPKG_REQUIRES_CMD, so its provider is built where the
# machine has none.
#
# Archives a command of their own unpacks: "<suffix> <command>".
MPKG_ARCHIVE_UNPACKERS=(
    ".zip unzip"
)
# Compressed tarballs: "<suffix> <command> <library>". GNU tar runs <command>;
# bsdtar (macOS, the BSDs) needs nothing when it was built with <library>.
MPKG_ARCHIVE_FILTERS=(
    ".tar.xz xz liblzma"     ".txz xz liblzma"
    ".tar.bz2 bzip2 bz2lib"  ".tbz2 bzip2 bz2lib"  ".tbz bzip2 bz2lib"
    ".tar.zst zstd libzstd"
)

# Has tar the decompressor <library> built in? bsdtar lists what it was built
# with in its version line; GNU tar has none.
mpkg::tar_has() {
    [[ -n "${_MPKG_TAR_ID+set}" ]] || _MPKG_TAR_ID="$(tar --version 2>/dev/null | head -n1)"
    [[ "${_MPKG_TAR_ID}" == *bsdtar* && "${_MPKG_TAR_ID}" == *"$1"* ]]
}

# archive_tool <file name, URL or template> — in MPKG_ARCHIVE_TOOL, the command
# this machine needs on PATH to unpack it; empty when tar and gzip are enough.
mpkg::archive_tool() {
    local name="$1" e rest
    MPKG_ARCHIVE_TOOL=""
    for e in "${MPKG_ARCHIVE_UNPACKERS[@]}"; do
        [[ "${name}" == *"${e%% *}" ]] && { MPKG_ARCHIVE_TOOL="${e#* }"; return 0; }
    done
    for e in "${MPKG_ARCHIVE_FILTERS[@]}"; do
        [[ "${name}" == *"${e%% *}" ]] || continue
        rest="${e#* }"
        mpkg::tar_has "${rest#* }" || MPKG_ARCHIVE_TOOL="${rest%% *}"
        return 0
    done
    return 0
}

# Every command of the two tables that this machine's tar leaves to a
# program, one per line.
mpkg::archive_commands() {
    local e
    for e in "${MPKG_ARCHIVE_UNPACKERS[@]}" "${MPKG_ARCHIVE_FILTERS[@]}"; do
        mpkg::archive_tool "x${e%% *}"
        [[ -n "${MPKG_ARCHIVE_TOOL}" ]] && printf '%s\n' "${MPKG_ARCHIVE_TOOL}"
    done | sort -u
}

# ---------------------------------------------------------------------------
# Templates
# ---------------------------------------------------------------------------

# Expand a single-quoted spec template once the version is known.
# Placeholders: ${name} ${tag} ${version} ${asset} plus any exported variable
# (${_OS}, ${_ARCH}, ${MPKG_PREFIX}, ...).
mpkg::render() {
    local name="${MPKG_NAME}" tag="${MPKG_TAG}" version="${MPKG_VERSION}" \
          asset="${MPKG_ASSET_FILE:-}"
    eval "printf '%s' \"$1\""
}
render() { mpkg::render "$@"; }

# ---------------------------------------------------------------------------
# Filesystem
# ---------------------------------------------------------------------------

# Is <name> linkable as a shared library from the prefix? (-l<name> resolves)
mpkg::have_shared_lib() {
    local name="$1" d
    for d in ${MPKG_LIBDIRS:-lib lib64}; do
        d="${MPKG_PREFIX}/${d}"
        [[ -e "${d}/lib${name}.so" || -e "${d}/lib${name}.dylib" ]] && return 0
    done
    return 1
}

# Does the compiler find <header> without help, i.e. does the system have the
# library's development files? (MPKG_SYSINC, from core_init.) A package depends
# on a library only where it is missing:
#   mpkg::have_header zlib.h || MPKG_DEPENDS+=(zlib)
mpkg::have_header() {
    local d
    local -a dirs
    IFS=':' read -r -a dirs <<< "${MPKG_SYSINC:-/usr/include}"
    for d in "${dirs[@]}"; do
        [[ -n "${d}" && -e "${d}/$1" ]] && return 0
    done
    return 1
}

# What a copy of the repository must never carry, and a digest of it never
# count: macOS AppleDouble companions (._name, which macOS writes next to every
# file with extended attributes on NFS/SMB/exFAT volumes -- a ._ui.lua in
# lua/plugins/ is a Lua file lazy.nvim tries to load), Finder metadata, editor
# swap files and agent state.
mpkg::is_junk() {
    case "/$1" in
        */._*|*/.DS_Store|*.swp|*/.claude|*/.claude/*) return 0 ;;
    esac
    return 1
}

# copy_clean <src> <dst> — copy a file or a directory tree, leaving junk out.
mpkg::copy_clean() {
    local src="$1" dst="$2"
    if [[ -d "${src}" ]]; then
        mkdir -p "${dst}" || return 1
        # COPYFILE_DISABLE: macOS tar would otherwise archive xattrs as ._ files.
        COPYFILE_DISABLE=1 tar -C "${src}" --exclude='._*' --exclude=.DS_Store \
            --exclude='*.swp' --exclude=.claude -cf - . \
            | tar -C "${dst}" -xf -
    else
        mpkg::is_junk "${src}" && return 0
        mkdir -p "$(dirname "${dst}")" && cp "${src}" "${dst}"
    fi
}

# sha256 — the hex SHA-256 of stdin. Status 1, with stdin left unread, when
# the machine has neither sha256sum (GNU) nor shasum (macOS, BSD perl).
mpkg::sha256() {
    local out
    if command -v sha256sum >/dev/null 2>&1; then out="$(sha256sum)"
    elif command -v shasum >/dev/null 2>&1; then out="$(shasum -a 256)"
    else return 1
    fi
    printf '%s\n' "${out%% *}"
}

# sha256_verify <file> <expected> — hold a download to its published SHA-256.
# Status 1 when they differ; a warning only on a machine that cannot compute
# one.
mpkg::sha256_verify() {
    local sum
    sum="$(mpkg::sha256 < "$1")"
    if [[ -z "${sum}" ]]; then
        mpkg::warn "${MPKG_NAME}: no sha256sum or shasum; $1 is not verified"
    elif [[ "${sum}" != "$2" ]]; then
        mpkg::err "${MPKG_NAME}: $1 does not match its published SHA-256"
        mpkg::err "  expected $2"
        mpkg::err "  got      ${sum}"
        return 1
    else
        mpkg::step "checksum verified"
    fi
}

# path_digest <file-or-dir> — a short content hash, names included, so it
# changes whenever a file is added, removed, renamed or edited; junk
# (mpkg::is_junk) does not count. MPKG_DIGEST_SKIP lists paths, relative to a
# directory, to leave out. Without a SHA-256 tool, cksum still tells versions
# apart.
mpkg::path_digest() {
    local path="$1"
    {
        if [[ -d "${path}" ]]; then
            (
                cd "${path}" || exit 1
                find . -type f -print 2>/dev/null | LC_ALL=C sort | while IFS= read -r f; do
                    f="${f#./}"
                    [[ " ${MPKG_DIGEST_SKIP:-} " == *" ${f} "* ]] && continue
                    mpkg::is_junk "${f}" && continue
                    printf '%s\n' "${f}"; cat "${f}"
                done
            )
        elif [[ -f "${path}" ]]; then
            printf '%s\n' "${path##*/}"; cat "${path}"
        fi
    } | { mpkg::sha256 || cksum; } | cut -c1-10
}

# The checkout mpkg's own files come from: this one, unless this is an
# installed copy whose checkout is still around (it records it in .source).
# Configuration packages install from here too, so an edit in the checkout is
# picked up without reinstalling mpkg first.
mpkg::source_root() {
    local src="${MPKG_ROOT}" origin
    if [[ -r "${MPKG_ROOT}/.source" ]]; then
        origin="$(cat "${MPKG_ROOT}/.source")"
        [[ -x "${origin}/mpkg/mpkg" ]] && src="${origin}"
    fi
    printf '%s\n' "${src}"
}

mpkg::confirm() {
    [[ ${MPKG_ASSUME_YES:-0} -eq 1 ]] && return 0
    local reply
    printf '%s [y/N] ' "$1"
    read -r reply || return 1
    [[ "${reply}" =~ ^[Yy] ]]
}
