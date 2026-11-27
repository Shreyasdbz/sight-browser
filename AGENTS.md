# Working on Sight

- Read [the docs index](docs/README.md) and the matching ADR, roadmap gate and issue before editing. Keep large plans and decisions in docs; keep the [GitHub Project](https://github.com/users/Shreyasdbz/projects/9) current with small, scoped issues, dependencies and acceptance evidence.
- Implement one core feature to its documented exit gate before starting the next. Preserve local/offline use; never gate export or restore on an account. Do not claim platform parity or extension compatibility without evidence.
- Keep domain code free of UI and WebKit; use narrow platform adapters. Document public APIs and security, data and thread/actor invariants. Follow [engineering standards](docs/engineering/standards.md).
- Treat web pages, extensions and model outputs as untrusted. Default deny privileged actions; never log secrets, private browsing data or raw agent context. Put service runtime variables in Railway; use approved secret storage elsewhere.
- Add deterministic tests and update [quality evidence](docs/engineering/quality.md) for behavioral changes. Use synthetic fixtures. Require real macOS checks for platform and UI claims; document what you could not run.
- Use focused commits. A passing build is not evidence of accessibility, visual correctness, durability or privacy. Do not bypass merge/release gates or add dependencies unnecessarily.
