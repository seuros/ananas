#!/bin/bash
# Workstation side: make the lab PKI (gen-certs.sh) and push what hostapd's INTERNAL EAP server needs to the
# board (RAM only, /etc/refbox/eap; lost at reboot and never baked into the image).
# Users: dev-peap (PEAP/MSCHAPv2), dev-ttls (TTLS/PAP), any client with a cert signed by the lab CA (EAP-TLS).
# Passwords are generated once and kept in run/internal-users (mode 600); they are printed by `--show`.
set -eu
here=$(cd "$(dirname "$0")" && pwd); BOARD=${BOARD:-192.168.3.240}
sh "$here/gen-certs.sh" >/dev/null
u=$here/run/internal-users
if [ ! -s "$u" ]; then
	umask 077
	printf 'dev-peap %s\ndev-ttls %s\n' "$(openssl rand -hex 8)" "$(openssl rand -hex 8)" > "$u"
fi
[ "${1:-}" = --show ] && { cat "$u"; exit 0; }
peap=$(awk '$1=="dev-peap"{print $2}' "$u"); ttls=$(awk '$1=="dev-ttls"{print $2}' "$u")
ssh -o BatchMode=yes root@"$BOARD" 'mkdir -p /etc/refbox/eap && chmod 700 /etc/refbox/eap'
{
	echo '* PEAP,TTLS,TLS'
	echo "\"dev-peap\" MSCHAPV2 \"$peap\" [2]"
	echo "\"dev-ttls\" TTLS-PAP \"$ttls\" [2]"
} | ssh root@"$BOARD" 'cat > /etc/refbox/eap/hostapd.eap_user'
for f in ca.crt server.crt server.key; do ssh root@"$BOARD" "cat > /etc/refbox/eap/$f" < "$here/run/pki/$f"; done
ssh root@"$BOARD" 'chmod 600 /etc/refbox/eap/*; ls -l /etc/refbox/eap'
