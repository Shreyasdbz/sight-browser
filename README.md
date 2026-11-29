# Sight

Sight is an early-stage open-source browser project for macOS. The goal is a quiet, lightweight place to work on the web: Arc-style Spaces and durable pins, the restraint of Search, and Dia-inspired assistance that stays out of the way until asked.

- **Keep your work.** Spaces, pinned tabs and pinned groups should survive restarts, work offline and be exportable.
- **Keep the page in focus.** Use system WebKit and favor fast startup, keyboard navigation and accessible, unobtrusive controls.
- **Bring your extensions.** Installing supported Chrome Web Store extensions directly from Sight is a release requirement, not a claim of full Chromium API parity.
- **Stay in control.** Sync and AI are optional. Browser control is local and permissioned.

The Apple silicon development build uses WebKit. It supports regular and private browsing, multiple windows, Spaces and pins, three tab layouts, page-only Zen mode, and Cmd+K search across windows in the same profile. The embedded Chromium build is available for qualification. The public installer and engine picker remain release gates. [Desktop verification](docs/engineering/feature-1-session.md) · [Engine decision](docs/adr/0009-engine-choice.md)

Sight starts without a browser account. The Mac app can exchange profiles, Spaces, pins, bookmarks and portable preferences through a workspace folder. Ordinary tabs restore on the Mac that opened them. Local folder recovery has been tested. Signed iCloud Drive delivery between two Macs is still open. [Workspace design](docs/adr/0010-workspace-folder.md) · [Current release gates](docs/product/roadmap.md#parity-checkpoint)

All independently deployable products live under `apps/`. The [repository layout](docs/architecture/overview.md#repository-layout) reserves `apps/web-site` for the marketing site and a separate prefix for any future hosted services. Folder sync runs in the native app.

Start with the [project docs](docs/README.md) and [contributor rules](AGENTS.md). The [Sight Browser GitHub Project](https://github.com/users/Shreyasdbz/projects/9) tracks delivery. Sight is licensed under the [Mozilla Public License 2.0](LICENSE).
