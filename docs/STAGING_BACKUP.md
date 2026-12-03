# Verify the existing staging database backup

Keep the archive on an encrypted local volume outside the Git checkout. It contains database records including Auth data. Store it alongside the release revision and back up the `product-images` object contents separately if the bucket contains uploads. The archive includes Storage metadata, application data, policies and migration history. Provider settings, secrets, scheduled jobs and Storage object contents need their own recovery records. [Recovery guide](RECOVERY.md)

## Connect the local backup tooling

Use PostgreSQL 17 client tools and a local Docker daemon. In **Connect** for the existing project, select **Session pooler** if the operator machine needs IPv4, or use **Direct connection** with IPv6. Set up a PostgreSQL service named `mamadev-staging` in a local `pg_service.conf` with the exact host, port `5432`, database `postgres`, and user shown in Connect. For a session pooler the user includes the project reference. Set `sslmode=verify-full` and use the provider certificate chain or the system trust store supported by your libpq installation. Use a protected PostgreSQL password file or the local password prompt.

The staging release command captures the backup and runs an isolated restore before applying schema changes. To perform the steps individually, run them from the repository root with a fresh backup path outside the checkout.

```sh
export PGSERVICE=mamadev-staging
backup_dir=../mamadev-staging-backup-$(date +%Y%m%d-%H%M%S)
deploy/staging_backup.sh capture xioavpiakcvwxumpwvoe "$backup_dir"
deploy/staging_backup.sh verify "$backup_dir"
deploy/staging_backup.sh check xioavpiakcvwxumpwvoe "$backup_dir"
```

The verify command restores into a disposable PostgreSQL 17 container with no host port or network. It checks migration history, Auth and Storage metadata, inventory and order history tables, order access controls, and the anonymous catalogue. If it reports a missing Supabase-specific extension or database role, use an approved compatible local PostgreSQL 17 image via `BAKERY_RESTORE_IMAGE` and rerun verification. The release gate requires a passing restore for the exact checksummed archive. [Supabase connection settings](https://supabase.com/docs/guides/database/connecting-to-postgres)
