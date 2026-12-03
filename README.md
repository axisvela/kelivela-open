# KELIVELA Open

Public integration surface for KELIVELA, a unified remote Sandbox lifecycle and
execution service.

This repository is intended to own the authoritative provider-neutral protocol,
client SDKs, examples, and conformance fixtures. Applications and language SDKs
consume this boundary without selecting or embedding a Sandbox provider.

## Status

Bootstrap only. A draft `/sandbox/v1` contract, shared client scenarios, the
tagged `sdk/go/v0.1.0` Go module, source Python, TypeScript, Java, C#, Dart, PHP, PowerShell, and R SDKs,
and Python and Go conformance runners now exist. No stable published contract, binary, or
additional supported language is available. The repository is licensed under Apache-2.0.
Its existence does not imply that the service is available or that any language
is supported.

## Contract Review

- [Draft contract](contracts/README.md)
- [Behavior and safety semantics](contracts/semantics.md)
- [Scenario format and cleanup rules](conformance/README.md)

```sh
(cd sdk/go && go test ./... && go vet ./... && go build ./...)
(cd sdk/go && go doc -all . | diff -u api.txt -)
(cd sdk/python && python -m unittest discover -s tests -v)
(cd sdk/typescript && npm ci && npm test)
(cd sdk/csharp && dotnet run --project Kelivela.Open.Tests -c Release)
(cd sdk/dart && dart pub get && dart analyze lib && dart run test/client_test.dart)
(cd sdk/php && php tests/client_test.php)
(cd sdk/powershell && pwsh -NoProfile -Command "Import-Module ./Kelivela.psm1 -Force")
(cd sdk/r && Rscript --vanilla test_client.R)
(cd conformance/go && go test ./... && go vet ./... && go build ./...)
python -m pip install -r scripts/requirements-validation.txt
python -m unittest discover -s scripts -p "test_*.py" -v
python scripts/check_contract.py
```

These are static checks and runner compilation, not a network conformance run or
backend acceptance.

## Planned Contents

```text
contracts/     OpenAPI, schemas, stable errors, capability and state definitions
sdk/           Thin language clients over the same protocol
conformance/   Shared protocol vectors and safe test harness
examples/      Consumer examples, not production support claims
docs/          Public integration and compatibility guidance
releases/      Approved binaries and manifests, when available
```

Provider adapters, credentials, service persistence, resource reconciliation,
and enterprise deployment belong in the service repositories.

## Repository Model

| Repository | Scope | Current visibility |
| --- | --- | --- |
| [`kelivela-open`](https://github.com/axisvela/kelivela-open) | Contracts, SDKs, examples, conformance | Public |
| [`kelivela`](https://github.com/axisvela/kelivela) | Base service and provider adapters | Public |
| [`kelivela-ee`](https://github.com/axisvela/kelivela-ee) | Enterprise extensions and internal design | Private |

## Boundaries

- A Sandbox interface or remote endpoint does not by itself prove isolation.
- Client-side tool filtering does not replace service-side authorization.
- HTTP disconnection does not prove that a remote command stopped.
- Provider-specific behavior must be declared or rejected, not silently ignored.
- Public client packages must not depend on private service implementation code.

## License

Apache-2.0. See [LICENSE](LICENSE). This license covers this repository's
original source; separately licensed binaries and third-party materials retain
their notices.
