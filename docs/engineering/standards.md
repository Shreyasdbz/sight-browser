# Code and documentation standards

- Prefer explicit domain types for IDs, URLs, profile, origin and commands. Keep transport/storage DTOs versioned at the boundary; avoid cross-feature singletons. Views should not perform filesystem or networking effects.
- Use Swift structured concurrency, cancellation propagation, actor isolation for mutable shared state, and main-actor UI/WebKit operations. Keep delegates thin; own callback mapping, cleanup and timeouts in the adapter. Dependency injection is for clocks, IDs, stores and platform effects—not a framework prerequisite.
- Validate external input; distinguish user denial, unsupported capability, transient failure and data corruption. Present recovery choices without destroying evidence. Use structured, redacted diagnostics; do not record browsing or credential contents in logs, tests or screenshots.
- Use Xcode/SwiftPM conventions, focused modules and reviewable diffs. Introduce formatter/linter and dependency update policies in foundation CI; do not modify project configuration in unrelated PRs. Pin toolchain/dependencies, audit licenses and minimize third-party code.
- Apply the [MPL-2.0 licensing ADR](../adr/0008-license.md): use `SPDX-License-Identifier: MPL-2.0` in new first-party source where supported, preserve third-party notices, and record new dependency and asset licenses.
- Use Swift DocC `///` comments for exported types and methods: intent, privacy or threading preconditions, units, error/recovery behavior, examples where helpful. Add file headers only where a module boundary or invariant is not otherwise apparent. Explain why a workaround or security check exists; avoid comments that paraphrase the code.
- Update contracts, state diagrams and assumptions alongside code. Mark proposed, observed and shipped separately. Record material tradeoffs in numbered ADRs. Keep operations instructions executable from a clean checkout and version external claims where needed.

For review: link the issue and acceptance evidence, describe rollback/migration impact, identify privacy or platform risk, and list missing checks explicitly. Keep issue conversation short by linking primary docs.
