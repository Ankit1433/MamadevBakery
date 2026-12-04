# Mamadev Bakery hosted staging acceptance

Use the existing Supabase project `xioavpiakcvwxumpwvoe`. The latest operator report is 39 migrations. The v1.4.0 release upgrades that baseline to 49 migrations. Record the actual migration count and use the matching upgrade file or the guarded CLI rollout. It checks the exact target and committed migrations, preserves data and disables seed application. Real provider tests use staging credentials and disposable test accounts. [Versioned builds](https://github.com/Ankit1433/MamadevBakery/tree/release-1.4.0-assets)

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

Use two dedicated confirmed customers and separate owner, cashier, and inventory accounts. Store their ten `TEST_*` bindings in the secure runtime, limited to the existing staging host. Use approved individual role grants after reviewing the staff matrix. [Staff permissions](PERMISSIONS.md)

Run the Auth and permission preflight first. It uses the existing project publishable key and writes only sanitized outcomes to its report. For a subsequent approved cash acceptance run, add `--execute-cash` and configure `BAKERY_QA_ZONE_ID` and `BAKERY_QA_ADDRESS_LINE` if the default sample zone does not apply. The runner generates a dedicated test product and address and archives or removes them during cleanup. Completed ledger records remain identifiable for reconciliation.

```sh
export SUPABASE_PROJECT_REF=xioavpiakcvwxumpwvoe
python3 -B deploy/hosted_acceptance.py --report hosted-acceptance.md
```

The optional `--execute-growth` switch uses explicitly marked fixture IDs for membership, loyalty and society scenarios. Each fixture is scoped to the dedicated accounts and checked before transactions. Staff roles, fixture creation and any feature flag changes require their approved staging setup. Keep payment, push and automated external reminders disabled. [Hosted evidence](HOSTED_ACCEPTANCE.md)

## 3. Enable Web and staged integrations when you are ready

- Provide the approved staging HTTPS hostname and access to an existing static host or Docker host and its DNS. Once Web is hosted, configure the exact Supabase Auth Site URL and recovery redirect. Enter SMTP credentials into Supabase and verify registration and recovery with a disposable inbox. [Web and HTTPS setup](STAGING_WEB.md)
- Install the four staging scheduler definitions in the existing project. The jobs start paused. Use disposable consented accounts to test weekly orders and birthday reminders before activation. [Scheduler setup](STAGING_PROVIDERS.md#install-and-activate-jobs)
- For online checkout, authorize a Razorpay test account and add its test key pair and webhook information to the existing Supabase project. For push, register the staging app in Firebase and add its server credential directly to Supabase Edge Secrets. Only those optional integrations need new feature-enabled client builds. [Provider test setup](STAGING_PROVIDERS.md)

Record the revision, migration count, restore check, browser and device used, and outcome. Keep account credentials and callback URLs out of evidence. Check the release gates before enabling production. [Production launch checklist](LAUNCH_CHECKLIST.md)
