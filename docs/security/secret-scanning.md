# Secret scanning

How secrets are kept out of this repository (HC-02, HC-05).

## Layers

| Layer | Where | What it does |
|---|---|---|
| pre-commit | `.pre-commit-config.yaml` | gitleaks + `detect-private-key` on staged files, before a commit exists |
| CI gate | `.github/workflows/secret-scan.yml` → `gitleaks / diff` | scans only the new commits of a PR or push and **fails** on any finding; required check on `main` |
| History report | same workflow → `gitleaks / full history` | weekly scan of the whole history, **report only** |

Both layers use `.gitleaks.toml`: the default gitleaks rules plus two rules for
plain passwords (dotenv variables and MS SQL connection strings). The default
rules alone found 0 of the 4 real leaks below.

## Setup (once per clone)

```bash
pre-commit install
```

## Known historical findings

All come from the upstream initial commit `8bd8098` and are public in the
course repository and every fork. Treat these values as burned: never reuse
them on any environment.

| File | Rule | Status |
|---|---|---|
| `.env` | `env-password-var` | removed from tracking in HC-02 (PR #1) |
| `Streetcode/Streetcode.WebApi/appsettings.json` | `mssql-connstring-password` | to move into env vars / secret store (HC-11) |
| `Streetcode/Streetcode.WebApi/appsettings.Local.json` | `mssql-connstring-password` | HC-11 |
| `Streetcode/Streetcode.WebApi/appsettings.IntegrationTests.json` | `mssql-connstring-password` | HC-11 |

Any finding in the weekly history report that is not in this table needs triage.

## If a secret is committed

1. Treat it as compromised: rotate it first.
2. Remove it from the branch and add a placeholder to the matching example file.
3. Record it in the table above.
