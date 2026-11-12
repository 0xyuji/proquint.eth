# Audit & Security Artifacts

This directory holds all pre-audit and audit output for the Proquint Name System.

| Artifact | Source | Description |
| --- | --- | --- |
| [`x-ray.md`](x-ray.md) | `pashov/skills` **x-ray** skill | Pre-audit report: threat model, trust boundaries, key attack surfaces, test analysis, git history, verdict |
| [`entry-points.md`](entry-points.md) | x-ray | Full entry-point catalog (permissionless / role-gated / admin) with call chains and flow paths |
| [`invariants.md`](invariants.md) | x-ray | Invariant catalog — enforced guards (G-N), inferred single-contract (I-N), cross-contract (X-N), economic (E-N) |
| [`architecture.svg`](architecture.svg) | x-ray | Architecture diagram (generated from `architecture.json`) |
| [`pashov-ai-audit-report-20260917-003320.md`](pashov-ai-audit-report-20260917-003320.md) | `pashov/skills` **solidity-auditor** skill | 12-agent security review: 4 findings + leads, with fixes |

## Status

- Open findings and their disposition are tracked in [`../tasks.md`](../tasks.md).
- The `pashov/skills` tooling itself is a third-party checkout kept locally and **not tracked**
  (see `.gitignore`); these artifacts are the tracked output.
