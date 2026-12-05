# recruitments-legacy-env

Composite GitHub Action that builds the legacy **ucdavis/Recruitments** web app (ASP.NET WebForms, .NET 4.0)
on a GitHub-hosted `windows-2022` runner and runs it in IIS, so later steps in the same job can test it
(e.g. with Playwright). Everything is local and synthetic: SQL Server Express, a fake CATBERT role database,
a fake CAS login server, and smtp4dev catching all mail. No UC Davis service is contacted.

## Usage

```yaml
jobs:
  parity:
    runs-on: windows-2022
    steps:
      - id: legacy
        uses: schraj/recruitments-legacy-env@v2
        # with:
        #   recruitments-commit: 31ee8826a09bb038e68071ad43d3cc35d56a73be   # default
        #   smoke: 'true'                                                    # default; fails the step on any failed check
      - run: echo "${{ steps.legacy.outputs.base-url }}"
```

The repo is private; it is usable from the owner's other private repositories (Actions access level "user").

| Output | Value |
|---|---|
| `base-url` | `http://localhost` |
| `cas-url` | `https://localhost/cas` (self-signed cert, ignore HTTPS errors) |
| `mail-url` | `http://localhost:5000` (smtp4dev UI and `/api/messages`; SMTP on `localhost:25`) |

Staff login without the redirect dance:
`https://localhost/cas/devlogin?username=admin01&returnUrl=/Authorized/AdminIndex.aspx&app=http://localhost`.
Synthetic users are listed in `scripts/fake-cas/users.json`. The full CAS redirect also works, because the hosts file
points `cas.ucdavis.edu` at the runner.

Takes about 8 minutes (SQL Server Express install ~3 min, IIS feature ~1 min, build ~1 min).

## What it runs

`scripts/bootstrap.ps1` (IIS, SQL Server Express `.\SQLEXPRESS` with named pipes, go-sqlcmd, nuget, smtp4dev), then
`00-prereqs` → `01-build` → `02-catbert` → `03-database` → `04-config` → `05-iis` → `fake-cas/Install-FakeCas.ps1` →
`06-seed` → `07-smoke`. These are the scripts used on the Azure test VM; CI-specific changes are marked `# CI:`.
`08-reset-all.ps1` restores the seeded state between test runs in the same job.

`07-smoke.ps1` is a liveness check only: it confirms the environment is up, not that the app behaves correctly.
It checks that the site answers without a server error page, the public page lists seeded data, a staff
(fake CAS dev) login and an applicant forms login succeed, and the fake CAS and the mail sink answer.
Exit code = number of failed checks.

`.github/workflows/selftest.yml` runs the action plus a small Playwright check.
