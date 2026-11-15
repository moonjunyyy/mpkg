# mpkg / lib/link.sh — stow-style linking of a package tree into the prefix.
#
# Every package installs into $MPKG_SOFT/<dest> and is then symlinked into
# $MPKG_PREFIX. The original implementation walked the tree with `find -type f`,
# which silently dropped the *symlinks* a package ships. That is not cosmetic:
# a shared library installs as
#
#     lib/libcurl.so     -> libcurl.so.4.8.0   (symlink)
#     lib/libcurl.so.4   -> libcurl.so.4.8.0   (symlink)
#     lib/libcurl.so.4.8.0                     (regular file)
#
# and only the last one was linked. With no $PREFIX/lib/libcurl.so, `-lcurl`
# resolves to the static libcurl.a, whose link fails on the undefined zlib/zstd
# symbols -- so git's configure concludes curl is unusable, sets NO_CURL, and
# builds a git with no git-remote-http/git-remote-https. That is exactly why
# `git clone https://...` failed with "unable to find remote helper for https".
#
# The walk below takes regular files *and* symlinks.
#
# Linking is checked before anything is changed. A tree that cannot be linked
# whole is not linked at all, and the links the package had stay as they were:
# stopping half way left the previous version unlinked and the new one's first
# links pointing into a tree the failed install then deleted.

# Emit every linkable path inside a package tree, relative to the tree root.
# A tree's top-level .mpkg/ is private: it holds what the package's links
# point into but must not itself appear in the prefix (Go's GOROOT, thousands
# of files nothing outside the go command reads).
mpkg::link_entries() {
    local root="$1"
    [[ -d "${root}" ]] || return 1
    find "${root}" -mindepth 1 -path "${root}/.mpkg" -prune -o \( -type f -o -type l \) -printf '%P\0' 2>/dev/null \
        || find "${root}" -mindepth 1 -path "${root}/.mpkg" -prune -o \( -type f -o -type l \) -print0 \
           | while IFS= read -r -d '' p; do printf '%s\0' "${p#"${root}"/}"; done
}

# --- the directories links go into ------------------------------------------
#
# The prefix is the user's. Its directories are used as they are, and so is a
# link to a directory outside the store (lib64 -> lib). A link into the store
# is a package's, and is never written through: what went through it would
# land inside another package's tree and go when that tree does.
#
#   where a directory has to be             what happens
#   a directory                             used
#   a link to a directory, not in the store used
#   a link into a tree that is gone         deleted (what `mpkg prune` deletes)
#   a link of the version being replaced    deleted with that version's links
#   anything else: a file, a link into a    a collision; --force moves it to
#   tree that is there, a dead link         *.mpkg-orig
#   elsewhere

# Relative directory -> the status link_dir gave it, in the pass under way.
declare -A MPKG_LINK_DIRS=()
# What a check has said is in the way, so that each is said once.
declare -A MPKG_LINK_BLOCKED=()
MPKG_LINK_CLASHES=0

# link_dir <check|make> <into> <rel-dir> <replaced-tree>
# The directory <into>/<rel-dir>, which links are about to go into. `check`
# changes nothing and reports what is in the way; `make` clears what the table
# above lets it clear and makes the directory.
# Status: 0 it is there; 2 (check) it is not there yet, so nothing under it can
# be in the way; 1 something is in the way.
mpkg::link_dir() {
    local mode="$1" into="$2" rel="$3" replaced="$4"
    [[ -n "${rel}" ]] || return 0
    [[ -n "${MPKG_LINK_DIRS[${rel}]+set}" ]] && return "${MPKG_LINK_DIRS[${rel}]}"

    local dir="${into}" rest="${rel}/" part to state status=0
    while [[ -n "${rest}" ]]; do
        part="${rest%%/*}"; rest="${rest#*/}"
        dir+="/${part}"
        to=""
        if [[ -L "${dir}" ]]; then
            to="$(readlink "${dir}")"
            if   [[ -n "${replaced}" && "${to}" == "${replaced}/"* ]];  then state=gone
            elif [[ "${to}" == "${MPKG_SOFT}/"* && ! -e "${dir}" ]];    then state=gone
            elif [[ "${to}" != "${MPKG_SOFT}/"* && -d "${dir}" ]];      then state=dir
            else state=blocked
            fi
        elif [[ -d "${dir}" ]]; then state=dir
        elif [[ -e "${dir}" ]]; then state=blocked
        else state=none
        fi

        case "${state}" in
            dir)  continue ;;
            none) status=2; break ;;
            gone)
                if [[ "${mode}" == make ]]; then
                    rm -f "${dir}" || { mpkg::err "cannot remove the link ${dir}"; return 1; }
                    mpkg::step "removed ${dir} -> ${to}, where a directory has to be"
                fi
                status=2; break ;;
        esac

        # blocked
        if [[ ${MPKG_FORCE:-0} -eq 1 ]]; then
            if [[ "${mode}" == make ]]; then
                mv -f "${dir}" "${dir}.mpkg-orig" || { mpkg::err "cannot move ${dir} out of the way"; return 1; }
                mpkg::warn "kept ${dir} as ${dir}.mpkg-orig"
            fi
            status=2; break
        fi
        if [[ -z "${MPKG_LINK_BLOCKED[${dir}]+set}" ]]; then
            MPKG_LINK_BLOCKED[${dir}]=1
            mpkg::err "collision: ${dir}${to:+ -> ${to}} is where a directory has to be"
            MPKG_LINK_CLASHES=$(( MPKG_LINK_CLASHES + 1 ))
        fi
        MPKG_LINK_DIRS[${rel}]=1
        return 1
    done

    if [[ "${mode}" == make && ${status} -ne 0 ]]; then
        mkdir -p "${into}/${rel}" || { mpkg::err "cannot make the directory ${into}/${rel}"; return 1; }
        status=0
    fi
    MPKG_LINK_DIRS[${rel}]="${status}"
    return "${status}"
}

# link_check <tree> <target-prefix> [<replaced-tree>]
# Can every entry of <tree> be linked into <target-prefix>? Says what is in
# the way and changes nothing. <replaced-tree> is the tree whose links these
# are about to replace: its own links are not in the way.
mpkg::link_check() {
    local root="$1" into="$2" replaced="${3:-}"
    local rel dir target

    [[ -d "${root}" ]] || { mpkg::err "nothing to link: ${root} is missing"; return 1; }

    MPKG_LINK_DIRS=()
    MPKG_LINK_BLOCKED=()
    MPKG_LINK_CLASHES=0
    while IFS= read -r -d '' rel; do
        dir=""; [[ "${rel}" == */* ]] && dir="${rel%/*}"
        mpkg::link_dir check "${into}" "${dir}" "${replaced}" || continue
        target="${into}/${rel}"
        if [[ ! -L "${target}" && -e "${target}" && ${MPKG_FORCE:-0} -eq 0 ]]; then
            mpkg::err "collision: ${target} exists and is not an mpkg link"
            MPKG_LINK_CLASHES=$(( MPKG_LINK_CLASHES + 1 ))
        fi
    done < <(mpkg::link_entries "${root}" | sort -z)

    (( MPKG_LINK_CLASHES == 0 )) && return 0
    mpkg::err "${MPKG_LINK_CLASHES} collision(s); nothing was changed. Re-run with --force to displace them"
    return 1
}

# link_tree <tree> <target-prefix> <manifest> [<replaced-tree>]
# Symlink every entry of <tree> into <target-prefix>, in place of the links
# <manifest> lists now (or, with no manifest, those of <replaced-tree>), and
# record what was linked in <manifest>. Shared by the base prefix and by
# environments (lib/venv.sh).
mpkg::link_tree() {
    local root="$1" into="$2" manifest="$3" replaced="${4:-}"
    local rel dir target n=0

    mpkg::link_check "${root}" "${into}" "${replaced}" || return 1
    mpkg::unlink_tree "${into}" "${manifest}" "${replaced}"

    MPKG_LINK_DIRS=()
    : > "${manifest}"
    while IFS= read -r -d '' rel; do
        dir=""; [[ "${rel}" == */* ]] && dir="${rel%/*}"
        mpkg::link_dir make "${into}" "${dir}" "${replaced}" || return 1
        target="${into}/${rel}"
        if [[ -L "${target}" ]]; then
            rm -f "${target}"
        elif [[ -e "${target}" ]]; then
            # Only with --force: the check lets nothing else through.
            [[ ${MPKG_FORCE:-0} -eq 1 ]] \
                || { mpkg::err "collision: ${target} exists and is not an mpkg link"; return 1; }
            mv -f "${target}" "${target}.mpkg-orig" || { mpkg::err "cannot move ${target} out of the way"; return 1; }
            mpkg::warn "kept existing file as ${target}.mpkg-orig"
        fi
        ln -s "${root}/${rel}" "${target}" || { mpkg::err "cannot link ${target}"; return 1; }
        printf '%s\n' "${rel}" >> "${manifest}"
        n=$(( n + 1 ))
    done < <(mpkg::link_entries "${root}" | sort -z)

    mpkg::step "linked ${n} entries into ${into}"
}

# unlink_manifest <target-prefix> <manifest> — drop the links a manifest lists.
mpkg::unlink_manifest() {
    local into="$1" manifest="$2" rel target n=0
    [[ -f "${manifest}" ]] || return 0
    while IFS= read -r rel; do
        target="${into}/${rel}"
        [[ -L "${target}" ]] && { rm -f "${target}"; n=$(( n + 1 )); }
    done < "${manifest}"
    mpkg::step "removed ${n} links"
    rm -f "${manifest}"
}

# unlink_tree <target-prefix> <manifest> [<tree>] — drop a package's links:
# those its manifest lists or, for a tree linked before there were manifests,
# the links to its entries that stand where they go. With no manifest to say
# whose a link is, one that leads elsewhere is another package's (the cc of
# the seed compiler, where an unlinked gcc has a bin/cc too) and stays.
mpkg::unlink_tree() {
    local into="$1" manifest="$2" root="${3:-}" rel target n=0
    if [[ -f "${manifest}" ]]; then
        mpkg::unlink_manifest "${into}" "${manifest}"
        return 0
    fi
    [[ -n "${root}" && -d "${root}" ]] || return 0
    while IFS= read -r -d '' rel; do
        target="${into}/${rel}"
        [[ -L "${target}" && "${target}" -ef "${root}/${rel}" ]] && { rm -f "${target}"; n=$(( n + 1 )); }
    done < <(mpkg::link_entries "${root}")
    mpkg::step "removed ${n} links"
}

# Is <name> a package that is left unlinked (MPKG_UNLINKED), and still so? One
# that `mpkg link` put into the base prefix has a manifest there, and is from
# then on treated like any other, until `mpkg unlink`.
mpkg::kept_unlinked() {
    [[ -f "$(mpkg::db_files "$1")" ]] && return 1
    mpkg::exists "$1" || return 1
    [[ "$(mpkg::meta "$1" unlinked 2>/dev/null)" == 1 ]]
}

# The store tree the database records for <name>, or nothing.
mpkg::db_tree() {
    local dest; dest="$(mpkg::db_dest "$1" 2>/dev/null)"
    [[ -n "${dest}" ]] && printf '%s/%s' "${MPKG_SOFT}" "${dest}"
    return 0
}

# link <name> <dest-dir-name> — into the base prefix, in place of the links
# the package has there now.
mpkg::link() {
    mpkg::link_tree "${MPKG_SOFT}/$2" "${MPKG_PREFIX}" "$(mpkg::db_files "$1")" "$(mpkg::db_tree "$1")"
}

# unlink <name> — drop only the links this package owns in the base prefix.
mpkg::unlink() {
    mpkg::unlink_tree "${MPKG_PREFIX}" "$(mpkg::db_files "$1")" "$(mpkg::db_tree "$1")"
}

# Backwards-compatible names used by package scripts.
link_package()   { mpkg::link "${MPKG_NAME}" "$1"; }
unlink_package() { mpkg::unlink "${MPKG_NAME}"; }

# Every symlink in the prefix except those inside the store and mpkg's own
# state, as NUL-separated <path> <target> pairs. One find for the lot: a
# prefix holds tens of thousands of links, too many for one readlink each.
mpkg::prefix_links() {
    local p="${MPKG_PREFIX}"
    if find "${p}" -maxdepth 0 -printf '' 2>/dev/null; then
        find "${p}" -mindepth 1 \( -path "${MPKG_SOFT}" -o -path "${MPKG_STATE}" \) -prune \
            -o -type l -printf '%p\0%l\0' 2>/dev/null
    else
        # BSD find has no -printf.
        local t
        find "${p}" -mindepth 1 \( -path "${MPKG_SOFT}" -o -path "${MPKG_STATE}" \) -prune \
            -o -type l -print0 2>/dev/null \
            | while IFS= read -r -d '' t; do printf '%s\0%s\0' "${t}" "$(readlink "${t}")"; done
    fi
}

# Drop links that point at a package tree that no longer exists.
mpkg::prune_links() {
    local t target n=0
    while IFS= read -r -d '' t && IFS= read -r -d '' target; do
        if [[ "${target}" == "${MPKG_SOFT}/"* && ! -e "${t}" ]]; then
            rm -f "${t}"; n=$(( n + 1 ))
        fi
    done < <(mpkg::prefix_links)
    mpkg::say "pruned ${n} dangling link(s)"
}
