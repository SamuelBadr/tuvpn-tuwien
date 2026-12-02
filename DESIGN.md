# Design notes

## Goals

- Support TU Wien's split-tunnel profile, which requires MFA.
- Keep long-lived credentials in the Keychain, out of process arguments, files
  and logs.
- Shut down when the link dies. A long reconnect loop keeps TU's DNS entry
  pointed at a dead tunnel, and every `*.tuwien.ac.at` lookup hangs.
- Carry data over HTTPS (CSTP). DTLS is disabled because it is unreliable on the
  current network path.
- Survive an OpenConnect crash without leaving routes or DNS pointed at a dead
  tunnel.
- Never authenticate repeatedly without the user asking, which could lock the
  TU account.
- Run as little code as root as possible, and never code the user can modify.

## Architecture

The `tuvpn` wrapper calls a root-owned controller through a sudo rule that
allows only that one file. The controller accepts a fixed set of commands and
launches a root-owned, relocated OpenConnect runtime with a root-owned route and
DNS script, so the wrapper can't substitute other programs or options.

OpenConnect makes one immediate reconnect attempt (`--reconnect-timeout=0`),
which covers server rekeys and short TCP resets. If it fails, OpenConnect exits
and the `vpnc-script` disconnect hook removes the routes and the DNS entry.
After a Wi-Fi switch this attempt can hang for about two minutes before it
fails, probably because its first TCP handshake goes out before the new network
is up and its IPv4 fallback address lies inside TU's own split route
`128.130.0.0/15`.

Nothing runs in the background. `connect` starts with the same cleanup that
`disconnect` does, so stale state from an earlier session is gone before a new
one starts. `connect` never retries on its own: each attempt uses a login and a
TOTP code, and a retry inside the same 30-second window would replay the code.
It either ends with a working tunnel or tears everything down.

`lockf(1)` serialises concurrent operations. The kernel drops its lock when the
process exits, so a stale lock can't exist.

## Crash recovery

A crash skips the `vpnc-script` disconnect hook. The split routes disappear with
the `utun` device, and the controller removes the stale gateway host route and
VPN DNS entry before the next `connect` and during `disconnect`. tuvpn never
changes the physical default route, so a VPN crash can't cut general internet
access.

## vpnc-script

`src/vpnc-script` is a short hook for macOS split tunnels. The generic upstream
script it replaced also handles Linux, the BSDs, full tunnels and resolvconf,
but only ever ran one path here. The hook runs as root, so it is kept short
enough to read in full. `test/vpnc-script.sh` dry-runs it with TU's real server
settings against stub `route`, `ifconfig`, `scutil` and `netstat` commands.

## Security decisions

- OpenConnect checks the server certificate against macOS's public CA bundle.
  A pinned leaf certificate would break at TU's next certificate renewal.
- `P11_KIT_NO_USER_CONFIG=1` stops root OpenConnect from loading PKCS#11 modules
  the user chooses. The copied GnuTLS still has Homebrew's
  `/opt/homebrew/etc/gnutls/` policy file and CA bundle compiled in, and both
  are user-writable, so the controller sets `GNUTLS_SYSTEM_PRIORITY_FILE=/dev/null`
  and passes `--no-system-trust` with `--cafile=/etc/ssl/cert.pem`.
- macOS sudo passes `HOME`, `LANG`, `LC_*`, `TZ` and more through, so the
  controller first re-executes itself with an empty environment
  (`HOME=/var/root`, a fixed `PATH`, `LC_ALL=C`). Root tools then never read
  user files such as `~/.digrc` or load message catalogs from the Homebrew tree.
- The build copies Homebrew's Mach-O dependencies, relocates and ad-hoc signs
  them, and the installer puts them in place root-owned. Both reject a runtime
  that still has a Homebrew load command. p11-kit's compiled config and module
  paths point at root-owned locations that don't exist, so it loads no PKCS#11
  modules.
- `install.sh` rebuilds the runtime from current Homebrew every time, so GnuTLS
  security fixes reach the root-run copy on the next install.
- Before sending a signal, the controller checks that the PID belongs to
  OpenConnect at the expected path with TU's host on its command line, so a
  reused PID can't get an unrelated process killed.
- The password travels over stdin and the TOTP seed through an inherited file
  descriptor, never as `--token-secret=base32:...` in the process arguments.
  OpenConnect's stderr therefore holds no credentials; it goes to a root-owned
  `0600` log under `/var/run/tuwien-vpn/`.
- Credentials stay in the user's Keychain, and only an explicit `tuvpn connect`
  logs in. OpenConnect's reconnect reuses the session cookie.
- If the Keychain is unavailable (for example, locked), `connect` stops with a
  message instead of hanging. `SIGALRM` cuts off a hung system resolver; if the
  resolver still fails, `connect` passes OpenConnect an address from public DNS
  with `--resolve`.

## Non-goals

- No private or reverse-engineered Apple Passwords API.
- No always-on VPN and no connection at login.
- No silent removal of Cisco Secure Client. Cisco's official uninstaller is the
  way to remove it, since it can roll back its own changes.
