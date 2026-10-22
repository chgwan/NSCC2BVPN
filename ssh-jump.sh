#!/bin/bash
# Author: Chenguang WAN
# Created: 2026-10-22
#
# ssh ProxyCommand for logging in to NSCC from another machine (e.g. your
# laptop) through the machine running this repository: when the VPN here is
# down (first login, or after the gateway ends the session), brings it up
# with "vpn.sh up" (one Duo push), then pipes to HOST:PORT through the VPN
# like "vpn.sh nc". When the VPN is already up, it is just "vpn.sh nc".
#
# In ~/.ssh/config on the other machine, with "workstation" being how you
# ssh to the machine running this repository:
#
#   Host aspire2b
#       HostName aspire2b.nscc.sg
#       User <username>
#       ProxyCommand ssh workstation /path/to/NSCC2BVPN/ssh-jump.sh %h %p
#
# The credentials must be in ./.env, since there is no terminal to prompt on.
set -euo pipefail

ROOT=$(cd "$(dirname "$0")" && pwd)

[ $# -eq 2 ] || { echo "usage: $(basename "$0") HOST PORT" >&2; exit 2; }
host=$1 port=$2

mkdir -p "$ROOT/logs"
# stdin/stdout are the ssh stream: all other output goes to stderr (shown by
# the ssh client), and nothing else may read stdin
{
    # Parallel logins wait for the one bringing the VPN up instead of each
    # sending their own Duo push. 9>&-: the VPN daemon started below must not
    # inherit the lock, or it stays held while the VPN is up and every later
    # login blocks here
    flock 9
    if ! "$ROOT/vpn.sh" status >/dev/null 2>&1; then
        grep -q "^USERNAME=." "$ROOT/.env" 2>/dev/null && grep -q "^PASSWORD=." "$ROOT/.env" ||
            { echo "The VPN is down and $ROOT/.env lacks USERNAME/PASSWORD" >&2; exit 1; }
        "$ROOT/vpn.sh" up </dev/null >&2 9>&-
    fi
} 9>"$ROOT/logs/ssh-jump.lock.$(hostname -s)"

exec "$ROOT/vpn.sh" nc "$host" "$port"
