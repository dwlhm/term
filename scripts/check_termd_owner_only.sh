#!/bin/sh
# check_termd_owner_only.sh <termctl>: law D1 (Term core Spec v0, tab termd)
# — a core serves only its own uid. Needs root (make linux-check runs it in
# its container): root starts a core in a sandbox session dir, opens the dir
# and socket to everyone, so the filesystem lets any uid connect and only
# the listener's peer-uid check is left; then a client as nobody must be cut
# off at once, while one as root stays connected (the control).
ctl=$1
if [ "$(id -u)" -ne 0 ]; then
	echo "D1: needs root (a second uid to connect from); run make linux-check"
	exit 2
fi
dir=$(mktemp -d /tmp/td1.XXXXXX) || exit 1
export TERM_SESSION_DIR="$dir"
id=""
cleanup() {
	[ -n "$id" ] && "$ctl" kill "$id" >/dev/null 2>&1
	rm -rf "$dir" # the mktemp dir above
}
trap cleanup EXIT
id=$("$ctl" new -- /bin/sleep 30) || { echo "D1: cannot start a session"; exit 1; }
chmod 0777 "$dir" "$dir/core.sock" || exit 1

# probe <uid>: connect to core.sock as uid and say what the core did:
# open (still connected after 1 s, waiting for a HELLO), closed (cut off),
# or refused:<errno> (connect itself failed).
probe() {
	python3 - "$dir/core.sock" "$1" <<'EOF'
import os, socket, sys
path, uid = sys.argv[1], int(sys.argv[2])
if uid != 0:
    os.setgid(uid); os.setuid(uid)
s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
try:
    s.connect(path)
except OSError as e:
    print("refused:%s" % e.strerror); sys.exit()
s.settimeout(1.0)
try:
    print("closed" if s.recv(1) == b"" else "open")
except socket.timeout:
    print("open")
except OSError:
    print("closed")
EOF
}

fail=0
root=$(probe 0)
nobody=$(probe 65534)
if [ "$root" = open ]; then echo "D1 ok   the owner stays connected"; else echo "D1 FAIL the owner: $root, want open"; fail=1; fi
case $nobody in
closed) echo "D1 ok   another uid is cut off at once" ;;
refused:*) echo "D1 FAIL setup: the filesystem refused nobody ($nobody), so the listener was never asked"; fail=1 ;;
*) echo "D1 FAIL another uid: $nobody, want closed"; fail=1 ;;
esac
exit $fail
