#!/bin/bash
# Author: Chenguang WAN
# Created: 2026-10-02
#
# One-time rootless install of snx-rs, the client in NSCC's "Check Point VPN
# Access on Linux with snx-rs" guide (docs/ASPIRE2B-VPN-LINUX-v1.0.pdf), into
# ./opt. Run vpn.sh afterwards.
#
# snx-rs needs glibc >= 2.34, newer than this host's, so a Rocky 9 glibc is
# unpacked next to it and used as its program loader.
set -euo pipefail

ROOT=$(cd "$(dirname "$0")" && pwd)
OPT=$ROOT/opt
SERVER=${SERVER:-vpn2.nscc.sg}
SNXRS_VERSION=${SNXRS_VERSION:-v6.7.1}

mkdir -p "$OPT"/{dl,snx-rs,glibc}
cd "$OPT/dl"

echo "== snx-rs $SNXRS_VERSION"
f=snx-rs-$SNXRS_VERSION-linux-x86_64.tar.xz
curl -fsSL -o "$f" "https://github.com/ancwrd1/snx-rs/releases/download/$SNXRS_VERSION/$f"
tar xJf "$f" --strip-components=1 -C "$OPT/snx-rs"

echo "== glibc 2.34 for snx-rs (Rocky 9 RPM, unpacked)"
rm -f glibc-2.*.rpm
dnf download -q --releasever=9 --arch=x86_64 --nogpgcheck --repo=rocky9 \
    --repofrompath=rocky9,https://dl.rockylinux.org/pub/rocky/9/BaseOS/x86_64/os/ glibc
mkdir -p "$ROOT/logs"
tmp=$(mktemp -d "$ROOT/logs/setup.XXXX")
(cd "$tmp" && rpm2cpio "$OPT"/dl/glibc-2.*.rpm | cpio -idm --quiet)
cp "$tmp"/usr/lib64/{ld-linux-x86-64.so.2,libc.so.6,libm.so.6,libpthread.so.0,libdl.so.2} "$OPT/glibc/"
rm -rf "$tmp"

echo "== slirp4netns (EL8 RPMs, unpacked; not installed on every node)"
rm -f slirp4netns-*.rpm libslirp-*.rpm
dnf download -q --arch=x86_64 slirp4netns libslirp
mkdir -p "$OPT/slirp4netns"
tmp=$(mktemp -d "$ROOT/logs/setup.XXXX")
(cd "$tmp" && for r in "$OPT"/dl/{libslirp,slirp4netns}-*.rpm; do rpm2cpio "$r" | cpio -idm --quiet; done)
cp "$tmp"/usr/bin/slirp4netns "$tmp"/usr/lib64/libslirp.so.0* "$OPT/slirp4netns/"
rm -rf "$tmp"

echo "== GlobalSign intermediate CA (the gateway does not send it)"
curl --noproxy '*' -fsSL -o gsrsaovsslca2018.crt \
    http://secure.globalsign.com/cacert/gsrsaovsslca2018.crt
openssl x509 -inform DER -in gsrsaovsslca2018.crt -out "$OPT/gs2018.pem"

echo "== check: login options offered by $SERVER"
env -u http_proxy -u https_proxy -u HTTP_PROXY -u HTTPS_PROXY \
    "$OPT/glibc/ld-linux-x86-64.so.2" --library-path "$OPT/glibc" \
    "$OPT/snx-rs/snx-rs" -m info -s "$SERVER" -k "$OPT/gs2018.pem"

echo "Done. Connect with: $ROOT/vpn.sh"
