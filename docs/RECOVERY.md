# Backup and recovery

Use the hosted Supabase backup facilities available to your plan or a protected logical archive for local and self-managed instances. Include database records and policies, actual Storage object contents, app release revision, and the server configuration needed to reconstruct the deployment. Database backup archives contain private customer and staff records. Restrict access and keep an encrypted copy away from the live VM.

## Logical backup for a local or self-managed database

Use a PostgreSQL client matching the server's major version. Store connection settings in a PostgreSQL service and pass credentials through a protected `PGPASSFILE`, a secure prompt, or the platform's secret store. Choose the direct database connection or a session-mode pooler. Use certificate validation for remote connections.

```sh
umask 077
backup_dir="$PWD/../bakery-backup-$(date -u +%Y%m%dT%H%M%SZ)"
mkdir -p "$backup_dir"
PGSERVICE=bakery-source pg_dump --format=custom --no-owner \
  --file "$backup_dir/bakery.dump"
pg_restore --list "$backup_dir/bakery.dump" > "$backup_dir/archive-contents.txt"
git rev-parse HEAD > "$backup_dir/app-revision.txt"
(cd "$backup_dir" && sha256sum bakery.dump app-revision.txt > SHA256SUMS)
```

Use the provider's protected Storage export or an authorized S3-compatible backup profile to copy the `product-images` contents to the protected backup. Keep the bucket names and paths. Take a consistent copy of database metadata and objects within the same backup window. Record the backup timestamp, active integrations, secret names and deployment revision without copying secret values into the archive manifest.

For migrating between hosted Supabase projects, use Supabase's documented managed backup or CLI restore procedure. It accounts for existing platform-managed schemas and roles. [Supabase backup and restore](https://supabase.com/docs/guides/platform/migrating-within-supabase/backup-restore)

## Restore into an isolated target

The following command is for a fresh, compatible local database with PostgreSQL roles already present. The hosted procedure must account for platform-managed schemas. Keep the restore target out of production DNS and leave payment and outbound notification jobs stopped while verifying it.

```sh
(cd "$backup_dir" && sha256sum -c SHA256SUMS)
PGSERVICE=bakery-empty-restore pg_restore --no-owner --exit-on-error \
  --single-transaction --dbname='service=bakery-empty-restore' "$backup_dir/bakery.dump"
```

Restore Storage objects and reapply approved environment values through the secrets store. Install the app revision matching the archive. Validate the restored state with a staff test account and a customer account. Check catalogue and images, stock batches and movements, open orders and their histories, payment totals and pending reservations, and private records across two test users. Reconcile orders occurring after the backup with the original store and provider transaction records before resuming jobs or customer traffic.

Perform a staging drill before a release requiring a schema change. Record the archive time, restore duration and latest recovered transaction. Rollback of the web image alone cannot revert database changes. Use compatible migrations or a separately authorized recovery after identifying newer records that need reconciliation.

## Automated disposable drill

This command creates a test order, backs up a disposable PostgreSQL 17 database, restores into a second database and checks the receipt, history, stock and role enforcement. It then reruns the regression suite against the restored database.

```sh
scripts/qa/db-docker.sh --verify-restore
```

Run `scripts/qa/db-docker.sh --verify-api --verify-restore --verify-upgrade` for an advanced release. It verifies both the exact 21-migration hosted baseline and the 30-migration v1.2 baseline. Separate populated databases preserve order, identity, stock, and v1.2 offline and credit records through the incremental migrations. Keep the operator backup gate before altering the hosted schema. Roll back the client by publishing a corrected build with a higher Android build number. Leave database restoration to the reviewed recovery procedure after checking which newer orders and stock changes need reconciliation.

The drill validates the database mechanics with Supabase component stubs. It can run without production credentials. A staging restore with actual Auth, Storage and Realtime verifies the service configuration. [QA guide](QA.md)

## Staging capture and resume

The staging helper writes a verified-format archive to a new directory and checks that the source migration history stayed stable during capture. It publishes the directory only after the archive can be listed and the metadata is checksummed. The isolated restore test checks row security and client grants on the operational ledgers it finds.

For a fresh rollout, the verified archive's migration history must exactly match the live pre-apply history. To resume a reviewed interrupted rollout, use the original restore-verified archive with `deploy/staging_rollout.sh apply BACKUP_DIR`. Its migration history must be a prefix of the current history for that same project. Record the interrupted batch, confirm which migrations ran, and keep any newer accepted orders and ledger entries available for reconciliation. [Staging runbook](STAGING_RUNBOOK.md)
