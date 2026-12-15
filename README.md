# Full `/srv` Backup

Bash script that backs up the entire `/srv` directory on a Linux server without stopping services. It produces a timestamped `.tar.gz` archive under `/backup`.

Main file: `srv-backups.sh`

---

## Overview

| Item | Value |
|------|--------|
| Backup source | `/srv` |
| Archive destination | `/backup/srv_full_YYYY-MM-DD_HHMM.tar.gz` |
| Logs | `/srv/logs/backups/srv_backup_YYYY-MM-DD_HHMM.log` |
| Concurrency lock | `/var/run/srv-backup.lock` |
| Retention | 14 days (`RETENTION_DAYS`) |
| Minimum free space | 25 GB (`MIN_FREE_GB`) |
| Archive permissions | `600` (owner read/write only) |

The script runs with low CPU/IO priority (`nice` and `ionice`) to reduce impact on live services. It uses `--one-file-system` so the backup stays on the `/srv` mount and does not follow other mounts.

---

## Prerequisites

- Linux with Bash
- **root** privileges (the script refuses to run otherwise)
- Standard tools: `tar`, `gzip`, `flock`, `nice`, `ionice`, `df`, `find`
- Directory `/srv` must exist
- Enough free space on the backup destination (`/backup`) — at least 25 GB by default (configurable)

---

## Installation

### 1. Copy the script onto the server

Suggested path (matches the comment inside the script):

```bash
sudo mkdir -p /srv/scripts
sudo cp srv-backups.sh /srv/scripts/srv-backup.sh
```

You may keep the filename as `srv-backups.sh`; just make sure cron and your commands use the real path.

### 2. Set ownership

The script should be owned by root so only an administrator can modify it:

```bash
sudo chown root:root /srv/scripts/srv-backup.sh
```

### 3. Set `chmod` (important)

#### The script itself

```bash
sudo chmod 750 /srv/scripts/srv-backup.sh
```

| Digit | Meaning |
|-------|---------|
| `7` (owner = root) | read + write + execute |
| `5` (group) | read + execute (no write) |
| `0` (others) | no access |

Why `750`?

- It must be **executable** (`x`) so it can run via `sudo` or cron.
- It must not be writable by unprivileged users, so backup paths and logic cannot be tampered with.
- `755` also works, but everyone can read the script; for a system script, `750` is safer.
- `700` restricts read/execute to root only; use `750` if you want an admin group to read/run it without write access.

**Recommended for the script: `750` with owner `root:root`.**

#### Backup destination directory (`/backup`)

Archives often contain sensitive application data; only root should access them:

```bash
sudo mkdir -p /backup
sudo chown root:root /backup
sudo chmod 700 /backup
```

`700` means only root can list or create files inside `/backup`.

#### Log directory

```bash
sudo mkdir -p /srv/logs/backups
sudo chown root:root /srv/logs/backups
sudo chmod 750 /srv/logs/backups
```

The script creates this path if missing; setting it manually on first deploy is still recommended.

#### Generated archive files

After a successful backup, the script applies:

```bash
chmod 600 "$ARCHIVE_PATH"
```

So only the owner (root) can read or write the `.tar.gz` file — group and others get no access. This is intentional and normally needs no manual change.

#### Permission summary

| Path / object | Owner | Recommended chmod | Notes |
|---------------|-------|-------------------|--------|
| `/srv/scripts/srv-backup.sh` | `root:root` | `750` | Executable for root (and group if needed) |
| `/backup` | `root:root` | `700` | Protects archives |
| `/srv/logs/backups` | `root:root` | `750` | Backup logs |
| `srv_full_*.tar.gz` | `root:root` | `600` | Set automatically by the script |
| `/var/run/srv-backup.lock` | root (at runtime) | usually automatic | Prevents concurrent runs |

Quick check:

```bash
ls -l /srv/scripts/srv-backup.sh
ls -ld /backup /srv/logs/backups
ls -l /backup/srv_full_*.tar.gz
```

Expected output looks like:

```text
-rwxr-x--- 1 root root ... /srv/scripts/srv-backup.sh
drwx------ 2 root root ... /backup
drwxr-x--- 2 root root ... /srv/logs/backups
-rw------- 1 root root ... /backup/srv_full_2026-03-15_0130.tar.gz
```

---

## Usage

Manual run:

```bash
sudo /srv/scripts/srv-backup.sh
```

If run without root, you get:

```text
This script must be run as root.
```

On success, terminal and log output look similar to:

```text
[2026-03-15 01:30:01] Free space on /backup: 120G
[2026-03-15 01:30:01] Starting backup of /srv -> /backup/srv_full_2026-03-15_0130.tar.gz
[2026-03-15 01:45:22] Backup completed: /backup/srv_full_2026-03-15_0130.tar.gz (18G)
[2026-03-15 01:45:22] Done.
```

---

## Scheduling with cron

For a nightly backup (e.g. 02:00 every day):

```bash
sudo crontab -e
```

Example line:

```cron
0 2 * * * /srv/scripts/srv-backup.sh >> /srv/logs/backups/cron.log 2>&1
```

Notes:

- Use root’s crontab (`sudo crontab -e`) because the script requires root.
- Keep the script path consistent with where you installed it.
- The `flock` lock prevents overlapping runs; if a previous backup is still running, the new run exits with an error.

---

## Configuration

Near the top of the script:

```bash
BACKUP_DIR="/backup"           # where archives are stored
SOURCE_DIR="/srv"              # backup source
LOG_DIR="/srv/logs/backups"    # log directory
LOCK_FILE="/var/run/srv-backup.lock"
RETENTION_DAYS=14              # delete archives older than N days
MIN_FREE_GB=25                 # minimum free space required (GB)
```

Before changing `BACKUP_DIR`, ensure the destination volume has enough capacity and that `chmod`/`chown` match the recommendations above.

---

## How the backup works

Core behavior:

- `nice -n 19` and `ionice -c 3`: lowest practical CPU and IO priority
- `tar --create --gzip`: create a gzip archive
- `--one-file-system`: stay on the `/srv` filesystem only
- `--warning=no-file-changed`: tolerate files changing during a live backup
- `--ignore-failed-read`: skip unreadable files instead of aborting entirely
- `--exclude='*.tmp'`: ignore temporary files
- Write first to a temporary `.*.tmp` file, then `mv` to the final name (so a partial archive is not treated as a complete backup)

`tar` exit codes:

- `0`: full success
- `1`: file-change warnings during backup (normal on a live server; the script continues and logs a WARNING)
- `> 1`: failure; the temp file is removed and the script exits with that code

---

## Retention

After each successful backup, `srv_full_*.tar.gz` files older than `RETENTION_DAYS` are deleted from `/backup`. Default is 14 days.

Change `RETENTION_DAYS` in the script to adjust how long archives are kept.

---

## Restore

**Warning:** Restoring onto a live `/srv` can break running services. Prefer extracting to a temporary path for inspection, or restore during a maintenance window.

Extract to a temporary path for inspection:

```bash
sudo mkdir -p /tmp/srv-restore-test
sudo tar -xzf /backup/srv_full_YYYY-MM-DD_HHMM.tar.gz -C /tmp/srv-restore-test
ls /tmp/srv-restore-test/srv
```

Restore directly to the root filesystem (only when you are sure):

```bash
sudo tar -xzf /backup/srv_full_YYYY-MM-DD_HHMM.tar.gz -C /
```

Because the archive is created with `-C / srv`, paths inside are relative as `srv/...`, so extracting with `-C /` restores under `/srv` again.

---

## Troubleshooting

| Problem | Likely cause | What to do |
|---------|--------------|------------|
| `This script must be run as root.` | Not running as root | Run with `sudo` or from root’s cron |
| `Not enough free space` | Free space on `/backup` below `MIN_FREE_GB` | Free disk space or lower `MIN_FREE_GB` deliberately |
| `Another backup is already running.` | Lock is held | Wait for the previous run; a dead process normally releases the lock on exit |
| `Permission denied` on the script | Missing execute bit | `sudo chmod 750` on the script |
| Archives readable by other users | Wrong perms on `/backup` or archives | Set `/backup` to `700` and archives to `600` |
| `tar failed` | Read/disk errors | Check that day’s log under `/srv/logs/backups` |

---

## Security

- `/srv` archives often include app data, configs, and secrets; keep files at `600` and `/backup` at `700`.
- Keep the script owned by root and not writable by others (`750` or `700`).
- Prefer storing backups on a separate disk/partition from the primary service disk, and copy off-site when possible.
- This script is a compressed snapshot of `/srv`, not a full disaster-recovery plan by itself.

---

## License

See `LICENSE` for license details.
