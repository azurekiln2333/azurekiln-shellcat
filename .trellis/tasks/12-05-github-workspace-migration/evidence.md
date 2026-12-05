# Migration evidence

## Preservation baseline: December 5, 2026

Old checkout: `D:/MyOtherNewProj/terminax` (remote `github`).
New checkout: `E:/MyNewProjects/AppProjects/azurekiln-shellcat` (remote `origin`).
Both fetch and push URLs are `https://github.com/azurekiln2333/azurekiln-shellcat.git`.
Compare canonical Git blobs, not Windows CRLF/LF working-file bytes.

Independent audit at `e8407071423b168eef02829d8856f30ed3880fe9` found:

- Old HEAD and GitHub migration branch: 389/389 blobs equal, no missing/extra blobs.
- New checkout and GitHub main: 196/196 blobs equal at initial
  `53023dc35be256f728f1bdd1a4d986cd985781ef`. Final synchronization is pending.
- Tracked durable Trellis: 67 files; portable integrations: `.agents` 46,
  `.claude` 53, `.codex` 8 and `.pi` 8. Trellis version is 0.6.17 and
  `.trellis/.developer` is tracked. Later evidence/spec additions increase totals.
- Four original `.workbuddy-ai/tools` sources and all seven preview PNGs retained.
- No application source removed. The only app/test/native-config deltas against
  initial main are the approved enum compatibility fix, three approved welcome
  assertion corrections and removal of machine signing fields.
- Thirteen reachable commit messages plus author/committer fields had zero
  Claude/Anthropic/Co-Authored-By/Generated-with or other AI attribution matches.
- No tracked compiled packages, credential files or build/cache trees. Original
  88-byte rawfile `buildinfo.json5` is a documented static source exception.

## Local-only preservation

Approved holding directory:
`E:/MyNewProjects/Temp/azurekiln-shellcat-migration-20261205`.

`preserved-local-config` contains 237 files, all SHA-256 equal to originals.
It preserves other agent-platform integrations, IDE settings, local properties,
OHOS local package/lock metadata and historical scratch content. The manifest
`preserved-local-config-sha256.json` SHA-256 is
`53F4189F8A15701377D3B57E9D7DAFB838DFB92E79DCB0CC02EB4C20EB282015`.
`preserved-trellis-local` contains nine matching originals: template hashes and
eight split workflow copies. Runtime session pointers, context/validation
snapshots and generated build/cache outputs are intentionally excluded from Git.

Historical memory files were also preserved byte-identically in
`research/legacy-notes/`. Their old local validation instructions are historical;
the current repository's cloud-only policy takes precedence.

An independent Temp/ARecyclerBin inventory inspected 44,843 non-build/cache
directories and 82 Git markers, finding zero shellcat/terminax remotes or common
directories. Old and new clones each list only themselves in `git worktree list`;
neither has a `.git/worktrees` administration directory. No migration worktree
was created. Repeat the checkout inventory at final synchronization.

## Cloud validation and fixes

PR #1 at `e840707` passed run `47504435366`, attempt 1: all ten jobs succeeded.
This includes source policy, complete Linux and Windows analysis/test suites,
six platform builds and the required aggregate. Both Windows SSH regression
cases executed and passed without skipping.

Earlier cloud failures led to these bounded fixes:

- `d435212`: desktop platform enum-name compatibility, explicitly user approved.
- `2788794`: Flutter warmup before strict machine JSON, Windows SSH fixture,
  direct Android download-retry helper, unsigned verbose iOS build.
- `8e2a769`: three test expectations match the already-existing ShellCat text,
  explicitly user approved.
- `e840707`: require complete iOS frameworks and desktop asset manifests.

OHOS validation was added after that green baseline: packager `fd42134`, pinned
workflow `466c4d2`, release manifest `f7bde1c`. GitHub rejected the initial YAML
because embedded Python escaped the indented block; `dc058a2` corrects it.
OHOS runtime results and final current-SHA checks remain to be recorded.

No local application builds or test suites were run. Two Pi reviewers reported
local Python AST/syntax checks contrary to the no-local-analysis instruction.
The coordinator stopped further execution and moved the generated
`.github/scripts/__pycache__/ohos-package.cpython-313.pyc` into the approved Temp
directory as `ohos-review-unintended.cpython-313.pyc`; it was not staged or pushed.
Subsequent reviews are source-text-only and executable checks run on GitHub.

## Signing

Central ShellCat registration merged via `qflistudio-release` PR #7 at
`2971c095a06e48028868d94d5337cf0d7b1277a4`. Runs `47499976854` and
`47502215455` succeeded. The current source IDs remain Android
`com.example.terminax` and OHOS `com.azurekiln.terminax`.

Names-only Actions secret inventory on December 5 is empty: 0/11 required
ShellCat credentials. The credential owner must provision the central service;
production signer equality has not been verified. Initial public history includes
encrypted password fields and local signing paths. Cleanup `c953a0c` only removes
them from the current tree; credential owner assessment/rotation remains open.
No historical values are reproduced here and history was not rewritten.

## Handoff and remaining gates

Herdr old workspace `w70`: root `p1`, workers `p3/p4/p5/p6`, watchdog `p7`.
New workspace `w81`: Codex `p1`, workers `p2/p3/p4/p5`, watchdog `p6`.
Codex is configured gpt-6-astra ultra. Worker target is newapi/gpt-6.1-sol/max;
repeated real provider errors caused a task-scoped deepseek-v4.1-flash fallback
for the old workers. Restore sol at their next task boundary. Both watchdogs use
deepseek-v4.1-flash and keep durable replay task text outside the repository.

Watchdog repair disabled time-idle/stall recovery after it incorrectly reset
completed workers. Recovery is permitted only for fresh actual errors or the
100-user-turn cap, with warning at 95. Normal completed/idle workers stay untouched.

Required remaining steps: latest PR Cloud CI and OHOS success; merge; main runs
success; fast-forward both clones; compare GitHub/old/new HEAD, trees and tracked
blobs; final branch/worktree audit; acknowledged new Codex handoff. Existing
bootstrap and entry-build tasks retain their real unfinished statuses. Do not
delete the old directory or recycle active watchdog/preservation paths before
these gates are satisfied.
