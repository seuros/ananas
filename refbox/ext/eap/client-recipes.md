# Workstation client recipes: wlo1 (nmcli) and eapol_test

Two independent ways to drive the refbox RADIUS server from the workstation:

1. `nmcli` on the physical `wlo1` radio, through the board's AP — this is the
   end-to-end path the FreeBSD developer is comparing against.
2. `eapol_test` talking RADIUS directly to `127.0.0.1:18120` — no radio, no
   hostapd. Use it to prove the FreeRADIUS side before blaming the air.

All paths assume the kit directory:

```sh
KIT=$HOME/Projects/ananas/refbox/ext/eap
SECRET=$(cat "$KIT/run/secret")
PEAP_PASS=$(sed -n 's/^PEAP_PASS=//p' "$KIT/run/passwords")
TTLS_PASS=$(sed -n 's/^TTLS_PASS=//p' "$KIT/run/passwords")
```

`run/pki/ca.crt` is the only certificate a client needs. Client keys are
unencrypted by design (lab); NetworkManager wants `private-key-password` only
if you later encrypt them.

---

## Preflight: eapol_test against the RADIUS server

`eapol_test` is a wpa_supplicant with a fake EAPOL state machine. Its config
file is a wpa_supplicant network block plus global identity fields. Each recipe
below writes its config to `/tmp` and runs the same command shape:

```sh
eapol_test -c /tmp/eapol-<method>.conf \
           -a 127.0.0.1 -p 18120 -s "$SECRET" \
           -t 15 -M 02:00:00:00:00:01
```

- `-a 127.0.0.1` matches the `localhost` client in `clients.conf`.
- `-p 18120` is the private auth port from `run-radiusd.sh` (the default 1812
  is the system server, which this kit does not touch).
- `-s` is `run/secret`, not a placeholder.
- `-t 15` bounds a hung TLS handshake; a healthy run finishes in ~1 s.
- `-M` fixes the Calling-Station-Id so repeated runs are comparable in the
  RADIUS log. Use a distinct MAC per method if you keep logs side by side.

Exit status 0 (and a `SUCCESS` line) means the RADIUS side is correct. Run the
server with `REFBOX_DEBUG=1` during preflight for a per-request trace.

### EAP-TLS (valid client)

```sh
cat > /tmp/eapol-tls.conf <<EOF
network={
	key_mgmt=IEEE8021X
	eap=TLS
	identity="dev-tls"
	ca_cert="$KIT/run/pki/ca.crt"
	client_cert="$KIT/run/pki/client-valid.crt"
	private_key="$KIT/run/pki/client-valid.key"
	private_key_passwd=""
	# Pin the server identity: SAN DNS radius.refbox.lab / IP 192.168.3.44.
	domain_suffix_match="radius.refbox.lab"
}
EOF
eapol_test -c /tmp/eapol-tls.conf -a 127.0.0.1 -p 18120 -s "$SECRET" -t 15
```

### EAP-TLS (revoked client, must fail)

Identical except for the certificate. A `FAILURE` is the expected result; if
this succeeds, the CRL is not being enforced (`check_crl` / `ca-crl.pem`).

```sh
sed -e 's|client-valid|client-revoked|g' /tmp/eapol-tls.conf > /tmp/eapol-tls-revoked.conf
eapol_test -c /tmp/eapol-tls-revoked.conf -a 127.0.0.1 -p 18120 -s "$SECRET" -t 15 \
	; echo "exit=$? (expect non-zero)"
```

### PEAP-MSCHAPv2

```sh
cat > /tmp/eapol-peap.conf <<EOF
network={
	key_mgmt=IEEE8021X
	eap=PEAP
	identity="peapuser"
	password="$PEAP_PASS"
	ca_cert="$KIT/run/pki/ca.crt"
	phase2="auth=MSCHAPV2"
	domain_suffix_match="radius.refbox.lab"
}
EOF
eapol_test -c /tmp/eapol-peap.conf -a 127.0.0.1 -p 18120 -s "$SECRET" -t 15
```

The board's hostapd/wpad only forwards outer EAP; the inner MSCHAPv2 exchange
happens between supplicant and FreeRADIUS inside the TLS tunnel, so this
preflight and an on-air PEAP run exercise the same credentials path.

### TTLS-PAP

```sh
cat > /tmp/eapol-ttls.conf <<EOF
network={
	key_mgmt=IEEE8021X
	eap=TTLS
	identity="ttlsuser"
	anonymous_identity="anonymous"
	password="$TTLS_PASS"
	ca_cert="$KIT/run/pki/ca.crt"
	phase2="auth=PAP"
	domain_suffix_match="radius.refbox.lab"
}
EOF
eapol_test -c /tmp/eapol-ttls.conf -a 127.0.0.1 -p 18120 -s "$SECRET" -t 15
```

`anonymous_identity` is what appears in the outer EAP-Response/Identity; the
real name travels only inside the tunnel. The RADIUS log should show both, and
the on-air capture should show only the anonymous one in cleartext.

---

## nmcli on wlo1 (through the board)

Every recipe creates a throwaway profile named `rb-eap` and deletes it after.
`wlo1` is returned to its home connection at the end; adjust `HOME_CON` if your
default profile differs. These assume the board is running the `sec=eap`
scenario from `DIRECTIVES.md` and is reachable on 192.168.3.240 for control.

```sh
IF=wlo1
HOME_CON=${HOME_CON:-NoNetwork}
SSID_2G=refbox-eap
SSID_5G=refbox-eap-5g
cleanup() {
	nmcli con down rb-eap >/dev/null 2>&1
	nmcli con delete rb-eap >/dev/null 2>&1
	nmcli con up "$HOME_CON" >/dev/null 2>&1
}
```

### EAP-TLS

```sh
nmcli con delete rb-eap >/dev/null 2>&1
nmcli con add type wifi ifname "$IF" con-name rb-eap ssid "$SSID_2G" \
	802-11-wireless-security.key-mgmt wpa-eap \
	802-1x.eap tls \
	802-1x.identity dev-tls \
	802-1x.ca-cert "$KIT/run/pki/ca.crt" \
	802-1x.client-cert "$KIT/run/pki/client-valid.crt" \
	802-1x.private-key "$KIT/run/pki/client-valid.key" \
	802-1x.domain-suffix-match radius.refbox.lab
nmcli con modify rb-eap connection.autoconnect no ipv4.never-default yes ipv6.method disabled
timeout 40 nmcli con up rb-eap ifname "$IF"
cleanup
```

`802-1x.domain-suffix-match` pins the server cert to `radius.refbox.lab`. If
your NetworkManager is older than 1.20 and rejects the property, set
`802-1x.domain-match` instead or drop it (weaker: any CA-signed cert passes).

### PEAP-MSCHAPv2

```sh
nmcli con delete rb-eap >/dev/null 2>&1
nmcli con add type wifi ifname "$IF" con-name rb-eap ssid "$SSID_2G" \
	802-11-wireless-security.key-mgmt wpa-eap \
	802-1x.eap peap \
	802-1x.phase2-auth mschapv2 \
	802-1x.identity peapuser \
	802-1x.password "$PEAP_PASS" \
	802-1x.ca-cert "$KIT/run/pki/ca.crt" \
	802-1x.domain-suffix-match radius.refbox.lab
nmcli con modify rb-eap connection.autoconnect no ipv4.never-default yes ipv6.method disabled
timeout 40 nmcli con up rb-eap ifname "$IF"
cleanup
```

### TTLS-PAP

```sh
nmcli con delete rb-eap >/dev/null 2>&1
nmcli con add type wifi ifname "$IF" con-name rb-eap ssid "$SSID_5G" \
	802-11-wireless-security.key-mgmt wpa-eap \
	802-1x.eap ttls \
	802-1x.phase2-auth pap \
	802-1x.identity ttlsuser \
	802-1x.anonymous-identity anonymous \
	802-1x.password "$TTLS_PASS" \
	802-1x.ca-cert "$KIT/run/pki/ca.crt" \
	802-1x.domain-suffix-match radius.refbox.lab
nmcli con modify rb-eap connection.autoconnect no ipv4.never-default yes ipv6.method disabled
timeout 40 nmcli con up rb-eap ifname "$IF"
cleanup
```

NetworkManager may warn that PAP is "insecure"; that is expected for
TTLS-PAP. The outer TLS tunnel protects it, but the inner method is cleartext
to the RADIUS server — which is exactly the interop edge worth capturing.

---

## What success and failure look like

| Symptom | Likely cause |
|---------|--------------|
| `eapol_test` fails immediately, no EAP | wrong port (1812 vs 18120) or `run-radiusd.sh` down |
| `Access-Reject`, log says "Unknown client" | the source IP is not 127.0.0.1/192.168.3.44; add a `client` block |
| TLS alert `unknown_ca` | client not given `run/pki/ca.crt`, or a stale copy |
| TLS alert `certificate revoked` on dev-revoked | correct; CRL is working |
| PEAP inner failure | wrong `PEAP_PASS`, or `run/passwords` regenerated without restarting RADIUS |
| TTLS-PAP inner failure | `phase2` set to MSCHAPv2 (default) instead of PAP |
| nmcli joins but no IP | expected: `ipv4.never-default` and no DHCP on a 802.1X-only VAP unless `refbox ap` also started dnsmasq (it does, per radio subnet) |

After changing `run/templates/*` or regenerating passwords/secret, restart
`run-radiusd.sh`; it re-renders on every start, but a running daemon keeps the
old values in memory.
