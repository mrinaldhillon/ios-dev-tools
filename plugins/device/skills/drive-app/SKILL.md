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
- A list holds only the rows near the screen, so a row that `elements` does not list may be further
  down. `scroll_to` searches for it, about ten rows in two seconds: pass `toward` when you know the way.
  A row of cards that moves sideways needs `inside`, with the name
  of one card in it.
- `tap` waits 3 seconds for its element. After a step that loads, `wait_for` the result, or with
  `gone` for the spinner to go.
- A switch, a slider or a picker's wheel: `adjust` sets it and reads it back.
- To move a row, `swipe` between two points with `holdFirst`.
- iOS's own alerts are on the Home Screen (no `bundleId`), but for the one after a failed Face ID,
  which `biometrics` names.
- `elements` does not show colour, clipping or overlap: `screenshot` does.
- To see what the app prints as it starts, `launch` with `console`. On a phone `log` takes about two
  minutes.
- To prove that a change works, `record_steps` with a folder before the first step, and with `stop` at the
  end, before `stop_runner`: it keeps every step with its answer, a picture and the elements. Have each step show one thing,
  `wait_for` what must be there, and give the user the path of `steps.md`. What is on the screen is kept as it
  is, so use made-up data.
- At the end `stop_runner`, and `set` each setting back to what `get` first said.

## A phone

- It must be unlocked, on a cable or on the same Wi-Fi, and named in the plugin's `phones` setting. The
  user may have to enter the passcode once when automation starts: tell them before the first call.
- `status_bar`, `privacy`, `send_push`, `add_media`, `biometrics`, `boot`, `erase` and the like are a
  simulator's only.
