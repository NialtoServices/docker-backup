# Docker container for coherent multi-source backup

A container that snapshots one or more databases **together with** the file assets they belong to — the DB dumps and the files land in the same restic snapshot, rsync run, or rclone sync. Built for the case where restoring an application (WordPress, Directus, Rails, …) requires the database and its uploads/config to match in time.

One backup run can fan out to any combination of **restic** (snapshot-based with dedup), **rsync**, and **rclone** (tree mirrors).

## Image tags

| Tag | Contents |
|---|---|
| `files` | No database clients — pure file-level backup. |
| `mariadb-10.11`, `mariadb-11.4` | Adds `mariadb-client` pinned to that MariaDB line. |
| `postgresql-14`, `postgresql-15`, `postgresql-16`, `postgresql-17`, `postgresql-18` | Adds `postgresql-client` pinned to that major. |

Pick the tag that matches the database you're backing up. The tag determines what's in the image; *which* specific DB instance to dump is configured at runtime via secret files (see below).

> **Not MariaDB or PostgreSQL?** For Oracle MySQL use [docker-mysql-backup](https://github.com/NialtoServices/docker-mysql-backup) — MariaDB's client isn't reliable against modern MySQL. For single-database-to-one-rclone-target backups with per-file timestamped retention, use [docker-mariadb-backup](https://github.com/NialtoServices/docker-mariadb-backup) or [docker-postgres-backup](https://github.com/NialtoServices/docker-postgres-backup) — those have a different output shape that doesn't fit this container's tree-based model.

## Quick start

A minimal `docker-compose.yml` that backs up a MariaDB database plus some files to a local restic repo:

```yaml
services:
  backup:
    image: ghcr.io/nialtoservices/backup:mariadb-11.4
    restart: unless-stopped
    environment:
      BACKUP_SCHEDULE: '0 3 * * *'
      TZ: Europe/London
    secrets:
      - mariadb_app
      - restic_local
    volumes:
      - restic-cache:/root/.cache/restic
      - restic-repo:/repo
      - app-uploads:/mnt/uploads:ro

secrets:
  mariadb_app:
    file: ./secrets/mariadb_app
  restic_local:
    file: ./secrets/restic_local

volumes:
  restic-cache:
  restic-repo:
  app-uploads:
```

Create `./secrets/mariadb_app`:

```sh
MARIADB_HOST=mariadb.example.internal
MARIADB_PORT=3306
MARIADB_USER=backup
MARIADB_PASSWORD='xxxxx'
```

Create `./secrets/restic_local`:

```sh
RESTIC_REPOSITORY=local:/repo
RESTIC_PASSWORD='xxxxx'
RESTIC_KEEP_DAILY=7
RESTIC_KEEP_WEEKLY=4
```

Start the container, initialise the restic repository, run a first backup:

```sh
docker compose up -d
docker compose exec backup restic-env local restic init
docker compose exec backup backup
```

The cron schedule takes over from there. `docker compose exec backup restic-env local restic snapshots` will list what's in the repo.

## Configuration

### Backup sources

Every variant captures files; the DB variants add dump support on top.

**Files** — mount the paths you want backed up under `$BACKUP_SOURCE` (default `/mnt`). Anything in the tree beneath is captured.

```yaml
volumes:
  - /srv/app/uploads:/mnt/uploads:ro
  - /srv/app/config:/mnt/config:ro
```

DB dumps (below) are staged into `$BACKUP_SOURCE/databases/` before each run, so they're part of the same tree the destinations see.

Per-database settings live in shell-sourced files under `/run/secrets/`. Each file defines one logical *environment*; drop more files to back up more environments (all captured in the same snapshot).

**MariaDB** — `/run/secrets/mariadb_<name>`:

```sh
MARIADB_HOST=mariadb.example.internal
MARIADB_PORT=3306
MARIADB_USER=backup
MARIADB_PASSWORD='xxxxx'

# Optional. Without this, all non-system databases are auto-discovered.
# MARIADB_DATABASES="app_prod app_staging"

# Optional. Override the default of skipping information_schema/performance_schema/sys/mysql when auto-discovering.
# MARIADB_SKIP_DEFAULT_DATABASES=false
```

Dumps land at `/mnt/databases/mariadb/<name>/<db>.sql`.

**PostgreSQL** — `/run/secrets/postgresql_<name>`:

```sh
PGHOST=postgres.example.internal
PGPORT=5432
PGUSER=backup
PGPASSWORD='xxxxx'
PGDATABASE=postgres   # used only to open the discovery connection

# Optional. Without this, all non-template databases are auto-discovered.
# PGDATABASES="app_prod app_staging"

# Optional. Override the default of skipping postgres/template0/template1 when auto-discovering.
# POSTGRES_SKIP_DEFAULT_DATABASES=false
```

Dumps land at `/mnt/databases/postgresql/<name>/<db>.dump` (restic custom format).

### Backup destinations

Each destination is a shell-sourced secret file under `/run/secrets/`. Drop as many as you like — each run fans out to all of them.

**Restic** — `/run/secrets/restic_<name>` — snapshot-based with dedup and built-in history:

```sh
RESTIC_REPOSITORY=b2:my-bucket:/backups
RESTIC_PASSWORD='xxxxx'

# Backend credentials pass through to restic natively. Examples:
# B2_ACCOUNT_ID=xxx
# B2_ACCOUNT_KEY=xxx
# AWS_ACCESS_KEY_ID=xxx
# AWS_SECRET_ACCESS_KEY=xxx

# Retention policy (any subset). If none are set the repo is never pruned.
# RESTIC_KEEP_LAST=7
# RESTIC_KEEP_HOURLY=24
# RESTIC_KEEP_DAILY=14
# RESTIC_KEEP_WEEKLY=8
# RESTIC_KEEP_MONTHLY=12
# RESTIC_KEEP_YEARLY=3
# RESTIC_KEEP_WITHIN=30d
```

**Rsync** — `/run/secrets/rsync_<name>` — SSH-based tree mirror:

```sh
RSYNC_DESTINATION=user@host.example.internal:/backups/app
```

SSH reachability is provided by three shared secrets:
- `ssh_config` → `~/.ssh/config`
- `ssh_known_hosts` → `~/.ssh/known_hosts`
- `ssh_key_*` → referenced from `ssh_config` (e.g. `IdentityFile /run/secrets/ssh_key_id_ed25519`)

**Rclone** — `/run/secrets/rclone_<name>` — tree mirror to any rclone-supported remote:

```sh
RCLONE_DESTINATION=b2:my-bucket/backups
```

The rclone config itself is loaded from `$RCLONE_CONFIG` (default `/root/.config/rclone/rclone.conf`) — mount it in, or run `docker exec -it <container> rclone config` with a persistent volume at that path.

#### Choosing between them

- **restic** is snapshot-based with content-addressable dedup. Every run produces a browseable, restorable snapshot; history lives inside the repo regardless of what the backend supports. Retention is expressed with `RESTIC_KEEP_*`.
- **rsync** and **rclone** are tree mirrors — the destination is an exact copy of `$BACKUP_SOURCE` after each run. Deletions at the source propagate. History comes from the target backend's own versioning (Backblaze B2 file versions, S3 versioned buckets, filesystem snapshots on an SSH destination) or not at all.

Reach for restic when you want history without trusting the target. Use rsync or rclone when the target already has its own versioning and you want a direct mirror. You can enable all three simultaneously.

### Runtime environment variables

| Variable | Default | Description |
|---|---|---|
| `BACKUP_SCHEDULE` | `0 0 * * *` | Cron schedule for the backup job. |
| `BACKUP_SOURCE` | `/mnt` | Path to back up — DB dumps are staged to `$BACKUP_SOURCE/databases/`, and this tree is what the destinations see. |
| `RCLONE_CONFIG` | `/root/.config/rclone/rclone.conf` | Path to the rclone configuration file. |
| `NOTIFY_FAILURE_WEBHOOK_URL` | | Webhook URL for failure notifications (Discord-compatible). |
| `NOTIFY_FAILURE_USERNAME` | | Username for failure notifications. |
| `TZ` | | Timezone for cron and log timestamps. |

## Operations

### Running a backup manually

```sh
docker exec <container> backup
```

A run always processes every configured destination. To disable a destination temporarily, remove its secret file and restart the container.

### Interactive or one-shot restic

The `restic-env <name>` wrapper loads a restic repo's credentials from its secret file. Pass a command after the environment name to run it once, or omit the command to drop into an ash shell with the environment pre-loaded.

```sh
# One-shot:
docker exec <container> restic-env mybucket restic snapshots
docker exec <container> restic-env mybucket restic ls latest
docker exec <container> restic-env mybucket restic restore latest --target /tmp/restored

# Interactive:
docker exec -it <container> restic-env mybucket
# prompt becomes `(mybucket) $ ` — run any restic commands from here
```

### Retention and snapshot pinning

Scheduled backups are tagged `automated`. The `RESTIC_KEEP_*` retention policy is scoped to that tag (via `restic forget --tag automated`), so snapshots with any other tag are never auto-pruned.

To create a snapshot that survives retention indefinitely (e.g. a pre-migration pin), tag it with anything else:

```sh
docker exec <container> restic-env mybucket restic backup --tag before-upgrade --host my-app /mnt
```

To filter only the automated snapshots in a listing:

```sh
docker exec <container> restic-env mybucket restic snapshots --tag automated
```

### Periodic integrity verification

Repository integrity checks (`restic check`, or `restic check --read-data-subset=X%` for bit-rot detection) are not run as part of every backup — they're slow and the right cadence is weekly or monthly. Run them from host cron on your own schedule:

```sh
docker exec <container> restic-env mybucket restic check
```

## Before you deploy

Four points worth reading before shipping this into production.

### Mount a persistent restic cache

Restic keeps a local index at `~/.cache/restic`. Without a persistent volume there, the index is re-fetched from the remote on every run — fine for small repositories, painfully slow and bandwidth-hungry for larger ones. You can skip this if you don't use restic destinations.

```yaml
volumes:
  - restic-cache:/root/.cache/restic
```

### Prune is deferred

Retention is enforced in two phases. `restic forget` runs inline with each per-repo backup (fast — just updates the snapshot list), and `restic prune` runs in a separate pass at the very end of the run. This means the rsync and rclone mirror destinations aren't stuck waiting behind restic's pack-file rewrites. Expect the `pruning restic repository …` log lines at the tail of the run, not interleaved with backups.

### Concurrent runs are rejected

A lockfile prevents two `backup` invocations from running simultaneously. Manually kicking off a backup while cron is mid-run exits with `FATAL: another backup is already running`. This is intentional — don't try to work around it by removing the lockfile.

### Scope per application, not per host

The container holds credentials for every DB environment and every destination configured on it — compromise of the backup container equals compromise of everything it can reach. Keep one backup container per **application group**, not one per host: a WordPress stack's backup container holds only its MariaDB credentials and its own restic repo credentials, not credentials for unrelated services. Smaller blast radius.

## License

Apache-2.0 — see the `LICENSE` file.
