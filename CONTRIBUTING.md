# Contributing to .minions

## Development Workflow

All changes happen on a **feature branch** off `fm/<task-name>` (never on `main`).
The branch name should reflect the task, e.g. `fm/claude-cli-deps`.

### Before making changes

1. **Check inbox** — list `/home/codespace/.firstmate/state/<task-name>.inbox/*.msg` and act on each in numeric order, then move to `handled/`
2. **Run `no-mistakes doctor`** — ensure the repo is initialized and the daemon is healthy
3. **Accept the brief** — the `## Captain's intent` subsection defines the work; preserve those exact words when passing `--intent` to no-mistakes

### Making changes

- **Edit inside the worktree only** — keep all proofs/scratch output under `/home/codespace/.firstmate/data/<task-name>/` or a temporary directory
- **Never push to `main`** — always commit to your feature branch
- **Use `git -c commit.gpgsign=false`** to avoid GPG signing errors (the signing agent is separate from the workflow)
- **`bash -n` + `shellcheck` on every edited script** — syntax and lint must pass before committing
- **No `cd` in scripts** — use absolute paths, `git -C <abs>`, or subshells `( cd <abs> && ... )`

### The no-mistakes pipeline

- **`/no-mistakes`** (validate-only) or **`/no-mistakes <task>`** (task-first)
- Pass `--intent` with only the Captain's intent subsection body, not `## Task`, not `## Firstmate spec`, not your own decisions/tradeoffs
- The `--intent` string must be self-sufficient: codebase + that string should let a reviewer reconstruct the specification
- **Never pass `--yes`** to `no-mistakes axi run` or `no-mistakes axi respond` — it auto-resolves every gate including `ask-user` findings
- Gates: respond with `--action approve`, `--action fix --findings <id1,id2>`, `--action skip`, or `--action abort --reason "<why>"`
- **ask-user findings** are escalated verbatim — never approve/fix/skip them yourself

### Before reporting done

- **`done:` line** in `/home/codespace/.firstmate/state/<task-name>.status` — format: `done [at=<epoch>]: {summary}`
- PR must be non-draft: `gh-axi pr view <number>` must print `draft: no`
- If draft, mark ready: `gh-axi pr ready <number>`
- After `no-mistakes` reports CI green, read the PR back and confirm it is not a draft
- Append `done [at=<epoch>]: PR {url} checks green` and stop

### Code standards

- **Shell scripts**: `bash -n` must pass; `shellcheck` exit 0 preferred; no `cd` at top level
- **Markdown**: follow existing doc patterns in `docs/` (YAML front matter not used; free-form with H2/H3 headers)
- **Dependencies**: `etc/deps.yaml` is the single source of truth; `scripts/sync-versions.sh` regenerates `versions.env`; never hardcode versions
- **Dependencies out of scope**: no docker changes, no VS Code extension work, no new dependency beyond what the brief requires

### Getting help

- `no-mistakes doctor` — checks repo + daemon health
- `no-mistakes axi status` — pipeline state + branch sync
- `no-mistakes axi retry --run <id>` — continues a parked run from the preserved head
- Inbox messages: `find /home/codespace/.firstmate/state/claude-cli-deps.inbox -maxdepth 1 -name '*.msg' | sort -V`
- Always append status via: `echo "{state} [at=<epoch>]: {one short line}" >> '/home/codespace/.firstmate/state/<task-name>.status'`

## Common Pitfalls

- Forgetting to run `scripts/admin-update.sh` after `deps.yaml` changes → badge/version sync failure
- Forgetting `bash -n` on edited scripts → CI lint failure
- Passing `--yes` to no-mistakes → auto-resolves gates, violates fleet rule
- Merging to `main` directly — always use a feature branch + PR
- Editing `.github/workflows/` directly is usually discouraged; prefer `.node-version`/deps flow, but required CI fixes (e.g. disk space) may edit workflows with justification

## Who to Contact

- Inbox messages from `/home/codespace/.firstmate/state/<task-name>.inbox/` — act in numeric order
- `no-mistakes` daemon errors → check socket connection, then `no-mistakes doctor`
- PR review blocks → `gh-axi pr view <number>` to inspect, `gh-axi pr ready <number>` to unblock
