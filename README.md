# Mamadev Bakery 1.1.0 staging artifacts

The application and database migrations are in the work branch. These artifacts are for the existing staging Supabase project.

The SQL upgrade expects the first 14 migration versions. Take a recoverable staging backup, confirm the project, then use the deployment guide or run the complete upgrade file in the SQL Editor. A successful result records 21 migrations. The upgrade leaves the existing catalogue, stock and orders in place and Edge Function deployment is a separate step.

The staging Android build uses the Smart Bakery test signing certificate. The permanent distribution key belongs to the shop. The public staging clients keep Razorpay and push disabled until their test setup is verified.

[Application source and staging deployment guide](https://github.com/Ankit1433/MamadevBakery/blob/work/docs/DEPLOYMENT.md)

The Android 1.1.0 build 2 APK is for ARM64 phones on Android 7 or later. The Android App Bundle includes ARM64, ARMv7 and x86-64. The Android and Web builds were produced from application source revision `25ca430`.

[Acceptance and test report](https://github.com/Ankit1433/MamadevBakery/blob/work/docs/ACCEPTANCE.md)
