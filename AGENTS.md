# AGENTS.md

Guidance for coding agents working in KELIVELA Open.

## Status

Bootstrap only. A draft contract, conformance runner, and source Go SDK exist.
No packaged SDK, binary, or supported language is published. Do not invent other
language build commands before their artifacts exist.

## Repository Rules

- Keep the public contract provider-neutral and independent of this repository's
  service implementation.
- Do not import AGPL service code, private enterprise code, or provider SDKs into
  public SDKs.
- Do not add a language SDK without a named consumer and a verified packaged
  artifact.
- Treat protocol, SDK, examples, and production support as separate claims.
- Preserve Apache-2.0 notices and all third-party license obligations.
- Do not put credentials, tenant data, or private endpoints in examples.
- A disconnection or timeout is not proof that a remote command stopped.
- Client-side filtering is not an authorization boundary.

## Validation

Install the development-only tools with
`python -m pip install -r scripts/requirements-validation.txt`.
Run `python -m unittest discover -s scripts -p "test_*.py" -v` and
`python scripts/check_contract.py`. These check standard OpenAPI, JSON Schema,
project safety rules, scenario bindings, and payload vectors.
`conformance/run.py` uses a running compatible service; it runs in
`ci-conformance` against the reference Core service. Add isolated
package-consumer checks with each artifact.

## Git Identity

Use `hanhuiwen <hanhuiwen@axisvela.com>` for release tags and commits when the
user has not specified another identity. Apply it per command; do not change the
global Git configuration.
