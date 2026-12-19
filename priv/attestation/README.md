# Attestation trust anchors

Vendored so the gateway can verify attestations offline. Refresh with
`scripts/fetch-attestation-roots.sh` and check the fingerprints against the
sources before committing.

| File | Source | SHA-256 fingerprints |
|---|---|---|
| `google_key_attestation_roots.pem` | <https://android.googleapis.com/attestation/root>, linked from [Verify hardware-backed key pairs with key attestation](https://developer.android.com/privacy-and-security/security-key-attestation#root_certificate) | RSA root `CE:DB:1C:B6:DC:89:6A:E5:EC:79:73:48:BC:E9:28:67:53:C2:B3:8E:E7:1C:E0:FB:E3:4A:9A:12:48:80:0D:FC`; EC "Key Attestation CA1" `6D:9D:B4:CE:6C:5C:0B:29:31:66:D0:89:86:E0:57:74:A8:77:6C:EB:52:5D:9E:43:29:52:0D:E1:2B:A4:BC:C0`; ML-DSA-87 "PQC Key Attestation CA1" `18:6B:2E:7E:EB:8D:5B:6A:64:4F:B6:CF:26:D0:3F:FE:D2:5C:80:3D:A1:FB:77:91:D7:98:DA:C3:90:C4:AE:28` (OTP 27 cannot read ML-DSA keys; that root is skipped when loading) |
| `apple_app_attestation_root_ca.pem` | <https://www.apple.com/certificateauthority/Apple_App_Attestation_Root_CA.pem> ([Validating apps that connect to your server](https://developer.apple.com/documentation/devicecheck/validating-apps-that-connect-to-your-server)) | `1C:B9:82:3B:A2:8B:A6:AD:2D:33:A0:06:94:1D:E2:AE:4F:51:3E:F1:D4:E8:31:B9:F7:E0:FA:7B:62:42:C9:32` |

Fetched 2026-12-20.
