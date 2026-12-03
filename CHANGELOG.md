# Changelog

## Unreleased

- Add the first Go SDK for the draft sandbox protocol, with fake-server tests.
- Add `conformance/run.py` and a cross-repository CI job that runs the six
  shared client scenarios against the reference Core service.
- Add a Go SDK conformance runner over the same fixtures; keep the Python runner
  for exact HTTP success-status and raw wire validation.
- Add a `go doc` API snapshot check and a clean tagged-consumer build for the
  public Go SDK surface.
- Add the standard-library Python SDK with fake-server tests and packaged-wheel
  smoke coverage.
- Add the TypeScript SDK with Node HTTP-server tests and packaged-consumer
  coverage.
- Add the Java 21 SDK with a JDK HTTP client, Jackson JSON, and HTTP-server
  tests.
- Add the .NET 8 C# SDK with a fake-handler self-test.
- Add the Dart SDK with an HTTP-server self-test.
- Add the PHP SDK with an injectable transport and self-test.
- Add the PowerShell SDK module over the sandbox HTTP API.
- Add the R SDK with an injectable transport and self-test.
- Resolve the draft review: identity-scoped idempotency with target binding,
  immutable templates and mandatory controls, asynchronous lifecycle, stop
  evidence, bounded file/output semantics, and explicit HTTP errors.
- Define scenario resource aliases, bounded waits, cleanup, and schema vectors;
  validate them with standard OpenAPI/JSON Schema tools and negative tests.
- Replace the earlier draft shapes without claiming published SDK compatibility.
  Protocol version is plain `0.1.0`; draft status is separate metadata.
- Add the draft `/sandbox/v1` OpenAPI contract and six shared client scenarios.
- Add a contract checker and its unit tests; no runner, SDK, or service is
  certified by these fixtures.

## 0.1.0 - 2026-12-02

- Establish the public integration-surface repository bootstrap.
- Record planned contract, SDK, conformance, and example scope.
- Adopt Apache-2.0.
- No contract, package, SDK, binary, or example is published.
