# Session monitoring and migration

Pulse reads activity from enabled clients on the current Mac. An idle
session can remain listed after a turn ends. An agent stays busy while any
session is working. A request for attention takes precedence over working.

**Unknown** means a source is unreadable or its status is unrecognized.
A readable source with no active work shows **Idle**. When visibility returns,
Pulse resumes monitoring without replaying alerts for existing work.

## Local sources

- The first integration watches JSON metadata under `~/.claude/sessions`.
  It checks the process ID and, where available, process start time. It can
  distinguish desktop and terminal sessions when the record supplies an origin.
- The second integration discovers compatible numbered history and state
  databases in `~/.codex` and opens them read-only. It uses recent session
  logs for new or resumed work and during index outages. Project names come
  from the catalog even when turn history is locked. Missing labels can also
  come from the most recent 4 MiB of the thread name index. Pulse checks
  writer ownership for active sessions where the client creates writer files.
- The third integration reads Gemini CLI session logs (`session-*.json` and
  `session-*.jsonl`) under `~/.gemini/tmp/<project>/chats` and Antigravity
  session metadata and transcripts under `~/.gemini/antigravity`,
  `~/.gemini/antigravity-cli`, and Orca-managed Antigravity session folders.
  Project names come from `.project_root`, `~/.gemini/projects.json`,
  non-hashed directory names, or Antigravity workspace metadata. Machines
  without local session logs report the activity source as unavailable while
  still displaying account limits when available.

The app honors absolute `CLAUDE_CONFIG_DIR`, `CODEX_HOME`, and
`GEMINI_CLI_HOME` paths supplied to its process. Finder and login launches may
have a different environment from your terminal. A custom profile does not
borrow the default desktop account for usage.

Client formats can change. Some sessions may be missing, especially short
turns, remote sessions, and clients with history disabled. An abandoned turn
without a writer file can stay visible until it ages out. Work status is
independent of account limits. On launch or wake, existing work establishes a
baseline so it does not generate a burst of alerts.

## Remove old registrations

1. Quit the previous version. Replace the complete app bundle.
2. From the repository root, run `scripts/remove-legacy-hooks` to preview which
   default configuration files would change. The script requires Python 3.8+.
3. Inspect the preview. Run `scripts/remove-legacy-hooks --apply` to back up and
   remove matching entries. Backups have a timestamp and a `.bak` suffix in the
   original directory. Keep these private because they contain the full settings.
4. Restart affected clients. Run the preview again to confirm no matches remain.
   To roll back, quit those clients and restore the appropriate backup after
   checking for later edits.

The script skips symlinks, custom paths, modified managed blocks it does not
recognize, and other hook commands. It leaves the old bridge binary and token
directory alone. The current app does not invoke either.
