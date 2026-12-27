# Open Quota: audit (December 2026)

What the audit pass changed, what was checked on the simulator, and what is
still open. Built with Xcode 27.3 against the iOS 26 SDK; deployment target iOS 26.

## Fixed

**Secrets**
- The AccessKey Secret is masked on entry, stored in the Keychain and no longer shown.
- "Replace key" asks for both halves of an AccessKey pair.
- Existing accounts move their secrets into the Keychain on first launch.

**App lock**
- The cover is its own window above sheets and alerts, so an open sheet no longer shows through.
- It also covers the app while it is inactive, so the app switcher never takes a picture of the figures.

**Alerts**
- One delivery path for threshold, reset, budget and spike alerts.
- A sent-stamp is saved only when iOS accepted the notification.
- Permission is asked at the first alert that is due, and when a budget is saved.
- If notifications are denied, every alert switch goes back off and an "Open Settings" prompt appears.
- Threshold alerts fire once per limit window, not once per launch.
- Background refresh finishes the alert checks.

**Spend**
- Missed days share the rise evenly instead of spiking on the day the app next ran.
- A new month starts from zero. Last month's readings no longer count toward this month.
- Monthly totals use `BillingMonth`, so the UTC month and the device month are kept apart.

**Keychain**
- A read while the device is locked before first unlock is no longer reported as a missing key.

**ChatGPT**
- A rolled session cookie is saved back to the Keychain.
- Renamed session cookies are accepted.

**Providers**
- Anthropic and OpenAI month labels say UTC. OpenAI's day total reads "Today (UTC)".
- OpenRouter resets at midnight UTC, with weeks starting on Monday.
- xAI debt is shown as a negative figure. The sign is confirmed in xAI's documentation.
- The Alibaba Cloud credit line is no longer counted twice.
- Alibaba Token Plan is listed under plans, not rate limits.

**Titles and labels**
- A figure that is what remains gets "left" in its title ("36% left").
- The heatmap label respects "Hide amounts".
- Budget input accepts grouped numbers ("1.000,50" and "1,000.50").

**Other**
- Demo mode never writes saved files, so sample data cannot overwrite a real board.
- Widgets show the sample board in demo mode.
- `Services/WatchSync.swift` is removed. There is no watch app.
- Provider logos replace the old glyphs in the app and widgets. LiteLLM and custom endpoints keep an SF Symbol.

## Checked

- `xcodebuild test`: 12 of 12 tests pass, with no compiler warnings.
- Simulator (iPhone 18 Pro, iOS 26, light and dark):
  - Home Screen medium widget, with the top right filled and the real Claude mark.
  - Live Activity card on the Lock Screen and the Dynamic Island compact view.
  - Widget tap opens the account it shows.
  - Budget alert prompt, and the "Open Settings" prompt after notifications are denied.
  - App lock: the cover goes over an open sheet, and after unlock the sheet returns.
  - Face ID unlock on the simulator (simulated match).
- Each widget size rendered in light and dark.

## Not checked

- Control Center control on a device.
- "Replace key" with a real secret.
- Alerts actually delivered on a device, and the threshold text on a real account.
- A sideloaded build with a renamed App Group. The unsigned IPA needs a signing tool before it can read the widget data.
- Lock Screen widgets in dark mode with real data.
