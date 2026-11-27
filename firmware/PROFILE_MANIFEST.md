# Original MB120 profile manifest

The original binaries are stored locally under `firmware/originals/` and are
excluded from source control. This manifest records their identities so later
experiments can always be compared with the untouched export.

| File | Size | Declared length | SHA-256 |
| --- | ---: | ---: | --- |
| `mb120_hwprofile.bin` | 67,123 | 99,428 | `4EEC7EA022ECC77ADA68F7B4602B5147A0F83948A53A02E7BC9DD835D8F65B2F` |
| `mb120_swprofile.bin` | 44,161 | 65,568 | `06497BEDF7F7903A67977D559C3864AABFB813EA64E0653A3F5F3A1B1B3A2926` |
| `mb120_langprofile.bin` | 2,575,326 | 2,575,545 | `6A1C658162113D44EF37907B870212CCC051C5663A65A8E1E93971BDBE082DD1` |
| `power_up.log` | 17,000 | n/a | `F77446632464337B2D1745EE5D71E409DD3B85B2355A7EC4257A3E0EA5367C77` |

All three binary profiles use the `EFSL` container signature and container
version 1. The mismatch between file length and declared length is expected to
be container overhead or compression and must not be “corrected” manually.

