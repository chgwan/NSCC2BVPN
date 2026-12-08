#!/bin/bash
# Author: Chenguang WAN
# Created: 2026-10-02
#
# Rootless NSCC VPN: snx-rs to vpn2.nscc.sg (CISCO_DUO_LDAP, IPsec over TCPT,
# split routes), as in docs/ASPIRE2B-VPN-LINUX-v1.0.pdf but with IPsec instead
# of its SSL tunnel (TUNNEL_TYPE=ssl for that), and inside a
# user+net+mount+pid namespace instead of with sudo. slirp4netns gives the
# namespace internet access; the tunnel exists only inside it, so programs
# reach NSCC only when run through this script. Run setup.sh once first.
#
#   ./vpn.sh up          connect in the background (one Duo push), then return
#   ./vpn.sh             open a shell that uses the VPN
#   ./vpn.sh CMD ...     run CMD through the VPN, e.g. ./vpn.sh ssh u@aspire2b.nscc.sg
#   ./vpn.sh nc HOST PORT  pipe to HOST:PORT through the VPN (ssh ProxyCommand)
#   ./vpn.sh status      show whether the background VPN is up
#   ./vpn.sh down        disconnect the background VPN
#
# While a background VPN is up, the shell and CMD forms (from any terminal)
# join it. Otherwise they connect just for that shell/CMD and disconnect after.
#
# The username and password come from USERNAME/PASSWORD in ./.env when it
# exists, otherwise they are prompted for. Approve the Duo push on your phone.
set -euo pipefail

ROOT=$(cd "$(dirname "$0")" && pwd)
# This script by absolute path, for re-running itself: entering the
# namespace (nsenter -m) moves to its root, where a relative $0 is gone
SELF=$ROOT/$(basename "$0")
OPT=$ROOT/opt
SERVER=${SERVER:-vpn2.nscc.sg}
# ipsec (IPsec over TCPT) or ssl
TUNNEL_TYPE=${TUNNEL_TYPE:-ipsec}
# Kept from the environment when re-run inside the namespace, where id -u is 0
HOST_UID=${HOST_UID:-$(id -u)} HOST_GID=${HOST_GID:-$(id -g)}
# Points at the RUN dir of the background VPN while it is up. Named per host,
# since the home (and so ./logs) is shared between nodes and the namespace's
# pid only means something on the node that started it.
STATE=$ROOT/logs/state.$(hostname -s)
export OPT SERVER HOST_UID HOST_GID STATE

inner() {
    # Running as namespace root here. Private copies of the /etc files that
    # change in here live in RUN/etc and are bind-mounted over the originals
    # (bind mounts, unlike overlayfs, work from the NFS home).
    mkdir -p "$RUN/etc/ssh_config.d"
    # resolv.conf, for snx-rs to rewrite with the NSCC resolvers. It starts
    # with the host resolvers (via slirp NAT; slirp's own forwarder SERVFAILs
    # here).
    cat /etc/resolv.conf > "$RUN/etc/resolv.conf"
    mount --bind "$RUN/etc/resolv.conf" /etc/resolv.conf
    # ssh rejects Include'd config files not owned by root or the user, and
    # root-owned files show up as nobody in here; the copies are the user's
    if [ -d /etc/ssh/ssh_config.d ]; then
        cp /etc/ssh/ssh_config.d/*.conf "$RUN/etc/ssh_config.d/" 2>/dev/null || true
        mount --bind "$RUN/etc/ssh_config.d" /etc/ssh/ssh_config.d
    fi
    local cp_conf=/etc/crypto-policies/back-ends/openssh.config
    if [ -e "$cp_conf" ]; then
        cat "$cp_conf" > "$RUN/etc/openssh.config"
        mount --bind "$RUN/etc/openssh.config" "$cp_conf"
    fi
    # Hides the host's D-Bus/systemd-resolved sockets, so snx-rs edits the
    # private resolv.conf instead of the host's DNS
    mount -t tmpfs tmpfs /run
    mount -t proc proc /proc
    ip link set lo up

    unset_proxies
    "$OPT/glibc/ld-linux-x86-64.so.2" --library-path "$OPT/glibc" \
        "$OPT/snx-rs/snx-rs" -m standalone -c "$RUN/snx-rs.conf" \
        >"$RUN/snx-rs.log" 2>&1 &
    local snx=$!
    # As pid 1 of the namespace, this shell only gets signals it traps;
    # "vpn.sh down" sends TERM
    trap 'kill "$snx" 2>/dev/null' TERM
    echo "Logging in to $SERVER; approve the Duo push on your phone..."
    # snx-rs brings up snx-tun, adds the NSCC routes and rewrites resolv.conf,
    # then logs "Tunnel connected" (SSL and IPsec alike; only SSL adds a
    # policy rule for table 18000)
    for _ in $(seq 180); do
        tunnel_up && break
        if ! kill -0 "$snx" 2>/dev/null; then
            echo "snx-rs exited before the tunnel came up:" >&2
            cat "$RUN/snx-rs.log" >&2
            exit 1
        fi
        sleep 1
    done
    if ! tunnel_up; then
        echo "Timed out waiting for the tunnel:" >&2
        cat "$RUN/snx-rs.log" >&2
        exit 1
    fi
    sleep 1
    # snx-rs has read its config; the password need not stay on disk
    rm -f "$RUN/snx-rs.conf"
    ip -brief addr show dev snx-tun
    echo "NSCC routes: $(ip route show table all dev snx-tun \
        | awk '$1 !~ /^(local|broadcast|multicast|fe80)/ {print $1}' | sort -u | xargs)"

    if [ "${1:-}" = __daemon ]; then
        touch "$RUN/connected"
        local t0=$(date +%s)
        wait "$snx" || true
        # One line per background session for the "does it stay alive?"
        # analysis: when it connected/dropped, how long it lasted, why it
        # ended, and the gateway's session lifetime in seconds (the last only
        # shows up when connected with LOG_LEVEL=trace; NA otherwise).
        local t1 reason lifetime
        t1=$(date +%s)
        reason=$(sed 's/\x1b\[[0-9;]*m//g' "$RUN/snx-rs.log" \
            | grep -oE 'Keepalive failed|receiver is gone|Tunnel disconnected|Error: .*' \
            | tail -1 || true)
        lifetime=$(grep -aoE 'authentication: [0-9]+' "$RUN/snx-rs.log" \
            | head -1 | awk '{print $2}' || true)
        printf '%s connect=%s disconnect=%s uptime=%ds lifetime=%s reason=%s\n' \
            "$(hostname -s)" "$(date -d "@$t0" +%FT%T)" "$(date -d "@$t1" +%FT%T)" \
            "$((t1 - t0))" "${lifetime:-NA}" "${reason:-unknown}" \
            >>"$ROOT/logs/sessions.log"
    elif [ $# -gt 0 ]; then
        as_user "$@" || true
    else
        echo
        echo "Connected. Only this shell (and what it starts) uses the VPN, e.g."
        echo "  ssh <username>@aspire2b.nscc.sg"
        echo "Exit the shell to disconnect. snx-rs log: $RUN/snx-rs.log"
        as_user env PS1='(nscc-vpn) \u@\h:\w\$ ' bash --norc -i || true
    fi
    kill "$snx" 2>/dev/null || true
    wait "$snx" 2>/dev/null || true
}

tunnel_up() {
    grep -q 'Tunnel connected' "$RUN/snx-rs.log" 2>/dev/null
}

# A proxy on the host's 127.0.0.1 is unreachable from the namespace, and VPN
# traffic must not go through it anyway
unset_proxies() {
    unset http_proxy https_proxy ftp_proxy all_proxy no_proxy \
        HTTP_PROXY HTTPS_PROXY FTP_PROXY ALL_PROXY NO_PROXY
}

# Runs "$@" as the real user rather than namespace root, in a nested user
# namespace mapping the real uid/gid back, so ssh and friends use the real
# home (~/.ssh) and see the user's files as their own
as_user() {
    (
        local me=$BASHPID
        {
            while [ "$(readlink "/proc/$me/ns/user")" = "$(readlink /proc/$$/ns/user)" ]; do
                sleep 0.02
            done
            echo "$HOST_UID 0 1" >"/proc/$me/uid_map"
            echo "$HOST_GID 0 1" >"/proc/$me/gid_map"
        } &
        exec unshare --user bash -c \
            'while [ "$(id -u)" != "$HOST_UID" ]; do sleep 0.02; done; exec "$@"' _ "$@"
    )
}

# Prints the pid (host view) of the background VPN namespace if it is up
bg_nspid() {
    local run pid
    run=$(cat "$STATE" 2>/dev/null) || return 1
    pid=$(cat "$run/nspid" 2>/dev/null) || return 1
    [ -e "$run/connected" ] && kill -0 "$pid" 2>/dev/null || return 1
    echo "$pid"
}

# Runs "$@" (or an interactive shell) in the background VPN's namespace
join() {
    local pid
    pid=$(bg_nspid)
    unset_proxies
    if [ $# -eq 0 ]; then
        set -- env PS1='(nscc-vpn) \u@\h:\w\$ ' bash --norc -i
    fi
    # --wd: keep the caller's directory, which entering the mount namespace
    # would otherwise reset to /
    exec nsenter -t "$pid" -U -m -n -p --preserve-credentials --wd="$PWD" \
        "$SELF" __as_user "$@"
}

# The SSL tunnel logs in but drops after minutes, or passes no traffic (see
# the README), so IPsec over TCPT is the default; TUNNEL_TYPE=ssl
# brings the old tunnel back
tunnel_conf() {
    if [ "$TUNNEL_TYPE" = ssl ]; then
        echo tunnel-type=ssl
    else
        printf '%s\n' tunnel-type=ipsec transport-type=tcpt use-internal-gateway-ip=true
    fi
}

read_credentials() {
    user= pass=
    if [ -f "$ROOT/.env" ]; then
        # Parsed rather than sourced, so the password may contain shell syntax
        user=$(sed -n 's/^USERNAME="\{0,1\}\([^"]*\)"\{0,1\}$/\1/p' "$ROOT/.env")
        pass=$(sed -n 's/^PASSWORD="\{0,1\}\([^"]*\)"\{0,1\}$/\1/p' "$ROOT/.env")
    fi
    [ -n "$user" ] || read -rp "NSCC username: " user
    [ -n "$pass" ] || { read -rsp "NSCC password: " pass; echo; }

    # Read by snx-rs inside the namespace; RUN is mode 700 and the file is
    # removed once the tunnel is up (or on exit)
    (
        umask 077
        cat >"$RUN/snx-rs.conf" <<EOF
server-name=$SERVER
login-type=vpn_DUO_LDAP
$(tunnel_conf)
user-name=$user
password=$(printf %s "$pass" | base64 -w0)
ca-cert=$OPT/gs2018.pem
keychain=false
default-route=false
log-level=${LOG_LEVEL:-info}
EOF
    )
    unset pass
}

# RUN: logs, run state and private /etc files, under ./logs
new_run() {
    mkdir -p "$ROOT/logs"
    RUN=$(mktemp -d "$ROOT/logs/$(date +%Y%m%d-%H%M%S).XXXX")
    export RUN
}

cleanup() {
    if [ -n "${SLIRP:-}" ]; then
        kill "$SLIRP" 2>/dev/null || true
        wait "$SLIRP" 2>/dev/null || true
    fi
    [ "$(cat "$STATE" 2>/dev/null)" = "$RUN" ] && rm -f "$STATE"
    # Keep the logs; drop the password, run-state files and /etc copies
    rm -rf "$RUN"/{snx-rs.conf,nspid,ready,connected,slirp.ready,etc}
}

# Starts the namespace and slirp4netns, runs inner with "$@", and cleans up
# once it ends. RUN must hold snx-rs.conf.
launch() {
    trap cleanup EXIT
    # <&0: without job control a background job's stdin defaults to
    # /dev/null, which would end the shell (and ssh sessions) at once
    unshare --user --map-root-user --net --mount --pid --fork --kill-child \
        bash -c 'while [ ! -e "$RUN/ready" ]; do sleep 0.1; done; exec "$@"' \
        _ "$SELF" __inner "$@" <&0 &
    local unshare_pid=$!

    # The forked child (pid 1 in the namespace) is the target for slirp4netns
    local nspid=
    for _ in $(seq 100); do
        nspid=$(cat "/proc/$unshare_pid/task/$unshare_pid/children" 2>/dev/null | awk '{print $1}')
        [ -n "$nspid" ] && break
        sleep 0.1
    done
    [ -n "$nspid" ] || { echo "namespace did not start" >&2; exit 1; }
    echo "$nspid" >"$RUN/nspid"

    # The host's slirp4netns, else the copy setup.sh unpacks (some nodes lack it)
    local slirp=slirp4netns
    command -v slirp4netns >/dev/null || slirp="env LD_LIBRARY_PATH=$OPT/slirp4netns $OPT/slirp4netns/slirp4netns"
    # A /24 away from 10.0.0.0/8, which NSCC routes through the tunnel
    $slirp --configure --mtu=65520 --cidr=192.168.250.0/24 --ready-fd=3 \
        "$nspid" tap0 3>"$RUN/slirp.ready" >"$RUN/slirp.log" 2>&1 &
    SLIRP=$!
    for _ in $(seq 100); do
        [ -s "$RUN/slirp.ready" ] && break
        sleep 0.1
    done
    [ -s "$RUN/slirp.ready" ] || { echo "slirp4netns failed:" >&2; cat "$RUN/slirp.log" >&2; exit 1; }
    touch "$RUN/ready"

    wait "$unshare_pid"
}

up() {
    if bg_nspid >/dev/null; then
        echo "The VPN is already up."
        return
    fi
    new_run
    read_credentials
    echo "$RUN" >"$STATE"
    # setsid: the VPN outlives this terminal
    setsid "$SELF" __launch __daemon </dev/null >"$RUN/vpn.log" 2>&1 &
    local launcher=$!
    trap 'down >/dev/null; exit 130' INT
    echo "Logging in to $SERVER; approve the Duo push on your phone..."
    for _ in $(seq 200); do
        [ -e "$RUN/connected" ] && break
        if ! kill -0 "$launcher" 2>/dev/null; then
            echo "The VPN failed to start:" >&2
            cat "$RUN/vpn.log" >&2 2>/dev/null
            exit 1
        fi
        sleep 1
    done
    if [ ! -e "$RUN/connected" ]; then
        echo "Timed out waiting for the tunnel:" >&2
        cat "$RUN/vpn.log" >&2
        down >/dev/null
        exit 1
    fi
    grep -E '^(snx-tun|NSCC routes)' "$RUN/vpn.log"
    echo "Connected in the background. From any terminal:"
    echo "  $0 ssh <username>@aspire2b.nscc.sg"
    echo "  $0            (a shell that uses the VPN)"
    echo "  $0 down       (disconnect)"
}

down() {
    local run pid
    run=$(cat "$STATE" 2>/dev/null) || { echo "The VPN is not up."; return; }
    pid=$(cat "$run/nspid" 2>/dev/null) || true
    if [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null; then
        kill -TERM "$pid"
        for _ in $(seq 50); do
            kill -0 "$pid" 2>/dev/null || break
            sleep 0.2
        done
        kill -KILL "$pid" 2>/dev/null || true
    fi
    # The launcher removes STATE once the namespace is gone
    for _ in $(seq 25); do
        [ -e "$STATE" ] || break
        sleep 0.2
    done
    if [ -e "$STATE" ]; then
        # Left behind by a launcher that died
        rm -rf "$STATE" "$run/snx-rs.conf" "$run/etc"
    fi
    echo "Disconnected."
}

status() {
    local pid
    if pid=$(bg_nspid); then
        echo "The VPN is up."
        nsenter -t "$pid" -U -n --preserve-credentials ip -brief addr show dev snx-tun
    else
        echo "The VPN is not up."
        return 1
    fi
}

case "${1:-}" in
    __inner) shift; RUN=${RUN:?}; inner "$@"; exit ;;
    __launch) shift; launch "$@"; exit ;;
    __as_user) shift; as_user "$@"; exit ;;
esac

[ -x "$OPT/snx-rs/snx-rs" ] || { echo "Run $ROOT/setup.sh first" >&2; exit 1; }

case "${1:-}" in
    up) up; exit ;;
    down) down; exit ;;
    status) status; exit ;;
    nc)
        [ $# -eq 3 ] || { echo "usage: $0 nc HOST PORT" >&2; exit 2; }
        pid=$(bg_nspid) || { echo "The VPN is not up; run: $0 up" >&2; exit 1; }
        # -p: "down" then ends this pipe (and an ssh ControlMaster using it)
        exec nsenter -t "$pid" -U -m -n -p --preserve-credentials ncat "$2" "$3"
        ;;
esac

if bg_nspid >/dev/null; then
    join "$@"
fi

# No background VPN: connect for this shell/CMD only
new_run
read_credentials
launch "$@"
