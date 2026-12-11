# AEye system — Design documentation package

Version 0.1 | Draft for approval | No production code included.

AEye system is a point-of-sale (POS) platform. IIS publishes both the frontend and backend, and Microsoft SQL Server is the application database. This folder contains its eleven Markdown design documents. Start with the BRD and phased plan, approve the open decisions, then use the SRS and technical documents for Stage 0 and General Retail. Later industries have logical scope outlines and must receive detailed specifications before implementation.

| Document | File |
|---|---|
| BRD | [01-Master-BRD](01-Master-BRD.md) |
| SRS | [02-SRS](02-SRS.md) |
| Feature catalog | [03-Module-Feature-Catalog](03-Module-Feature-Catalog.md) |
| Workflows | [04-Business-Workflows](04-Business-Workflows.md) |
| Database/ERD | [05-Database-Architecture-ERD](05-Database-Architecture-ERD.md) |
| UI/UX | [06-UI-UX-Screen-Catalog](06-UI-UX-Screen-Catalog.md) |
| Security | [07-Security-Privilege-Matrix](07-Security-Privilege-Matrix.md) |
| APIs | [08-API-Integration-Specifications](08-API-Integration-Specifications.md) |
| Deployment | [09-Deployment-Maintenance](09-Deployment-Maintenance.md) |
| Roadmap | [10-Phased-Plan-Acceptance](10-Phased-Plan-Acceptance.md) |
| Coding prompt | [11-Master-AI-Coding-Prompt](11-Master-AI-Coding-Prompt.md) |

## Decision register
| ID | Decision | Status |
|---|---|---|
| D01 | Python, IIS publication for frontend and backend, Microsoft SQL Server, English/Arabic, multi-org/branch, device support, audit, backup, AI last | User requirements |
| D02 | General Retail then Restaurants then Cafés; remaining industry order | Proposed roadmap, confirm later sequence |
| D03 | Django/DRF, React, ASGI, Windows agents | Proposed; compatibility spike required |
| D04 | One shared AEye database with organization-scoped data | Initial implementation assumption. Shared catalog rules remain open. |
| D05 | Accounting depth, costing, rounding, tax obligations | Open |
| D06 | Offline sales limits and conflict policy | Open |
| D07 | Device models and provider contracts | Open |
| D08 | RPO/RTO, performance targets, retention, licensing/payroll | Proposed or open |

Mermaid diagrams can be previewed with a compatible Markdown viewer in VS Code. External regulatory and provider specifications are not verified by this package.
