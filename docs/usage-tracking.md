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
  usage. If unsupported, it can use recent desktop usage history, then local
  account credentials for a direct provider request. The direct fallback can
  read the CLI credentials file, Keychain, an environment token, or encrypted
  desktop state. A refreshed CLI credential may be saved to its original
  record. Environment and desktop credentials are never written back.
- The second integration asks a temporary local account server for the plan
  and limits. It identifies the common windows by duration. A recent timestamped
  log reading can supply usage during temporary failures. Older clients without
  duration metadata use the legacy slot order.

## Privacy and troubleshooting

Account checks can contact the provider. Recent session logs may contain
conversation text. The app parses local records in memory and does not save
transcripts. Provider credentials are excluded from copied diagnostics.

If a number looks stale, open **Settings → Diagnostics** to see the activity
source, usage source, and last successful check. Confirm the local client is
signed in to the intended account, then refresh. If Keychain access was denied,
a manual check can prompt again. Avoid sharing credentials, session logs or
configuration backups when reporting a problem.
