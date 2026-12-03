# Mamadev Bakery hosted staging acceptance

Use the existing Supabase project `xioavpiakcvwxumpwvoe`. The latest reported hosted baseline has 21 migrations and three Edge Functions. The v1.3.0 release supports the 21-migration history and the 30-migration v1.2.0 history. Record the actual migration count and use the matching upgrade file or the guarded CLI rollout. It checks the exact target and committed migrations, preserves data and disables seed application. Real provider tests use staging credentials and disposable test accounts. [Versioned builds](https://github.com/Ankit1433/MamadevBakery/tree/release-1.3.0-assets)

The rollout runs only during an approved staging window. Open the existing app for a read-only check beforehand. Keep advanced settings off until the database upgrade and acceptance checks are complete.

## 1. Authorize and run the staging rollout

On a trusted machine with Bash, Git, Supabase CLI, PostgreSQL 17 client tools, Docker, curl, jq and `sha256sum`, authorize the Supabase CLI using your own staging account. Configure one local PostgreSQL service and private password store as described in the backup guide. Keep the database password and management token in the local credential tools. [Backup connection setup](STAGING_BACKUP.md#connect-the-local-backup-tooling)

In a current checkout of `work`, export the existing public staging publishable key and run one command for the backup, test restore, migration upgrade, three Edge deployments, and anonymous isolation smoke checks.

```sh
supabase login
export PGSERVICE=mamadev-staging
export SUPABASE_PUBLISHABLE_KEY='<staging publishable key>'
deploy/staging_rollout.sh release "../mamadev-staging-backup-$(date +%Y%m%d-%H%M%S)"
```

Use `deploy/staging_rollout.sh plan` for a read-only preflight. If a partial rollout fails, fix the specific error, then use `deploy/staging_rollout.sh apply <verified-backup-directory>` to continue with the existing verified archive. Record the final migration count from the release notes and the three active Edge functions. The workflow uses local credentials for deployment. GitHub hosts the code, public artifacts and automated checks.

If the local Supabase CLI also needs the database password, use a private shell prompt before the rollout and clear the variable afterward.

```sh
read -rsp 'Staging database password: ' SUPABASE_DB_PASSWORD
printf '\n'
export SUPABASE_DB_PASSWORD
# Run the rollout or retry command, then clear the temporary credential.
unset SUPABASE_DB_PASSWORD
```

## 2. Set up test identities and verify cash orders

In the existing project, create or designate two separate confirmed test customers and one confirmed test staff account. Grant staff only to the intended identity. For a test account without SMTP, use the dashboard’s confirmation option when creating it. Use disposable addresses and a separate browser profile for each role. [Staff setup](../supabase/README.md#local-supabase)

Run the cash acceptance command with the same public key. Enter the three test accounts at the local prompts. It uses the existing Udhna Gam sample zone unless you provide `BAKERY_QA_ZONE_ID` and the corresponding synthetic `BAKERY_QA_ADDRESS_LINE`. Schedule this run during a staging test window since it creates a temporary active product, a synthetic address and four clearly marked cash records. It archives the test product and leaves the order ledger intact. Release or cancel any remaining marked open records if the run reports that cleanup could not complete.

```sh
export SUPABASE_PROJECT_REF=xioavpiakcvwxumpwvoe
python3 deploy/staging_acceptance.py --prepare --execute
```

The runner checks customer address and order isolation, staff-only operations, server prices and delivery fees, pickup, COD, proof of delivery, counter billing, order retry and inventory deductions and restoration. In the signed APK, verify sign-in, order tracking and the counter workflow on an Android phone. Test scanning and receipt printing with the shop’s actual equipment. [APK download](https://raw.githubusercontent.com/Ankit1433/MamadevBakery/release-1.3.0-assets/Mamadev-Bakery-1.3.0-staging-arm64.apk)

## 3. Enable Web and staged integrations when you are ready

- Provide the approved staging HTTPS hostname and access to an existing static host or Docker host and its DNS. Once Web is hosted, configure the exact Supabase Auth Site URL and recovery redirect. Enter SMTP credentials into Supabase and verify registration and recovery with a disposable inbox. [Web and HTTPS setup](STAGING_WEB.md)
- Install the four staging scheduler definitions in the existing project. The jobs start paused. Use disposable consented accounts to test weekly orders and birthday reminders before activation. [Scheduler setup](STAGING_PROVIDERS.md#install-and-activate-jobs)
- For online checkout, authorize a Razorpay test account and add its test key pair and webhook information to the existing Supabase project. For push, register the staging app in Firebase and add its server credential directly to Supabase Edge Secrets. Only those optional integrations need new feature-enabled client builds. [Provider test setup](STAGING_PROVIDERS.md)

Record the revision, migration count, restore check, browser and device used, and outcome. Keep account credentials and callback URLs out of evidence. Check the release gates before enabling production. [Production launch checklist](LAUNCH_CHECKLIST.md)
