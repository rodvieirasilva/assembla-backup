# Assembla Backup

Archive every project from an Assembla account: space metadata via the Assembla API, full Subversion repository dumps, and an optional conversion of those dumps into ready-to-use Git repositories.

## What it does

- `backup-assembla.sh`
  1. Lists every Space through the [Assembla v1 API](https://api-docs.assembla.cc/).
  2. Saves each Space's metadata, repository tool URLs, tickets and file metadata as JSON.
  3. Dumps every Subversion repository with `svnrdump` (also tries the default SVN path for old Trac spaces).
  4. Falls back to a Git-over-SSH clone if an SVN dump fails.
- `convert-to-git.sh`
  1. Loads each SVN dump into a temporary local repository.
  2. Detects the layout (`trunk`/`branches`/`tags` or flat).
  3. Runs `git svn clone` with full history into `backups/assembla/git/<name>`.
  4. Turns SVN tag branches into real Git tags.

The original SVN dumps are kept untouched, so the Git repositories are an extra copy, not a replacement.

## Requirements

- `curl` and `jq`
- `subversion` (`svn`, `svnrdump`, `svnadmin`) for the repository dumps
- `git` with the `git svn` subcommand for the conversion
- optional: `gitleaks` (via `mise`) to scan for leaked secrets

## Setup

```bash
cp .env.example .env
$EDITOR .env   # fill in your Assembla API key and SVN credentials
```

`ASSEMBLA_KEY`, `ASSEMBLA_KEY_SECRET` and `ASSEMBLA_KEY_NAME` come from your Assembla account's API keys. The SVN dumps additionally need your Assembla account login in `SVN_USER` / `SVN_PASSWORD` (API keys are not accepted by the SVN server).

## Usage

```bash
./backup-assembla.sh              # API data + SVN dumps
./backup-assembla.sh --api-only   # only the API data
./convert-to-git.sh              # convert every dump
./convert-to-git.sh myproject    # convert only one
```

With [mise](https://mise.jdx.dev/):

```bash
mise run backup
mise run convert
mise run verify
```

## Output

Everything lands in one folder, reused across runs:

```
backups/assembla/
├── spaces.json                 # all spaces
├── spaces/<space>/             # per-space metadata, repo URLs, tickets, documents
├── svn/<space>.dump            # full SVN repository dumps
├── git/<space>/                # converted Git repositories
├── backup.log                  # appended run log
└── SHA256SUMS                  # checksums of the dumps
```

## Security

- `.env` is git-ignored and must never be committed; only `.env.example` is tracked.
- `backups/` is git-ignored: the archive stays on your own storage.
- `mise run verify` runs `gitleaks` over the working tree.

## Limitations

- Wiki pages and binary files are not exposed through the API. Use *Space Settings → Backup and Data Export* in the Assembla UI for those.
- The SVN server only accepts your Assembla account credentials, not the API keys.
