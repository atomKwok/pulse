# Usage and permissions

The menu shows whole percentages consumed. Open the panel to see each reported
window, remaining time until reset, plan information and optional model or
individual allowances. Zero is a valid reading. Missing windows are omitted.
The app does not infer a five-hour limit from the subscription name.

Automatic checks run about every five minutes in the background and every
minute with a panel open. Manual refresh bypasses the previous reading on
failure. During a temporary failure, automatic checks can keep a labeled copy
of the last successful reading for up to 15 minutes. Expired windows are removed
when recovering from a failed refresh.

## Where readings come from

- The first integration asks the signed-in command-line client for account
  usage. A confirmed sign-out stops the lookup. If unsupported, the app can
  use recent desktop history for the matching organization, then local
  account credentials for a direct provider request. The direct fallback can
  read the CLI credentials file, Keychain, an environment token, or encrypted
  desktop state. A refreshed CLI credential may be saved to its original
  record. Environment and desktop credentials are never written back.
- The second integration asks a temporary local account server for the plan
  and limits. It identifies the common windows by duration. A recent timestamped
  log reading can supply usage during temporary failures. Older clients without
  duration metadata use the legacy slot order.

## Local token usage

The **Usage** dashboard combines enabled clients. Choose Both or one client
and select Today, Yesterday, 7D, 30D or 13W. The longer periods include today
and the preceding six, 29 or 90 local calendar dates. The dashboard remembers
the selection. These filters never hide the clients’ plan limits or sessions.

Click **API value** or **Tokens** to switch the chart and rankings. The trend
shows hours for single days and days for longer periods. Each color shows the
selected client's contribution. Hover over a bar for the split or the token
total for exact input and output counts. Models and projects list the top three
for the current measure. Project groups use the working folder's final name,
so equally named folders are combined.

The activity grid always covers 13 weeks, or 91 local calendar days including
today. Each square represents one day. Dates outside the selection are dimmed.
Active days require recorded tokens. Busiest day follows the selected
measure. Daily average includes days with zero activity.

The reader uses local project logs under `~/.claude/projects` and session logs
under `~/.codex/sessions` and `~/.codex/archived_sessions`, respecting the
configured profile directories. It streams both plain JSONL and compressed
JSONL archives in memory. During the first scan, account limits can appear
before the dashboard finishes loading. A partial history warning means at
least one archive could not be read completely. The reader skips that archive
until a subsequent successful scan.

It merges repeated response blocks and uses
per-response counters where available. On older cumulative logs it counts
increments. Cached input and reasoning output already included in a reported
total are counted only once.

Local totals can span sign-ins. Missing logs and work on other machines can
make them differ from account activity. They cannot determine remaining plan
allowances. If the client reports no sign-in, sign in through that client
and use the refresh button. Local token totals remain available independently.

## Estimated API value

The API value card estimates what the selected period's
recorded tokens would cost at standard API list prices in USD. It does not
measure subscription charges, savings, or remaining plan capacity.

The estimate uses a bundled rate table dated December 14, 2026, from the
[Claude pricing table](https://platform.claude.com/docs/en/about-claude/pricing)
and [OpenAI API pricing](https://developers.openai.com/api/docs/pricing/).
Rates are applied per deduplicated response before adding up the period.
Input, output, cache reads and cache writes use separate rates. Long-context
thresholds apply per request. Cache writes use the shorter retention rate
unless a longer write is recorded. The estimate excludes service-tier and
regional adjustments, tool charges, and discounts. Historical periods use
the bundled rates throughout. No pricing data is downloaded at runtime.

A partial estimate omits unrecognized models. An asterisk marks partial chart amounts. Hover over the value for the
number of excluded tokens. If no model can be priced, the value is unavailable.

## Privacy and troubleshooting

Account checks can contact the provider. Recent session logs may contain
conversation text. The app parses local records in memory and does not save
transcripts. Provider credentials are excluded from copied diagnostics.

If a number looks stale, open **Settings → Diagnostics** to see the activity
source, usage source, and last successful check. Confirm the local client is
signed in to the intended account, then refresh. If Keychain access was denied,
a manual check can prompt again. Avoid sharing credentials, session logs or
configuration backups when reporting a problem.
