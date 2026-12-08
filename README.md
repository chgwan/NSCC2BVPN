# NSCC2BVPN

Connect to the NSCC VPN (`vpn2.nscc.sg`) and ssh to ASPIRE2B from a Linux
machine where you **don't need to have sudo**

- no root access or admin help is needed (once the requirements below are met)
- only programs you start through `vpn.sh` use the VPN; the rest of the
  machine and other users are unaffected

**Tip: use a stable server as a relay.** If the VPN keeps dropping on your
laptop, run it on a Linux server with a stable network connection instead,
e.g. an internal workstation at NTU. The VPN then stays up on the server, and
you ssh to NSCC through it from your laptop with
[`ssh-jump.sh`](#ssh-jumpsh-log-in-from-your-laptop): no VPN client on the
laptop, and no reconnecting when your Wi-Fi changes or the laptop sleeps.

## Contents

- [NSCC2BVPN](#nscc2bvpn)
  - [Contents](#contents)
  - [Requirements](#requirements)
  - [Quick start](#quick-start)
  - [Saving your credentials](#saving-your-credentials)
  - [Everyday use](#everyday-use)
    - [`vpn.sh`: the VPN](#vpnsh-the-vpn)
    - [`aspire2b.sh`: ssh to ASPIRE2B](#aspire2bsh-ssh-to-aspire2b)
    - [Plain `ssh`, `scp` and `rsync`](#plain-ssh-scp-and-rsync)
    - [`ssh-jump.sh`: log in from your laptop](#ssh-jumpsh-log-in-from-your-laptop)
  - [Troubleshooting](#troubleshooting)
  - [How it works](#how-it-works)
  - [Reference](#reference)
    - [Files](#files)
    - [Downloaded by `setup.sh` into `./opt`](#downloaded-by-setupsh-into-opt)
    - [System packages](#system-packages)
  - [License](#license)

## Requirements

Tested on Rocky Linux 8.10. `setup.sh` uses `dnf` and `rpm`, so it needs an
EL8-family distribution (Rocky, Alma, RHEL 8).

| Requirement | Check with | Expected |
|---|---|---|
| User namespaces enabled | `cat /proc/sys/user/max_user_namespaces` | a number > 0 |
| TUN device usable | `ls -l /dev/net/tun` | `crw-rw-rw-` |
| System packages installed | see [System packages](#system-packages) | all installed |
| Internet access | `curl -sI https://vpn2.nscc.sg` | any HTTP response |

If any check fails, ask your system admin; it cannot be fixed without root.

## Quick start

```bash
git clone https://github.com/chgwan/NSCC2BVPN.git && cd NSCC2BVPN
./setup.sh          # one time: downloads the VPN client into ./opt
./vpn.sh up         # enter username and password, approve the Duo push
./aspire2b.sh <username>    # ssh to aspire2b.nscc.sg
./vpn.sh down       # disconnect when done
```

The VPN stays up in the background after `./vpn.sh up`, so you can log out,
open more terminals, and run `./aspire2b.sh` again without another Duo push.

## Saving your credentials

To skip typing your username and password, copy the template and fill it in:

```bash
cp env.example .env
chmod 600 .env      # readable by you only
```

```bash
USERNAME="<your_nscc2b_username>"
PASSWORD="<your_nscc2b_password>"
```

With `.env` in place:

- `./vpn.sh up` logs in without prompting (you still approve the Duo push)
- `./aspire2b.sh` needs no username, and answers the ssh password prompt for
  you; if that fails, ssh asks as usual

Notes:

- The password may contain any character except a double quote (`"`).
- `.env` is gitignored. Never commit it; only `env.example` belongs in git.

## Everyday use

### `vpn.sh`: the VPN

| Command | What it does |
|---|---|
| `./vpn.sh up` | Connect in the background (one Duo push) |
| `./vpn.sh status` | Show whether the VPN is up |
| `./vpn.sh down` | Disconnect |
| `./vpn.sh` | Open a shell whose programs use the VPN |
| `./vpn.sh CMD ...` | Run one command through the VPN |
| `./vpn.sh nc HOST PORT` | Pipe to HOST:PORT through the VPN (for ssh `ProxyCommand`) |

If the VPN is not up, `./vpn.sh` and `./vpn.sh CMD` connect just for that
shell or command, and disconnect when it ends.

### `aspire2b.sh`: ssh to ASPIRE2B

| Command | What it does |
|---|---|
| `./aspire2b.sh [USER]` | Log in to `aspire2b.nscc.sg` |
| `./aspire2b.sh USER HOST` | Log in to another NSCC host |
| `./aspire2b.sh [USER] [HOST] -- CMD ...` | Run CMD on the host and return |

`USER` can be left out when `.env` has `USERNAME`. The script starts the VPN
first if it is down. All logins to the same host share one connection, so
the ssh password is asked only once while the VPN stays up.

### Plain `ssh`, `scp` and `rsync`

To use the normal tools (for example to copy files), add this to
`~/.ssh/config`, replacing the user and the path:

```
Host aspire2b
    HostName aspire2b.nscc.sg
    User <username>
    ProxyCommand /path/to/NSCC2BVPN/vpn.sh nc %h %p
```

Then, while the VPN is up:

```bash
ssh aspire2b
scp results.tar.gz aspire2b:~/
rsync -av data/ aspire2b:~/data/
```

### `ssh-jump.sh`: log in from your laptop

> **Note:** keep your phone at hand. If the VPN on the workstation is down,
> logging in from your laptop starts it, and you must approve the Duo push
> before the login goes through.

To ssh to NSCC from another machine (your laptop, say) through the machine
running this repository, without logging in to it first, use `ssh-jump.sh`
as the `ProxyCommand` in the **laptop's** `~/.ssh/config`. Replace
`workstation` with how you ssh to the machine running this repository:

```
Host aspire2b
    HostName aspire2b.nscc.sg
    User <username>
    ProxyCommand ssh workstation /path/to/NSCC2BVPN/ssh-jump.sh %h %p
```

Then `ssh aspire2b`, `scp` and `rsync` work directly from the laptop:

- If the VPN is down, the first login brings it up (approve the Duo push),
  then connects. If the VPN is up, it just connects.
- Several logins at once share one Duo push.
- It needs `USERNAME` and `PASSWORD` in `.env` on the workstation (see
  [Saving your credentials](#saving-your-credentials)), since there is no
  terminal there to type them in. The ssh password for ASPIRE2B is still
  asked on the laptop as usual.

## Troubleshooting

| Symptom | What to do |
|---|---|
| `Run ./setup.sh first` | Run `./setup.sh` |
| `The VPN is not up` | Run `./vpn.sh up` |
| Login worked before but ssh now hangs or fails | The gateway ends sessions after a while; run `./vpn.sh down` then `./vpn.sh up` |
| No Duo push arrives | Check your username and password; see the snx-rs log below |
| `.env lacks USERNAME/PASSWORD` (from `ssh-jump.sh`) | Fill in `.env` on the workstation |
| `setup.sh` fails at `dnf download` | `dnf-plugins-core` is missing; see [System packages](#system-packages) |
| `namespace did not start` or `slirp4netns failed` | A [requirement](#requirements) is not met |

Logs are kept under `./logs`, one directory per connection (`snx-rs.log`,
`vpn.log`). For more detail, connect with
`LOG_LEVEL=debug ./vpn.sh up` (or `trace`).

## How it works

`vpn.sh` creates a user, network, mount and PID namespace with `unshare`, in
which it acts as root without being root on the host. Inside:

1. `slirp4netns` gives the namespace internet access through the host.
2. `snx-rs` logs in to `vpn2.nscc.sg` (username, password, Duo) and creates
   the `snx-tun` tunnel with routes to NSCC's networks. The tunnel is IPsec
   over TCPT, since after NSCC's maintenance on 2026-12-07 vpn2's SSL
   tunnel drops after minutes or passes no traffic;
   `TUNNEL_TYPE=ssl ./vpn.sh up` brings back the SSL tunnel.
3. Programs started through `vpn.sh` (or joined with `nsenter`) see the
   tunnel; programs outside the namespace do not.

snx-rs needs a newer glibc than EL8 has, so `setup.sh` unpacks one from
Rocky 9 next to it, used only by snx-rs.

## Reference

### Files

| File | Purpose |
|---|---|
| `setup.sh` | One-time download of snx-rs and its dependencies into `./opt` |
| `vpn.sh` | Bring the VPN up or down, or run a shell or command through it |
| `aspire2b.sh` | ssh to ASPIRE2B or another NSCC host through the VPN |
| `ssh-jump.sh` | ssh `ProxyCommand` for logging in from another machine through this one |
| `env.example` | Template for `.env` (your credentials) |
| `LICENSE` | MIT license |

### Downloaded by `setup.sh` into `./opt`

| Component | Source | Why |
|---|---|---|
| snx-rs v6.7.1 | GitHub release `ancwrd1/snx-rs` | The VPN client; 6.7 adds `use-internal-gateway-ip`, which IPsec on vpn2 needs |
| glibc 2.34 | Rocky 9 BaseOS RPM | snx-rs needs glibc >= 2.34 (with `libpthread` and `libdl`); EL8 has 2.28 |
| slirp4netns 1.2.3 + libslirp 4.4.0 | EL8 RPMs | Internet access for the namespace; the host's copy is used when installed |
| GlobalSign RSA OV SSL CA 2018 | `secure.globalsign.com` | Intermediate certificate the gateway does not send |

### System packages

Check that all are installed:

```bash
rpm -q bash util-linux hostname iproute nmap-ncat openssh-clients coreutils sed gawk \
    grep libseccomp curl dnf-plugins-core rpm cpio tar xz openssl
```

Missing ones need an admin (`sudo dnf install <package>`). The most often
missing on a minimal install are `nmap-ncat` and `dnf-plugins-core`.

| Package | Provides | Used by | Tested version |
|---|---|---|---|
| bash | `bash` | all | 4.4.20-6.el8_10 |
| util-linux | `unshare`, `nsenter`, `setsid`, `mount`, `flock` | `vpn.sh`, `aspire2b.sh`, `ssh-jump.sh` | 2.32.1-48.el8_10 |
| hostname | `hostname` | `vpn.sh` | 3.20-6.el8 |
| iproute | `ip` | `vpn.sh` | 6.2.0-6.el8_10 |
| nmap-ncat | `ncat` | `vpn.sh` | 7.92-1.el8 |
| openssh-clients | `ssh` | `aspire2b.sh` | 8.0p1-33.el8_10 |
| coreutils | `base64`, `mktemp`, `seq`, `readlink` | all | 8.30-21.el8_10 |
| sed, gawk, grep | `sed`, `awk`, `grep` | all | 4.5-5.el8, 4.2.1-4.el8, 3.1-6.el8 |
| libseccomp | `libseccomp.so.2` | slirp4netns | 2.5.2-1.el8 |
| curl | `curl` | `setup.sh` | 7.61.1-34.el8_10.13 |
| dnf-plugins-core | `dnf download` | `setup.sh` | 4.0.21-25.el8 |
| rpm, cpio | `rpm2cpio`, `cpio` | `setup.sh` | 4.14.3-32.el8_10, 2.12-11.el8 |
| tar, xz | `tar` with xz | `setup.sh` | 1.30-13.el8_10, 5.2.4-4.el8_6 |
| openssl | `openssl` | `setup.sh` | 1.1.1k-17.el8_10 |

Also tested with glibc 2.28-251.el8_10.40 and kernel 4.18.0-553.58.1.el8_10.

## License

[MIT](LICENSE), Copyright (c) 2026 Chenguang WAN.

This covers the scripts in this repository only. The software `setup.sh`
downloads keeps its own license, e.g. snx-rs is
[AGPL-3.0](https://github.com/ancwrd1/snx-rs).
