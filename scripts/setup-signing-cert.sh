#!/usr/bin/env bash
set -euo pipefail

CERT_NAME="Hercai Local Dev"
KEYCHAIN="${HOME}/Library/Keychains/login.keychain-db"

if security find-certificate -c "${CERT_NAME}" "${KEYCHAIN}" >/dev/null 2>&1; then
  echo "==> Code signing certificate '${CERT_NAME}' already exists."
  exit 0
fi

TMP_DIR="$(mktemp -d)"
trap 'rm -rf "${TMP_DIR}"' EXIT

cat > "${TMP_DIR}/cert.cfg" <<EOF
[ req ]
distinguished_name = req_distinguished_name
x509_extensions = v3_codesign
prompt = no

[ req_distinguished_name ]
CN = ${CERT_NAME}

[ v3_codesign ]
keyUsage = critical, digitalSignature
extendedKeyUsage = critical, codeSigning
basicConstraints = critical, CA:false
subjectKeyIdentifier = hash
EOF

openssl req -x509 -newkey rsa:2048 -nodes \
  -keyout "${TMP_DIR}/key.pem" \
  -out "${TMP_DIR}/cert.pem" \
  -days 3650 \
  -config "${TMP_DIR}/cert.cfg" >/dev/null 2>&1

openssl pkcs12 -export \
  -inkey "${TMP_DIR}/key.pem" \
  -in "${TMP_DIR}/cert.pem" \
  -out "${TMP_DIR}/cert.p12" \
  -passout pass:hercai-local-dev \
  -legacy >/dev/null 2>&1 || \
openssl pkcs12 -export \
  -inkey "${TMP_DIR}/key.pem" \
  -in "${TMP_DIR}/cert.pem" \
  -out "${TMP_DIR}/cert.p12" \
  -passout pass:hercai-local-dev >/dev/null 2>&1

security import "${TMP_DIR}/cert.p12" \
  -k "${KEYCHAIN}" \
  -P "hercai-local-dev" \
  -T /usr/bin/codesign \
  -T /usr/bin/security >/dev/null

echo "==> Created persistent local code signing certificate: ${CERT_NAME}"
