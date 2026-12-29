---
name: drive-app
description: "How to drive an app's screen with the device plugin's elements, tap, type and swipe, on a simulator or a paired phone. Load before the first of them in a session."
---

# Driving an app's screen

The same tools are an MCP server and the shell command `ios-device <tool>`; if it does not resolve,
`${CLAUDE_PLUGIN_ROOT}/bin/ios-device`.

- `launch` the app, then read `elements`. Name an element by the label or `id=` printed there, and
  pass `bundleId` each time: without it the tools act on the Home Screen, where iOS's alerts are.
- Read `elements` again after each step that moves the screen, and narrow it with `contains` or `type`.
- An element outside the screen is refused, and not scrolled to. A row that is not listed may only be
  off screen. To scroll without losing rows, drag between two points (`fromX`, `fromY`, `toX`,
  `toY`); a flick with `direction` slides on.
- A drag down from the top of a list can close a sheet or refresh.
- `tap` waits 3 seconds for its element; `wait` makes it longer. After a step that loads, read
  `elements` until the result is there.
- `elements` does not show colour, clipping or overlap: `screenshot` does.
- To see what the app prints as it starts, `launch` with `console`. On a phone `log` takes about two
  minutes.
- At the end `stop_runner`, and `set` each setting back to what `get` first said.

## A phone

- It must be unlocked, on a cable or on the same Wi-Fi, and named in the plugin's `phones` setting. The
  user may have to enter the passcode once when automation starts: tell them before the first call.
- `status_bar`, `privacy`, `boot`, `erase` and the like are a simulator's only.
