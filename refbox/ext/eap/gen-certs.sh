#!/bin/sh
# gen-certs.sh - throwaway EAP PKI for the refbox workstation RADIUS lab.
#
# Everything is ECDSA P-384 / SHA-384 (Suite-B-192 capable), valid 30 days, written under run/pki:
#   ca.crt / ca.key              lab CA (private key never leaves the workstation)
#   server.crt / server.key      RADIUS server cert, CN radius.refbox.lab,
#                                SANs: radius.refbox.lab, refbox, $REFBOX_RADIUS_ADDR, 127.0.0.1
#   client-valid.crt / .key      EAP-TLS client that must succeed
#   client-revoked.crt / .key    EAP-TLS client listed in crl.pem; must be rejected
#   crl.pem                      CRL containing client-revoked
#   ca-crl.pem                   ca.crt + crl.pem; this is what the eap module's
#                                ca_file points at, so check_crl works
#
# Env: REFBOX_RADIUS_ADDR  workstation IP in the server SAN (default 192.168.3.44).
#      Changing it needs --force.
#
# Idempotent: a complete run/pki is left alone and the script exits 0.
# A partial tree is an error (it means a previous run died); use --force.
# --force removes run/pki first. Never point run/pki at a symlink: the script
# refuses rather than delete through a link.
#
# Failure modes:
#   * LibreSSL or an OpenSSL too old for `req -addext` fails at the CA step;
#     the error names the command. Install OpenSSL 1.1.1+ (ideally 3.x).
#   * If gen-certs --force runs while run-radiusd.sh is up, the running
#     FreeRADIUS keeps the old certs in memory; restart it.
#   * Certificates expire in 30 days. A client failing with "certificate has
#     expired" is the clock, not the config.
#
# This is a LAB CA. Its key is unencrypted on disk, under your home directory.
# Do not reuse any of it outside this bench.

set -eu
umask 077

case "$0" in
	*/*) self_dir=${0%/*} ;;
	*)   self_dir=. ;;
esac
DIR=$(unset CDPATH; cd -- "$self_dir" && pwd)
RUN=$DIR/run
PKI=$RUN/pki
CA=$PKI/ca
RADIUS_ADDR=${REFBOX_RADIUS_ADDR:-192.168.3.44}

FORCE=0
usage() {
	cat <<EOF
usage: $0 [--force]

  (no args)  create run/pki if absent or complete; do nothing if already complete
  --force    delete run/pki and recreate every certificate and the CRL

Certificates are ECDSA P-384 / SHA-384, valid for 30 days.
EOF
}

die() { echo "gen-certs: $*" >&2; exit 1; }

for a in "$@"; do
	case "$a" in
		--force) FORCE=1 ;;
		-h|--help) usage; exit 0 ;;
		*) usage >&2; die "unknown argument: $a" ;;
	esac
done

command -v openssl >/dev/null 2>&1 || die "openssl not found in PATH"

NEED="ca.crt ca.key server.crt server.key client-valid.crt client-valid.key
client-revoked.crt client-revoked.key crl.pem ca-crl.pem"

pki_complete() {
	for f in $NEED; do
		[ -s "$PKI/$f" ] || return 1
	done
	return 0
}

[ -L "$PKI" ] && die "run/pki is a symlink; refusing to touch it"

if [ "$FORCE" = 0 ] && [ -d "$PKI" ] && pki_complete; then
	echo "run/pki is complete; nothing to do (use --force to regenerate)"
	exit 0
fi

if [ "$FORCE" = 0 ] && [ -e "$PKI" ]; then
	die "run/pki exists but is incomplete; inspect it, then rerun with --force"
fi

if [ "$FORCE" = 1 ] && [ -e "$PKI" ]; then
	# Belt and braces: only ever remove the exact directory we expect.
	case "$PKI" in
		"$RUN"/pki) ;;
		*) die "refusing to remove unexpected path: $PKI" ;;
	esac
	rm -rf -- "$PKI"
fi

# openssl version check is advisory: the commands below fail loudly if a
# feature is missing, and that message is more useful than a version guess.
openssl version | grep -qi libressl && die "LibreSSL detected; use OpenSSL (addext/extfile are required)"

mkdir -p "$PKI" "$CA/newcerts"
chmod 700 "$PKI" "$CA"
: > "$CA/index.txt"
printf '1000\n' > "$CA/serial"
printf '1000\n' > "$CA/crlnumber"

# Minimal CA database. $dir is avoided on purpose: absolute paths make it
# obvious if the tree is moved and the script is rerun.
cat > "$CA/ca.cnf" <<EOF
[ ca ]
default_ca = CA_default

[ CA_default ]
certificate   = $PKI/ca.crt
private_key   = $PKI/ca.key
database      = $CA/index.txt
new_certs_dir = $CA/newcerts
serial        = $CA/serial
crlnumber     = $CA/crlnumber
default_md    = sha384
default_days  = 30
default_crl_days = 30
policy        = policy_any
unique_subject = no
email_in_dn   = no
copy_extensions = none

[ policy_any ]
commonName = supplied

[ server_cert ]
basicConstraints = critical,CA:FALSE
keyUsage = critical,digitalSignature
extendedKeyUsage = serverAuth
subjectKeyIdentifier = hash
authorityKeyIdentifier = keyid,issuer
subjectAltName = @alt_server

[ alt_server ]
DNS.1 = radius.refbox.lab
DNS.2 = refbox
IP.1  = $RADIUS_ADDR
IP.2  = 127.0.0.1

[ client_cert ]
basicConstraints = critical,CA:FALSE
keyUsage = critical,digitalSignature
extendedKeyUsage = clientAuth
subjectKeyIdentifier = hash
authorityKeyIdentifier = keyid,issuer
EOF

echo "generating lab CA"
openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-384 -nodes \
	-keyout "$PKI/ca.key" -out "$PKI/ca.crt" -days 30 \
	-subj "/CN=refbox lab CA/O=refbox" \
	-addext "basicConstraints=critical,CA:TRUE,pathlen:0" \
	-addext "keyUsage=critical,keyCertSign,cRLSign" \
	-addext "subjectKeyIdentifier=hash" >/dev/null

ca_run() { # openssl ca writes progress to stderr even under -quiet; show it only on failure
	err=$RUN/.ca.err
	if ! openssl ca "$@" >/dev/null 2>"$err"; then
		echo "gen-certs: openssl ca failed:" >&2
		cat "$err" >&2
		return 1
	fi
	rm -f "$err"
}

issue() { # $1=CN $2=basename $3=extensions section
	cn=$1; base=$2; ext=$3
	openssl req -new -newkey ec -pkeyopt ec_paramgen_curve:P-384 -nodes \
		-keyout "$PKI/$base.key" -out "$PKI/$base.csr" \
		-subj "/CN=$cn/O=refbox lab" >/dev/null
	ca_run -config "$CA/ca.cnf" -batch -notext -quiet \
		-extensions "$ext" -days 30 \
		-in "$PKI/$base.csr" -out "$PKI/$base.crt" >/dev/null
	rm -f "$PKI/$base.csr"
}

echo "issuing server cert"
issue radius.refbox.lab server server_cert

echo "issuing client certs"
issue dev-tls     client-valid   client_cert
issue dev-revoked client-revoked client_cert

echo "revoking client-revoked and generating CRL"
ca_run -config "$CA/ca.cnf" -batch -quiet \
	-revoke "$PKI/client-revoked.crt" -crl_reason keyCompromise >/dev/null
ca_run -config "$CA/ca.cnf" -gencrl -quiet -out "$PKI/crl.pem" >/dev/null

# FreeRADIUS' tls-config loads CRLs from ca_file alongside the CA certs.
# Clients only need ca.crt, so the two files are kept separate.
cat "$PKI/ca.crt" "$PKI/crl.pem" > "$PKI/ca-crl.pem"

# Self-checks: these catch a broken CRL or a wrong EKU before the RADIUS
# server is started, where the failure would only show as a vague TLS error.
openssl verify -CAfile "$PKI/ca.crt" \
	"$PKI/server.crt" "$PKI/client-valid.crt" "$PKI/client-revoked.crt" >/dev/null

openssl verify -purpose sslserver -CAfile "$PKI/ca.crt" "$PKI/server.crt" >/dev/null \
	|| die "server cert is not valid for sslserver (EKU/SAN)"
openssl verify -purpose sslclient -CAfile "$PKI/ca.crt" "$PKI/client-valid.crt" >/dev/null \
	|| die "client cert is not valid for sslclient (EKU)"

openssl verify -crl_check -CAfile "$PKI/ca-crl.pem" "$PKI/client-valid.crt" >/dev/null \
	|| die "CRL rejects the valid client; CA/CRL mismatch"
if openssl verify -crl_check -CAfile "$PKI/ca-crl.pem" "$PKI/client-revoked.crt" >/dev/null 2>&1; then
	die "CRL does not reject client-revoked; revocation test would be meaningless"
fi

openssl x509 -in "$PKI/ca.crt" -noout -fingerprint -sha256
openssl crl -in "$PKI/crl.pem" -noout -lastupdate -nextupdate

chmod 600 "$PKI"/*.key
chmod 644 "$PKI"/*.crt "$PKI"/*.pem

cat <<EOF
PKI ready under $PKI
  CA cert        ca.crt (give this to clients)
  Server cert    server.crt / server.key   (SAN IP $RADIUS_ADDR)
  Valid client   client-valid.crt / client-valid.key   (CN dev-tls)
  Revoked client client-revoked.crt / client-revoked.key (CN dev-revoked)
  Server CA file ca-crl.pem (CA + CRL; used by the eap module)

Next: refbox/ext/eap/run-radiusd.sh   (render private raddb and start RADIUS)
EOF
