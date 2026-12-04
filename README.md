# Mamadev Bakery 1.4.0 staging

Application source revision: `9dc8229c2915ae11d188089c71538247cdb301a2`. Documentation and verification revision: `97ddb80a06d8ad38e82aeee632f0532638156fcb`.

The APK and AAB use the v1.3.0 staging signer and build number 6. Make sure the APK suits your ARM64 phone. The AAB also includes ARMv7 and x86-64.

The connected Web archive uses Flutter 3.41.6. The Android builds use Flutter 3.44.0, including its SDK-pinned meta and test_api revisions.

The incremental SQL targets the 39-migration v1.3.0 baseline. It preserves existing data and skips seed. The upgrade was exercised on a populated disposable database. Hosted deployment and physical acceptance require their separate approval and checks.

[Staging runbook](https://github.com/Ankit1433/MamadevBakery/blob/work/docs/STAGING_RUNBOOK.md)

The corrected 39-to-49 SQL artifact at this branch head accepts equivalent formatting of existing PL/pgSQL function bodies when installing cashier scope checks. Its source revision is `61fce19`. Use the corrected download for a project still on the 39-migration baseline.
