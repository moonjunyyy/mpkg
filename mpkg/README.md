# mpkg

A small package manager for a user-owned prefix (`$HOME/.local` by default).
It downloads, builds, links, tracks and removes the handful of tools this
workspace needs, on machines where there is no root and no system package
manager worth using.

```
./install.sh                    # bootstrap the whole workspace
./install.sh mpkg               # just mpkg itself, as ~/.local/bin/mpkg
mpkg install git                # one package, dependencies first
mpkg update                     # what has a newer release upstream?
mpkg doctor --fix               # check the prefix, repair what is repairable
```

mpkg installs itself like any other executable: the `mpkg` package copies
`mpkg/` and `config/` into `$MPKG_PREFIX/soft/mpkg-<version>/libexec/mpkg` and
links a `bin/mpkg` wrapper into `$MPKG_PREFIX/bin`. The version is
`MPKG_VERSION_STR` plus a hash of the copied files, so installing again after
the checkout changed replaces the tree. The installed copy remembers its
checkout; after a `git pull` there, `mpkg upgrade mpkg` picks up the changes.

## What it takes from the system

mpkg manages userspace on a system it never touches. The OS, its C library,
`sh`, `tar`/`gzip`, `curl` or `wget` and a C compiler are the system's -- on
macOS the Command Line Tools (`xcode-select --install`), whose clang, ld and
SDK nothing else can stand in for. Every install checks the first few;
`mpkg doctor` checks them all and says where each one comes from on this OS.
Elsewhere a machine without a compiler is given a seed: `zig-cc`, the
pre-built Zig toolchain's `zig cc` under the names a C toolchain is called
by. It carries libc headers of its own, so it needs neither a compiler
nor the C library's development files, and the resolver brings it in exactly
where a package requires `cc` and there is none (see "Seed compiler").
What a C compiler and a shell alone can produce is a package, built only
where the system lacks it: `make` (bootstrapped through GNU make's `build.sh`
when there is no make at all), `m4`, `perl`, `pkgconf`; and what unpacks the
archives `tar` and `gzip` do not, where a package downloads one: `xz`,
`bzip2`, `unzip` (from `libarchive`). The bash mpkg itself runs on is one of
these too: a machine with an old bash or none starts in `mpkg/stage0`, which
is POSIX sh (see "Shell setup").

## Layout

```
config/               configuration, as data, that the *-config packages install
  nvim/               ~/.config/nvim
  vim/vimrc           ~/.vimrc
mpkg/
  mpkg                CLI entry point (bash)
  stage0              finds a bash for it, or builds one (POSIX sh)
  shell/
    env.sh            what every shell, and every build, loads (POSIX sh)
    interactive.sh    what interactive bash/zsh load after it
  lib/
    seed.sh           what stage 0 and the engine both read (POSIX sh)
    core.sh           platform detection, prefix layout, logging, build flags
    util.sh           downloads, release discovery, version compare, templates
    class.sh          the inheritance mechanism (mpkg_inherit / mpkg_super)
    registry.sh       package discovery and metadata
    depsolve.sh       topological dependency resolution
    db.sh             installed-package database
    link.sh           symlinking a package tree into the prefix
    engine.sh         install / remove orchestration
    venv.sh           environments: extra symlink views of the store
    doctor.sh         checking the prefix and its links, and repairing them
    update.sh         checking upstream for newer releases
    shell.sh          the environment packages declare, as shell fragments
  packages/
    *common.sh        base classes
    <name>.sh         one file per package
```

Each package installs into its own tree, `$MPKG_PREFIX/soft/<name>-<version>`,
and is then symlinked into `$MPKG_PREFIX`. Versions never collide, and removing
a package is exact: the link manifest says which paths it owns.

Linking is checked before anything is changed: if a file stands where a link
has to go, or something other than a directory where a directory has to be,
the package is not linked at all and the links it had stay (`--force` moves
what is in the way to `*.mpkg-orig`). The prefix's directories are the user's,
and so is a link to a directory outside the store (`lib64 -> lib`): both are
used as they are. A link into the store is a package's and is never written
through; one whose tree is gone -- what a removed package left -- is deleted
on the way, as `mpkg prune` would.

In the prefix a tree shows under two kinds of name. Every command is linked
under its tree's name as well -- `bin/git-2.56.1-git` beside `bin/git` --
which no other tree can want, so two packages with a command of the same
name never hide one another altogether. The plain paths (`bin/git`,
`lib/...`) are what a package claims, and a path that is in several trees
goes to the strongest claim:

| `MPKG_CLAIM` | the package |
| --- | --- |
| `take` (the default) | takes its plain paths |
| `yield` | takes them until a package that takes them is there (`zig-cc`: its `ar`, `ranlib` and `ld` are stand-ins) |
| `none` | takes no plain path: only its commands, under the tree's name (`gcc`: `gcc-16.2.0-gcc`) |

Between equal claims the package that has a path keeps it, and the one being
linked is told. `mpkg link <pkg>` is your choice: the package takes its plain
paths, from an equal claim too, and even where it declares less (which is
remembered across upgrades). `mpkg unlink <pkg>` gives them up again and
leaves the names under the tree's. A path a package lets go of -- unlinked,
removed, or upgraded to a version without it -- passes to the strongest of
the other packages that have it. An environment is a choice in itself, so in
one `none` counts as `take`.

Only commands have the second name: a library or a header is found by the
one name it has, which is why a `none` package's are not linked at all. And
a program that decides what to do from the name it is called by (`unxz`, which
is `xz`) may not know itself under the tree's name.

## Commands

| command | what it does |
| --- | --- |
| `install <pkg>...` | resolve dependencies and install, in order |
| `remove <pkg>...` | unlink and delete; refuses if something still needs it |
| `upgrade [pkg]...` | rebuild anything whose upstream version moved on |
| `update [pkg]...` | check upstream for newer versions; installs nothing (see below) |
| `list` / `available` | installed / installable |
| `info <pkg>` | metadata, dependencies, install state |
| `deps <pkg>` / `order <pkg>...` | dependency tree / resolved install order |
| `link <pkg>` | link a package into the prefix as your choice: it takes its plain names (see "Layout") |
| `unlink <pkg>` | the package gives its plain names up; its files and the names under its tree's stay |
| `relink`, `prune` | repair the symlink farm: link everything as it claims; drop links to trees that are gone |
| `adopt` | register trees already in `soft/` that predate the database |
| `doctor [--fix]` | check the prefix and every link in it (see below) |
| `venv <sub> ...` | environments: create, add, rm, update, list, delete, activate, run |
| `gc` | delete store trees that nothing uses |
| `env [pkg]...` | the lines a startup file needs; with names, what those packages add to the shell |
| `log <pkg>` | the last build log |

Useful flags: `--prefix DIR`, `-j N`, `-n/--dry-run`, `-f/--force`, `--fix`, `--auto`,
`--force-all`, `--no-deps`, `-k/--keep-going`, `-v/--verbose`, `--keep-work`.

## Updates and upgrade notices

`mpkg update` asks upstream what each installed package's newest release is
-- the discover stage `upgrade` starts with, and nothing after it -- and lists
what is behind:

```
$ mpkg update
==> checking 19 package(s) for newer releases
  openssl              4.0.2            -> 4.0.3
  ruby                 4.0.7            -> 4.0.8
2 upgrade(s) available. Install with: mpkg upgrade [pkg...]
  not checked, updated by their own installers: nodejs oh-my-zsh rust starship uv
```

The result is cached in `var/mpkg/updates`; `mpkg list` marks those packages.
Packages run by their own installers (rustup, nvm, uv, elan, install-tl,
starship, Oh My Zsh) are not checked, and neither are config and meta
packages. For `mpkg` itself
a "newer version" means the checkout has changed since it was installed.

With `shell-config` installed, every interactive bash/zsh says so at start:

```
mpkg: 2 upgrade(s) available: openssl ruby  (mpkg upgrade)
```

That reads the cache only, so starting a shell never waits on the network.
When the last check is older than `MPKG_UPDATE_INTERVAL` minutes (default
1440, a day) the shell also starts `mpkg update --auto` in the background,
and the next shell has the answer. `--auto` is silent and does nothing if a
check is recent or already running. `MPKG_NO_UPDATE_CHECK=1` turns off both
the notice and the background check.

## Doctor

`mpkg doctor` checks the build tools, the database, every link, the trust
store, the shared libraries curl and openssl provide, and git's https helper.
The link check compares each package's manifest with what is really in the
prefix (and in each environment):

| finding | meaning | `--fix` does |
| --- | --- | --- |
| missing | the link is gone | relinks the package |
| pointing elsewhere | a link is there, to the wrong place | relinks the package |
| replaced by files | a real file sits where the link was | nothing; `mpkg link --force <pkg>` moves it to `*.mpkg-orig` |
| dangling | the link is right but its file is gone from the store tree | reinstalls the package |
| tree is gone | the whole store tree was deleted | reinstalls the package |

Links nobody owns that point at nothing are reported too: into the store
(left by a package that is gone; `--fix` and `mpkg prune` delete them), or
anywhere else (a warning; mpkg never deletes what it did not make). After
repairing, `--fix` runs the checks again, so what it prints last is the state
it left.

## Environments

The store (`soft/`) holds every package tree once; the base prefix is one view
of it. `mpkg venv` makes more views -- named symlink farms under
`$MPKG_PREFIX/envs/<name>` -- in the spirit of a Python venv or a Nix profile,
at the cost of a few symlinks:

```
mpkg venv create media ffmpeg          # ffmpeg plus its dependencies
mpkg venv create --isolated tools rg fd
mpkg_activate media                    # or: . ~/.local/envs/media/activate
mpkg_deactivate
mpkg venv run media -- ffmpeg -version # one command, no activation
mpkg venv list [media]
```

- **Pinning.** An environment keeps the exact tree it linked. `mpkg upgrade`
  and `mpkg remove` leave a tree alone while an environment uses it; it is
  deleted when the last user lets go (`venv update`, `venv rm`,
  `venv delete`). `venv list <env>` flags packages pinned behind the base.
- **Older versions.** `pkg@version` links any version still in the store,
  e.g. one another environment pinned before an upgrade. mpkg only builds the
  latest release, so a version never installed cannot be requested.
- **Isolation.** `--isolated` environments drop the base prefix from `PATH`,
  `LD_LIBRARY_PATH`, `LIBRARY_PATH`, `CPATH`, `PKG_CONFIG_PATH` and `MANPATH`
  when activated, so only their own packages (and the system) are visible.
- **Activation** is a POSIX script, so bash and zsh both work; it saves every
  variable it changes and `mpkg_deactivate` puts them back exactly. Activating
  a second environment leaves the first. `$MPKG_VENV` names the active one;
  the prompt gets a `(name)` prefix unless `MPKG_VENV_NO_PROMPT` is set.

Packages are still built and installed through the base prefix, because
configure scripts need their dependencies' headers and libraries there;
`venv add` installs anything missing into the base first. Packages managed by
their own installers (rust, nodejs, uv, rvm, lean, texlive) have no tree and
are skipped.

What a package claims of the base prefix's plain names (`MPKG_CLAIM`, see
"Layout") does not bind an environment, which is a choice in itself. A
package that claims `none` there -- `gcc`, which as a second compiler in the
base prefix would be `cc` for every build after it -- is under its plain
names in an environment:

```
mpkg venv create gcc gcc               # builds it (GCC's own bootstrap)
mpkg venv run gcc -- gcc --version     # in the base prefix: gcc-16.2.0-gcc --version
```
Libraries resolve through the base prefix's `lib/` at run time (rpath), so a
pinned tree keeps using the base's current copy of a shared library with the
same soname.

`mpkg gc` lists store trees nothing uses (failed builds, pre-database trees)
and deletes them after asking.

## Writing a package

Bash has no classes, so mpkg builds one by sourcing scripts in layers. A
package starts by inheriting a base class and then overrides only what differs:

```bash
# packages/curl.sh
mpkg_inherit srccommon

MPKG_TITLE="cURL"
MPKG_DEPENDS=(openssl)
MPKG_LISTING_URL="https://github.com/curl/curl/tags"
MPKG_TAG_PATTERN='curl-[0-9]+_[0-9]+_[0-9]+'
MPKG_TARBALL_URL='https://github.com/curl/curl/releases/download/${tag}/${tag//_/.}.tar.gz'

mpkg_discover() {
    mpkg_super discover || return 1      # run srccommon's version first
    MPKG_VERSION="${MPKG_VERSION//_/.}"  # then fix up the result
}
```

`mpkg_inherit` sources the base, then seals it: every method the layer defined
is copied to a level-tagged name and replaced by a dispatcher. The dispatcher
runs the most-derived implementation; `mpkg_super <method>` runs the nearest
one *below* the currently executing layer. That is what makes the override
above an extension rather than a replacement, at any inheritance depth.

### Base classes

| class | for | pipeline |
| --- | --- | --- |
| `pkgcommon` | root; discovery, linking, cleanup | — |
| `srccommon` | source tarball + autotools | discover, fetch, prepare, configure, build, install, link, cleanup |
| `gnucommon` | GNU FTP packages (derives every URL from the name) | as `srccommon` |
| `bincommon` | one pre-built executable from a release | discover, fetch, install, link |
| `tarcommon` | a pre-built tarball with `bin/ lib/ share/` inside | discover, fetch, install, link |
| `ghcommon` | executables inside a GitHub release archive (ripgrep, fd, fzf) | discover, fetch, install, link |
| `mesoncommon` | source tarball built with Meson (`--libdir=lib`) | as `srccommon` |
| `gnomecommon` | GNOME projects, newest stable (even minor) from `cache.json` (gtk) | as `mesoncommon` |
| `pwmtcommon` | pwmt.org projects, URLs derived from the name (girara, zathura) | as `mesoncommon` |
| `cmakecommon` | source tarball built with CMake (poppler) | as `srccommon` |
| `scriptcommon` | upstream installer scripts (rustup, nvm, uv, elan, install-tl) | guard, fetch, install |
| `configcommon` | configuration from `config/`, installed into the home directory | discover, install |
| `metacommon` | dependencies only (`workspace`, `toolchain`) | — |

### Dependencies the system may already satisfy

`MPKG_REQUIRES_CMD` names tools that must be on `PATH`. A package that puts
one there says so in `MPKG_PROVIDES_CMD` (pkgconf: `pkg-config`; perl, m4,
bison, texinfo, autoconf), and the resolver turns a required command this
machine lacks into a dependency on its provider; where the system has it,
nothing is built. Libraries go by their headers:
`mpkg::have_header zlib.h || MPKG_DEPENDS+=(zlib)` depends on zlib only where
the compiler would not find `zlib.h` by itself (the SDK on macOS,
`/usr/include` elsewhere). Libraries built for that reason are static and
position-independent (zlib, libyaml, ncurses), so they never shadow the
system's copies on `LD_LIBRARY_PATH`.

What unpacks a package's download follows from its suffix, so a package
declares nothing: a `.zip` asset requires `unzip`; a `.tar.xz` or `.tar.bz2`
tarball requires `xz` or `bzip2` where `tar` is GNU tar, which runs them, and
nothing where it is bsdtar (macOS), which has them built in. The table is
`MPKG_ARCHIVE_UNPACKERS` and `MPKG_ARCHIVE_FILTERS` in `lib/util.sh`.

### Hooks

`mpkg_describe` runs after the package body, for defaults that need
`MPKG_NAME`. `mpkg_post_install` runs only after an actual install.
`mpkg_verify` runs last and can fail the install — `git` uses it to refuse a
build with no https support.

### The environment a package needs

A package that needs something in the environment declares it; nothing else
in mpkg names it. `MPKG_ENV` holds directives whose values are expanded when
the shell starts:

```bash
# packages/go.sh
MPKG_ENV=(
    'default GOPATH ${HOME}/go'                # export, unless already set
    'path PATH ${GOBIN:-${GOPATH%%:*}/bin}'    # to the front, if the directory exists
)
# packages/jdk.sh
MPKG_ENV=('set JAVA_HOME ${MPKG_PREFIX}/libexec/jdk')
```

What a directive cannot say, `mpkg_shell_env` prints as POSIX sh (nodejs puts
the newest node on `PATH`), and `mpkg_shell_rc` prints what only interactive
bash/zsh should run (starship's init, Oh My Zsh, `nvm.sh`).
`MPKG_SHELL_ORDER` (default 50) orders the fragments: Oh My Zsh is 10,
starship 80 so its prompt wins, RVM 90 because it wants its `PATH` first.

After every install mpkg writes these out as
`var/mpkg/shell/env.d/NN-<pkg>.sh` and `rc.d/NN-<pkg>.sh`, and removes them
with the package. `mpkg/shell/env.sh` loads every `env.d` fragment and
`interactive.sh` every `rc.d` one. mpkg sources the same `env.sh` before it
builds, and again after each package, so what a shell sees and what the next
build sees are the same thing: once `go` is installed, a later package that
runs `go install` finds its result on `PATH`. `mpkg env go` shows a package's
fragments; `mpkg doctor` reports fragments out of step with their packages,
and `--fix` rewrites them.

Templates in `MPKG_TARBALL_URL`, `MPKG_ASSET`, `MPKG_MAKE_VARS` and friends are
single-quoted and expanded once the version is known. Available placeholders:
`${name} ${tag} ${version} ${asset}`, plus any exported variable
(`${MPKG_PREFIX}`, `${MPKG_SOFT}`) and the platform in the spellings release
assets use:

| variable | Linux x86_64 | Linux arm64 | macOS arm64 |
| --- | --- | --- | --- |
| `${_OS}` | `linux` | `linux` | `macos` |
| `${_GOOS}` | `linux` | `linux` | `darwin` |
| `${_ARCH}` | `amd64` | `arm64` | `arm64` |
| `${_UARCH}` | `x86_64` | `aarch64` | `aarch64` |
| `${_TRIPLE}` | `x86_64-unknown-linux-musl` | `aarch64-unknown-linux-musl` | `aarch64-apple-darwin` |

A tree's top-level `.mpkg/` directory is never linked into the prefix. It is
for a payload that other links point into but that should not be spread over
the prefix itself: `go` keeps its GOROOT (some 15000 files) in
`.mpkg/goroot` and links only `bin/go` and `bin/gofmt`.

Instead of a listing URL, a package can set `MPKG_GITHUB_REPO="owner/repo"`;
discovery then takes that repository's latest release, and the version is the
first dotted number in its tag (`v1.2.3`, `release-2.1.13-stable`, `3.7c`).

To see which assets another platform would get, override detection:
`MPKG_OS=macos MPKG_ARCH=arm64`.

## Notes on two bugs this design fixes

**Symlinks were dropped when linking.** The original walk used
`find -type f`, so for a shared library only `libcurl.so.4.8.0` was linked and
the `libcurl.so` / `libcurl.so.4` symlinks were not. With no
`$PREFIX/lib/libcurl.so`, `-lcurl` fell back to the static `libcurl.a`, whose
link fails on undefined zlib/zstd symbols. git's `configure` decides https
support by *linking* a libcurl test program, so it set `NO_CURL` and produced a
git with no `git-remote-http`/`git-remote-https` — `git clone https://...`
then died with "unable to find remote helper for 'https'". `mpkg::link_entries`
now takes `-type f -o -type l`, and `git`'s `mpkg_verify` fails loudly rather
than shipping a git that cannot clone.

**No trust store.** OpenSSL is installed with `--openssldir=$PREFIX/ssl`, and
`install_ssldirs` leaves `certs/` empty, so anything linked against it rejects
every certificate. `openssl`'s `mpkg_post_install` points `$PREFIX/ssl/cert.pem`
at the system CA bundle, and `curl` is configured with an explicit
`--with-ca-bundle` instead of relying on configure's probe.

## Configuration packages

Configuration is data in the repository: `config/<name>/` (a directory or a
single file) is what the `<name>-config` package installs, by default as
`~/.config/<name>`. They share one base class, `configcommon`; a new one is a
directory under `config/` plus a package of a few lines:

```bash
# packages/vim-config.sh
mpkg_inherit configcommon
MPKG_TITLE="Vim configuration"
MPKG_CONFIG_SRC='config/vim/vimrc'     # default: config/${name%-config}
MPKG_CONFIG_DEST='${HOME}/.vimrc'      # default: ~/.config/${name%-config}
```

- **Ownership.** mpkg records a digest of the copy it installed
  (`var/mpkg/config/<pkg>`). A target that does not match -- written by hand,
  edited in place, or older than mpkg -- is moved to
  `<target>.mpkg-backup.<time>` before the new copy goes in, and `mpkg remove`
  leaves it where it is; an unchanged one it deletes. `MPKG_CONFIG_KEEP`
  lists files the program rewrites itself (nvim's `lazy-lock.json`), which do
  not count as edits.
- **Versions.** The version is a digest of the source, read from the checkout
  even by an installed mpkg, so `mpkg update` reports a configuration that
  changed there and `mpkg upgrade` installs it.

The packages:

- `nvim-config` installs `config/nvim` (lazy.nvim, the built-in LSP client,
  nvim-treesitter's main branch), then the plugins at the commits in
  `lazy-lock.json`, the tree-sitter parsers and the Python/Ruby providers, so
  the first start downloads nothing. It pulls in `tree-sitter` and `jdk`
  (Eclipse Temurin LTS in `libexec/jdk`, which is `JAVA_HOME`).
- `vim-config` installs `config/vim/vimrc` as `~/.vimrc` for plain vim.
- `mason` installs the servers listed in `lua/config/languages.lua` of the
  configuration nvim runs (the same list it gives mason-lspconfig), headless
  and synchronously, after the runtimes Mason's installers need (nodejs, uv,
  rust, jdk). Names with no Mason package are skipped with a warning.

## PDF viewer

`zathura-pdf-poppler` pulls in `zathura`, `girara`, `gtk` (GTK 4) and
`poppler`. The libraries below GTK (glib, cairo, pango, ...) come from the
system when pkg-config finds them, otherwise from GTK's Meson wraps. zathura
is built to look for plugins in `$MPKG_PREFIX/lib/zathura`, where each
plugin's links land. GTK's GSettings schemas are compiled in
`$MPKG_PREFIX/share/glib-2.0/schemas`, found through `XDG_DATA_DIRS`.

## GCC

`mpkg install gcc` builds the newest GCC release with the machine's compiler
and then with itself: GCC's three-stage bootstrap, which also compares the
last two stages. gmp, mpfr, mpc and isl are built in its tree. It takes long
(the compiler is built three times); `MPKG_GCC_BOOTSTRAP=no` builds it once,
and `MPKG_GCC_LANGUAGES` (default `c,c++`) is what `--enable-languages` gets.
It claims no plain name (`MPKG_CLAIM=none`, see "Layout"): in the base
prefix it is `gcc-16.2.0-gcc`, `gcc-16.2.0-g++` and so on, and nothing of it
stands in `lib/`. Its tree has `cc` and `c++` beside `gcc` and `g++`: in an
environment that holds it every name is this compiler, and what it builds
finds its `libstdc++` while the environment is active.

It is built from its own tree and the system alone: the prefix's headers
and libraries are out of view for the whole build, and configure gets no
`CFLAGS`, so GCC's own defaults apply. GCC needs an assembler and a linker
(the system's binutils) and compiles against the system's C library, whose
headers have to be installed; the C library is the one part of a toolchain
mpkg does not build.

## Go

`mpkg install go` installs the newest stable Go from go.dev, after checking
the archive against the SHA-256 go.dev publishes. The go command finds its
GOROOT from its own location, so nothing has to set GOROOT. Its `MPKG_ENV`
sets `GOPATH` (`~/go`) unless it is set, and puts `$GOBIN`, or else
`$GOPATH/bin`, on `PATH`; that directory is created at install, so what
`go install` builds is found by every new shell, and by mpkg's later builds.
`go` is part of `workspace`.

## Seed compiler

`zig` installs the newest Zig release for this platform (Linux, macOS and the
BSDs; the archive is checked against the SHA-256 in ziglang.org's download
index), and `zig-cc` puts one-line wrappers on `PATH`: `cc` and `c++`
(`zig cc`, `zig c++`; `gcc` and `g++` are the same, as on macOS), `ar`,
`ranlib` and `ld`. What they build runs on the system's C library and finds
the system's and the prefix's libraries like any compiler's output; C++ uses
zig's own libc++.

`zig-cc` provides `cc`, so on a machine without one `mpkg install git` plans
`jq zig zig-cc make ...` by itself, and from `make` on everything is built as
usual. It is not selected on macOS (the Command Line Tools are the compiler
there), nor to fill in for a missing `c++` next to an existing `cc`.

It is a seed, not a toolchain: there is no `nm`, no `strip` and no `as` in
it. What only compiles and links builds with it alone -- `make`, `bash`,
`zlib`, `xz`, `bzip2`, `ncurses` (unstripped where there is no `strip`),
`pkgconf`, `lua`, `m4`, `libarchive`, `openssl`. A package that calls one of
the missing tools requires it (`curl` requires `nm`: its libtool asks it for
the export list of `libcurl.so`), and `binutils`, built by the seed,
provides them. binutils has an `ar`, a `ranlib` and an `ld` of its own:
`zig-cc` claims its stand-ins with `yield` (see "Layout"), so they give way
to binutils' and come back if binutils is removed. gprofng is left out of a
binutils built this way, since `zig cc` does not pass its `-Wl,-lrt` on to
the linker.

One thing `zig cc` does differently from a compiler is undone in the
wrappers: it searches its own and the system's include directories before
those given with `-isystem`, so `cc` and `c++` hand them over as `-I`.

`MPKG_ZIG_CC_FLAGS` (default `-fno-sanitize=undefined`: without an
optimization level `zig cc` traps on undefined behaviour, which no `cc` does
unasked) is what every compile is given. `MPKG_ZIG_MIRROR` names a
[community mirror](https://ziglang.org/download/community-mirrors/) to
download the archive from; the index and the checksum still come from
ziglang.org. The archive is `.tar.xz`: a machine that has neither a compiler
nor `xz` (and whose `tar` does not read xz itself) cannot start, and mpkg
reports the cycle `zig-cc -> zig -> xz -> zig-cc`; `xz` has to come from the
system there.

## Lean

`mpkg install lean` runs elan's installer and then fetches the default
toolchain (`MPKG_LEAN_TOOLCHAIN`, default `stable`), which the installer only
records. elan lives in `~/.elan` (`ELAN_HOME`); its `bin/`, which `MPKG_ENV`
puts on `PATH`, holds proxies named `lean` and `lake` that run the toolchain a
project's `lean-toolchain` file pins, fetched on first use, and the default
one elsewhere. That is what the Neovim configuration's `lean` module needs on
`PATH`. A toolchain is about 3 GB (4.35.0), so `lean` is an optional part of
`workspace`: `mpkg install --with-optional workspace`.

## TeX Live

`mpkg install texlive` downloads TeX Live's installer, `install-tl`, and runs
it without interaction. Release YYYY goes to `$MPKG_PREFIX/texlive/YYYY`
(`TEXLIVE_INSTALL_PREFIX` names another root) and belongs to the user, so
`tlmgr install` and `tlmgr update --self --all` need no root.
`MPKG_TEXLIVE_SCHEME` chooses what is installed: `full` by default, which is
everything and what upstream recommends (about 10 GB installed and 5 GB to
download for the 2026 release); `medium` is about 3 GB, `small` 1.2 GB,
`basic` 0.3 GB. `MPKG_TEXLIVE_REPO` is the repository (default:
`mirror.ctan.org`, which redirects to a mirror nearby).

Nothing is linked into the prefix. When a shell starts, the package's fragment
puts `texlive/YYYY/bin/<platform>` of the newest release that runs on this
machine on `PATH`. After installing, mpkg builds a one-line document with
`pdflatex` and fails the install if no PDF comes out: `install-tl` itself
finishes even when building the formats failed. A release stops changing when
the next one comes out; `mpkg install --force texlive` then installs the new
year beside the old one, which can be deleted by hand. Like `lean`, `texlive`
is an optional part of `workspace`.

## Environment

`MPKG_PREFIX` (default `$HOME/.local`), `MPKG_WORK`, `MPKG_JOBS`,
`MPKG_GNU_MIRROR`, `MPKG_BASH` (the bash to run on, instead of the one stage 0
finds), `SSL_CERT_FILE`, `MPKG_OS`, `MPKG_ARCH`, `MPKG_MAKE`
(GNU make; `gmake` is picked up on the BSDs), `MPKG_GIT_RUST` (`yes`/`no`;
by default git's Rust parts are built only when a working `cargo` exists,
otherwise git is built with `NO_RUST`), `MPKG_UPDATE_INTERVAL` and
`MPKG_NO_UPDATE_CHECK` (see "Updates and upgrade notices"), `MPKG_SYSINC`
(the system header directories `mpkg::have_header` searches; default the SDK
on macOS, `/usr/local/include:/usr/include` elsewhere), `MPKG_LEAN_TOOLCHAIN`
(see "Lean"), `MPKG_TEXLIVE_SCHEME` and `MPKG_TEXLIVE_REPO` (see "TeX Live").

Commands that change the prefix take a lock, `$MPKG_PREFIX/var/mpkg/lock`, so
two mpkg runs cannot interleave. A lock left by a crashed run on the same host
is taken over; one held from another host (a shared NFS home) is reported
with the command that clears it. A build that fails has its half-installed
tree removed from `soft/` (kept with `--keep-work`).

## Shell setup

`mpkg install shell-config` adds a `# >>> mpkg >>>` block to each startup file
of the shells on the machine; nothing else in those files is touched, and
`mpkg remove shell-config` takes the blocks out again. The block only sets the
prefix and sources mpkg's two shell files, which the `mpkg` package links into
`share/mpkg/`:

```sh
# >>> mpkg >>>
export MPKG_PREFIX="/home/me/.local"
[ -f "${MPKG_PREFIX}/share/mpkg/env.sh" ] && . "${MPKG_PREFIX}/share/mpkg/env.sh"
[ -f "${MPKG_PREFIX}/share/mpkg/interactive.sh" ] && . "${MPKG_PREFIX}/share/mpkg/interactive.sh"
# <<< mpkg <<<
```

| file | contents | sourced from |
| --- | --- | --- |
| `share/mpkg/env.sh` | the prefix's directories and every package's `env.d` fragment (POSIX sh, re-sourcing is harmless) | `~/.profile`, `~/.bash_profile` (only if it exists), `~/.bashrc`, `~/.zprofile`, `~/.zshrc` |
| `share/mpkg/interactive.sh` | `mpkg_activate`, every package's `rc.d` fragment, the upgrade notice | `~/.bashrc`, `~/.zshrc` |

Neither file names a package, and neither is generated: installing or
removing a package changes the next shell without touching them. bash and zsh
files are only written when that shell is installed, and Oh My Zsh is only
part of `workspace` where zsh exists. `env.sh` moves the prefix to the front
of `PATH` rather than only adding it, so macOS's `path_helper` cannot push it
behind `/usr/bin`. `mpkg env` prints the block.

mpkg needs bash 4 or newer, and does not need the machine to have one.
`install.sh` and the installed `bin/mpkg` are POSIX sh and start in
`mpkg/stage0`, which looks for a fit bash in `MPKG_BASH`, the prefix, `PATH`,
then Homebrew's and MacPorts' directories; `mpkg/mpkg` started on an older
bash goes the same way. Where there is none -- macOS ships 3.2, the BSDs and
small containers none at all -- stage 0 builds a throwaway bash in
`var/mpkg/stage0` with the C compiler, a downloader, `tar` and `gzip` (and a
GNU make first, where there is no make of any kind), and the engine runs on
that. `mpkg install mpkg` then brings the `bash` package with it, and the
first run that finds a bash that stays deletes the throwaway; until then
`mpkg doctor` says so. What stage 0 and the engine both read -- the bash
floor, where to look, the GNU mirror -- is declared once, in `lib/seed.sh`.
State lives in `$MPKG_PREFIX/var/mpkg/{db,log,work,shell,config}`.
