#!/bin/bash
# Author: Chenguang WAN
# Created: 2026-10-02
#
# ssh to ASPIRE2B (or another NSCC host) through vpn.sh's background VPN,
# starting the VPN first if it is down. Logins share one connection
# (ControlMaster): the password is asked once, and later logins reuse the
# connection while it and the VPN stay up.
#
#   ./aspire2b.sh [USER] [HOST]              log in (HOST: aspire2b.nscc.sg)
#   ./aspire2b.sh [USER] [HOST] -- CMD ...   run CMD on HOST
#
# USER defaults to USERNAME in ./.env (needed to give HOST without USER).
# With PASSWORD in ./.env, the shared connection logs in with it instead of
# prompting; if that fails, ssh prompts as usual.
set -euo pipefail

# Called by ssh as SSH_ASKPASS: answers password prompts only, so host key
# and other prompts fail instead of being sent the password
if [ -n "${ASPIRE2B_ASKPASS:-}" ]; then
    case "${1:-}" in
        *[Pp]assword*) printf '%s\n' "$ASPIRE2B_PASSWORD"; exit 0 ;;
        *) exit 1 ;;
    esac
fi

ROOT=$(cd "$(dirname "$0")" && pwd)

usage() {
    echo "usage: $(basename "$0") [USER] [HOST] [-- CMD ...]  (USER: USERNAME in .env, HOST: aspire2b.nscc.sg)" >&2
    exit 2
}

env_user= env_pass=
if [ -f "$ROOT/.env" ]; then
    # Parsed rather than sourced, as in vpn.sh
    env_user=$(sed -n 's/^USERNAME="\{0,1\}\([^"]*\)"\{0,1\}$/\1/p' "$ROOT/.env")
    env_pass=$(sed -n 's/^PASSWORD="\{0,1\}\([^"]*\)"\{0,1\}$/\1/p' "$ROOT/.env")
fi

case "${1:-}" in -h|--help) usage ;; esac
if [ $# -gt 0 ] && [ "$1" != -- ]; then
    user=$1
    shift
else
    user=$env_user
fi
[ -n "$user" ] || usage
host=aspire2b.nscc.sg
if [ $# -gt 0 ] && [ "$1" != -- ]; then
    host=$1
    shift
fi
if [ $# -gt 0 ]; then
    [ "$1" = -- ] || usage
    shift
fi

opts=(-l "$user"
    -o ProxyCommand="$ROOT/vpn.sh nc %h %p"
    -o ControlMaster=auto
    -o ControlPath="$HOME/.ssh/cm-%r@%h:%p"
    -o ControlPersist=yes)

"$ROOT/vpn.sh" status >/dev/null || "$ROOT/vpn.sh" up

if [ -n "$env_pass" ] && ! ssh "${opts[@]}" -O check "$host" 2>/dev/null; then
    # OpenSSH 8.0 uses SSH_ASKPASS only without a terminal (hence setsid) and
    # with DISPLAY set. Only the shared connection is started this way; the
    # login below reuses it with the real terminal.
    ASPIRE2B_ASKPASS=1 ASPIRE2B_PASSWORD=$env_pass SSH_ASKPASS="$ROOT/$(basename "$0")" \
        DISPLAY=${DISPLAY:-none} setsid -w ssh "${opts[@]}" -o NumberOfPasswordPrompts=1 \
        -fN "$host" </dev/null ||
        echo "Login with the .env password failed; falling back to the prompt" >&2
fi
unset env_pass

exec ssh "${opts[@]}" "$host" "$@"
