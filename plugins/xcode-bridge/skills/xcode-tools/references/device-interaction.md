# Xcode's `DeviceInteraction` tools

They drive a simulator by coordinates. Load Apple's `device-interaction` skill first.

- Call `DeviceInteractionInstallAndRun` once a session, whatever its description says: a second call
  wipes the state under test.
- Tap the `hitPoint` from a fresh dump. Dump again after typing and after each scroll. A target under a
  bar or the keyboard still reports one: scroll it clear first.
- When an enabled button does nothing, tap the element inside it, which has a tighter frame.
- Type and delete with `sender keyboard` (`sender keyboard kbd \u{0008}`), never by tapping keys.
- Scroll with one drag a call, `mt [x 740] 0.35 [x 183] 0.25 [x 180] 0.05`, over at most 85% of the
  `Vertical scroll bar`'s frame. The creep before the lift stops the list; a flick, or two drags, skips rows.
- A row missing from a dump may only be off the screen: scroll to it before calling it absent.
- Do not drag down at a list's start (`value: 0%`): it closes a sheet or refreshes.
- End every session.

## When a session fails

- "already in use by a different session with key '<key>'": `DeviceInteractionEndSession` with that
  key, if the session is yours.
- "Session doesn't exist anymore", and still "already in use by that key": shut the simulator down,
  and start under a new key.
- "Session not found" on the first call: `ios-xcode status` must show the service running. If it does,
  report it and stop: new keys and another install do not help.
- "Session not found" later, or "currently in use or was recently used": start under a new key.
- After a recovery, trust the screen over `applicationState`.
- Never kill `XcodeService`: it breaks every open session's Xcode tools.
