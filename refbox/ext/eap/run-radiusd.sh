#!/bin/sh
# run-radiusd.sh - render a private FreeRADIUS 3.x raddb under refbox/ext/eap/run
# and run it as the invoking user on non-privileged ports.
#
#   auth  UDP 18120      acct  UDP 18121      (no root, no system raddb touched)
#
# What it does, in order:
#   1. gen-certs.sh if run/pki is missing (30-day ECDSA P-384 lab PKI)
#   2. create run/secret and run/passwords once, then reuse them
#   3. copy the distro raddb to run/raddb (first run, or REFBOX_RESEED=1)
#   4. render clients.conf / users / mods-enabled/eap / sites-enabled/default
#      and sites-enabled/inner-tunnel from run/templates
#   5. rewrite listener ports, logdir, radacctdir and user/group in
#      run/raddb/radiusd.conf
#   6. run a config check, then exec `freeradius -f -d run/raddb -l stdout`
#
# Point the board at it (see DIRECTIVES.md):
#   ap wmac refbox-eap 6 sec=eap radius=192.168.3.44:18120 radius_secret=<run/secret>
#
# Environment:
#   FREERADIUS_RADDB      distro raddb to copy (default: probe /etc/raddb,
#                         /etc/freeradius/3.0, /etc/freeradius)
#   REFBOX_RADIUS_BIND    listener ipaddr (default *; set 192.168.3.44 to keep
#                         it off other interfaces)
#   REFBOX_TLS_MAX        maximum TLS version sent to the eap module (default
#                         1.3; use 1.2 on FreeRADIUS 3.0.x, which rejects 1.3)
#   REFBOX_RESEED=1       discard run/raddb and copy the distro tree again
#   REFBOX_DEBUG=1        run with -X instead of -f (very verbose, one request
#                         at a time; for a single eapol_test, not for the board)
#
# Failure modes:
#   * freeradius not installed: exits 2, nothing is written.
#   * Port already in use: exits 1 before starting; ss -lunp | grep 1812 shows
#     the holder. Two labs on one workstation need different ports, hence the
#     overridable defaults below.
#   * FreeRADIUS 3.0.x rejects tls_max_version 1.3; set REFBOX_TLS_MAX=1.2.
#   * If the config check fails after a distro upgrade, rerun with
#     REFBOX_RESEED=1: a stale run/raddb copied from an older package is the
#     usual cause.
#   * The server binds the secret to client IPs. Moving the board off
#     192.168.3.240 requires editing run/templates/clients.conf.in (or the
#     rendered copy) and restarting.
#
# This is a lab server. It authenticates two throwaway users with cleartext
# (NT-hash-derived) passwords and must not be exposed beyond the bench.

set -eu
umask 077

case "$0" in
	*/*) self_dir=${0%/*} ;;
	*)   self_dir=. ;;
esac
DIR=$(unset CDPATH; cd -- "$self_dir" && pwd)
RUN=$DIR/run
TMPL=$RUN/templates
RADDB=$RUN/raddb

AUTH_PORT=${REFBOX_RADIUS_AUTH_PORT:-18120}
ACCT_PORT=${REFBOX_RADIUS_ACCT_PORT:-18121}
BIND=${REFBOX_RADIUS_BIND:-*}
TLSMAX=${REFBOX_TLS_MAX:-1.3}

die() { echo "run-radiusd: $*" >&2; exit 1; }
note() { echo "run-radiusd: $*" >&2; }

RADIUSD=$(command -v freeradius || command -v radiusd || true)   # Arch ships it as radiusd
[ -n "$RADIUSD" ] || {
	note "freeradius not found in PATH"
	exit 2
}

[ -d "$TMPL" ] || die "missing templates directory: $TMPL"

# --- locate the distro raddb -------------------------------------------------
src=
if [ -n "${FREERADIUS_RADDB:-}" ]; then
	src=$FREERADIUS_RADDB
else
	for d in /etc/raddb /etc/freeradius/3.0 /etc/freeradius; do
		[ -f "$d/radiusd.conf" ] && { src=$d; break; }
	done
fi
[ -n "$src" ] && [ -f "$src/radiusd.conf" ] \
	|| die "cannot find the distro raddb; set FREERADIUS_RADDB=/path/to/raddb"

# --- private PKI -------------------------------------------------------------
if [ ! -d "$RUN/pki" ]; then
	note "no run/pki, generating lab certificates"
	"$DIR/gen-certs.sh"
fi

# --- secrets and passwords, created once -------------------------------------
need_openssl() { command -v openssl >/dev/null 2>&1 || die "openssl required to generate $1"; }

if [ ! -s "$RUN/secret" ]; then
	need_openssl "run/secret"
	openssl rand -hex 16 > "$RUN/secret"
	chmod 600 "$RUN/secret"
	note "generated run/secret"
fi
SECRET=$(cat "$RUN/secret")

if [ ! -s "$RUN/passwords" ]; then
	need_openssl "run/passwords"
	{
		printf 'PEAP_PASS=%s\n' "$(openssl rand -hex 8)"
		printf 'TTLS_PASS=%s\n' "$(openssl rand -hex 8)"
	} > "$RUN/passwords"
	chmod 600 "$RUN/passwords"
	note "generated run/passwords"
fi
# shellcheck disable=SC1091
. "$RUN/passwords"
[ -n "${PEAP_PASS:-}" ] && [ -n "${TTLS_PASS:-}" ] \
	|| die "run/passwords is missing PEAP_PASS or TTLS_PASS"

# --- seed the private raddb ---------------------------------------------------
if [ "${REFBOX_RESEED:-0}" = 1 ] && [ -d "$RADDB" ]; then
	note "REFBOX_RESEED=1: discarding $RADDB"
	rm -rf -- "$RADDB"
fi
if [ ! -d "$RADDB" ]; then
	note "copying $src -> $RADDB"
	mkdir -p "$RUN"
	if ! cp -a "$src" "$RADDB" 2>/dev/null; then
		# Arch installs /etc/raddb as radiusd:radiusd 750: read it through sudo, own the copy
		rm -rf -- "$RADDB"; mkdir -p "$RADDB"
		sudo -n tar -C "$src" -cf - . | tar -C "$RADDB" -xf - 2>/dev/null \
			|| die "cannot read $src (try: sudo chmod -R o+rX $src, or run once with sudo available)"
	fi
fi

mkdir -p "$RUN/log" "$RUN/acct" "$RUN/run" \
	"$RADDB/mods-enabled" "$RADDB/sites-enabled" "$RADDB/mods-config/files"

# Modules the two virtual servers reference. Distro packages enable these; a
# minimal build may not, and a missing symlink is a confusing "unknown module"
# at config-check time. Wiring them inside run/raddb is always safe.
for m in files mschap pap chap preprocess acct_unique attr_filter detail; do
	if [ ! -e "$RADDB/mods-enabled/$m" ] && [ -e "$RADDB/mods-available/$m" ]; then
		ln -s "../mods-available/$m" "$RADDB/mods-enabled/$m"
	fi
done

render() { # $1=src $2=dst ; @TOKENS@ substituted
	sed -e "s|@SECRET@|$SECRET|g" \
	    -e "s|@PEAPPASS@|$PEAP_PASS|g" \
	    -e "s|@TTLSPASS@|$TTLS_PASS|g" \
	    -e "s|@PKI@|$RUN/pki|g" \
	    -e "s|@TLSMAX@|$TLSMAX|g" \
	    -e "s|@BIND@|$BIND|g" -e "s|@AUTHPORT@|$AUTH_PORT|g" -e "s|@ACCTPORT@|$ACCT_PORT|g" \
	    "$1" > "$2"
	chmod 640 "$2"
}

render "$TMPL/clients.conf.in" "$RADDB/clients.conf"
render "$TMPL/users.in"       "$RADDB/users"
# FreeRADIUS 3.x keeps the default users file under mods-config/files; point
# that copy at the same content so the stock files module finds the users.
if [ -d "$RADDB/mods-config/files" ]; then
	render "$TMPL/users.in" "$RADDB/mods-config/files/authorize"
fi

# Replace the eap module (usually a symlink into mods-available).
rm -f "$RADDB/mods-enabled/eap"
render "$TMPL/eap.in" "$RADDB/mods-enabled/eap"

# Replace both virtual servers; distro sites-enabled entries are symlinks.
for pair in default:site-default.in inner-tunnel:site-inner-tunnel.in; do
	name=${pair%%:*}; tmpl=${pair#*:}
	rm -f "$RADDB/sites-enabled/$name"
	render "$TMPL/$tmpl" "$RADDB/sites-enabled/$name"
done

# --- rewrite server-wide knobs in radiusd.conf --------------------------------
CONF=$RADDB/radiusd.conf
USER_NAME=$(id -un)
GROUP_NAME=$(id -gn)

awk -v authport="$AUTH_PORT" -v acctport="$ACCT_PORT" \
    -v bind="$BIND" -v logdir="$RUN/log" -v acctdir="$RUN/acct" \
    -v rundir="$RUN/run" \
    -v user="$USER_NAME" -v group="$GROUP_NAME" '
function flush_listen(   i, t) {
	t = ""
	for (i = 1; i <= n; i++)
		if (buf[i] ~ /^[[:space:]]*type[[:space:]]*=/) {
			split(buf[i], a, "="); t = a[2]; gsub(/[ \t]/, "", t)
		}
	for (i = 1; i <= n; i++) {
		if (buf[i] ~ /^[[:space:]]*ipaddr[[:space:]]*=/) {
			sub(/=.*/, "= " bind, buf[i])
		} else if (buf[i] ~ /^[[:space:]]*port[[:space:]]*=/) {
			if (t == "auth") sub(/=.*/, "= " authport, buf[i])
			else if (t == "acct") sub(/=.*/, "= " acctport, buf[i])
		}
		print buf[i]
	}
	n = 0
}

/^[[:space:]]*listen[[:space:]]*\{/ { inlisten = 1; n = 0; depth = 1; buf[++n] = $0; next }
inlisten {
	buf[++n] = $0
	depth += gsub(/\{/, "{", $0) - gsub(/\}/, "}", $0)
	if (depth <= 0) { flush_listen(); inlisten = 0; depth = 0 }
	next
}

/^[[:space:]]*logdir[[:space:]]*=/     { print "logdir = " logdir; next }
/^[[:space:]]*radacctdir[[:space:]]*=/ { print "radacctdir = " acctdir; next }
/^[[:space:]]*run_dir[[:space:]]*=/    { print "run_dir = " rundir; next }
/^[[:space:]]*user[[:space:]]*=/       { print "user = " user; next }
/^[[:space:]]*group[[:space:]]*=/      { print "group = " group; next }
{ print }
' "$CONF" > "$CONF.refbox" && mv "$CONF.refbox" "$CONF"

# Point the detail accounting module at run/acct, whatever the distro used.
for f in "$RADDB/mods-enabled/detail" "$RADDB/mods-enabled/detail.log"; do
	[ -f "$f" ] || continue
	sed -i "s|^[[:space:]]*filename[[:space:]]*=.*|	filename = $RUN/acct/detail-%Y%m%d|" "$f"
done

# Refuse to start if the auth port is already held (ss is the usual holder;
# a missing ss only skips the warning).
if command -v ss >/dev/null 2>&1; then
	if ss -lun 2>/dev/null | awk '{print $5}' | grep -q ":$AUTH_PORT\$"; then
		die "UDP :$AUTH_PORT already in use (ss -lunp | grep :$AUTH_PORT)"
	fi
fi

# --- config check, then run ---------------------------------------------------
note "checking configuration (freeradius -C -d $RADDB)"
if ! "$RADIUSD" -C -d "$RADDB" >"$RUN/log/config-check.log" 2>&1; then
	tail -40 "$RUN/log/config-check.log" >&2 || true
	die "configuration check failed; full log: $RUN/log/config-check.log"
fi

cat <<EOF
RADIUS ready to run
  auth    udp/$AUTH_PORT on bind $BIND
  acct    udp/$ACCT_PORT on bind $BIND
  secret  $RUN/secret
  users   peapuser / $PEAP_PASS     (PEAP-MSCHAPv2)
          ttlsuser / $TTLS_PASS     (TTLS-PAP)

Board side (DIRECTIVES.md): radius=${REFBOX_RADIUS_ADDR:-192.168.3.44}:$AUTH_PORT
hostapd's auth_server_addr/port use this port; accounting is only generated if a
scenario adds acct_server (see DIRECTIVES.md).
EOF

if [ "${REFBOX_DEBUG:-0}" = 1 ]; then
	exec "$RADIUSD" -X -d "$RADDB" -l stdout
else
	exec "$RADIUSD" -f -d "$RADDB" -l stdout
fi
