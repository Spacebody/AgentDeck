# Antigravity CLI usage (opt-in)

Opening AgentDeck or showing the agent does not enable collection. With a CLI
that advertises the `usage` command, enable **设置 → Agent 管理 → Antigravity →
通过 agy 自动刷新额度** to fetch official `agy usage --json` reports without
an interactive session. This separate opt-in is off by default. Ordinary quota
polls schedule at most one query per three minutes; manual refresh has a
30-second minimum interval. Cache-only reads never launch a process. Only
validated quota buckets are recorded, never the response text or token totals.
Older CLI versions can still use the status-line receiver below.

For interactive status-line collection, explicitly
enable it from the Antigravity quota panel, or manually merge the entry below
into `~/.gemini/antigravity-cli/settings.json` using the actual installed path.
Desktop alone does not supply these measurements.

## Desktop quota: feasibility assessment (not enabled)

The running desktop app is a plausible independent source, not a substitute name
for the CLI snapshot. [CodexBar's provider notes](https://github.com/steipete/CodexBar/blob/main/docs/antigravity.md)
describe an authenticated local quota-summary call, but this is not a documented
public integration contract. Desktop and IDE responses may differ in both
window coverage and account identity. The inspected installation had no verified
standalone quota snapshot. AgentDeck does not inspect session credentials or
make these calls.

Before considering an opt-in implementation:

1. Offer a one-shot "Read desktop quota" action with explicit consent. Explain
   which running app is queried and what is retained. Do not start an app or
   CLI, access Keychain, or fall back to a remote host on failure.
2. Require a supported, authenticated way to identify both the peer and the
   account. If unavailable, stop; process presence, model availability and
   identical percentages are not proof of account identity.
3. Compare a measured bucket ID, used/remaining direction, percent and reset
   time against the same account's official display near the same instant.
   Validate wrong account, missing weekly window, reset, signed-out, timeout
   and switched-account cases. Never infer 100% from a missing measurement.
4. Persist only normalized windows, actual observation time and a scoped
   account identifier. No credentials or raw server responses. Do not combine
   desktop and CLI observations until account identity has been verified.

This assessment is not permission for background polling. Enabling any
desktop query requires a separate decision after these checks.

```json
{
  "statusLine": {
    "type": "command",
    "stack_with_default": true,
    "command": "/usr/bin/python3 '/Applications/AgentDeck.app/Contents/Resources/antigravity_usage.py'"
  }
}
```

This keeps the CLI's built-in status line and adds the fixed label `Antigravity CLI`.
It does not display quota, session identifiers, or input text. Keep any
previous entry and restore it (or remove this entry) to stop collection.
The [official status-line JSON contract](https://antigravity.google/docs/cli/statusline/)
is the only input. No network, credentials, transcripts or prompts are accessed;
raw stdin is never saved or logged.

The opt-in action only inserts a missing `statusLine` into the initialized CLI
directory; it refuses custom/disabled entries, malformed settings and unsafe
paths. An already enabled AgentDeck command is left as-is. To stop collection,
disable the command in the CLI or remove the AgentDeck entry. Normal quota
refreshes pick up the first usable observation without forcing a scan.

The `antigravity.setup_state` field on `GET /api/quota` is `ready` when the
visible quota surface has usable reported quota; without it, `waiting` means
the receiver is configured, `available` means it can be installed, `conflict`
means settings cannot safely be changed, and `cli_missing` means the CLI
configuration directory is absent. These are not subscription or usage values.
`POST /api/antigravity/enable` accepts only a valid per-instance `proof` with
the usual loopback Host, Origin and JSON checks. The proof is lowercase hex
HMAC-SHA256 over UTF-8 `antigravity-enable:<health.instance_id>`, keyed by the
UTF-8 hex contents of the daemon's owner-only `antigravity-enable.token` in
AgentDeck Application Support. The key rotates after successful port binding,
is never sent over HTTP, and is not needed to read quota. A rejected proof
returns HTTP 403; an authorized request returns `{ok, setup_state}` without
returning settings, paths, credentials or command text.

- Quota is the latest reported CLI quota map, not a list of accounts. Only bucket
  IDs, reported balances/fractions, reset fields and observation time are retained.
  Disabled or known-expired buckets are omitted. Missing is unknown, not zero.
  Identical snapshots are coalesced for up to a minute; reset seconds are relative
  to `observed_at`, not to the time the dashboard reads the record.
- Each session's first cumulative input/output counters establish a baseline,
  not historical usage. A restored session with the same ID resumes from its
  saved high-water mark. Replays and regressing counters add nothing. Increases
  are grouped by the UTC hour they were observed, including after a gap; actual
  generation times within that gap are unknown. No missing hours are backfilled.
- Only hashed session IDs and their counters, hourly sums, and the quota snapshot
  are stored in `~/Library/Application Support/AgentDeck/antigravity-usage/`
  (directory 0700, SQLite file 0600). After disabling the hook, removing this
  directory clears collection history and baselines.

**Packaging:** bundle `antigravity_usage.py` beside `agentdeckd.py` in
`Contents/Resources/` before signing. No third-party Python packages are needed.
With automatic CLI refresh off, the daemon calls `antigravity_usage.read_usage()` without starting the CLI.
It returns `quota` and up to 744 observed UTC hourly bins in `hourly`; no
store returns `{"quota": {}, "hourly": []}` without creating files.
