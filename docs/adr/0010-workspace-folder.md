# 0010. An account-free workspace folder

**Accepted direction.** Sight opens directly into a local profile. When iCloud Drive is available, its default shared workspace is the user-visible **Sight** folder in iCloud Drive. Settings offers **Choose Workspace Folder…** for a local disk or another file provider. With iCloud Drive turned off, the browser works from local storage. Sight provides no sign-in or pairing flow. This decision supersedes the CloudKit and device-tab transport in [ADR 0004](0004-sync.md).

| Travels through the chosen folder | Stays on this device |
| --- | --- |
| Regular profile identities and names, Spaces, their order and settings, pin groups, saved pin names and home URLs, bookmarks, explicitly saved Reading List entries, and portable browser preferences | Open tabs, their current titles and URLs, selected tab and Space, split panes, back/forward lists, recently closed tabs, browsing history and download records |
| A pin’s saved destination, including its Space and group | The page a user navigated to after opening that pin |
| Portable configuration records | Folder access bookmarks, device-specific paths, cookies, tokens, passwords, per-device approvals, caches and live engine databases |

Private activity stays ephemeral. A private query, page or cookie never enters a shared record or a local session snapshot. Regular tab restore remains available on the device that opened the tabs. Putting a separate session file for each device inside iCloud Drive would still transfer those files to other devices. Store local session files outside the provider folder. Keep explicit user-selected export and restore independent of the sync format.

**Folder changes and offline use.** Keep a last-known-good local copy and pending local edits while the folder is offline. The Mac shell owns provider coordination, access persistence and availability reporting. The shared format uses stable profile, Space and pin identities, ordered membership and versioned records. Merge offline edits with deterministic revisions and deletion records. Distinguish an unavailable or partially downloaded folder from an intentionally empty workspace before applying deletions. Changing the root or an iCloud identity must preserve the old data and show which workspace will open.

**Qualification.** Build the [portable workspace format](https://github.com/Shreyasdbz/sight-browser/issues/106) before the [Mac folder integration](https://github.com/Shreyasdbz/sight-browser/issues/107). Test an old local profile, two devices with different open tabs, concurrent edits, folder relocation and offline recovery. Verify actual iCloud Drive propagation between two Macs before claiming cross-device sync. The current app still uses device-local stores.
