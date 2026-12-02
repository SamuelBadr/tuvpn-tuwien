# tuvpn: TU Wien split-tunnel VPN for macOS

tuvpn replaces Cisco Secure Client with OpenConnect, talking to TU Wien's
AnyConnect-compatible server. It only sets up the split tunnel: TU traffic goes
through the VPN and everything else uses your normal connection. The repo holds
no credentials; your password and TOTP seed stay in your own macOS Keychain.

## Setup

You need Apple Silicon Homebrew with `openconnect` (`brew install openconnect`),
because every install builds tuvpn's runtime from it. The installer puts
`tuvpn` in `/usr/local/bin`, which macOS already has on your `PATH`.

```sh
git clone https://github.com/SamuelBadr/tuvpn-tuwien.git
cd tuvpn-tuwien
sudo ./install.sh
```

Store your password and TOTP seed in the login Keychain under your own TU
account. Each command prompts for the value, and `tuvpn` reads the account name
back from these items:

```sh
security add-generic-password -a you@tuwien.ac.at -s 'TUWien VPN Password' -w
security add-generic-password -a you@tuwien.ac.at -s 'TUWien VPN TOTP Seed' -w
```

Then run `tuvpn doctor` and `tuvpn connect`.

To update, run `brew upgrade openconnect`, `git pull` and `sudo ./install.sh`.
The installer rebuilds the runtime, which picks up GnuTLS security fixes, and
stops a running session, so reconnect afterwards.

## Commands

```sh
tuvpn connect      # 1_TU_getunnelt: only TU traffic is tunneled
tuvpn disconnect   # clean disconnect and DNS restoration
tuvpn status       # up, degraded, or down
tuvpn doctor       # check runtime, Keychain and server
tuvpn logs         # show current-session OpenConnect output
```

`connect` first stops any existing session and removes stale VPN routes and DNS
entries. It then either ends with a working tunnel or leaves nothing behind. It
never retries on its own, so a failure costs one login attempt; run it again.
`disconnect` does the same cleanup, so there is no separate repair command.

## How it works

`tuvpn` runs as your normal user, reads the account, password and TOTP seed from
your login Keychain, and passes them over stdin to a root-owned controller.
OpenConnect gets the password over stdin and the TOTP seed through an inherited
file descriptor, so no secret appears in config files, logs, environment
variables or process arguments. Run `tuvpn` as yourself, not through `sudo`,
because only you can read your login Keychain.

`install.sh` installs three root-owned pieces: the controller
(`/usr/local/sbin/tuwien-vpnctl`), a passwordless sudo rule for that one file,
and a copy of OpenConnect and its libraries
(`/usr/local/libexec/tuwien-openconnect/`) that `vendor_runtime.py` builds from
Homebrew. Your user can't modify anything that runs as root.

When the link dies (a Wi-Fi change, sleep, an outage), OpenConnect tries to
reconnect once. If that fails, it exits and removes the tunnel's routes and DNS
entries, and `tuvpn status` says `down`; run `tuvpn connect` again. After a
Wi-Fi switch the attempt can hang for about two minutes, with `status` saying
`degraded` in the meantime. `tuvpn connect` works right away anyway, because it
stops the stuck session first. OpenConnect carries data over HTTPS (CSTP) only;
DTLS is off because the current network path corrupts its packets.

The bundled `vpnc-script` sends lookups for the domains TU's server names
(currently `tuwien.ac.at` and `tuwien.at`) to TU's DNS servers, through a
volatile entry in macOS's `scutil` Dynamic Store. It never writes persistent DNS
settings, so a crash can't leave your Wi-Fi pointed at TU resolvers it can't
reach.

OpenConnect's output goes to `/var/run/tuwien-vpn/openconnect.log`, which only
root can read; `tuvpn logs` shows it. Each connect truncates the log, and a
failed connect prints its last 30 lines.

[DESIGN.md](DESIGN.md) explains why tuvpn is built this way.
