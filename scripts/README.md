# Contract Validation

Use Python 3.10 or newer and install `requirements-validation.txt`. The tools
are development/CI dependencies only, never a dependency of a client SDK.

The checker combines OpenAPI 3.1 validation, JSON Schema 2020-12 validation,
project-specific authentication/idempotency rules, scenario reference checking,
and positive/negative payload vectors. Base64 and aggregate UTF-8 byte limits
require supplemental checks: JSON Schema contentEncoding/maxLength alone do not
establish those guarantees.

All contract/schema references are local or explicitly registered in memory.
Validation does not contact the API or resolve arbitrary remote schemas.

## Dependency Licenses

The pinned installed validation dependency graph was inspected through package
metadata on 2026-12-02. Direct dependencies are jsonschema and referencing (MIT),
and openapi-spec-validator (Apache-2.0). Transitive metadata declares MIT,
Apache-2.0, BSD-2-Clause, BSD-3-Clause or PSF-2.0. No GPL format extra is enabled.
The pins include the inspected transitive versions; this is not a source audit
or a waiver of redistribution notices. Dependencies remain subject to artifact
and license review when upgrading. No validators are vendored into SDK source.

Passing static validation does not prove dispatch exactly-once, provider stop,
filesystem containment, isolation, or crash recovery. Those require a running
service, controlled effects, real providers and packaged consumer evidence.
