# 0007: Deploy service workloads to Railway; ship the app signed

**Status:** Accepted for hosting scope and sequencing. No approval to provision or deploy resources.

The later [workspace folder decision](0010-workspace-folder.md) supersedes the hosted sync plan. The website and distribution decisions below still apply.

**Original decision:** After iCloud-first continuity, the later Railway phase introduces the marketing site and separately gated hosted sync. Use distinct staging/production environments and service variables. The native macOS artifact is built, signed and notarized on macOS; release binaries may live on GitHub Releases with the website linking to checksummed assets. The site must not depend on sync, and a sync database is not part of the first site deploy by default. One small ingress and private PostgreSQL are starting candidates for hosted sync, not provisioned infrastructure.

**Alternatives and consequences:** Railway does not replace Apple signing or the macOS build runtime. Start without workers, queues and caches until the workload needs them. A free offering must stay within a real measured budget, with service limits, backups, restore drills, and a path to shut it off without disabling local use. See [release plan](../engineering/release.md).
