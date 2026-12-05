# Implementation
1. Audit old/new Git, ignored durable records, credentials, artifact paths and Herdr agents.
2. In the migration branch restore portable Trellis tracking/integrations and cloud-only policy; add CI and remove local signing material from the current source tree.
3. Review file lists and commit each completed change separately, without AI attribution. Push and open PR.
4. Read GitHub Actions results; fix failures through further commits. Merge only after all PR jobs succeed.
5. Fast-forward both checkouts to GitHub main, verify canonical Git hashes and source inventories, and inspect residual worktrees/ignored files.
6. Record evidence, configure watchdogs and hand off through Herdr. Do not remove old checkout.
