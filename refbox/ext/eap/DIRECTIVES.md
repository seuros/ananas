# EAP/802.1X refbox directives

`refbox` implements `sec=eap` (verified 2026-12-12: PEAP-MSCHAPv2, TTLS-PAP and EAP-TLS
pass, a wrong password and a revoked certificate are rejected, with PMF optional, both
against the board's built-in EAP server and against FreeRADIUS on the workstation).

## Scenario directive

```
ap <radio> <ssid> <chan> sec=eap radius=internal|<ip>:<port> [radius_secret=<s>] [pmf=0|opt|1]
```

- `radius=internal` (default): hostapd's built-in EAP server. Push the PKI and user file to
  the board first with `deploy-internal.sh` (they live in RAM; redo it after every reboot).
- `radius=<ip>:<port> radius_secret=<s>`: external RADIUS, e.g. `run-radiusd.sh` on the
  workstation. The `:port` is required (there is no default; this lab's private port is 18120).
- `pmf=` maps to `ieee80211w` (`opt` = 1, `1` = 2); EAP rows default to no PMF unless set.

Concrete example for this lab (workstation 192.168.3.44, secret from `run/secret`):

```
name eap-2g
country SG
ap wmac refbox-eap 6 sec=eap radius=192.168.3.44:18120 radius_secret=<run/secret> pmf=opt
mon pcie 36
capture mon-pcie 192.168.3.44:9999 0
```

`eap-matrix.sh` runs the whole PEAP/TTLS/TLS/wrong-password matrix through `wlo1`
(`EXTERNAL=1` targets FreeRADIUS). Operational notes: restart `run-radiusd.sh` if it has
run for hours (a stale daemon once stopped answering), and use snaplen 0 on `capture` for
EAP-TLS (certificate frames exceed the default 256 bytes).

## Pointing hostapd at the private RADIUS ports

`run-radiusd.sh` listens on UDP 18120 (auth) and 18121 (acct) so it never
collides with a system FreeRADIUS on 1812/1813 and needs no root. In hostapd
terms that is:

```
auth_server_addr=192.168.3.44
auth_server_port=18120
auth_server_shared_secret=<run/secret>
```

Accounting on 18121 is optional (`acct_server_addr/port/secret`); leaving it
out is a valid capture scenario and keeps the on-air frames to EAPOL only.

## Verifying the RADIUS side first

Before involving the board, run the `eapol_test` preflight in
`client-recipes.md` against 127.0.0.1:18120. A working EAP-TLS / PEAP / TTLS
there means any later failure is on-air, not in FreeRADIUS.

## Wireshark, workstation capture

`run-radiusd.sh` speaks plain RADIUS/UDP (no RadSec), so the workstation-side
view is EAP inside RADIUS:

```
radius || eap || eapol
```

The board's monitor VAP gives the 802.11 view (`wlan.fc.type_subtype == 0x0b`
for Authentication, EAPOL-Key for the 4-way handshake, EAP for the 802.1X
exchange).
