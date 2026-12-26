#!/usr/bin/env bash
# net_down cuts the way to the stand-in host and net_up gives it back, in a
# network namespace of its own with the address set up as root.sh does.
set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd)
[[ ${1:-} == inside ]] || exec unshare -Urn bash "$here/net_test.sh" inside

# shellcheck source=lib.sh
. "$here/lib.sh"
sudo() { "$@"; } # root in the namespace
ip link set lo up
ip link add "$UPSTREAM_IF" type dummy || exit 1
ip addr add 93.184.216.34/32 dev "$UPSTREAM_IF"
ip link set "$UPSTREAM_IF" up

failed=0
bad() { echo "net_test: $*"; failed=1; }
reached() { timeout 3 bash -c 'exec 3<>/dev/tcp/93.184.216.34/4443' 2>/dev/null; }
# The stand-in host, bound to the address as "trial upstream" is.
python3 -I -c '
import socket
s = socket.socket()
s.bind(("93.184.216.34", 4443))
s.listen(16)
while True:
    s.accept()[0].close()
' &
host=$!
sleep 0.5

reached || bad "not reachable to begin with"
net_down
! reached || bad "still reachable after net_down"
net_up
reached || bad "not reachable after net_up"
net_up || bad "net_up twice is an error"
kill "$host"

((failed)) || echo "net_test: ok"
exit "$failed"
