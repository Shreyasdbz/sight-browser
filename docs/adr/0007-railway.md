# 0007: Deploy service workloads to Railway; ship the app signed

**Status:** Proposed; credentials and production approval not verified.

**Decision:** Railway hosts the public website/status surface and approved services using separate staging/production environments and service variables. The native macOS artifact is built, signed and notarized on macOS; release binaries may live on GitHub Releases with the website linking to checksummed assets. Deploy no AI relay or sync database without an approved user need. If hosted sync is selected, start with one small ingress and private PostgreSQL; opaque encrypted payloads only, no in-memory source of truth, no public database.

**Alternatives and consequences:** Railway does not replace Apple signing or the macOS build runtime. Start without workers, queues and caches until the workload needs them. A free offering must stay within a real measured budget, with service limits, backups, restore drills, and a path to shut it off without disabling local use. See [release plan](../engineering/release.md).
