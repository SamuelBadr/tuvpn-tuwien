#!/bin/bash
# Dry run of src/vpnc-script with TU Wien's real server settings: route,
# ifconfig, scutil and netstat are stubs that record their arguments, so this
# runs unprivileged and changes nothing. Usage: test/vpnc-script.sh
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
mkdir "$WORK/bin"

# The script pins PATH to the system directories; put the stubs first instead.
sed "s|^PATH=.*|PATH=$WORK/bin:/usr/bin:/bin|" "$ROOT/src/vpnc-script" > "$WORK/vpnc-script"

for tool in route ifconfig scutil; do
  printf '#!/bin/sh\necho "%s $*" >> "%s/calls"\n' "$tool" "$WORK" > "$WORK/bin/$tool"
done
# scutil reads its commands from stdin; record those too.
printf '#!/bin/sh\necho "scutil" >> "%s/calls"\nsed "s/^/  /" >> "%s/calls"\n' "$WORK" "$WORK" > "$WORK/bin/scutil"
cat > "$WORK/bin/netstat" <<'EOF'
#!/bin/sh
case "$*" in
*inet6*) printf '%s\n' 'default  fe80::%utun0  UGcIg  utun0' 'default  fe80::1%en0  UGcg  en0' ;;
*)       printf '%s\n' 'default  link#28  UCSIg  utun8' 'default  192.168.1.1  UGScg  en0' ;;
esac
EOF
chmod +x "$WORK/bin/"*

export TUNDEV=utun9 VPNGATEWAY=2001:629:8010:795::4
export INTERNAL_IP4_ADDRESS=128.131.236.158 INTERNAL_IP4_DNS=128.130.4.3
export INTERNAL_IP4_NETADDR=128.131.236.0 INTERNAL_IP4_NETMASK=255.255.255.0
export INTERNAL_IP6_ADDRESS=2001:629:8011::c7 INTERNAL_IP6_NETMASK=2001:629:8011::c7/64
export CISCO_DEF_DOMAIN=tuwien.ac.at CISCO_SPLIT_DNS=tuwien.ac.at
export CISCO_SPLIT_INC=2 CISCO_SPLIT_INC_0_ADDR=193.170.72.0 CISCO_SPLIT_INC_0_MASKLEN=21
export CISCO_SPLIT_INC_1_ADDR=128.130.0.0 CISCO_SPLIT_INC_1_MASKLEN=15
export CISCO_IPV6_SPLIT_INC=1 CISCO_IPV6_SPLIT_INC_0_ADDR=2001:629:: CISCO_IPV6_SPLIT_INC_0_MASKLEN=32

failures=0
expect() {
  if grep -qxF -- "$1" "$WORK/calls"; then
    echo "ok    $1"
  else
    echo "FAIL  $1"
    failures=$((failures + 1))
  fi
}
run() { : > "$WORK/calls"; reason=$1 /bin/sh "$WORK/vpnc-script"; echo "== $1 =="; }

run connect
expect 'route -n delete -inet6 -host 2001:629:8010:795::4'
expect 'route add -inet6 -host 2001:629:8010:795::4 fe80::1%en0'
expect 'ifconfig utun9 inet 128.131.236.158 128.131.236.158 netmask 255.255.255.255 mtu 1412 up'
expect 'route add -net 128.131.236.0 -netmask 255.255.255.0 128.131.236.158'
expect 'ifconfig utun9 inet6 2001:629:8011::c7/64'
expect 'route add -net 193.170.72.0/21 128.131.236.158'
expect 'route add -net 128.130.0.0/15 128.131.236.158'
expect 'route add -inet6 -net 2001:629::/32 2001:629:8011::c7'
expect '  d.add ServerAddresses * 128.130.4.3'
expect '  d.add SupplementalMatchDomains * tuwien.ac.at '
expect '  set State:/Network/Service/utun9/DNS'

run disconnect
expect 'route -n delete -net 193.170.72.0/21'
expect 'route -n delete -net 128.130.0.0/15'
expect 'route -n delete -inet6 -net 2001:629::/32'
expect 'route -n delete -net 128.131.236.0 -netmask 255.255.255.0'
expect 'route -n delete -inet6 -host 2001:629:8010:795::4'
expect '  remove State:/Network/Service/utun9/DNS'
expect 'ifconfig utun9 down'

VPNGATEWAY=128.131.240.4 run attempt-reconnect
expect 'route -n delete -host 128.131.240.4'
expect 'route add -host 128.131.240.4 192.168.1.1'

CISCO_SPLIT_INC_0_ADDR=0.0.0.0 CISCO_SPLIT_INC_0_MASKLEN=0 run connect
if grep -q 'route add -net 0.0.0.0' "$WORK/calls"; then
  echo 'FAIL  full-tunnel route was added'
  failures=$((failures + 1))
else
  echo 'ok    full-tunnel route ignored'
fi

echo "failures: $failures"
(( failures == 0 ))
