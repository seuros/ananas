# FreeBSD WiFi interop checklist against the refbox TETRA

This maps each reference-peer scenario to what a FreeBSD net80211/driver
developer should observe and verify. It is written against the lab as built:
Hak5 TETRA (AR9344/ath9k, `wmac` 2.4 GHz 2x2, `pcie` AR9580 5 GHz, 2 chains populated = 2x2, MCS 0-15),
OpenWrt userland, hostapd `wpad-mbedtls`, country `SG`, board at
192.168.3.240 wired. FreeBSD side is the unit under test; the board is the
reference.

Board side verified on hardware (2026-12-12): PSK/SAE/mixed/OWE/EAP (internal and
FreeRADIUS), PMF optional/required, HT20/HT40, STA (psk/sae/4addr), IBSS vs an Intel
card, and the monitor capture path. **Not yet run: any FreeBSD client row, mesh, and the
roam/DFS/power-save rows.** Every Wireshark field name below was checked against
tshark 5.0.0 (`tshark -G fields`); a different version can rename a field. Re-check on yours:

```sh
tshark -G fields | grep -i 'wlan.rsn.capabilities\|wlan.fixed.auth'
```

## Ground rules for reading the tables

- **Scenario** is a `refbox apply` line. `sec=` values `psk|sae|mixed|owe|open|eap`
  all exist in `refbox` (`eap` is described in `refbox/ext/eap/DIRECTIVES.md`). Every
  `ap` line needs `psk=refbox-test-psk` for the PSK/SAE/mixed modes; rows below that
  show only `sec=psk` abbreviate it. Width: add `ht=40+` (HT40; 5 GHz ch 36 works, the
  2.4 GHz AP falls back to 20 MHz when it hears neighbouring networks).
- **Filter** is a Wireshark display filter for the monitor capture. `refbox
  capture` defaults to snaplen 256, which truncates EAP-TLS certificate
  frames; use `capture mon-<radio> <host:port> 0` for EAP rows.
- **Expected on-air** is what the standard requires, not what a particular
  driver happens to emit. A FreeBSD client that deviates is the finding.
- FreeBSD capability statements that depend on the tree (SAE, OWE, 11ax,
  mesh maturity) say **verify on your tree** on purpose. Do not treat this
  document as a feature matrix.

Notation used below for MAC subtypes: `wlan.fc.type_subtype` packs type in the
high nibble, so management Association Request is `0x00`, Beacon `0x08`,
Authentication `0x0b`, Deauthentication `0x0c`; control Block Ack Request
`0x18`, Block Ack `0x19`, PS-Poll `0x1a`, RTS `0x1b`, ACK `0x1d`; data `0x20`,
QoS Data `0x28`.

---

## 1. Association and authentication basics

The client must complete open authentication, association, and (where
configured) the 4-way handshake, with the state machine moving only forward.
Watch for retries and duplicate associations, which usually mean a stuck
net80211 state or a driver dropping the first Auth/Assoc Response.

| Check | refbox scenario | Wireshark filter | Expected on-air |
|---|---|---|---|
| Beacon content is complete | `ap wmac refbox-2g 6 sec=psk pmf=opt` | `wlan.fc.type_subtype == 0x08 && wlan.fixed.beacon` | Beacon every ~102.4 TU; SSID, supported rates, RSN IE, HT Capabilities/Operation, WMM element all present. FreeBSD must parse RSN+HT before associating. |
| Passive and active scan | `ap wmac refbox-2g 6 sec=psk` | `wlan.fc.type_subtype == 0x08 \|\| wlan.fc.type_subtype == 0x04 \|\| wlan.fc.type_subtype == 0x05` | Client probes each channel and/or listens; Probe Response carries the same IEs as the Beacon. A client that only ever scans passively shows no Probe Request. |
| Open authentication | same | `wlan.fc.type_subtype == 0x0b && wlan.fixed.auth.alg == 0` | Auth Request (seq 1) -> Auth Response (seq 2, status 0), open system, no challenge. |
| Association | same | `wlan.fc.type_subtype == 0x00 \|\| wlan.fc.type_subtype == 0x01` | Assoc Request -> Assoc Response status 0, AID assigned. Check the Request's RSN IE matches the AP's AKM/pairwise suites. |
| 4-way handshake | same | `eapol.type == 3` | M1(AP)->M2(STA)->M3(AP)->M4(STA). `wlan_rsna_eapol.keydes.key_info.key_ack` set on M1/M3, `...key_info.key_mic` on M2/M3/M4, `...key_info.install` on M3. A missing M4 or repeated M1 is the classic PMF/GTK-mismatch signature. |
| Data is protected | same | `wlan.fc.type == 2 && wlan.fc.protected == 1` | All data after the handshake has the Protected bit; no cleartext IP. |
| No spurious retransmission at join | same | `wlan.fc.retry == 1 && wlan.fc.type_subtype == 0x0b` | Ideally zero Retry Auth frames; a burst means the driver missed the first response window. |

## 2. Security modes: WPA2-PSK, SAE, OWE, EAP

Each mode has a distinct authentication exchange before the 4-way handshake.
The AKM suite in the RSN IE is the ground truth for which one is in play:
PSK = 2, PSK-SHA256 = 6, SAE = 8, FT-SAE = 9, EAP = 1, OWE = 18.

| Check | refbox scenario | Wireshark filter | Expected on-air |
|---|---|---|---|
| WPA2-PSK selected | `ap wmac refbox-2g 6 psk=refbox-test-psk sec=psk` | `wlan.rsn.akms.type == 2` | RSN IE with AKM PSK, pairwise CCMP (`wlan.rsn.pcs.type == 4`). Authentication is open (alg 0); the PSK only enters the 4-way PMK. |
| PSK with SHA256 AKM | `... sec=psk pmf=1` | `wlan.rsn.akms.type == 6` | AP advertises WPA-PSK-SHA256 alongside PSK; client picks one and the 4-way proceeds identically. Both sides must agree on the AKM or M1/M2 MIC fails. |
| SAE (WPA3-Personal) | `ap wmac refbox-2g 6 psk=refbox-test-psk sec=sae` | `wlan.fixed.auth.alg == 3` | SAE Commit (seq 1) / SAE Confirm (seq 2) in Authentication frames, then Assoc. No PSK 4-way shortcut: the PMK comes from the SAE exchange. **Verify SAE support on your FreeBSD tree.** |
| SAE transition mode | `... sec=mixed pmf=opt` | `wlan.rsn.akms.type == 2 \|\| wlan.rsn.akms.type == 8` | One BSS advertising both PSK and SAE. A client joining with PSK must not be forced into SAE; check which AKM the Assoc Request echoes. |
| OWE (opportunistic) | `ap wmac refbox-2g 6 sec=owe` | `wlan.rsn.akms.type == 18` | Open authentication followed by a Diffie-Hellman exchange (OWE DH Parameter element) and an encrypted 4-way; there is no passphrase. PMF is required by the profile. **Verify OWE on your tree.** |
| WPA2-Enterprise EAP | `ap wmac refbox-eap 6 sec=eap radius=192.168.3.44:18120 radius_secret=<run/secret> pmf=opt` **(eap ext)** | `eapol.type == 0 \|\| eap` | Auth open, Assoc, then EAPOL-Start -> EAP-Request/Identity -> EAP-Response -> TLS tunnel -> EAP-Success -> 4-way. The AP is a pass-through; the inner method runs to RADIUS and is invisible on air inside TLS. |
| EAP-TLS rejected client | same, with `refbox/ext/eap/run/pki/client-revoked.*` provisioned on the FreeBSD client | `eap \|\| eapol` | TLS alert `certificate revoked`, then EAP-Failure and Deauth. If it succeeds, CRL checking on the RADIUS side is broken, not the client. |
| EAP-TLS valid client | same, `client-valid.*` | `eap \|\| eapol` | EAP-Success after the TLS Finished; 4-way follows. Compare the EAPOL timings to the `eapol_test` preflight for the same method. |

## 3. PMF (802.11w) required vs optional

`ieee80211w` in refbox maps to hostapd: `0` none, `1` capable/optional,
`2` required. The RSN Capabilities field carries MFPC (capable) and MFPR
(required); both ends must agree.

| Check | refbox scenario | Wireshark filter | Expected on-air |
|---|---|---|---|
| Optional PMF advertised | `ap wmac refbox-2g 6 psk=... sec=psk pmf=opt` | `wlan.rsn.capabilities.mfpc == 1 && wlan.rsn.capabilities.mfpr == 0` | MFPC=1, MFPR=0. Non-PMF clients may still associate; PMF-capable clients negotiate BIP. |
| PMF required | `ap wmac refbox-2g 6 psk=... sec=psk pmf=1` | `wlan.rsn.capabilities.mfpr == 1` | MFPR=1. A client without PMF must be rejected at Assoc (status 30/31, "RSN capabilities unacceptable"). Watch for that status code. |
| BIP group management cipher | same as required | `wlan.rsn.gmcs.type` (group management cipher suite present) | RSN IE carries a group management cipher (BIP-CMAC-128). Absence with MFPR=1 is an AP bug. |
| Protected deauth/disassoc | PMF-required BSS; then deauthenticate the client | `wlan.fc.type_subtype == 0x0c && wlan.fc.protected == 1` | With PMF required, Deauth/Disassoc are protected management frames (BIP MIC). An unprotected Deauth from the client is dropped by the AP. |
| SAE implies PMF | `... sec=sae` | `wlan.rsn.capabilities.mfpr == 1` | SAE profiles set PMF required; expect MFPR=1 even without `pmf=1`. |

| FreeBSD side to verify (say **verify on your tree** for code-level symbols) |
|---|
| net80211 accepts and acts on MFPC/MFPR; the driver does not silently clear the PMF bits. |
| Protected Deauth/Disassoc are generated with BIP when PMF is negotiated, and unprotected ones are ignored on receive. |
| SAE/OWE builds force MFPR=1 in the client's RSN IE. |

## 4. Throughput: A-MPDU/BlockAck, 40 MHz, WMM

These are the rows where "it associates" hides most driver bugs. Capture at
full snaplen; aggregation and BA bitmap fields are beyond the first 256 bytes.

| Check | refbox scenario | Wireshark filter | Expected on-air |
|---|---|---|---|
| A-MPDU/BlockAck agreement | `ap wmac refbox-2g 6 psk=... sec=psk`, then iperf3 through the client | `wlan.fc.type_subtype == 0x0d && wlan.fixed.category_code == 3 && wlan.fixed.action_code <= 2` | ADDBA Request/Response (action code 0/1) then BlockAck traffic; DELBA (2) only at teardown. No ADDBA means the driver declined aggregation. |
| BlockAck actually flows | same | `wlan.fc.type_subtype == 0x18 \|\| wlan.fc.type_subtype == 0x19` | BAR/BA exchange interleaved with QoS Data; BA bitmap advances. A BA that never arrives means the reorder buffer is misconfigured. |
| Aggregation size | same | `wlan.fc.type_subtype == 0x28 && wlan.qos` | A-MPDU subframes are QoS Data with incrementing sequence numbers; check `wlan.seq` gaps and `wlan.fc.retry`. |
| 40 MHz operation | `ap pcie refbox-5g 36 psk=refbox-test-psk ht=40+`; confirm with `iw dev ap-pcie info` (2.4 GHz ch 6 usually falls back to 20 MHz, see above) | `wlan.ht.info.secchanoffset != 0 && wlan.ht.info.chanwidth == 1` | HT Operation element shows secondary channel offset (above/below) and STA channel width 1 (40 MHz). Client's HT Capabilities must include 40 MHz support. Mismatched secondary offset is a common interop failure. |
| 5 GHz 3x3 rates | `ap pcie refbox-5g 36 psk=... sec=psk` | `wlan.ht.mcsset.rxbitmask.8to15` | MCS 0-15 offered (2 streams; the third chain is not populated); client's supported MCS set is a subset. Rate selection drift is visible in `wlan_radio.data_rate`. |
| WMM / QoS | `... sec=psk` (wmm_enabled=1) | `wlan.tag.number == 221 && wlan.tag.oui == 0x0050f2` | WMM Parameter element in Beacon/Assoc; QoS Data uses TIDs. Best-effort traffic is TID 0; a client that never sets QoS means WMM was not negotiated. |
| Short GI | same | `wlan.ht.capabilities.short20 == 1` | HT Capabilities advertises short GI; actual GI is in the PLCP, visible as a higher `wlan_radio.data_rate` for the same MCS. |

## 5. Power save

| Check | refbox scenario | Wireshark filter | Expected on-air |
|---|---|---|---|
| PS-Poll polling | `ap wmac refbox-2g 6 ... sec=psk`; keep the client idle | `wlan.fc.type_subtype == 0x1a` | Client sets the Power Management bit, AP buffers, client sends PS-Poll, AP delivers. |
| PM bit transitions | same | `wlan.fc.pwrmgt == 1` | PM=1 only while the client sleeps; a client stuck at PM=1 while passing traffic is a driver bug. |
| Null/QoS-Null keepalive | same | `wlan.fc.type_subtype == 0x24 \|\| wlan.fc.type_subtype == 0x2c` | Null Data frames with PM transitions carry no payload; used to announce sleep/wake. |
| U-APSD (WMM-PS) | same | `wlan.wfa.ie.wme.qos_info.ap.u_apsd` | If advertised, Trigger frames and a service period; absence is fine (legacy PS). FreeBSD support **verify on your tree**. |

## 6. Scan behaviour, regulatory, DFS

The board runs country `SG`. The workstation capture shows whether the client
obeys the regulatory domain, not whether it *could*.

| Check | refbox scenario | Wireshark filter | Expected on-air |
|---|---|---|---|
| Active scan in allowed channels | `ap wmac refbox-2g 1 sec=psk` then `mon wmac 1` | `wlan.fc.type_subtype == 0x04 && wlan.ds.current_channel == 1` | Probe Requests on enabled channels only; a client probing a disabled channel is a regulatory finding. |
| Passive-only channels | `ap pcie refbox-5g 52 psk=... sec=psk` (DFS) | `wlan.fc.type_subtype == 0x08 && wlan.ds.current_channel == 52` | On DFS/regulatory-disabled channels the client must not transmit Probe Requests; it listens for Beacons. Active probing on 52-64 under a domain that forbids it is a violation. |
| Dwell time | `ap pcie refbox-5g 36 ...` | `wlan.fc.type_subtype == 0x04` + `frame.time_delta` | Bound the time between Probe Requests on the same channel; excessively long dwell delays association but is not a frame-level error. |
| Channel Switch Announcement | AP moved by hostapd to another channel on 5 GHz | `wlan.tag.number == 37` | CSA element in Beacon/Action with new channel and switch count; client follows. `wlan.csa.new_channel_number` shows the target. |
| Radar / DFS vacate | 5 GHz DFS channel | `wlan.fc.type_subtype == 0x0d && wlan.tag.number == 37` | AP sends CSA and vacates; no client may transmit during the non-occupancy period. Hostapd DFS handling depends on the board's reg domain and the `SG` rules — confirm `iw reg get`. |
| Country IE consistency | `country SG` in the scenario | `wlan.tag.number == 7` | Country element matches the AP's configured `SG`; a client using a different domain may refuse the channel. |

Regulatory note: channel availability is a property of the **regulatory
domain**, not of the radio. `wmac` (2.4 GHz) never sees DFS; the DFS rows use
`pcie`. Confirm enabled channels before each run with `iw phy <phy> channels`
on the board and `iw reg get` on both ends.

## 7. Deauthentication, reassociation and timing

| Check | refbox scenario | Wireshark filter | Expected on-air |
|---|---|---|---|
| Clean deauth | `ap wmac refbox-2g 6 ... sec=psk`; then stop the AP | `wlan.fc.type_subtype == 0x0c` | Deauth with reason 3 (station leaving) or 1 (unspecified); no data after it. |
| AP-initiated disassoc | same, `refbox stop` | `wlan.fc.type_subtype == 0x0a` | Disassoc then Deauth; client must not keep transmitting. |
| Reassociation | move the client between two BSSIDs of the same ESS | `wlan.fc.type_subtype == 0x02 \|\| wlan.fc.type_subtype == 0x03` | Reassoc Request carries the current AP address; Reassoc Response status 0. Measure the gap to the first data frame with `frame.time_delta`. |
| Roam timing | same; needs one SSID on both radios (`ap wmac X 6 ...` and `ap pcie X 36 ...`; the default lab uses different SSIDs per band, so there is no ESS to roam in) | `wlan.fc.type_subtype == 0x0c \|\| wlan.fc.type_subtype == 0x00` + `frame.time_delta` | Time from Deauth to successful Assoc; this is the number a FreeBSD developer tunes (scan-before-roam vs immediate). |
| Reason/status codes | same | `wlan.fixed.reason_code \|\| wlan.fixed.status_code` | Reason 1/3/4 normal; status 17 ("AP unable to handle") or 30/31 (RSN capability mismatch) point at PMF/security negotiation. |

## 8. WDS, IBSS and mesh: known Linux/FreeBSD gaps

Board side in `refbox`: `ibss <radio> <ssid> <chan>`, `sta <radio> <ssid> ... 4addr=1`,
`ap ... wds=1`, `mesh <radio> <id> <chan> [psk=..]`. Verified so far: IBSS against an
Intel card (join, 0% loss, 44 Mbit/s; `refbox/ibsstest`), STA psk/sae/4addr and the AP/VLAN
WDS interface. **Mesh is untested** (no partner). FreeBSD ends are all still to run.
Treat the FreeBSD side of every row as an experiment whose parameters you must pin down.

| Mode | How to produce it (verify syntax on your tree) | Wireshark filter | Expected on-air and known gaps |
|---|---|---|---|
| IBSS (ad-hoc) | Linux: `wpa_supplicant` `mode=1` or `iw ... ibss join`; FreeBSD: `ifconfig wlan0 create wlandev <dev> wlanmode adhoc ssid ... channel ...` | `wlan.fixed.capabilities.ibss == 1` | Both sides must use the same SSID and channel; the cell creator generates a random locally-administered BSSID (the Linux board did: `9a:40:...`), and joiners adopt it from Beacons with a matching SSID. Compare how each stack handles BSSID merge and the ATIM window. Beacon/ATIM: `wlan.fc.type_subtype == 0x08 \|\| 0x09`. |
| IBSS data path | same | `wlan.fc.tods == 0 && wlan.fc.fromds == 0` | Direct station-to-station data, no DS. Rate/HT negotiation in IBSS is weaker than in BSS; 11n IBSS requires matching HT Operation in beacons. |
| WDS (4-address) | Linux: `iw dev ... set 4addr on` / hostapd WDS; FreeBSD: `wlanmode wds` interfaces bridged | `wlan.fc.tods == 1 && wlan.fc.fromds == 1` | Both directions use 4-address frames in the fourth address (Wireshark shows it as the transmitter/source pair; filter on the ToDS/FromDS bits). Linux mac80211 WDS and FreeBSD net80211 WDS are known to be incomplete against each other (addressing, key handling, no standard discovery); verify per driver. |
| Mesh (802.11s) | Linux: `iw ... mesh join`; FreeBSD: `wlanmode mesh`, `ifconfig` meshid | `wlan.mesh.id` | Beacon/Probe carry Mesh ID and Mesh Configuration; path selection is HWMP. Both implement 802.11s but HWMP details, metric and security (AMP/SAE for mesh) differ by release. Interop is experimental; **verify on your tree** before relying on it. |
| 4-address security interaction | WDS/mesh with encryption | `wlan.fc.protected == 1 && wlan.fc.tods == 1 && wlan.fc.fromds == 1` | Key selection differs between Linux and FreeBSD for 4-address frames; a frame can be protected yet undecryptable on the peer. Capture both sides if possible. |

For all three modes: do not describe a failure as a driver bug until the
parameters (SSID, channel, HT mode, security, BSSID/mesh ID) are confirmed
identical on both ends. The most common "interop gap" is a parameter
mismatch, not a protocol defect.

---

## Capture recipe

Board (monitor follows the AP's channel on the same phy):

```
name checks
country SG
ap wmac refbox-2g 6 psk=refbox-test-psk sec=psk pmf=opt
mon wmac 6
capture mon-wmac 192.168.3.44:9999 0
```

Workstation:

```sh
refbox/collect 9999 ./captures        # one pcap per connection
tshark -r captures/<file>.pcap -Y '<filter from the table>'
```

For rows that test a client join, start the capture **before** the client
scans; a capture opened after association misses Auth/Assoc and the first
M1/M2. For 5 GHz/DFS, monitor on `pcie` and remember the monitor VAP follows
the AP channel only while the AP owns it.

## What this document does not claim

- It does not assert which FreeBSD release supports SAE, OWE, 11ax, PMF, WDS
  or mesh. Those are **verify on your tree** items.
- It does not name `ifconfig`/`sysctl` knobs that vary by driver; where a
  concrete command appears it is the generic form, and the driver's man page
  is authoritative.
- Every expected behaviour is stated in terms of 802.11 MAC frames visible on
  air. If a row's frame never appears, that is the observation; do not infer
  a cause from this table.
