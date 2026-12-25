# The `device` plugin: design

Accepted by the owner on 2026-12-25, and built.
Checked against Xcode 27.3: `devicectl`'s own help, and the simulator server in `ios-kit`
(`bin/simulator-mcp`), whose 21 tools this plugin takes over.

## The gap it fills

Xcode's MCP server can install and run a project's app and step through its screen. It does not
change a device's settings, manage simulators, grant privacy permissions, read a device's log or
work for a client that has no project open. A client with no shell cannot run `simctl` or
`devicectl` at all. This plugin is those commands as tools, with inputs checked and answers read back.

It does not tap or type yet. That is planned for this plugin, as the functions `ui-proof` is built
on, and comes with that phase (PLAN.md, section 4). Until then Xcode's own tools drive a simulator.

## One rule for both kinds of device

Every tool takes `device`: a name or UDID exactly as `list` shows it. A name that two devices share
is refused, with their UDIDs. The tool finds out whether it is a simulator or a phone, and the caller
does not say.

`devicectl` is used wherever it reaches both kinds, so one code path serves both. `simctl` is used
only for what a simulator alone has. A tool that a phone cannot do answers "not on a phone: <why>",
as an error, so a model does not try again.

## The tools

Built and tried on Xcode 27.3, on a simulator and on a paired iPhone (2026-12-25).

| Tool | What it does | Underneath | Simulator | Phone |
|---|---|---|---|---|
| `list` | Devices: name, kind, model, iOS, state, UDID | `devicectl list devices` | works | works |
| `get` | Every look and accessibility setting, as it reads now | `devicectl device info appearance`, `info voiceover` | works | works |
| `set` | Change settings; answers `name: was X, now Y`, an error if one does not read as asked | `devicectl device settings appearance`, `settings voiceover` | works | works |
| `screenshot` | The screen, as a JPEG no longer than 1568 pixels | `devicectl device capture screenshot`, scaled with ImageIO | works | works |
| `orientation` | Which way up the device is; with `to`, turn it | `devicectl device orientation get`, `set` | works | works |
| `apps` | Installed apps: name, bundle id, version | `devicectl device info apps` | works | works |
| `install` | Install a built `.app` | `devicectl device install app` | works | guarded; the guard is tried, a real install is not |
| `uninstall` | Remove an app and its data | `simctl uninstall`; on a phone `devicectl device uninstall app` | works | guarded; the guard is tried, a real uninstall is not |
| `launch` | Launch an app with arguments and environment; quits a running copy unless told to keep it | `devicectl device process launch` | works | works |
| `terminate` | Quit a running app | `simctl terminate`; on a phone the app's process is found, then `devicectl device process terminate` | works | works |
| `open_url` | Open a URL or a deep link | `devicectl device process openURL` | works | works |
| `location` | Set or clear a simulated location | `devicectl device simulate location` | works | works |
| `status_bar` | A fixed clock, battery and signal for screenshots | `devicectl device simulate statusBar` | works | no: the phone answers that it does not support it |
| `privacy` | Grant, revoke or reset an app's permission | `simctl privacy` | works | no: Apple has no such command for a phone |
| `log` | A process's recent log lines, filtered | `simctl spawn … log show` | works | no: not designed yet |
| `boot`, `shutdown`, `restart` | Simulator power | `simctl boot`, `bootstatus`, `shutdown` | works | no |
| `models`, `create`, `erase`, `delete` | Simulator lifecycle | `simctl list runtimes`, `create`, `erase`, `delete` | works | no |

What trying it showed:

- `devicectl` lists a simulator's processes without their programs, so it cannot find an app's
  process there. `terminate` uses `simctl` on a simulator for that reason.
- `devicectl device uninstall app` failed once and worked once on the same simulator with the
  same app, and the cause was not found. `uninstall` uses `simctl` on a simulator.
- `lookAndFeel` (clear or tinted) is accepted and changes nothing on iOS 27.3, on a simulator and
  on the phone. `set` reports it as not reading so.
- A color filter reads back as on or off: `devicectl` does not report which.
- An argument of the app's that begins with a dash reaches the app only after a `--`, and
  `devicectl`'s own flags must come before the app's bundle id.

Left out on purpose: push notifications, adding photos, the pasteboard, screen recording, reboot,
rename, and resetting a phone. Each can be added when a use for it appears.

## Guards

- Inputs are checked in the tool: a bundle id, a URL, an environment name and a process name each
  against a pattern; a path must be absolute and an existing `.app`. Arguments go to Apple's
  commands as a list, never through a shell.
- `erase` and `delete` work only on a simulator that is shut down, named by exactly one device.
- **A phone is someone's real device.** Reading, settings, launch, terminate, screenshot,
  orientation, location and opening a URL work on any paired phone. `install` and `uninstall` on a
  phone need the phone named in the plugin's setting `phones` (or `IOS_DEVICE_PHONES` for a client
  that is not Claude Code), which is empty by default. Nothing resets, renames or reboots a phone.
- Nothing is put back by itself: `set` answers with the old values so that the caller can.

## Depends on

Nothing but Xcode. No other plugin.

## Cost in a session's context

One MCP server with 22 tools: about 1,200 words of names, descriptions and schemas, and 94 words
of server instructions (measured). No skill and no hook.

## Tests

`swift test` runs 22 tests of the tools against a stand-in that keeps devices, settings and apps
and answers as `devicectl` and `simctl` do. They assert the answer and the resulting state.
`scripts/live-device` runs 28 steps on a simulator it makes and deletes. The phone was tried by
hand; there is no script for it.

## Still open

- Driving the screen: tap, type, swipe, press a button, read the elements on screen.
- A phone's log.
- A real install and uninstall on a phone, with a signed device build.
