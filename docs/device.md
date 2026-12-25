# The `device` plugin: design

For the owner to accept before the tools are written. One tool, `list`, exists already.
Checked against Xcode 27.3: `devicectl`'s own help, and the simulator server in `ios-kit`
(`bin/simulator-mcp`), whose 21 tools this plugin takes over.

## The gap it fills

Xcode's MCP server can install and run a project's app and step through its screen. It does not
change a device's settings, manage simulators, grant privacy permissions, read a device's log or
work for a client that has no project open. A client with no shell cannot run `simctl` or
`devicectl` at all. This plugin is those commands as tools, with inputs checked and answers read back.

It does not tap or type. On a simulator Xcode's own tools do; on a phone that is `ui-proof`'s job.

## One rule for both kinds of device

Every tool takes `device`: a name or UDID exactly as `list` shows it. A name that two devices share
is refused, with their UDIDs. The tool finds out whether it is a simulator or a phone, and the caller
does not say.

`devicectl` is used wherever it reaches both kinds, so one code path serves both. `simctl` is used
only for what a simulator alone has. A tool that a phone cannot do answers "not on a phone: <why>",
as an error, so a model does not try again.

## The tools

| Tool | What it does | Underneath | Phone |
|---|---|---|---|
| `list` | Devices: name, kind, model, iOS, state, UDID | `devicectl list devices` | yes (done) |
| `get` | Every look and accessibility setting, as it reads now | `devicectl device info appearance`, `info voiceover` | yes |
| `set` | Change settings; answers `name: was X, now Y`, an error if one does not read as asked | `devicectl device settings appearance`, `settings voiceover` | yes |
| `screenshot` | The screen, as a JPEG no wider than 1568 points | `devicectl device capture screenshot`, then ImageIO to scale | to try |
| `apps` | Installed apps: name, bundle id, version | `devicectl device info apps` | yes |
| `install` | Install a built `.app` | `devicectl device install app` | yes |
| `uninstall` | Remove an app and its data | `devicectl device uninstall app` | guarded |
| `launch` | Launch an app with arguments and environment; ends a running copy unless told to keep it | `devicectl device process launch` | yes |
| `terminate` | End a running app | `devicectl device process terminate` | yes |
| `open_url` | Open a URL or a deep link | `devicectl device process openURL` | to try |
| `orientation` | Read or set portrait and landscape (new) | `devicectl device orientation` | to try |
| `log` | An app's recent log lines, filtered | `simctl spawn … log show` | no: to design |
| `status_bar` | A fixed clock, battery and signal for screenshots | `devicectl device simulate statusBar`, else `simctl status_bar` | to try |
| `location` | Set or clear a simulated location | `devicectl device simulate location`, else `simctl location` | to try |
| `privacy` | Grant, revoke or reset an app's permission | `simctl privacy` | no: Apple has no such command for a phone |
| `boot`, `shutdown`, `restart` | Simulator power | `simctl boot`, `bootstatus`, `shutdown` | no |
| `models`, `create`, `erase`, `delete` | Simulator lifecycle | `simctl list`, `create`, `erase`, `delete` | no |

"To try" means `devicectl` has the command, and whether it works on a phone and on a simulator is
found out during the port, on a simulator of the suite's own and on a phone the owner names.
Each result goes into this table.

Left out on purpose: push notifications, adding photos, the pasteboard, screen recording, reboot,
rename, and resetting a phone. Each can be added when a use for it appears.

## Guards

- Inputs are checked in the tool: a bundle id, a URL, an environment name and a process name each
  against a pattern; a path must be absolute and an existing `.app`. Arguments go to Apple's
  commands as a list, never through a shell.
- `erase` and `delete` work only on a simulator that is shut down, named by exactly one device.
- **A phone is someone's real device.** Proposed: reading, settings, launch, terminate and
  screenshot work on any paired phone. `install` and `uninstall` on a phone need the phone named
  in the plugin's setting `phones`, which is empty by default. `set` on a phone answers with the
  old values so that they can be put back. Nothing ever resets, renames or reboots a phone.

## Depends on

Nothing but Xcode. No other plugin.

## Cost in a session's context

One MCP server with about 22 tool descriptions of one sentence each, and two sentences of server
instructions. No skill and no hook. The estimate is 900 words; it is measured when the tools exist.

## Tests

About ten for each group of tools (settings, apps, simulator lifecycle, the rest), against a
stand-in that keeps a device's state and answers as `devicectl` and `simctl` do. They assert the
answer and the resulting state. The 22 cases of `ios-kit`'s `tests/test_simulator_mcp.py` are the
list of behaviours to keep. A run on a real simulator is a separate script, `scripts/live-device`.

## What the owner decides

1. The phone guard above: is naming a phone in a setting the right bar for `install` and `uninstall`?
2. Which phone, if any, the port may be tried on.
