#!/bin/bash
# Workstation side: unattended 802.1X matrix against refbox's INTERNAL EAP server using wlo1.
# Needs: ext/eap/deploy-internal.sh already run, board reachable over the wired LAN. wlo1 is always put back.
BOARD=${BOARD:-192.168.3.240}; IF=${IF:-wlo1}; HOME_CON=${HOME_CON:-NoNetwork}
here=$(cd "$(dirname "$0")" && pwd); pki=$here/run/pki; u=$here/run/internal-users
# EXTERNAL=1: board's hostapd -> FreeRADIUS on the workstation (run-radiusd.sh); default: board's internal EAP server
if [ "${EXTERNAL:-0}" = 1 ]; then
	RADIUS=${RADIUS:-192.168.3.44:18120}; rsec=$(cat "$here/run/secret")
	peap=$(sed -n 's/^PEAP_PASS=//p' "$here/run/passwords"); ttls=$(sed -n 's/^TTLS_PASS=//p' "$here/run/passwords")
	peapid=peapuser; ttlsid=ttlsuser; apline="radius=$RADIUS radius_secret=$rsec"
else
	peap=$(awk '$1=="dev-peap"{print $2}' "$u"); ttls=$(awk '$1=="dev-ttls"{print $2}' "$u")
	peapid=dev-peap; ttlsid=dev-ttls; apline="radius=internal"
fi
# the board's host key changes every boot (RAM rootfs)
sb() { ssh -o ConnectTimeout=8 -o BatchMode=yes -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR root@$BOARD "$@"; }
revert() { nmcli con delete rb-eap >/dev/null 2>&1; nmcli con up "$HOME_CON" >/dev/null 2>&1; }
trap revert EXIT
# SEC=eap (WPA2-Enterprise, PMF from $PMF) | eap3 (WPA3-Enterprise) | eap192 (WPA3-Enterprise 192-bit, EAP-TLS only)
SEC=${SEC:-eap}; km=wpa-eap; [ "$SEC" = eap192 ] && km=wpa-eap-suite-b-192
printf 'name eap-test\ncountry SG\nap wmac refbox-eap 6 sec=%s %s pmf=%s\n' "$SEC" "$apline" "${PMF:-opt}" | sb 'cat > /root/scn.eap; refbox apply /root/scn.eap' | tail -1
try() { # label, nmcli 802-1x args...
	local label=$1; shift
	nmcli con delete rb-eap >/dev/null 2>&1
	nmcli con add type wifi ifname $IF con-name rb-eap ssid refbox-eap wifi-sec.key-mgmt $km "$@" 802-1x.ca-cert "$pki/ca.crt" connection.autoconnect no ipv4.never-default yes ipv6.method disabled >/dev/null
	if timeout 45 nmcli con up rb-eap ifname $IF >/dev/null 2>&1; then
		echo "$label: OK ip=$(ip -4 -o addr show $IF | awk '{print $4}') $(BOARD=10.20.0.1 sb 'iw dev ap-wmac station dump | grep -E "MFP|authorized" | tr -s "\t " " " | tr "\n" ";"; hostapd_cli -i ap-wmac all_sta | grep -E "^(AKMSuiteSelector|dot11RSNAStatsSelectedPairwiseCipher)=" | tr "\n" ";"')"
	else echo "$label: FAILED ($(sb 'logread | grep -E "ap-wmac.*(EAP|eap|RADIUS|authent)" | tail -2 | cut -c1-140' | tr "\n" "|"))"; fi
	nmcli con down rb-eap >/dev/null 2>&1
}
if [ "$SEC" = eap192 ]; then
	try EAP-TLS 802-1x.eap tls 802-1x.identity dev-tls 802-1x.client-cert "$pki/client-valid.crt" 802-1x.private-key "$pki/client-valid.key" 802-1x.private-key-password-flags 4
	exit
fi
try PEAP-MSCHAPv2 802-1x.eap peap 802-1x.phase2-auth mschapv2 802-1x.identity $peapid 802-1x.password "$peap"
try TTLS-PAP      802-1x.eap ttls 802-1x.phase2-auth pap 802-1x.identity $ttlsid 802-1x.password "$ttls"
try EAP-TLS       802-1x.eap tls 802-1x.identity dev-tls 802-1x.client-cert "$pki/client-valid.crt" 802-1x.private-key "$pki/client-valid.key" 802-1x.private-key-password-flags 4
try PEAP-badpass  802-1x.eap peap 802-1x.phase2-auth mschapv2 802-1x.identity $peapid 802-1x.password wrong-password
