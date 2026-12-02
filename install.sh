#!/bin/bash
set -euo pipefail
PATH='/usr/bin:/bin:/usr/sbin:/sbin'
export PATH

if [[ ${EUID:-$(id -u)} -ne 0 ]]; then
  echo 'install.sh must run as root (try: sudo ./install.sh)' >&2
  exit 1
fi

# Derive all paths from this script's location so it is portable.
SOURCE_ROOT="$(cd "$(dirname "$0")" && pwd)"
readonly SOURCE_ROOT
readonly RUNTIME_SOURCE="$SOURCE_ROOT/build/tuwien-openconnect"
readonly RUNTIME_DEST='/usr/local/libexec/tuwien-openconnect'
readonly OLD_RUNTIME_DEST='/usr/local/libexec/tuwien-openconnect-9.21'
readonly CONTROLLER_SOURCE="$SOURCE_ROOT/src/tuwien-vpnctl"
readonly CONTROLLER_DEST='/usr/local/sbin/tuwien-vpnctl'
readonly TUVPN_SOURCE="$SOURCE_ROOT/src/tuvpn"
readonly VENDOR_RUNTIME="$SOURCE_ROOT/vendor_runtime.py"
readonly SUDOERS_FILE='/etc/sudoers.d/tuwien-vpnctl'

# --- Determine the target user (the real human, not root) -------------------
if [[ $# -ge 1 ]]; then
  TARGET_USER=$1
elif [[ -n "${SUDO_USER:-}" ]]; then
  TARGET_USER=$SUDO_USER
else
  TARGET_USER=$(stat -f '%Su' /dev/console 2>/dev/null || echo "$USER")
fi
if ! id "$TARGET_USER" >/dev/null 2>&1; then
  echo "Unknown user: $TARGET_USER" >&2
  exit 1
fi
TARGET_UID=$(id -u "$TARGET_USER")
TARGET_HOME=$(dscl . -read "/Users/$TARGET_USER" NFSHomeDirectory | sed -n 's/^NFSHomeDirectory: //p')
[[ -d "$TARGET_HOME" ]] || { echo "No home directory for $TARGET_USER" >&2; exit 1; }
readonly TARGET_USER TARGET_UID TARGET_HOME

# Older installs put the wrapper here; /usr/local/bin is on every user's PATH via /etc/paths.
readonly USER_BIN="$TARGET_HOME/.local/bin"
readonly TUVPN_DEST='/usr/local/bin/tuvpn'

echo "Installing TUvpn for user: $TARGET_USER ($TARGET_HOME)"

# --- 1. Build the vendored OpenConnect runtime ----------------------------
# Rebuilt on every install so the root-run TLS stack picks up Homebrew's
# security fixes (brew upgrade openconnect gnutls first). Built as the target
# user, who owns Homebrew; install.sh copies the result root-owned.
echo 'Building the OpenConnect runtime from Homebrew...'
/usr/bin/sudo -u "$TARGET_USER" /usr/bin/python3 "$VENDOR_RUNTIME"

[[ -x "$RUNTIME_SOURCE/bin/openconnect" ]] || { echo 'vendored OpenConnect runtime is missing' >&2; exit 1; }
[[ -x "$RUNTIME_SOURCE/scripts/vpnc-script" ]] || { echo 'vendored vpnc-script is missing' >&2; exit 1; }
[[ -x "$CONTROLLER_SOURCE" ]] || { echo 'controller source is missing' >&2; exit 1; }

/bin/bash -n "$CONTROLLER_SOURCE"

# --- 2. Stop a running session ---------------------------------------------
# Replacing a running, signed binary in place can crash it, and a session left
# running from the old runtime path would be invisible to the new controller.
if [[ -x "$CONTROLLER_DEST" && "$("$CONTROLLER_DEST" status 2>/dev/null || true)" != down ]]; then
  echo 'Stopping the running VPN session; reconnect afterwards with: tuvpn connect'
  "$CONTROLLER_DEST" disconnect
fi

# --- 3. Install the root-owned OpenConnect runtime -------------------------
/bin/rm -rf "$RUNTIME_DEST" "$OLD_RUNTIME_DEST"
/usr/bin/install -d -o root -g wheel -m 755 /usr/local/libexec /usr/local/sbin /usr/local/bin
/usr/bin/install -d -o root -g wheel -m 755 "$RUNTIME_DEST"
/usr/bin/ditto --noqtn "$RUNTIME_SOURCE" "$RUNTIME_DEST"
/usr/sbin/chown -R root:wheel "$RUNTIME_DEST"
/usr/bin/find "$RUNTIME_DEST" -type d -exec /bin/chmod 755 {} +
/usr/bin/find "$RUNTIME_DEST" -type f -exec /bin/chmod 644 {} +
/bin/chmod 755 "$RUNTIME_DEST/bin/openconnect" "$RUNTIME_DEST/scripts/vpnc-script"

# Refuse an installation that still links executable code from user-owned Homebrew.
if /usr/bin/find "$RUNTIME_DEST/bin" "$RUNTIME_DEST/lib" -type f -print0 \
  | /usr/bin/xargs -0 -n1 /usr/bin/otool -L \
  | /usr/bin/grep -q '/opt/homebrew/'; then
  echo 'installed runtime still contains Homebrew load commands' >&2
  exit 1
fi
"$RUNTIME_DEST/bin/openconnect" --version

# --- 4. Install the root-owned controller ---------------------------------
/usr/bin/install -o root -g wheel -m 755 "$CONTROLLER_SOURCE" "$CONTROLLER_DEST"
/bin/bash -n "$CONTROLLER_DEST"

# --- 5. Create the sudoers NOPASSWD entry ---------------------------------
# Check before moving into place: a broken file in sudoers.d breaks all of
# sudo, and sudo ignores file names containing a dot.
echo "$TARGET_USER ALL=(root) NOPASSWD: $CONTROLLER_DEST" > "$SUDOERS_FILE.tmp"
/usr/sbin/chown root:wheel "$SUDOERS_FILE.tmp"
/bin/chmod 0440 "$SUDOERS_FILE.tmp"
visudo -cf "$SUDOERS_FILE.tmp" || { rm -f "$SUDOERS_FILE.tmp"; echo 'sudoers syntax check failed' >&2; exit 1; }
/bin/mv -f "$SUDOERS_FILE.tmp" "$SUDOERS_FILE"

# --- 6. Install the user-facing wrapper -----------------------------------
/usr/bin/install -o root -g wheel -m 755 "$TUVPN_SOURCE" "$TUVPN_DEST"

# Remove files from older installations. No background supervisor is needed:
# OpenConnect handles transport reconnects; the controller cleans stale state
# before connect and during disconnect.
/bin/launchctl bootout "gui/$TARGET_UID/at.tuwien.vpn-watchdog" 2>/dev/null || true
/bin/rm -f "$USER_BIN/tuvpn" "$USER_BIN/tuwien-vpn-watchdog" \
  "$TARGET_HOME/Library/LaunchAgents/at.tuwien.vpn-watchdog.plist" \
  "$TARGET_HOME/Library/Logs/tuwien-vpn-watchdog.log" \
  /var/run/tuwien-vpn.desired-state /var/run/tuwien-vpn-watchdog.state \
  /var/run/tuwien-vpn.dns-snapshot

echo
echo 'TUvpn installed successfully.'
echo 'Next: tuvpn doctor (it prints the Keychain commands if items are missing), then tuvpn connect'
