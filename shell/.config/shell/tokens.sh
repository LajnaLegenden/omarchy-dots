# Tokens from 1Password, one unlock per login session.
#
# All tokens live as fields of ONE 1Password item (default: "dotfiles-secrets"
# in the personal account). Each field whose label is an UPPER_CASE env var name
# (e.g. GITHUB_TOKEN) is exported. The first interactive shell after login asks
# 1Password once (desktop app / system auth); the result is cached in
# $XDG_RUNTIME_DIR, which is RAM-only, mode 0700 and wiped at logout/reboot,
# so every later shell just sources the cache with no prompt.
#
#   secrets            load (prompts only if not cached yet)
#   secrets refresh    re-fetch after changing the item in 1Password
#   secrets lock       forget the cache and unset the vars in this shell
#   secrets list       show which variable names are loaded (never values)
#
# Overrides (set before this file is sourced, e.g. in env.sh):
#   DOTFILES_SECRETS_ITEM, DOTFILES_SECRETS_ACCOUNT, DOTFILES_SECRETS_AUTOLOAD=0,
#   DOTFILES_SECRETS_TIMEOUT (seconds to wait for the 1Password unlock, default 30)

: "${DOTFILES_SECRETS_ITEM:=dotfiles-secrets}"
: "${DOTFILES_SECRETS_ACCOUNT:=my.1password.com}"
: "${DOTFILES_SECRETS_AUTOLOAD:=1}"
: "${DOTFILES_SECRETS_TIMEOUT:=30}"

_secrets_cache() {
  printf '%s/dotfiles-secrets.env' "${XDG_RUNTIME_DIR:-/run/user/$(id -u)}"
}

_secrets_fetch() {
  command -v op >/dev/null || { echo "secrets: 1Password CLI (op) not installed" >&2; return 1; }
  local cache tmp json n
  cache=$(_secrets_cache)
  # Several shells starting at once (e.g. terminals restored at login) would each
  # ask 1Password: take a lock, and if another shell filled the cache meanwhile, use it.
  exec {_secrets_lock}>"${cache}.lock" && flock -w "$((DOTFILES_SECRETS_TIMEOUT + 5))" "$_secrets_lock"
  if [ "${1:-}" != force ] && [ -s "$cache" ]; then
    exec {_secrets_lock}>&-; return 0
  fi
  tmp=$(umask 077 && mktemp "${cache}.XXXXXX") || { exec {_secrets_lock}>&-; return 1; }
  # The 1Password dialog itself can't carry a custom message, so say here what it is for.
  printf '\e[1;33m1Password:\e[0m unlocking item "%s" (%s) to load shell tokens, asked once per login (~/.config/shell/tokens.sh)\n' \
    "$DOTFILES_SECRETS_ITEM" "$DOTFILES_SECRETS_ACCOUNT" >&2
  # Only fields labelled like env vars become exports; values are shell-quoted by jq.
  # Time-limited so a locked or unresponsive 1Password fails instead of hanging the shell.
  # The header line keeps the cache non-empty even when the item has no such fields,
  # otherwise every new shell would prompt again.
  if json=$(timeout "$DOTFILES_SECRETS_TIMEOUT" op item get "$DOTFILES_SECRETS_ITEM" \
              --account "$DOTFILES_SECRETS_ACCOUNT" --reveal --format json 2>/dev/null) &&
     { echo "# dotfiles-secrets cache, $(date -Is)"
       printf '%s' "$json" | jq -r '.fields[]
            | select((.label // "") | test("^[A-Z_][A-Z0-9_]*$"))
            | select((.value // "") != "")
            | "export \(.label)=\(.value | @sh)"'; } >"$tmp" 2>/dev/null; then
    mv -f "$tmp" "$cache"
    n=$(grep -c '^export ' "$cache")
    [ "$n" -gt 0 ] || echo "secrets: '$DOTFILES_SECRETS_ITEM' has no fields labelled like env vars (e.g. GITHUB_TOKEN); nothing exported" >&2
  else
    rm -f "$tmp"
    echo "secrets: couldn't read '$DOTFILES_SECRETS_ITEM' from 1Password ($DOTFILES_SECRETS_ACCOUNT): locked, not found, or no answer within ${DOTFILES_SECRETS_TIMEOUT}s; run 'secrets' to retry" >&2
    exec {_secrets_lock}>&-; return 1
  fi
  exec {_secrets_lock}>&-
}

secrets() {
  local cache
  cache=$(_secrets_cache)
  case "${1:-load}" in
    load)
      [ -s "$cache" ] || _secrets_fetch || return 1
      source "$cache"
      ;;
    refresh)
      _secrets_fetch force && source "$cache"
      ;;
    lock)
      if [ -f "$cache" ]; then
        unset $(sed -nE 's/^export ([A-Z_][A-Z0-9_]*)=.*/\1/p' "$cache")
        rm -f "$cache" "$cache.lock"
      fi
      ;;
    list)
      [ -f "$cache" ] && sed -nE 's/^export ([A-Z_][A-Z0-9_]*)=.*/\1/p' "$cache"
      ;;
    *)
      echo "usage: secrets [load|refresh|lock|list]" >&2
      return 1
      ;;
  esac
}

# Already unlocked this session: load silently (also for non-interactive shells,
# so scripts and agents launched from a terminal get the tokens).
if [ -s "$(_secrets_cache)" ]; then
  source "$(_secrets_cache)"
# Not yet: only a real interactive terminal may trigger the 1Password prompt,
# never a background/non-interactive shell, and never over SSH (the unlock
# prompt appears on this machine's screen, so a remote login just hangs).
# Run `secrets` by hand in an SSH session if you need the tokens there.
elif [ "$DOTFILES_SECRETS_AUTOLOAD" = 1 ] && [[ $- == *i* ]] && [ -t 0 ] \
     && [ -z "${SSH_CONNECTION:-}${SSH_TTY:-}" ]; then
  secrets load || true
fi
