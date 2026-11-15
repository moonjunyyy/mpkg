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

# --- views, names and claims ------------------------------------------------
#
# The store holds every tree once; the base prefix and each environment are
# views of it. In a view a tree shows under two kinds of name:
#
#   bin/<tree>-<command>    every command of the tree, under the tree's own
#                           name (git-2.56.1-git). No two trees can want the
#                           same one, so these are always linked.
#   bin/<command>, lib/...  the plain paths. One path can be in several trees
#                           (ar in binutils and in the seed compiler), and a
#                           view has room for one of them: that of the package
#                           with the strongest claim.
#
# What a package claims is its MPKG_CLAIM:
#
#   take    its plain paths (the default)
#   yield   its plain paths, until a package that takes them is there
#   none    no plain path at all: its commands under the tree's name only.
#           For what must not stand in front of the system's (a second
#           compiler, with its libstdc++).
#
# Between equal claims the package that holds a path keeps it and the other
# is told. `mpkg link <pkg>` is the user's choice, and takes them. An
# environment is a choice as well -- what is put there is meant to be used
# there -- so in one, none counts as take. When a package lets go of a path
# (unlinked, removed, or upgraded to a version without it), the path passes
# to the strongest of the other packages that have it.
#
# A manifest lists what its package holds in the view, one path a line; a
# line "<path><TAB><entry>" is a link named otherwise than the entry it
# leads to.

# Entries directly in these directories are commands.
MPKG_COMMAND_DIRS=(bin sbin)

mpkg::is_command() {
    local d
    [[ "$1" == */* && "${1#*/}" != */* ]] || return 1
    for d in "${MPKG_COMMAND_DIRS[@]}"; do
        [[ "${1%%/*}" == "${d}" ]] && return 0
    done
    return 1
}

# The view being worked on: empty for the base prefix, else an environment's
# name. Set (local) by whoever links or unlinks.
MPKG_VIEW=""

mpkg::view_pkgs() {
    if [[ -z "${MPKG_VIEW}" ]]; then mpkg::db_list; else mpkg::venv_pkgs "${MPKG_VIEW}"; fi
}
mpkg::view_dest() {
    if [[ -z "${MPKG_VIEW}" ]]; then mpkg::db_dest "$1"; else mpkg::venv_get "${MPKG_VIEW}" "$1" dest; fi
}
mpkg::view_manifest() {
    if [[ -z "${MPKG_VIEW}" ]]; then mpkg::db_files "$1"
    else printf '%s.files' "$(mpkg::venv_rec "${MPKG_VIEW}" "$1")"
    fi
}

# view_claim <pkg> — in MPKG_VIEW_CLAIM, what <pkg> claims in this view: what
# the user chose for it in the base prefix (mpkg link), else what it declares.
mpkg::view_claim() {
    local c=""
    [[ -z "${MPKG_VIEW}" ]] && c="$(mpkg::db_get "$1" claim 2>/dev/null)"
    if [[ -z "${c}" ]]; then
        c=take
        if mpkg::exists "$1" && mpkg::meta_load "$1" 2>/dev/null; then
            c="${MPKG_META_CLAIM[$1]:-take}"
        fi
        [[ -n "${MPKG_VIEW}" && "${c}" == none ]] && c=take
    fi
    MPKG_VIEW_CLAIM="${c}"
}

# claim_rank <claim> — in MPKG_RANK, how strong a claim is.
mpkg::claim_rank() {
    case "$1" in
        take)  MPKG_RANK=2 ;;
        yield) MPKG_RANK=1 ;;
        *)     MPKG_RANK=0 ;;
    esac
}

# view_owner <tree-name> — in MPKG_VIEW_OWNER, the package of this view whose
# tree that is (empty: none). The index is read when first asked for, and
# again for every link_tree: what an install has just recorded has to be in it.
declare -A MPKG_VIEW_OWNERS=()
MPKG_VIEW_OWNERS_READ=0
mpkg::view_owner() {
    if (( ! MPKG_VIEW_OWNERS_READ )); then
        local p d
        local -a pkgs=()
        MPKG_VIEW_OWNERS=()
        mapfile -t pkgs < <(mpkg::view_pkgs)
        for p in "${pkgs[@]}"; do
            d="$(mpkg::view_dest "${p}")"
            [[ -n "${d}" ]] && MPKG_VIEW_OWNERS[${d}]="${p}"
        done
        MPKG_VIEW_OWNERS_READ=1
    fi
    MPKG_VIEW_OWNER="${MPKG_VIEW_OWNERS[$1]:-}"
}

# manifest_drop <manifest> <path>... — take plain paths out of a manifest.
mpkg::manifest_drop() {
    local manifest="$1"; shift
    [[ -f "${manifest}" ]] || return 0
    awk 'NR == FNR { drop[$0] = 1; next } !($0 in drop)' <(printf '%s\n' "$@") "${manifest}" \
        > "${manifest}.tmp" && mv -f "${manifest}.tmp" "${manifest}"
}

# link_tree <tree> <target-prefix> <manifest> [<replaced-tree> [<pkg>]]
# Link <tree> into the view at <target-prefix> as <pkg>'s, in place of the
# links <manifest> lists now (or, with no manifest, those of <replaced-tree>),
# and record what it holds in <manifest>. Shared by the base prefix and by
# environments (lib/venv.sh); MPKG_VIEW says which.
#
# Planned and checked first: every command under the tree's name, and -- as
# far as the package's claim goes -- every entry under its own. A plain path
# another package of the view holds is taken over from a weaker claim, and
# left where it is otherwise. What cannot be linked at all (a file, a
# directory position) stops the whole thing before anything is changed.
mpkg::link_tree() {
    local root="$1" into="$2" manifest="$3" replaced="${4:-}" pkg="${5:-}"
    local tree="${root##*/}" claim mine theirs rel view src dir target to owner i n=0
    local -a entries=() p_view=() p_src=() p_act=() p_owner=()
    local -A planned=() claims=()

    [[ -d "${root}" ]] || { mpkg::err "nothing to link: ${root} is missing"; return 1; }

    if [[ ${MPKG_LINK_CHOSEN:-0} -eq 1 ]]; then claim=take; mine=3
    else
        mpkg::view_claim "${pkg}"; claim="${MPKG_VIEW_CLAIM}"
        mpkg::claim_rank "${claim}"; mine="${MPKG_RANK}"
    fi

    # The plan. Plain paths first: an entry's own name goes before another
    # entry's name under the tree's.
    while IFS= read -r -d '' rel; do entries+=("${rel}"); done < <(mpkg::link_entries "${root}" | sort -z)
    if [[ "${claim}" != none ]]; then
        for rel in "${entries[@]}"; do
            p_view+=("${rel}"); p_src+=("${rel}"); planned[${rel}]=1
        done
    fi
    for rel in "${entries[@]}"; do
        mpkg::is_command "${rel}" || continue
        view="${rel%/*}/${tree}-${rel##*/}"
        [[ -n "${planned[${view}]+set}" ]] && continue
        p_view+=("${view}"); p_src+=("${rel}"); planned[${view}]=1
    done

    # The check: nothing is changed in it.
    MPKG_LINK_DIRS=()
    MPKG_LINK_BLOCKED=()
    MPKG_LINK_CLASHES=0
    MPKG_VIEW_OWNERS_READ=0
    for i in "${!p_view[@]}"; do
        view="${p_view[i]}"; src="${p_src[i]}"; p_act[i]=link
        dir=""; [[ "${view}" == */* ]] && dir="${view%/*}"
        mpkg::link_dir check "${into}" "${dir}" "${replaced}" || continue
        target="${into}/${view}"
        if [[ -L "${target}" ]]; then
            # This package's own, of this tree or of the one being replaced.
            if [[ -L "${root}/${src}" ]]; then
                to="$(readlink "${target}")"
                [[ "${to}" == "${root}/${src}" || ( -n "${replaced}" && "${to}" == "${replaced}/${src}" ) ]] && continue
            else
                [[ "${target}" -ef "${root}/${src}" ]] && continue
                [[ -n "${replaced}" && "${target}" -ef "${replaced}/${src}" ]] && continue
                to=""
            fi
            [[ -e "${target}" ]] || continue                     # leads nowhere: replaced
            [[ -n "${to}" ]] || to="$(readlink "${target}")"
            [[ "${to}" == "${MPKG_SOFT}/"* ]] || continue        # leads out of the store: replaced
            to="${to#"${MPKG_SOFT}/"}"
            mpkg::view_owner "${to%%/*}"; owner="${MPKG_VIEW_OWNER}"
            # A tree no package of this view has, or this package's own.
            [[ -z "${owner}" || "${owner}" == "${pkg}" ]] && continue
            # Another package holds the path. The stronger claim has it.
            if [[ -z "${claims[${owner}]+set}" ]]; then
                mpkg::view_claim "${owner}"; mpkg::claim_rank "${MPKG_VIEW_CLAIM}"
                claims[${owner}]="${MPKG_RANK}"
            fi
            p_owner[i]="${owner}"; theirs="${claims[${owner}]}"
            if (( mine > theirs )) || [[ "${view}" != "${src}" ]]; then p_act[i]=take
            elif (( mine == theirs )); then p_act[i]=same
            else p_act[i]=cede
            fi
        elif [[ -e "${target}" && ${MPKG_FORCE:-0} -eq 0 ]]; then
            mpkg::err "collision: ${target} exists and is not an mpkg link"
            MPKG_LINK_CLASHES=$(( MPKG_LINK_CLASHES + 1 ))
        fi
    done
    if (( MPKG_LINK_CLASHES )); then
        mpkg::err "${MPKG_LINK_CLASHES} collision(s); nothing was changed. Re-run with --force to displace them"
        return 1
    fi

    # What the package holds now, to know afterwards what it let go of.
    local -A held=()
    if [[ -f "${manifest}" ]]; then
        while IFS= read -r rel; do
            [[ -n "${rel}" && "${rel}" != *$'\t'* ]] && held[${rel}]=1
        done < "${manifest}"
    fi

    mpkg::unlink_tree "${into}" "${manifest}" "${replaced}"

    local -A took=() same=() ceded=() others=() linked=()
    MPKG_LINK_DIRS=()
    : > "${manifest}"
    for i in "${!p_view[@]}"; do
        view="${p_view[i]}"; src="${p_src[i]}"; owner="${p_owner[i]:-}"
        case "${p_act[i]}" in
            same|cede)
                if ! mpkg::is_command "${view}"; then others[${owner}]=$(( ${others[${owner}]:-0} + 1 ))
                elif [[ "${p_act[i]}" == same ]]; then same[${owner}]+=" ${view##*/}"
                else ceded[${owner}]+=" ${view##*/}"
                fi
                continue ;;
            take)
                took[${owner}]+="${view}"$'\n' ;;
        esac
        dir=""; [[ "${view}" == */* ]] && dir="${view%/*}"
        mpkg::link_dir make "${into}" "${dir}" "${replaced}" || return 1
        target="${into}/${view}"
        if [[ -L "${target}" ]]; then
            rm -f "${target}"
        elif [[ -e "${target}" ]]; then
            # Only with --force: the check lets nothing else through.
            [[ ${MPKG_FORCE:-0} -eq 1 ]] \
                || { mpkg::err "collision: ${target} exists and is not an mpkg link"; return 1; }
            mv -f "${target}" "${target}.mpkg-orig" || { mpkg::err "cannot move ${target} out of the way"; return 1; }
            mpkg::warn "kept existing file as ${target}.mpkg-orig"
        fi
        ln -s "${root}/${src}" "${target}" || { mpkg::err "cannot link ${target}"; return 1; }
        if [[ "${view}" == "${src}" ]]; then
            printf '%s\n' "${view}" >> "${manifest}"
            linked[${view}]=1
        else
            printf '%s\t%s\n' "${view}" "${src}" >> "${manifest}"
        fi
        n=$(( n + 1 ))
    done
    mpkg::step "linked ${n} entries into ${into}"

    # Who had what, and who has it now.
    local -a paths=()
    for owner in "${!took[@]}"; do
        mapfile -t paths <<< "${took[${owner}]%$'\n'}"
        mpkg::manifest_drop "$(mpkg::view_manifest "${owner}")" "${paths[@]}"
        mpkg::step "took over from ${owner}: $(printf '%s ' "${paths[@]##*/}")"
    done
    for owner in "${!ceded[@]}"; do
        mpkg::step "${owner} has${ceded[${owner}]}: left with it (the claim of ${pkg:-this tree} yields)"
    done
    for owner in "${!same[@]}"; do
        mpkg::warn "${owner} has${same[${owner}]} too, and keeps them: 'mpkg link ${pkg:-<pkg>}' takes them"
    done
    for owner in "${!others[@]}"; do
        mpkg::step "${others[${owner}]} other path(s) stay with ${owner}, which has them too"
    done
    if [[ "${claim}" == none ]]; then
        mpkg::step "claims no plain name here: its commands are ${tree}-<command> (mpkg venv add <env> ${pkg}, or mpkg link ${pkg})"
    fi

    local -a freed=()
    for rel in "${!held[@]}"; do
        [[ -n "${linked[${rel}]+set}" ]] || freed+=("${rel}")
    done
    mpkg::view_inherit "${into}" "${pkg}" "${freed[@]}"
}

# view_inherit <target-prefix> <pkg> <path>...
# Plain paths <pkg> has let go of in this view pass to the strongest of its
# other packages that have them.
mpkg::view_inherit() {
    local into="$1" leaving="$2"; shift 2
    (( $# )) || return 0
    local q d tree path rank
    local -a pkgs=()
    local -A heir=() heir_rank=()

    mapfile -t pkgs < <(mpkg::view_pkgs)
    for q in "${pkgs[@]}"; do
        [[ "${q}" == "${leaving}" ]] && continue
        [[ -f "$(mpkg::view_manifest "${q}")" ]] || continue     # not linked into this view
        d="$(mpkg::view_dest "${q}")"
        [[ -n "${d}" && -d "${MPKG_SOFT}/${d}" ]] || continue
        tree="${MPKG_SOFT}/${d}"
        rank=""
        for path in "$@"; do
            [[ -e "${tree}/${path}" || -L "${tree}/${path}" ]] || continue
            [[ -d "${tree}/${path}" && ! -L "${tree}/${path}" ]] && continue
            [[ -e "${into}/${path}" || -L "${into}/${path}" ]] && continue
            if [[ -z "${rank}" ]]; then
                mpkg::view_claim "${q}"; mpkg::claim_rank "${MPKG_VIEW_CLAIM}"; rank="${MPKG_RANK}"
            fi
            (( rank )) || break
            if (( rank > ${heir_rank[${path}]:-0} )); then
                heir[${path}]="${q}"; heir_rank[${path}]="${rank}"
            fi
        done
    done

    local -A got=()
    for path in "${!heir[@]}"; do
        q="${heir[${path}]}"
        tree="${MPKG_SOFT}/$(mpkg::view_dest "${q}")"
        [[ "${path}" == */* ]] && mkdir -p "${into}/${path%/*}" 2>/dev/null
        ln -s "${tree}/${path}" "${into}/${path}" 2>/dev/null || continue
        printf '%s\n' "${path}" >> "$(mpkg::view_manifest "${q}")"
        got[${q}]+=" ${path##*/}"
    done
    for q in "${!got[@]}"; do
        mpkg::step "now from ${q}:${got[${q}]}"
    done
    return 0
}

# unlink_manifest <target-prefix> <manifest> — drop the links a manifest lists.
mpkg::unlink_manifest() {
    local into="$1" manifest="$2" rel target n=0
    [[ -f "${manifest}" ]] || return 0
    while IFS= read -r rel; do
        target="${into}/${rel%%$'\t'*}"
        [[ -L "${target}" ]] && { rm -f "${target}"; n=$(( n + 1 )); }
    done < "${manifest}"
    mpkg::step "removed ${n} links"
    rm -f "${manifest}"
}

# unlink_tree <target-prefix> <manifest> [<tree>] — drop a package's links:
# those its manifest lists or, for a tree linked before there were manifests,
# the links to its entries that stand where they go. With no manifest to say
# whose a link is, one that leads elsewhere is another package's and stays.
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

# unlink_pkg <target-prefix> <pkg> — take <pkg> out of the view altogether:
# every link it holds, under either kind of name. The plain paths it held
# pass on (mpkg::view_inherit).
mpkg::unlink_pkg() {
    local into="$1" pkg="$2" manifest rel d
    local -a held=()
    manifest="$(mpkg::view_manifest "${pkg}")"
    if [[ -f "${manifest}" ]]; then
        while IFS= read -r rel; do
            [[ -n "${rel}" && "${rel}" != *$'\t'* ]] && held+=("${rel}")
        done < "${manifest}"
    fi
    d="$(mpkg::view_dest "${pkg}" 2>/dev/null)"
    mpkg::unlink_tree "${into}" "${manifest}" "${d:+${MPKG_SOFT}/${d}}"
    mpkg::view_inherit "${into}" "${pkg}" "${held[@]}"
}

# The store tree the database records for <name>, or nothing.
mpkg::db_tree() {
    local dest; dest="$(mpkg::db_dest "$1" 2>/dev/null)"
    [[ -n "${dest}" ]] && printf '%s/%s' "${MPKG_SOFT}" "${dest}"
    return 0
}

# link <name> <dest-dir-name> — into the base prefix, in place of the links
# the package has there now, with what it claims there.
mpkg::link() {
    local MPKG_VIEW=""
    mpkg::link_tree "${MPKG_SOFT}/$2" "${MPKG_PREFIX}" "$(mpkg::db_files "$1")" "$(mpkg::db_tree "$1")" "$1"
}

# link_chosen <name> <dest-dir-name> — the same as the user's choice (`mpkg
# link`): the package takes its plain paths, from an equal claim as well and
# whatever it declares. Where it would not take them by itself the choice is
# recorded, so that relinking and upgrades keep them.
mpkg::link_chosen() {
    local MPKG_VIEW=""
    MPKG_LINK_CHOSEN=1 mpkg::link "$1" "$2" || return 1
    local declared=take
    mpkg::exists "$1" && mpkg::meta_load "$1" 2>/dev/null && declared="${MPKG_META_CLAIM[$1]:-take}"
    [[ "${declared}" == take ]] || mpkg::db_set "$1" claim take
    return 0
}

# unlink <name> — take the package out of the base prefix altogether.
mpkg::unlink() {
    local MPKG_VIEW=""
    mpkg::unlink_pkg "${MPKG_PREFIX}" "$1"
}

# withdraw <name> — `mpkg unlink`: the package gives up the plain paths it
# holds in the base prefix, and any choice made for it. Its commands stay
# under the tree's name; the paths pass on.
mpkg::withdraw() {
    local MPKG_VIEW="" name="$1" manifest rel n=0
    local -a held=() kept=()
    manifest="$(mpkg::db_files "${name}")"
    [[ -f "${manifest}" ]] || { mpkg::step "${name} has no links in ${MPKG_PREFIX}"; return 0; }
    while IFS= read -r rel; do
        [[ -n "${rel}" ]] || continue
        if [[ "${rel}" == *$'\t'* ]]; then kept+=("${rel}"); else held+=("${rel}"); fi
    done < "${manifest}"
    for rel in "${held[@]}"; do
        [[ -L "${MPKG_PREFIX}/${rel}" ]] && { rm -f "${MPKG_PREFIX}/${rel}"; n=$(( n + 1 )); }
    done
    if (( ${#kept[@]} )); then printf '%s\n' "${kept[@]}" > "${manifest}"; else : > "${manifest}"; fi
    mpkg::db_set "${name}" claim ""
    mpkg::step "removed ${n} links; ${#kept[@]} under the tree's name stay"
    mpkg::view_inherit "${MPKG_PREFIX}" "${name}" "${held[@]}"
}

# The commands of <name>'s tree whose plain names it does not hold in the
# base prefix, one a line.
mpkg::link_unheld() {
    local name="$1" tree manifest rel
    tree="$(mpkg::db_tree "${name}")"
    manifest="$(mpkg::db_files "${name}")"
    [[ -n "${tree}" && -d "${tree}" && -f "${manifest}" ]] || return 0
    while IFS= read -r -d '' rel; do
        mpkg::is_command "${rel}" || continue
        grep -qxF -- "${rel}" "${manifest}" || printf '%s\n' "${rel##*/}"
    done < <(mpkg::link_entries "${tree}" | sort -z)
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
