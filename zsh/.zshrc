# ============================================================
#  .zshrc — main zsh configuration (interactive shells)
#
#  Everything for interactive use lives in this one file so
#  the behavior is the same in every shell. Your personal
#  functions/aliases go in user.zsh — it is sourced at the
#  very end, so it can override anything set here.
# ============================================================


# ---------- History ----------
HISTFILE="$ZDOTDIR/.zsh_history"
HISTSIZE=10000
SAVEHIST=10000
setopt HIST_IGNORE_DUPS HIST_IGNORE_SPACE SHARE_HISTORY


# ---------- PATH ----------
export PATH="$HOME/.local/bin:$PATH"           # user-local binaries
export PATH="/home/humam/.opencode/bin:$PATH"  # opencode
command -v go >/dev/null 2>&1 && export PATH="$PATH:$(go env GOPATH)/bin"  # Go binaries


# ---------- Completions path ----------
# Drop compdef-based completion files in the completions/ folder;
# they are picked up by compinit (run by oh-my-zsh below).
fpath=("$ZDOTDIR/completions" "${fpath[@]}")


# ---------- Inline suggestions (ghost text) ----------
# zsh-autosuggestions draws the rest of a remembered command ahead of the
# cursor in dim grey; it replaces atuin, which used to own this and Ctrl+R.
#   right-arrow / End  accept the whole suggestion
#   Ctrl+F             accept one word of it
#   Ctrl+R             fzf history search (from the fzf plugin below)
# Vars must be set BEFORE the plugin is sourced by oh-my-zsh.
ZSH_AUTOSUGGEST_HIGHLIGHT_STYLE='fg=8'           # dim grey ghost text
ZSH_AUTOSUGGEST_STRATEGY=(history completion)    # past commands first, then completions
ZSH_AUTOSUGGEST_BUFFER_MAX_SIZE=30               # don't suggest for very long lines


# ---------- Oh My Zsh ----------
# ZSH_THEME stays empty because the prompt belongs to starship (below).
# oh-my-zsh just supplies the plugins and helper functions.
if [ -d "$HOME/.oh-my-zsh" ]; then
    export ZSH="$HOME/.oh-my-zsh"
    ZSH_THEME=""
    # Bundled plugins: git sudo z extract
    # Custom plugins (must exist under $ZSH/custom/plugins): zsh-256color zsh-completions zsh-syntax-highlighting
    plugins=(git sudo z extract zsh-256color zsh-completions zsh-syntax-highlighting zsh-history-substring-search zsh-autosuggestions zsh-interactive-cd fzf virtualenv  docker)
    source "$ZSH/oh-my-zsh.sh"
fi

# Accept just the next word of the inline suggestion.
bindkey '^F' forward-word


# ---------- Custom functions & completions ----------
# Drop a .zsh file into the functions/ or completions/ folder and it's loaded here.
for f in "$ZDOTDIR"/functions/*.zsh(.N); do
    [ -r "$f" ] && source "$f"
done
for f in "$ZDOTDIR"/completions/*.zsh(.N); do
    [ -r "$f" ] && source "$f"
done

# ---------- Prompt (starship) ----------
command -v starship >/dev/null 2>&1 && eval "$(starship init zsh)"


# ---------- Aliases ----------
aurhelper=yay                                   # change to paru if you use paru

alias c='clear'                                                        # clear terminal
alias l='eza -lh --icons=auto'                                         # long list
alias ls='eza -1 --icons=auto'                                         # short list
alias ll='eza -lha --icons=auto --sort=name --group-directories-first' # long list all
alias ld='eza -lhD --icons=auto'                                       # long list dirs
alias lt='eza --icons=auto --tree'                                     # list folder as tree
alias un='$aurhelper -Rns'                                              # uninstall package
alias up='$aurhelper -Syyuu'                                            # update system/package/aur
alias pl='$aurhelper -Qs'                                               # list installed package
alias pa='$aurhelper -Ss'                                               # list available package
alias pc='$aurhelper -Sc'                                               # remove unused cache
alias po='$aurhelper -Qtdq | $aurhelper -Rns -'                        # remove unused packages, also try > $aurhelper -Qqd | $aurhelper -Rsu --print -
alias vc='code'                                                        # gui code editor
alias fastfetch='fastfetch --logo-type kitty'

# Directory navigation shortcuts
alias ..='cd ..'
alias ...='cd ../..'
alias .3='cd ../../..'
alias .4='cd ../../../..'
alias .5='cd ../../../../..'

# Always mkdir a path (doesn't inhibit making a single dir)
# alias mkdir='mkdir -p'


# ---------- Environment ----------
export EDITOR=nvim
# export EDITOR=code
export EXPLORER=thunar

# nvm (Node version manager)
export NVM_DIR="$HOME/.nvm"
[ -f /usr/share/nvm/init-nvm.sh ] && source /usr/share/nvm/init-nvm.sh
[ -s "$NVM_DIR/bash_completion" ] && . "$NVM_DIR/bash_completion"

# awen — terminal intelligence layer. Left off on purpose: its shell
# integration wraps the prompt and fights the inline suggestions above.
# Uncomment to bring it back.
# [ -f "$HOME/.config/awen/awen.zsh" ] && source "$HOME/.config/awen/awen.zsh"


# ---------- Startup art ----------
if [[ $- == *i* ]]; then
    if command -v pokego >/dev/null; then
        pokego --no-title -r 1,3,6
    elif command -v pokemon-colorscripts >/dev/null; then
        pokemon-colorscripts --no-title -r 1,3,6
    elif command -v fastfetch >/dev/null; then
        fastfetch --logo-type kitty
    fi
fi


# ---------- Personal config (sourced last so it wins) ----------
[ -f "$ZDOTDIR/user.zsh" ] && source "$ZDOTDIR/user.zsh"

# >>> elio shell integration >>>
elio() {
    case "${1-}" in
        shell|portal|-*)
            command elio "$@"
            return $?
            ;;
    esac

    local arg tmp cwd status_code
    for arg in "$@"; do
        case "$arg" in
            --chooser-file|--chooser-file=*)
                command elio "$@"
                return $?
                ;;
        esac
    done

    tmp="$(mktemp -t "elio-cwd.XXXXXX")" || return
    command elio --cwd-file "$tmp" "$@"
    status_code=$?

    if [ -s "$tmp" ]; then
        cwd="$(cat -- "$tmp")"
        rm -f -- "$tmp"
        if [ -n "$cwd" ] && [ "$cwd" != "$PWD" ] && [ -d "$cwd" ]; then
            cd -- "$cwd" || return $?
        fi
    else
        rm -f -- "$tmp"
    fi

    return "$status_code"
}
# <<< elio shell integration <<<


export SSH_AUTH_SOCK="$HOME/.bitwarden-ssh-agent.sock"

. "$HOME/.local/share/../bin/env"

# opencode
export PATH=/home/humam/.opencode/bin:$PATH
