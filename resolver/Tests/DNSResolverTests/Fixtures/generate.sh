#!/bin/zsh
set -eu
cd "${0:A:h}"
umask 077
openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -sha256 -days 3650 -subj '/CN=OpenConnection Test Root/O=Synthetic Local Fixture' -keyout test-root-key.pem -out test-root.pem -addext 'basicConstraints=critical,CA:TRUE' -addext 'keyUsage=critical,keyCertSign,cRLSign'
openssl req -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -sha256 -subj '/CN=resolver.test/O=Synthetic Local Fixture' -keyout test-leaf-key.pem -out test-leaf.csr
cat > test-leaf.ext <<'EXT'
basicConstraints=critical,CA:FALSE
keyUsage=critical,digitalSignature
extendedKeyUsage=serverAuth
subjectAltName=DNS:resolver.test,DNS:localhost,IP:127.0.0.1,IP:::1
EXT
# Apple's trust evaluation rejects TLS server certificates valid for more than 398 days, even under a custom
# anchor, so the leaf is valid for 397 days. Tests therefore evaluate it at a fixed verify date (see TLSVerificationContext).
openssl x509 -req -in test-leaf.csr -CA test-root.pem -CAkey test-root-key.pem -CAcreateserial -days 397 -sha256 -extfile test-leaf.ext -out test-leaf.pem
openssl x509 -in test-root.pem -outform DER -out test-root.der
openssl x509 -in test-leaf.pem -outform DER -out test-leaf.der
openssl pkcs12 -export -out test-identity.p12 -inkey test-leaf-key.pem -in test-leaf.pem -certfile test-root.pem -name 'OpenConnection synthetic resolver' -passout pass:synthetic-test-only
openssl x509 -in test-leaf.pem -pubkey -noout | openssl pkey -pubin -outform DER > test-leaf-spki.der
openssl dgst -sha256 -binary test-leaf-spki.der > test-leaf-spki.sha256
