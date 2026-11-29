# Sight

Sight is an early-stage open-source browser project for macOS. The goal is a quiet, lightweight place to work on the web: Arc-style Spaces and durable pins, the restraint of Search, and Dia-inspired assistance that stays out of the way until asked.

- **Keep your work.** Spaces, pinned tabs and pinned groups should survive restarts, work offline and be exportable.
- **Keep the page in focus.** Use system WebKit and favor fast startup, keyboard navigation and accessible, unobtrusive controls.
- **Bring your extensions.** Installing supported Chrome Web Store extensions directly from Sight is a release requirement, not a claim of full Chromium API parity.
- **Stay in control.** Sync and AI are optional. Browser control is local and permissioned.

**Status:** The first desktop development slice targets macOS 15.4+ on Apple silicon. It provides local navigation, keyboard tabs and session restore. There is no public installer, hosted sync service or deployed Railway project yet. See the [desktop test and profiling guide](docs/engineering/feature-1-session.md) for verification commands. `apps/ios` remains reserved; the [workspace folder design](docs/adr/0010-workspace-folder.md) specifies automatic iCloud Drive sync for profiles, Spaces, pins and bookmarks, with a user-selected folder override. Open tabs restore locally. Folder sync is in development.

All independently deployable products live under `apps/`. The [repository layout](docs/architecture/overview.md#repository-layout) reserves `apps/web-site` for the marketing site and a separate prefix for any future hosted services. Folder sync runs in the native app.

Start with the [project docs](docs/README.md) and [contributor rules](AGENTS.md). The [Sight Browser GitHub Project](https://github.com/users/Shreyasdbz/projects/9) tracks delivery. Sight is licensed under the [Mozilla Public License 2.0](LICENSE).
