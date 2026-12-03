# Workflow

Roles, who decides what, models, agents and cost: [`docs/development/process.md`](docs/development/process.md). Maintainer (human) decides product questions and releases; coordinator (Claude) labels, starts sub-coordinators (the build sub-coordinator stays until the merge), runs the gate, merges; sub-coordinators run the agents and post their work (where none can be started, or none can start agents, the coordinator does their tasks itself, also those named below, as `docs/development/process.md` section 6, "Fallback", says); implementers build one PR each; reviewers review only. All Claude work runs in Claude sessions; there is no Claude GitHub Action.

Language, signatures and the no-model-names rule: `process.md` section 1.

## Product
Dokumentum: a native SwiftUI document archive (paperless-ngx style) for one person's iPhone and Mac, synced through the private CloudKit database. No external services (no Mistral, no cloud OCR or AI); documents stay on the owner's devices and iCloud. No server, no web UI, no iPad. Minimum iOS 27 / macOS 27 (or the newest SDK the CI runners offer, plan §2). Plan and roadmap: [`docs/development/plan.md`](docs/development/plan.md).

## Development docs
What is built and how, by topic (data model, processing, library UI, tests, checks and more): [`docs/development/index.md`](docs/development/index.md) is the table of contents. Read only the topic file your work concerns, never all of them; new text goes into that file. A reference names the file and the section: `docs/development/testing.md`, "Waiting in tests".

## Ticket flow
1. Issue (template). 2. Coordinator labels `plan` → a plan sub-coordinator has the plan written and posts the `## Plan` comment (approach, files, data model, tests, open questions, size), label becomes `review`. 3. Every plan gets an independent plan review (`process.md` section 3, "Risk levels"; never the planner, and the coordinator does not check plans itself). On an approving plan review the coordinator replaces `review` with `ready`, naming the review (or the maintainer does). Only `ready` issues are built.
4. A plan with parts gets one sub-issue per part ("<what> (#N, part K)"), created by the plan sub-coordinator when the plan is posted; each lists the parent's "Done when" items it delivers. The coordinator sets `risk:` and `ready` on each sub-issue when the plan is approved.
5. One branch + PR per part, opened by the build sub-coordinator; body "Closes #<sub>." and "Part K of #N.".
6. Review and risk level: the coordinator labels each planned issue `risk: normal`, `risk: high` or `risk: critical`; the build sub-coordinator copies the label to the PR it opens. What falls under each level, the reviews each gets and the loop review are in `process.md` section 3, "Risk levels".
7. Merge: approving review + green required checks (the four Linux checks and `app-tests` from the pre-merge gate, on a branch that contains `main`'s tip) + the pre-merge comment (`process.md` section 2); squash merge pinned to the reviewed head SHA, the one `app-tests` was posted for.
   - A PR that touches the pre-merge gate (`scripts/pr-gate.sh`, `scripts/app-scope.py`) is merged only after the maintainer's explicit OK, asked via AskUserQuestion and noted on the PR.
   - A PR that touches the secret scan's allowlist or configuration (`.gitleaks.toml` and files it extends, `.gitleaksignore`, a new `gitleaks:allow` comment, `.github/workflows/secrets.yml`, `scripts/secret-scan-*`, `.githooks/pre-commit`) is merged only after the maintainer's explicit OK. The coordinator asks via AskUserQuestion, names the changed entries (file, rule id, path or fingerprint) and never posts secret values; the OK is noted on the PR.

Maintainer-only steps: deploying the CloudKit schema to Production, TestFlight uploads, App Store Connect settings, signing certificates.

Blocking in reviews only: crash, data loss/corruption, hang, wrong result in a main function, security/privacy problem, broken main flow, missing/failing test for new behaviour, violation of plan or maintainer decision. Everything else is a follow-up issue labelled `followup`.

## GitHub operations
Commands per operation: `.claude/github-operations.md`, read before the first GitHub write. An MCP `issue_write` labels update replaces the whole set.

## Rules
- Tests never touch real documents, real iCloud, real credentials or the network (in-memory store; stub external APIs).
- Every behaviour change has tests; a bug fix has a regression test that fails without the fix. Tests wait for signals, never for time.
- CloudKit schema changes are additive only; every model change comes with a schema version and a migration test. **Synced enums** are stored as raw strings with a fallback for unknown values.
- The share extension never opens the store; it hands files to the app through the app-group queue.
- Locally run only the tests of what changed (a change in `Packages/`, `Dokumentum/` or `DokumentumTests/` on iOS and on macOS). The full Default plan runs in the pre-merge gate: the coordinator runs `scripts/pr-gate.sh run <n>` from its worktree of `origin/main` once the head is approved, and only a green run posts the required status `app-tests` (a docs-only pull request gets it without a build; `docs/development/checks.md`, "The pre-merge gate"). Agents and sub-coordinators never run the gate, never post a status and never watch CI (a sub-coordinator reads the Linux checks once before it hands back `approved head`).
- Builds and app tests run on the build machine (local sessions and the pre-merge gate, unsigned builds). Xcode Cloud runs the Default plan nightly on `main` (workflow `Nightly`) and on `release/<version>` before a release (workflow `Release`), not on pull requests (pklnx/dokumentum-legacy#394; budget in `docs/development/checks.md`, "Xcode Cloud"). The Linux checks run on GitHub-hosted `ubuntu-latest` runners (pklnx/dokumentum-legacy#449). TestFlight uploads are manual from the maintainer's Mac ([`docs/development/release.md`](docs/development/release.md), #2 P2), not Xcode Cloud; cloud sessions verify only what runs on Linux.
- Ask instead of guessing on product decisions (AskUserQuestion, recommendation first).

## Session handover
At session start read the handover on the build machine (outside the repository, `process.md` section 7); before a session ends, write the full current state into it.
