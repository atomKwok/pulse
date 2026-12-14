# Notifications

All alerts use one macOS permission and sender. In **Settings → Notifications**
enable starts, finishes or attention requests independently. Sounds are off
by default. Send a test for an enabled agent to check permission and app routing.

A desktop alert opens the corresponding app. Terminal alerts try the owning
application when available and fall back to the desktop app. This does not
select a particular conversation, terminal tab or editor window.

An idle transition can also mean cancellation. Where the client only reports
idle, the alert says so. Explicit interruptions do not produce a finish alert.
Rapid transitions can replace a pending alert. Work already present when
monitoring starts does not send a start alert.

**Settings → Privacy** can hide project names in future notifications. This does
not delete delivered banners or change the session list. Use macOS Notification
Center to clear older alerts. If a test is submitted but no banner appears,
check notification settings, Focus, and the selected alert style.
