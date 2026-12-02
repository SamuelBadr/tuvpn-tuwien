# Design notes

## Goals

- Support TU Wien's split tunnel profile with mandatory MFA.
- Keep long-lived credentials in Keychain and out of argv/files/logs.
- Tear down cleanly when the link dies instead of lingering half-up: a
  long reconnect loop leaves TU DNS pointed at a dead tunnel, so every
  `*.tuwien.ac.at` lookup hangs.
- Use the HTTPS/CSTP data path; DTLS is disabled because it is unreliable on
  the current network path.
- Recover safely from process crashes without leaving default routes or DNS
  pointed at a dead tunnel.
- Avoid repeated unattended authentication that could lock the TU account.
- Minimize privileged and user-writable executable code.

## Architecture

A root-owned controller exposes a small command surface through the existing
scoped sudo policy. It launches a root-owned, relocated OpenConnect runtime and
a root-owned route/DNS script. The user-facing wrapper can therefore request
fixed operations but cannot substitute arbitrary executables or options.

OpenConnect makes one immediate reconnect attempt (`--reconnect-timeout=0`),
enough for server rekeys and short TCP resets. If it fails, OpenConnect exits
and its `vpnc-script` disconnect hook removes routes and DNS. No background supervisor
or desired-state file is needed: explicit `connect` and `disconnect` operations
clean up stale state at their boundaries. `connect` never retries on its own:
each attempt spends a login and a TOTP code, and a retry inside the same
30-second window would replay the code. It either ends healthy or tears down.

Concurrent operations are serialised with `lockf(1)`, whose kernel lock dies
with the process, so there is no stale-lock recovery to get wrong.

## Crash recovery ordering

A crash skips the `vpnc-script` disconnect hook. The split routes vanish with
the `utun` device; the controller removes the stale gateway host route and VPN
DNS state before a new `connect`, and during `disconnect`. The physical default
route is never modified, so general internet connectivity is never affected by
a VPN crash.

## vpnc-script

`src/vpnc-script` is a small macOS split-tunnel hook, replacing the generic
upstream script (Linux, BSDs, full tunnel, resolvconf) that only ever ran one
path here. It runs as root, so it is kept short enough to read in full.
`test/vpnc-script.sh` dry-runs it with TU's real server settings against stub
`route`/`ifconfig`/`scutil`/`netstat`.

## Security decisions

- Public CA validation is retained using macOS's CA bundle; there is no brittle
  leaf-certificate pin that would break at TU's next certificate renewal.
- `P11_KIT_NO_USER_CONFIG=1` prevents root OpenConnect from loading user-selected
  PKCS#11 modules. The copied GnuTLS still compiles in Homebrew's
  `/opt/homebrew/etc/gnutls/` policy file and CA bundle, both user-writable, so
  the controller sets `GNUTLS_SYSTEM_PRIORITY_FILE=/dev/null` and passes
  `--no-system-trust` with `--cafile=/etc/ssl/cert.pem`.
- macOS sudo passes `HOME`, `LANG`, `LC_*`, `TZ` and more through, so the
  controller first re-executes itself with an empty environment (`HOME=/var/root`,
  fixed `PATH`, `LC_ALL=C`). Root tools then never read user files such as
  `~/.digrc`, and never load message catalogs from the Homebrew tree.
- Homebrew Mach-O dependencies are copied, relocated, ad-hoc signed, and
  installed root-owned. Runtime validation rejects remaining Homebrew load
  commands. p11-kit's compiled config and module paths are redirected to
  root-owned locations that do not exist, so it loads no PKCS#11 modules.
- `install.sh` rebuilds the runtime from current Homebrew every time, so GnuTLS
  security fixes reach the root-run copy on the next install.
- PID ownership is validated by executable path and TU host before sending any
  signal, preventing stale PID reuse from killing an unrelated process.
- The TOTP seed is supplied via an inherited descriptor rather than
  `--token-secret=base32:...` in argv.
- Credentials remain inside the user's Keychain boundary and MFA is manual;
  OpenConnect owns transport recovery without unattended reauthentication.
- OpenConnect stderr is captured to a root-owned `0600` log under
  `/var/run/tuwien-vpn/`; it carries no credentials because the password and
  TOTP seed travel via stdin and an inherited descriptor.
- Keychain unavailability (e.g. login keychain locked) fails closed with an
  explicit message rather than hanging. System-resolver hangs are bounded by
  `SIGALRM`; if the resolver still fails, connect falls back to a public-DNS
  `--resolve` address.

## Deliberate non-goals

- No private/reverse-engineered Apple Passwords API.
- No always-on VPN or connection at login.
- No silent Cisco removal; Cisco's official uninstaller remains the appropriate
  rollback-aware removal mechanism.
