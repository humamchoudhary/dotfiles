#!/usr/bin/env bash
#
# Make this Neovim config root's config too, so `sudo nvim` and root's own
# shell get the same editor as the user.
#
#     sudo /home/humam/dotfiles/nvim/install-root.sh            # symlink
#     sudo /home/humam/dotfiles/nvim/install-root.sh --copy      # snapshot
#          /home/humam/dotfiles/nvim/install-root.sh --dry-run   # show only
#
# WHY A SEPARATE SCRIPT: ../install.sh links every top-level folder of the
# repo into $HOME/.config, which is right for a user (hypr, waybar, dunst) and
# wrong for root, who runs no desktop. This links nvim and nothing else.
#
# WHAT ROOT DOES NOT SHARE: plugins and Mason packages live under
# stdpath("data"), i.e. /root/.local/share/nvim. Root installs its own copy on
# first launch -- a few hundred MB, and jdtls/treesitter take a few minutes.
# That is deliberate: pointing root at the user's data directory would have
# root write root-owned files into it and break the user's own Neovim.
#
#   NOTE ON `sudo -E nvim`: -E keeps HOME=/home/<user>, so root would load the
#   user's config *and write to the user's data directory as root*. Use plain
#   `sudo nvim` (sudo sets HOME=/root under the default env_reset) or `sudo -i`.

set -euo pipefail

REPO="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"
ROOT_HOME="${ROOT_HOME:-/root}"
DEST="$ROOT_HOME/.config/nvim"

MODE="link"
DRY_RUN=0
BOOTSTRAP=0
SAFE_DIR=1

usage() {
    # The leading comment block, however long it grows -- stop at the first
    # line that is not a comment, rather than hardcoding a line number.
    awk 'NR>1 { if (!/^#/) exit; sub(/^# ?/, ""); print }' "$0"
    cat <<USAGE
Options:
  --copy          Copy the config instead of symlinking it. Root then runs a
                  snapshot that no non-root user can edit, but you must re-run
                  this script after every config change.
  --bootstrap     After installing, download plugins and language servers for
                  root right away instead of on first launch.
  --no-safe-dir   Skip adding the repo to root's git safe.directory list.
  -n, --dry-run   Print what would happen and change nothing. Works as any user.
  -h, --help      This text.
USAGE
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --copy) MODE="copy" ;;
        --bootstrap) BOOTSTRAP=1 ;;
        --no-safe-dir) SAFE_DIR=0 ;;
        -n|--dry-run) DRY_RUN=1 ;;
        -h|--help) usage; exit 0 ;;
        *) echo "unknown option: $1" >&2; usage >&2; exit 2 ;;
    esac
    shift
done

if (( ! DRY_RUN )) && [[ "$(id -u)" -ne 0 ]]; then
    EXTRA_ARGS=""
    [[ "$MODE" == copy ]] && EXTRA_ARGS="--copy"
    cat >&2 <<EOF
This has to run as root -- it writes $DEST.

    sudo $0 $EXTRA_ARGS

Or see what it would do first, as yourself:

    $0 --dry-run
EOF
    exit 1
fi

run() {
    if (( DRY_RUN )); then
        printf '      would: %s\n' "$*"
    else
        "$@"
    fi
}

say()  { printf '  %s\n' "$*"; }
step() { printf '\n==> %s\n' "$*"; }

[[ -f "$REPO/init.lua" ]] || { echo "No init.lua in $REPO -- is this the nvim config directory?" >&2; exit 1; }

echo
(( DRY_RUN )) && echo "DRY RUN -- nothing will be changed" && echo
say "source: $REPO"
say "target: $DEST  ($MODE)"

# ── Back up or clear whatever is at the destination ────────────────────────
step "Preparing $DEST"

if [[ -L "$DEST" ]]; then
    current="$(readlink -f "$DEST" || true)"
    if [[ "$MODE" == link && "$current" == "$REPO" ]]; then
        say "already a symlink to $REPO"
        ALREADY=1
    else
        say "replacing existing symlink -> ${current:-broken}"
        run rm -- "$DEST"
    fi
elif [[ -e "$DEST" ]]; then
    bak="$DEST.bak"
    [[ -e "$bak" ]] && bak="$DEST.bak.$(date +%Y%m%d%H%M%S)"
    say "moving existing config aside -> $(basename "$bak")"
    run mv -- "$DEST" "$bak"
fi

run mkdir -p -- "$ROOT_HOME/.config"

# ── Install ───────────────────────────────────────────────────────────────
step "Installing"

if [[ "${ALREADY:-0}" == 1 ]]; then
    say "nothing to do"
elif [[ "$MODE" == link ]]; then
    run ln -s -- "$REPO" "$DEST"
    say "linked"
else
    # -T so a re-run replaces the directory rather than nesting inside it.
    # Exclude nothing: the config is small, and lazy-lock.json is wanted so
    # root gets the same plugin revisions the user has.
    run cp -aT -- "$REPO" "$DEST"
    say "copied"
fi

# ── git: root editing a repo owned by someone else ────────────────────────
# Without this, gitsigns and fugitive fail on every buffer in the repo with
# "detected dubious ownership", which looks like the config being broken.
if (( SAFE_DIR )); then
    step "git safe.directory for root"
    owner_repo="$(cd "$REPO" && git rev-parse --show-toplevel 2>/dev/null || true)"
    if [[ -n "$owner_repo" ]]; then
        if (( DRY_RUN )); then
            printf '      would: git config --global --add safe.directory %s\n' "$owner_repo"
        elif git config --global --get-all safe.directory 2>/dev/null | grep -qxF "$owner_repo"; then
            say "already listed: $owner_repo"
        else
            git config --global --add safe.directory "$owner_repo"
            say "added: $owner_repo"
        fi
    else
        say "$REPO is not in a git repository, skipping"
    fi
fi

# ── Plugins and language servers ──────────────────────────────────────────
step "Plugins for root"

if (( BOOTSTRAP )); then
    if (( DRY_RUN )); then
        printf '      would: nvim --headless "+Lazy! install" +qa   (as root)\n'
        printf '      would: nvim --headless "+MasonInstall jdtls lemminx java-debug-adapter java-test" +qa\n'
    else
        say "installing plugins (several minutes; treesitter parsers are compiled)"
        # Headless nvim ignores SIGTERM, so -k follows up with SIGKILL.
        timeout -k 10 900 nvim --headless "+Lazy! install" "+qa" || \
            say "! plugin install did not finish cleanly -- just start nvim as root once"
        say "installing language servers"
        timeout -k 10 900 nvim --headless \
            "+MasonInstall jdtls lemminx java-debug-adapter java-test" "+qa" || \
            say "! mason install did not finish cleanly -- run :Mason as root"
    fi
else
    say "skipped (--bootstrap does it now); otherwise the first"
    say "\`sudo nvim\` installs them, which takes a few minutes"
fi

# ── Done ──────────────────────────────────────────────────────────────────
step "Done"
say "Check it with:   sudo nvim +JavaHealth"
if [[ "$MODE" == link ]]; then
    echo
    say "Root now loads Lua from $REPO, which $(stat -c '%U' "$REPO") can write."
    say "That is no new privilege for a user who is already in wheel/sudoers,"
    say "but it does mean a non-root account that can write the repo would get"
    say "root execution. Use --copy if that account exists."
fi
echo
