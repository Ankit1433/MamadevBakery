# Mamadev Bakery 1.3.0 staging

Application source revision: `558659a28f4b00e3fc2a69a9fe78d7a17fd4231f`. Documentation and verification revision: `4963db142bf6f93105677b1f274ae83c2a33491f`.

The APK and AAB use the v1.2.0 staging signer and build number 5. Make sure the APK suits your ARM64 phone. The AAB also includes ARMv7 and x86-64.

The connected Web archive uses Flutter 3.41.6. The Android builds use Flutter 3.44.0, including its SDK-pinned meta and test_api revisions.

Choose the incremental SQL matching the exact 21- or 30-migration baseline. Both paths preserve existing data, skip seed and finish with 39 records. Supabase CLI dry runs recognized both upgraded histories on disposable databases. Hosted deployment and physical acceptance require their separate approval and checks.

[Staging runbook](https://github.com/Ankit1433/MamadevBakery/blob/work/docs/STAGING_RUNBOOK.md)
