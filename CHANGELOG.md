# Changelog

Notable user-facing changes follow [Keep a Changelog](https://keepachangelog.com/en/1.1.0/).

## [Unreleased]

### Added

- Settings offers a project-name privacy switch, permission status and per-client test alerts ([#106](https://github.com/martinbha/agent-pulse/pull/106)).
- Diagnostics shows activity and usage sources and copies a summary without account or project details ([#107](https://github.com/martinbha/agent-pulse/pull/107)).
- Configured builds support signed update checks with automatic checking disabled by default ([#112](https://github.com/martinbha/agent-pulse/pull/112)).
- About opens the bundled font and symbol notices ([#116](https://github.com/martinbha/agent-pulse/pull/116)).

### Changed

- The app is now called Pulse and installs as `Pulse.app`, with a redrawn paper and green heartbeat icon. Settings carry over ([#118](https://github.com/martinbha/pulse/pull/118)).
- Local session monitoring replaces hook setup and separate notification senders, with usage bars for the windows each account reports ([#100](https://github.com/martinbha/agent-pulse/pull/100)).
- Session discovery accepts compatible database versions and custom profile directories ([#104](https://github.com/martinbha/agent-pulse/pull/104)).
- Session log monitoring reads new entries incrementally and avoids relaying out unchanged lists ([#108](https://github.com/martinbha/agent-pulse/pull/108)).
- The build supports universal binaries and validates bundled resources before replacing the local app ([#111](https://github.com/martinbha/agent-pulse/pull/111)).

### Fixed

- Session disclosures resize with the panel and show distinct project or session names where available ([#101](https://github.com/martinbha/agent-pulse/pull/101)).
- Monitoring reestablishes its baseline after wake and checks for abandoned writers ([#105](https://github.com/martinbha/agent-pulse/pull/105)).
- Resized panels stay within the bounds of their own display ([#110](https://github.com/martinbha/agent-pulse/pull/110)).
- Account readings appear independently and cached limits expire at reset ([#114](https://github.com/martinbha/agent-pulse/pull/114)).
- Settings controls respond to clicks across their full rows ([#120](https://github.com/martinbha/pulse/pull/120)).

### Security

- Pulse no longer reads Keychain, credential files or tokens. Plan limits come from the clients’ own sign-ins, and the bundle check rejects direct Keychain calls ([#120](https://github.com/martinbha/pulse/pull/120)).
