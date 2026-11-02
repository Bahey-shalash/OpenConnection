# Synthetic test-only TLS material

All private keys and the PKCS12 password in this folder are public, generated fixtures for loopback tests. They are not credentials, developer identities, or trusted system certificates. Never use them to secure a deployed service.

`generate.sh` records the generation commands. The certificates cover resolver.test, localhost and loopback IPs. Tests import the PKCS12 with kSecImportToMemoryOnly=true and use per-connection custom root anchors inside internal test constructors. Nothing is installed in Keychain or system trust stores.

The .sha256 file is the binary SHA256 of canonical DER SubjectPublicKeyInfo produced independently by OpenSSL, not a raw SecKey export.

The leaf certificate is valid for 397 days from 27 October 2026 because Apple's trust evaluation rejects longer-lived TLS server certificates even under a custom anchor. Tests evaluate it at a fixed date inside that window (`TLSVerificationContext.testVerifyDate`, reachable only with test anchors), so the fixtures do not expire for the test suite. The leaf was reissued under the same key, so the SPKI hash is unchanged.
