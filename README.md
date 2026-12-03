# Mamadev Bakery 1.2.0 staging

The ARM64 APK uses the same signing certificate as the 1.1.1 staging APK and is build 4 of `in.smartbakery.smart_bakery`. The AAB includes ARM64, ARMv7 and x86-64. The Web archive is a connected release for the existing staging project.

Application source revision: `8cf6b87ad231de895eb44e2e908bac27bb4d9bac`.

The connected Web build uses Flutter 3.41.6. The signed Android builds use Flutter 3.44.0, whose SDK resolves meta 1.18.0 and test_api 0.7.11. The checked-in lockfile and automated checks use Flutter 3.41.6.

The incremental SQL applies nine migrations to the confirmed 21-version baseline. It preserves existing data and stops if the required history differs. Follow the [staging runbook](https://github.com/Ankit1433/MamadevBakery/blob/work/docs/STAGING_RUNBOOK.md) for the rollout and test accounts. Hosted upgrade and physical device acceptance are still pending.
