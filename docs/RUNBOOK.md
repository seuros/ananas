# ananas WiFi reference lab: runbook

A Hak5 WiFi Pineapple TETRA (AR9344, 128 MB RAM, ath9k: AR9340 2.4 GHz "wmac" + AR9580 5 GHz "pcie")
used as a clean, scriptable WiFi **reference peer** for FreeBSD driver work. Everything below was run on
the real board unless it says "untested".

## Boot flow
1. U-Boot 2027.01-rc4+main (SPI, `../uboot-ananas`). `bootcmd = run tftp74; run nand74; run nandboot || run netboot`.
   `tftp74` = DHCP on `eth@0x1a000000`, then `tftpboot ${loadaddr} ${tfile}` from `${tsrv}`
   (workstation wired address) with `${tsrv2}` as fallback, then `bootm`. NAND 7.4, then NAND 6.18, are the fallbacks.
2. Kernel: 7.4.0 (`../linux-ananas`), a uImage with appended DTB and an embedded OpenWrt initramfs.
   The rootfs is RAM: **nothing you change on the board survives a reboot** unless it is in the image.
3. `/etc/rc.local` (baked in) waits 40 s, then runs `refbox apply /etc/refbox/scenarios/dual-ap-mon.scn`.
   After any reset the lab (both APs, 5 GHz monitor, country SG) comes back by itself in about a minute.
4. U-Boot console tips: long `setenv` lines lose characters over the serial link, type in chunks of ~8-12
   characters. A first `dhcp` right after a Linux `reboot` has failed once (needed a second reset).

## Workstation services
- TFTP server on the workstation (serves `tetra-74.bin`). Wired address is in `tsrv`; it is a DHCP lease, so if it
  changes, update `tsrv` in the U-Boot env (SPI env sector at 0xa0000; `saveenv`).
- `refbox-collect` (user systemd unit running `refbox/collect 9999 <outdir>`): receives pcap streams, one file
  per connection under `<outdir>`. `systemctl --user status refbox-collect`.
- Console: serial via an FTDI adapter (minicom in tmux). Log it: `tmux pipe-pane -t <pane> -o 'cat >> /tmp/tetra-serial.log'`.

## refbox (on the board, `/usr/bin/refbox`; source `refbox/refbox`)
    refbox radios                       # wmac -> phyX, pcie -> phyY (by bus, numbering changes between boots)
    refbox apply <scenario>             # atomic: stop, apply, verify APs ENABLED, snapshot before/after, manifest, rollback
    refbox ap wmac <ssid> <chan> psk=.. sec=psk|sae|sae-ext|mixed|owe|open|eap|eap3|eap192 pmf=0|opt|1 pwe=0|1|2 wds=1 [radius=internal|ip:port radius_secret=..]
    refbox mon pcie <chan>; refbox capture mon-pcie <host:port> [snaplen]
    refbox sta|ibss|mesh ...            # modes added, UNTESTED (need a partner AP on the same band)
    refbox netem <iface> clean|wan-50ms|lossy-1pct|lossy-5pct|reorder|cellular|bufferbloat|show   # egress only
    refbox snapshot <dir>; refbox stop
WPA3: `sae`/`mixed` H2E per `pwe` (default 2 = both); `sae-ext` = SAE-EXT-KEY, group 20, H2E, GCMP-256; `eap3` = WPA-EAP-SHA256 + PMF
required; `eap192` = Suite-B-192, EAP-TLS with P-384 certs, GCMP-256. SAE-PK: `sec=sae psk=<pw>|pk=<m>:<key>` from hostapd's
`sae_pk_gen` (wpad is built with `CONFIG_SAE_PK`). ath9k has no GCMP or beacon protection in hardware: GCMP-256 runs in
mac80211 software, beacon protection is not available.
Each AP gets its own lab subnet with DHCP (wmac 10.20.0.0/24, pcie 10.21.0.0/24, board = .1) and an iperf3 server.
Run records: `/tmp/refbox/runs/<utc>-<name>/{scenario,before,after,apply.log,manifest.json,status}`.
Scenarios live in `refbox/scenarios/` (baked into the image under `/etc/refbox/scenarios`).

## Test drivers (workstation)
- `refbox/clienttest`: security matrix with the workstation WiFi (`wlo1`) as client: psk / sae / sae-h2e / mixed / owe on both
  bands, join time, rtt, iperf3 up/down, MFP, negotiated AKM and cipher. `SECS="sae owe" ./clienttest [outfile]`.
  Always returns `wlo1` to `$HOME_CON`.
- `refbox/wpastest <sae-ext|sae-pk> [2g|5g]`: modes NetworkManager cannot request, with a bare `wpa_supplicant` (sudo).
  `sae-pk` needs `SAEPK=<sae_pk_gen output>` for the SSID under test. NM gets `wlo1` back on exit.
- `refbox/ext/eap/`: 802.1X. `deploy-internal.sh` makes the throwaway ECDSA PKI and pushes it to the board (RAM), then
  `eap-matrix.sh` runs PEAP / TTLS / EAP-TLS / wrong-password; `SEC=eap3` (WPA3-Enterprise) or `SEC=eap192` (EAP-TLS only). `gen-certs.sh`, `run-radiusd.sh` and the templates are the
  FreeRADIUS kit for an external server (FreeRADIUS is **not installed** here; untested).
- Impairment: `refbox netem ap-wmac wan-50ms` etc. while a client pings/iperfs through the AP.

## Results so far (country SG, 2.4 GHz unless noted)
- WPA2-PSK, WPA3-SAE (MFP), mixed, OWE (MFP): join OK, downlink 69-89 Mbit/s, uplink 44-61 Mbit/s, MCS 15 / 144 Mbit PHY.
- 802.1X via hostapd internal EAP server: PEAP, TTLS, EAP-TLS OK with PMF; wrong password rejected.
- 5 GHz (7.4.0): all four security modes join, downlink 82-102 Mbit/s, uplink 106-113 Mbit/s, MCS 15 / 144 Mbit PHY.
- WPA3 (7.4.0, both bands unless noted): SAE H2E-only, SAE-EXT-KEY (AKM 24, GCMP-256), SAE-PK (5 GHz), WPA3-Enterprise
  (AKM 5) and 192-bit (AKM 12, GCMP-256, 2.4 GHz) join. GCMP-256 is software crypto: ~20 Mbit/s vs ~100 with CCMP.
- netem: wan-50ms ~53 ms avg, cellular ~84 ms, others as configured.

## Recovery
- Bad kernel image: U-Boot falls back to NAND (6.18) only if the TFTP step *fails*; a TFTP image that boots and hangs needs
  a reset, then press a key to stop autoboot and fix `tfile`.
- Bad U-Boot: SPI clip + `flashrom`. Keep the full 1 MiB SPI dump taken before the first flash.
  Partitions: u-boot 0x0-0xa0000, env 0xa0000-0xb0000, art 0xb0000-0x100000.
  The `art` calibration partition is irreplaceable per board: never flash over it.
- The breaker MCP / `uhubctl` on the front USB-C port only power-cycles the FTDI console adapter; it does not reset the board.

## Known issues
- **Unexplained board resets**: 8+ so far, each with a one-second USB drop of the FTDI adapter on the workstation
  (`journalctl -k | grep 'usb 3-1.2: USB disconnect'`). They happened during full client-matrix runs and never during
  single-factor tests (idle join, downlink, uplink, repeated `refbox apply`, netem). Cause unknown; not shown to be load,
  `iw reg set`, or the radios. Check the host kernel log first when it happens.
- `hostapd` (OpenWrt snapshot, mbedtls) segfaults on SIGTERM at shutdown; it leaves stations to be deauthenticated
  by the next instance ("Class 3 frame from nonassociated STA").
- Do not hammer `iw reg set` in a loop; busybox `sleep` takes integers only.
- No nftables in the 7.4 kernel config (no firewall). Root has an empty password and ssh is open on every interface:
  lock down (keys, no password auth) last, before the board leaves the bench.
- The regulatory db needs `CFG80211_CERTIFICATION_ONUS` (unsigned regulatory.db). SG allows 2.4 GHz ch 1-13 and 5 GHz 36-165;
  transmitting outside the local country's rules is only appropriate in a shielded or low-power lab setup.

## NAND layout and boot order (flashed 2026-12-12)
UBI on `ubi` (mtd0, 4096 LEBs of 504 KiB): `kernel` 21 LEB + `rootfs` 18 LEB (stock OpenWrt 6.18.35, last-resort fallback),
`kernel74` 80 LEB (the 7.4.0 initramfs uImage, ~35 MB, includes the refbox overlay), `rootfs_data` 3893 LEB.
U-Boot env (SPI, `/dev/mtd2`): `nand74=ubi part ubi && ubi read ${loadaddr} kernel74 && bootm ${loadaddr}`,
`bootcmd=run tftp74; run nand74; run nandboot || run netboot`  (TFTP wins when the workstation serves `tetra-74.bin`; otherwise NAND 7.4; otherwise 6.18).
Edit the env from Linux: `echo "/dev/mtd2 0x0 0x10000 0x10000" > /tmp/fw_env.config; fw_setenv -c /tmp/fw_env.config ...`
(the shipped /etc/fw_env.config points at mtd1 = u-boot, wrong). Back up the env first: `cat /dev/mtd2 > env.bin`.
Update NAND from the running board without a copy on the RAM disk:
`ssh root@board "ubiupdatevol /dev/ubi0_3 -s <bytes> -" < tetra-74.bin` (verify with `head -c <bytes> /dev/ubi0_3 | sha256sum`).
Verified: cold boot with the TFTP image absent comes up on 7.4 and auto-applies dual-ap-mon (~3 min after power-up).
