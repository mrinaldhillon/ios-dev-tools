---
name: drive-app
description: "How to drive an app's screen with the device plugin's elements, tap, type and scroll_to, on a simulator or a paired phone. Load before the first of them in a session."
---

# Driving an app's screen

The same tools are an MCP server and the shell command `ios-device <tool>`; if it does not resolve,
`${CLAUDE_PLUGIN_ROOT}/bin/ios-device`.

- `launch` the app, then read `elements`. Name an element by the label or `id=` printed there, and
  pass `bundleId` each time: without it the tools act on the Home Screen, where iOS's alerts are.
- Read `elements` again after each step that moves the screen, and narrow it with `contains` or `type`.
- A list holds only the rows near the screen: `scroll_to` searches for one that `elements` does not
  list. Pass `toward` when you know the way, and for a row of cards that moves sideways `inside`, with
  the name of one card in it.
- `tap` waits 3 seconds for its element. After a step that loads, `wait_for` the result, or with
  `gone` for the spinner to go.
- To move a row, `swipe` between two points with `holdFirst`. A drag down at a list's start closes a
  sheet or refreshes, and a swipe along a whole row can run its Delete: drag half the row's width.
- When an enabled button does nothing, tap the element inside it.
- An element with no label, or with one that many share: give it an `accessibilityIdentifier` in the
  code, named for its role (`task.done`). On a `Group`, `ForEach` or `Section` every child gets it.
- To prove a notification, read `getDeliveredNotifications` in the app: a swipe for Notification Center
  locks the device.
- `elements` does not show colour, clipping or overlap: `screenshot` does.
- At the end `stop_runner`, and `set` with `putBack` for the settings you changed.

## Proof

- To show that a change works, `record_steps` with a folder before the first step, and with `stop` at the
  end, before `stop_runner`. Have each step show one thing, `wait_for` what must be there, and give the
  user the path of `steps.md`. What is on the screen is kept as it is, so use made-up data.
- A simulator's result is no check on a phone.
- What is to be checked again and again belongs in a test: a screen's words and their order in a unit
  test; a flow, VoiceOver and the audit in a UI test. `ios-device support --help` has files for both.

## A phone

It must be unlocked, on a cable or on the same Wi-Fi, and named in the plugin's `phones` setting. The
user may have to enter the passcode once when automation starts: tell them before the first call.
