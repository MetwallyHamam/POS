# BH-DOC-009 — Deployment and Maintenance Architecture

Version 0.1 | IIS publication for the frontend and backend and Microsoft SQL Server are required. Validate component versions and the proposed topology in S0.

## Topology
The proposed topology uses IIS over HTTPS to serve the built frontend and reverse-proxy `/api` and supported WebSockets to Python ASGI server (Uvicorn proposed) bound to loopback. SQL Server via supported ODBC; Python service, job worker and update agent run under dedicated Windows identities. Device agent runs on authorized workstation. No public SQL or backend port. DEV/QA/UAT/PILOT/PROD isolated with separate credentials and databases. On-premises-first; centralized branch access via secured connectivity; branch-local topology remains a decision.

## Installation runbook
1. Verify supported Windows/IIS, reverse proxy modules, TLS, Python, SQL/ODBC, disk and service accounts.
2. Create application directories, ACLs, database and least-privilege identities; store secrets outside Git.
3. Deploy signed/versioned backend package and locked dependencies; frontend built in CI, no production Node requirement unless explicitly needed.
4. Run approved migrations under separate identity; seed roles/translations without default passwords.
5. Configure IIS routing, headers, TLS, service wrappers and firewall; register worker and scheduler.
6. Verify that the frontend loads and the backend API responds through IIS, and that the backend can write and read data in SQL Server. Run readiness checks, tenant isolation smoke test, bilingual login, test print and backup; record version and configuration.

## Backup and recovery (proposed defaults)
| Job | Frequency |
|---|---|
| Full SQL backup | Daily |
| Differential | Every 6 hours |
| Log backup | Every 15 minutes if FULL recovery and log chain established |
| Files/config/template storage | Daily and pre-update |
| Encrypted offsite copy | Daily |
| Verify backup metadata/checksum | Daily |
| Isolated test restore | Monthly and before major release |

Target RPO 15 min/RTO 4 h subject to topology and testing. Retention proposed 30 daily copies plus agreed monthly retention; legal/business approval needed. Backup secrets/keys securely and separately. Monitor disk capacity. Restore full + differential + logs as needed into isolated environment, verify consistency, reconcile invoices/stock/ledger/outbox and approve cutover. Verification alone is not restore testing.

## Update manager
Discover approved signed release -> verify signature/hash -> check version, disk and compatibility -> preflight and backup -> drain transactions/queues and maintenance mode -> deploy versioned app -> run migrations -> smoke tests -> activate -> record result. Use expand/contract migrations and rollback-compatible releases where possible. Roll back application only if schema compatible; database restore requires explicit approval because it can lose post-backup transactions. Pilot ring before production; no unsigned auto-execution.

## Monitoring and routine maintenance
Track IIS/API availability, SQL blocking/latency/connections/disk, CPU/memory, job lag, tax/payment failures, offline sync, printers, certificate expiry, backup age and integrity. Structured logs with correlation, rotation, redaction and alerts. Scheduled statistics/index maintenance based on measurements, not blind rebuilding. Use controlled watchdog restart with backoff and escalation. Provide sanitized diagnostic export and documented incident runbooks.

## Operational acceptance
Clean install, upgrade from previous version, failed-update scenario, isolated restore, provider outage, duplicate replay, service restart, disk alert and rollback rehearsal. Document exact commands after technology proof of concept; no installer or production scripts are included in this design draft.

## Local Stage 0 compatibility check

Verified on the development PC on 2026-12-11.

| Check | Result |
|---|---|
| IIS frontend | IIS 10 returned HTTP 200 at `http://127.0.0.1:8182/`. |
| IIS backend | IIS HTTP Platform Handler started Python 3.11 and served `/api/health` successfully. Direct access to the Python source returned HTTP 404. |
| SQL Server | Python 3.11 with pyodbc 5.1 and ODBC Driver 18 created a temporary table, inserted a row and read it back on the local SQL Server Standard instance (15.0.2220.5). The test used an encrypted connection with local certificate trust bypass. |

The dedicated `AEye-Stage0` IIS site and app pool use a loopback-only binding. IIS serves the frontend from `AEye/Release/FrontEnd` and maps the `/api` application to `AEye/Release/BackEnd`. Both routes were verified after publication. The `AEye` SQL Server database was created after space became available on D:. SQL Server reports `AEye/DB/AEye.mdf` and `AEye/DB/AEye_log.ldf` as its physical files. A session-local temporary table write and read succeeded while connected to `AEye`. The backend uses Windows integrated authentication as `IIS APPPOOL\AEye-Stage0`, with database connection access and no application table grants. `/api/health` checks the Python process. `/api/ready` runs a query against `AEye` and returns HTTP 503 if SQL Server is unavailable. The frontend displays the readiness result. The local probe trusts the SQL Server certificate without validation. The initial tenant schema migration is applied. Production HTTPS remains pending.

### Server-local clock

SQL Server supplies authoritative application timestamps with `SYSDATETIMEOFFSET()`. Store timestamps as `DATETIMEOFFSET` and retain the offset in API values and display. Derive POS business dates from server-local wall time and the configured trading-day cutoff. Convert incoming device stamps with a known zone or offset before deriving their business date. HTTP protocol headers and external provider protocols retain their required formats.

When applying migration 003, set `AEye.ServerTimeZone` in the same SQL session to the SQL Server host's Windows time zone. On this PC it is `Egypt Standard Time`. The migration converts existing entries while preserving their instants.

### Applying schema migrations

Run `pwsh -File .\AEye\DB\Invoke-Migrations.ps1` from the repository root as an authorized deployment operator. The runner uses Windows authentication by default. When SQL authentication is required, pass a `PSCredential` obtained with `Get-Credential`. For remote instances pass `-Server` and the SQL Server host's `-ServerTimeZone`. Use `-TrustServerCertificate` only for the local compatibility environment. The runner applies migrations in filename order and checks the database migration history on subsequent runs.

Migration 004 creates tenant-scoped audit and outbox tables. A duplicate event ID is rejected within its organization. Audit producers must redact data before insertion. Migration 005 adds atomic message claiming and token-checked resolution. Workers can schedule a retry after a confirmed retryable outcome. Expired claims move to Review so operations with uncertain outcomes are reconciled before any replay. Application audit writers, transactional event producers and the worker service are pending.

### Local sign-in and operator provisioning

Migration 006 adds local sign-in, expiring and revocable sessions, successful sign-in/sign-out audit records, and an organization list filtered by the account's scope assignments. On this PC the IIS application pool identity is a member of `AEyeWebRuntime`, which has execute permission on the sign-in and organization-list procedures. Use the intended IIS app pool identity when deploying a new instance.

Provision a local account from the repository root with `pwsh -File .\AEye\DB\New-LocalOperator.ps1 -Login operator -DisplayName "Local operator" -NewOrganizationName "My organization"`. The script prompts for the operator password. Use `-OrganizationID` for an existing organization and pass a deployment `-SqlCredential` if Windows authentication is unavailable. Add `-TrustServerCertificate` only in the local compatibility environment. The operator role provides organization visibility. Business action permissions are assigned separately.

The development site is bound to loopback and serves HTTP. Publish an HTTPS site before making sign-in available across a network. Business audit wiring and a running integration worker with an approved adapter are pending.

Migration 007 adds the organization workspace. Signed-in users can open an assigned organization to see branches and warehouses within their assigned scope. The API returns the same forbidden response for unknown and unassigned organizations. The IIS test covered a warehouse-restricted account and Arabic branch names.

### Stage 0 database recovery rehearsal

Run `pwsh -File .\AEye\DB\Backup-AEye.ps1` under an authorized database backup identity. The script creates a new copy-only checksum backup in `AEye/DB/Backups` and verifies it. Use a deployment `-SqlCredential` if Windows authentication is unavailable. The SQL Server service requires write access to this folder. Backup files are excluded from Git.

The development PC successfully restored a rehearsal backup to an isolated database and ran `DBCC CHECKDB`. A separate empty SQL Server database passed all seven migrations and a full replay. Both scratch databases were removed after testing. The migration runner accepts `-InstallProbeDatabase` for an explicitly named disposable database matching `AEye_InstallProbe_<10 lowercase hex characters>`.

### Local IIS installation rehearsal

Run `pwsh -File .\AEye\Install-LocalIis.ps1 -SiteName AEye-Local -Port 8183` in an elevated PowerShell session. The installer creates a loopback site and a dedicated application pool. It maps the existing `Release/FrontEnd` directory to the site root and `Release/BackEnd` to `/api`. Verify the Python executable and script path in the backend web.config when moving the release to another machine. Provision the pool's Windows login and database user, then add that user to `AEyeWebRuntime`.

The rehearsal used a fresh IIS site, application pool and SQL identity on this PC. The frontend loaded, the backend reached SQL Server, and requests for Python source returned HTTP 404. The rehearsal resources were removed and the original Stage 0 site still passes readiness.

For Excel pricing, install the dependencies listed in `AEye/Release/BackEnd/requirements-pricing.txt` using the IIS Python version. The local IIS configuration reads them from `AEye/.pricing-deps` via `PYTHONPATH`. For this workspace, run the following from the repository root before enabling the pricing routes.

```powershell
& 'C:/Program Files/Python311/python.exe' -m pip install --target AEye/.pricing-deps -r AEye/Release/BackEnd/requirements-pricing.txt
```
