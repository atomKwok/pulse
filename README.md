<h1>
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/brand/pulse-lockup-dark.svg">
    <img src="docs/brand/pulse-lockup.svg" alt="Pulse" width="280">
  </picture>
</h1>

Pulse is a macOS menu bar utility that shows both the **live work status**
and the **current usage** of local AI coding agents such as Claude Code,
Codex, and Gemini.

The app watches local session records and reads account limits using existing
sign-ins. It needs no custom hooks or local server.

> This project is unofficial and is not affiliated with, endorsed by, or
> maintained by Anthropic, OpenAI, or Google.

<table>
  <tr>
    <td width="50%" valign="top" align="center">
      <picture>
        <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/panel-dark.webp">
        <img src="docs/screenshots/panel.webp" width="400" alt="Pulse menu bar pills reading 24/68 and 12/41, with the dropdown showing Claude Code and Codex limits, three Claude sessions, and 30-day usage">
      </picture>
      <br>
      <sub><b>Menu bar and dropdown</b>: limits, reset times and live sessions</sub>
    </td>
    <td width="50%" valign="top" align="center">
      <picture>
        <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/usage-dark.webp">
        <img src="docs/screenshots/usage.webp" width="400" alt="Pulse usage details with a daily cost trend, top models and projects, and a 90-day activity grid">
      </picture>
      <br>
      <sub><b>Usage details</b>: daily trend, models, projects and activity</sub>
    </td>
  </tr>
</table>

## What it shows

- **Menu bar** shows the percentage consumed for each available limit. For
  example, `24/68` means 24% of the five-hour allowance and 68% of the weekly
  allowance. A weekly-only plan shows one number. A solid pill means idle.
- **Dropdown** shows the plan, reset times, optional limits, and expandable
  sessions. Click the refresh icon to check usage immediately.
- **Settings** controls visibility, colors, launch at login, the pinned panel
  shortcut, alerts, and project-name privacy. Diagnostics shows how each
  integration is working and when usage last succeeded.

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/settings-dark.webp">
    <img src="docs/screenshots/settings.webp" width="560" alt="Pulse Settings on the Appearance tab, with pill previews, per-client colors and activity state colors">
  </picture>
</p>

Plan limits come from the signed-in Claude, Codex, and Gemini (Antigravity)
clients or recent local usage history, with no separate sign-in. Pulse never
reads Keychain or manages provider credentials. See
[docs/usage-tracking.md](docs/usage-tracking.md) for the sources and privacy
details.

## Install from source

Pulse currently supports macOS 14 and newer. Until Homebrew distribution
is available, building from source requires:

- Apple Command Line Tools with Swift 6.2 or newer (`xcode-select --install`)
- Git

Clone and build the app:

```bash
git clone https://github.com/martinbha/pulse.git
cd pulse
scripts/build-app-bundle
mkdir -p "$HOME/Applications"
ditto "dist/Pulse.app" "$HOME/Applications/Pulse.app"
open "$HOME/Applications/Pulse.app"
```

The source build is locally signed. Open the menu bar dropdown and choose
**Settings**. Allow notifications if you want alerts. Pulse does not access
Keychain or manage provider credentials. The clients handle their own sign-ins,
and local session monitoring works independently of plan checks.

**Upgrading from Agent Pulse?** The app is now called Pulse and installs as
`Pulse.app`. Quit Agent Pulse and delete `Agent Pulse.app` from Applications.
Your settings carry over because the bundle identifier is unchanged. If you
used Launch at login, turn it on again in Pulse's Settings.

**Upgrading from a hook-based installation?** Quit the old app and replace the
whole bundle. Copying into an existing bundle with `ditto` may retain obsolete
helpers. Run `scripts/remove-legacy-hooks` to preview old registrations, then
review the [migration instructions](docs/session-monitoring.md) before applying
changes.

## Development

Build the executable:

```bash
swift build
```

Run the tests (use the wrapper — it adds the framework search paths that
Command Line Tools-only installs need; with full Xcode, plain `swift test`
also works):

```bash
scripts/test
```

Build a launchable menu bar app bundle:

```bash
scripts/build-app-bundle
open "dist/Pulse.app"
```

Refresh the README screenshots. The script opens the real panel and settings
with sample sessions and usage, captures only its own windows in light and
dark, and writes lossless WebP files to `docs/screenshots`. It needs `cwebp`
(`brew install webp`):

```bash
scripts/capture-screenshots
```

## Documentation

- [Session monitoring and migration](docs/session-monitoring.md)
- [Usage sources and account permissions](docs/usage-tracking.md)
- [Notification privacy and routing](docs/notifications.md)
- [Build validation and optional updates](docs/packaging.md)
