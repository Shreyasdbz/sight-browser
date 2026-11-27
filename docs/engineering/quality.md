# Quality gates

This is a policy for the future implementation, not a claim that CI or test suites already exist. Seed fixtures with Feature 1. For each change test the nearest public behavior and add a regression reproducing any failure. Never lower a coverage floor silently.

| Layer | Required checks and fixtures |
| --- | --- |
| Portable unit/property | Domain transitions, navigation parsing, invalid inputs, identity/order, snapshot recovery, schema migrations, merge permutations; inject deterministic dates, IDs and filesystem effects. |
| Integration | Real local fixture server, real filesystem and app-owned WKWebView: redirects/popups, permission outcomes, content termination, downloads, profile/extension isolation. Test actual container/entitlement paths separately in staging. |
| UI and accessibility | XCTest keyboard and mouse workflows, focus/back/escape/IME, reopen after quit or crash, screenshot evidence for changed surfaces, reduced motion/contrast, VoiceOver manual pass for critical screens. Let iOS use touch-first fixtures when approved. |
| Performance | Record cold/warm shell startup, first navigation and switch latency, total attributable memory, packaged size and idle/background CPU. Pin Mac model, OS and test pages; sample repeated runs with median/tail, fresh profiles and 1/20/100 active/dormant tabs. Determine launch budgets before Feature 1 exits; flag >10% median regression versus agreed baseline on dedicated hardware for review, not noisy hosted runners. |
| Persona/agent evals | (1) keyboard-heavy multitasker restores work, (2) heavy tab user never loses a dormant tab, (3) developer asks local MCP for approved context, (4) privacy-sensitive user declines AI/context. Add adversarial page instructions and permission denial as deterministic negative fixtures. Record task outcome, unintended writes/data, allowed tool calls and time. |
| Migration/recovery | Prior and corrupt snapshots, disk full/permission failure, interrupted atomic write, downgrade/newer schema, account switch, offline/out-of-order sync, tombstones and long-absent device restore. Benchmark a backup restore before enabling hosted data writes. |

## Thresholds and evidence

- Enforce **≥85% line coverage** for portable domain/persistence packages and **≥90% changed-line coverage** for new portable code. Enforce **≥95% line coverage** for separately testable authorization/permission/privacy policy and require named negative tests for each allow/deny boundary regardless of coverage. No coverage target substitutes for explicit migration, restore or system integration evidence.
- Critical deterministic workflows and policy denials must pass 100%; track flakiness, quarantine only with an owner and expiry, and never skip a critical release gate. Exploratory model-dependent evals use synthetic content, budgets, pinned prompts/tool schemas and model identifiers; score using observed outcomes and invariant checks rather than an LLM’s self-assessment. Run outside fork PRs; publish redacted summaries. Deterministic fake-client evals remain required.
- Exclude generated files with an explicit report, not hard-to-test policy. Change thresholds only by a documented review. Gather macOS coverage with Xcode tooling; portable reports use SwiftPM/LLVM. Keep platform UI acceptance scenario-based.
- Every release includes an evidence matrix: OS/toolchain, artifact and fixture versions, checks run, results and known gaps; include minimum and current OS coverage.

## CI plan

Use Linux for Markdown/link/config checks and `swift test --package-path packages/sight-core` once the package lands. Use pinned Apple silicon GitHub Actions macOS images for `apps/macos` Xcode builds, XCTest integration/UI smoke and artifact checks; macOS Devin sessions can cover interactive testing and the macOS 15.4 floor when the hosted image cannot. Split minimum-OS and signed-entitlement verification into explicit required pre-release evidence when hosted runners don’t provide that environment. Nightly jobs cover long-run browser, restore, compatibility and deterministic persona suites. Never expose deployment secrets to fork PRs or untrusted code; sign only reviewed release refs in protected jobs. Protect main with required checks and review after workflows exist. There are no such workflows in this phase.
