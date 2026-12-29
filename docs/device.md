# The `device` plugin: design

Accepted by the owner on 2026-12-25, and built.
Checked against Xcode 27.3: `devicectl`'s own help, and the simulator server in `ios-kit`
(`bin/simulator-mcp`), whose 21 tools this plugin takes over.

## The gap it fills

Xcode's MCP server can install and run a project's app and step through its screen. It does not
change a device's settings, manage simulators, grant privacy permissions, read a device's log or
work for a client that has no project open. A client with no shell cannot run `simctl` or
`devicectl` at all. This plugin is those commands as tools, with inputs checked and answers read back.

It also reads and drives an app's screen (since 0.5.0). Xcode's own interaction tools do that on
a simulator only: they refuse a paired phone, they address the screen by coordinates alone, and
they need Xcode's MCP service. This plugin's `elements`, `tap`, `type`, `swipe` and `press` work
the same on a simulator and a phone, find an element by its label or identifier, and need only
Xcode. `ui-proof` is to be built on them.

## One rule for both kinds of device

Every tool takes `device`: a name or UDID exactly as `list` shows it. A name that two devices share
is refused, with their UDIDs. The tool finds out whether it is a simulator or a phone, and the caller
does not say.

`devicectl` is used wherever it reaches both kinds, so one code path serves both. `simctl` is used
only for what a simulator alone has. A tool that a phone cannot do answers "not on a phone: <why>",
as an error, so a model does not try again.

## The tools

Built and tried on Xcode 27.3, on a simulator and on a paired iPhone with iOS 27.3.1 (2026-12-25;
the screen tools, the console, the phone's log and a signed install on 2026-12-27).

| Tool | What it does | Underneath | Simulator | Phone |
|---|---|---|---|---|
| `list` | Devices: name, kind, model, iOS, state, UDID | `devicectl list devices` | works | works |
| `get` | Every look and accessibility setting, as it reads now | `devicectl device info appearance`, `info voiceover` | works | works |
| `set` | Change settings; answers `name: was X, now Y`, an error if one does not read as asked | `devicectl device settings appearance`, `settings voiceover` | works | works |
| `screenshot` | The screen, as a JPEG no longer than 1568 pixels | `devicectl device capture screenshot`, scaled with ImageIO | works | works |
| `orientation` | Which way up the device is; with `to`, turn it | `devicectl device orientation get`, `set` | works | works |
| `apps` | Installed apps: name, bundle id, version | `devicectl device info apps` | works | works |
| `install` | Install a built `.app` | `devicectl device install app` | works | works, guarded, with a build signed for the phone |
| `uninstall` | Remove an app and its data | `simctl uninstall`; on a phone `devicectl device uninstall app` | works | works, guarded |
| `launch` | Launch an app with arguments and environment; quits a running copy unless told to keep it. With `console`, answers after that many seconds with what the app printed and logged | `devicectl device process launch`, with `--console` | works | works |
| `terminate` | Quit a running app | `simctl terminate`; on a phone the app's process is found, then `devicectl device process terminate` | works | works |
| `open_url` | Open a URL or a deep link | `devicectl device process openURL` | works | works |
| `location` | Set or clear a simulated location | `devicectl device simulate location` | works | works |
| `elements` | The elements on an app's screen, one a line: type, label, identifier, value, frame, state | the runner: `XCUIApplication.snapshot()` | works | works, guarded |
| `tap` | Tap an element by label or identifier, or a point; long press and double tap | the runner: `XCUIElement.tap()`, `press(forDuration:)`, `doubleTap()` | works | works, guarded |
| `type` | Type into the field with the keyboard, or into a named field | the runner: `XCUIApplication.typeText(_:)` | works | works, guarded |
| `swipe` | Flick one way, or drag slowly between two points | the runner: `swipeUp()` and the others; `press(forDuration:thenDragTo:withVelocity:thenHoldForDuration:)` | works | works, guarded |
| `press` | Press Home, Action, Camera or a volume button | the runner: `XCUIDevice.press(_:)` | Home works; no volume buttons | Home works; the others were not pressed |
| `stop_runner` | Stop the runner; with `remove`, uninstall its app | the runner's `end`, then `devicectl` or `simctl` | works | works |
| `status_bar` | A fixed clock, battery and signal for screenshots | `devicectl device simulate statusBar` | works | no: the phone answers that it does not support it |
| `privacy` | Grant, revoke or reset an app's permission | `simctl privacy` | works | no: Apple has no such command for a phone |
| `log` | A process's recent log lines, filtered | `simctl spawn … log show`; on a phone `devicectl device sysdiagnose`, then `log show --archive` | works | works, guarded: about two minutes a call (106 s measured) |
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

- A failed install's cause sits under a wrapper that says only "Failed to install the app on the
  device". A refusal now carries the words of each cause under it.

Left out on purpose: push notifications, adding photos, the pasteboard, screen recording, reboot,
rename, and resetting a phone. Each can be added when a use for it appears.

## Reading and driving the screen

**The runner.** `devicectl` and `simctl` have no command that touches the screen or reads its
elements, and no public Mac framework reaches an iOS device's screen. XCUIAutomation does, from
inside a UI test. So the plugin ships the source of one small UI test, the runner
(`plugins/device/runner`: an 18-line hand-written Xcode project and one Swift file), and builds it
on the user's Mac with `xcodebuild`. A Swift package cannot hold it: a package's tests are hosted
by Apple's `xctest` tool, which answers "use of XCUIApplication is not supported".

**A call.** The first `elements`, `tap`, `type`, `swipe` or `press` for a device:

1. copies the runner's source to `~/Library/Application Support/ios-dev-tools/device/runner` and
   runs `xcodebuild build-for-testing` there, which rebuilds only what changed;
2. takes the test run file Xcode wrote, and writes a copy that keeps no attachments (as written,
   Xcode films the whole session) and names no install root (see below);
3. starts `xcodebuild test-without-building` on that copy, in a session of its own, with a port,
   a random token and an idle limit in its environment;
4. waits until the runner answers, and keeps the session (address, port, token, process) in a file
   only the user can read.

Later calls find the session and send one line of JSON each. The runner stops after ten minutes
without a call, or on `stop_runner`. A runner built from other source than this version's is
stopped and replaced. One call at a time reaches a device's runner: a second caller waits for the
first, since the runner serves one connection at a time and a busy one would look dead.

A saved session is used only while the process it started is still that `xcodebuild`. A port is
given out again once its runner has ended, and the token must not go to whatever listens there next.

**Addressing.** The runner listens on `::1` for a simulator. For a phone it listens on the address
of the tunnel between this Mac and the phone, and the Mac connects to it directly. Over Wi-Fi that
tunnel exists only while it is used: it ends after some idle seconds, and the next one has another
address. So the address is asked for with `devicectl device info details`, which opens the tunnel,
just before the runner is started, and asked for again while waiting, which keeps the tunnel up.

**What the app must be.** In front. The runner never starts an app: `launch` does that, and an
app that is not in front is refused with those words. Starting an app that is not installed from
inside a UI test blocks for 280 seconds (measured), which is why. With no `bundleId` the tools
read and drive the Home Screen, which also holds iOS's own alerts.

**Finding an element.** By exact label, identifier or both, optionally of one type, as `elements`
prints it. Several matches are refused with each of them listed, unless all the others lie inside
the first: the text inside a button carries the button's label, and to a finger they are one thing.
An element that is covered or outside the screen is refused, and not scrolled to.

**What `elements` leaves out.** Elements with no label, identifier, value or placeholder; a text
that repeats the label of the element it is inside; a picture with no label; a keyboard's keys.
`type` and `contains` narrow the list, and `type: Image` shows every picture.

Measured on 2026-12-27 (Xcode 27.3):

| | Simulator | iPhone 18 Pro, iOS 27.3.1, on a cable |
|---|---|---|
| First call ever on this Mac, runner never built | 19 s | not timed apart |
| First call, runner's source changed | about 7 s | not timed apart |
| First call, runner built | 3 s | 4 to 5 s |
| `elements` | 0.2 s | under 1 s |
| `tap` | about 1 s | 1 s |
| `type` into a named field | about 2 s | 2 to 3 s |
| `press` Home | 1 s | 1 s |

What trying it showed:

- **The install root.** Xcode 27.3 writes `DSTROOTPath` into the test run file. With it,
  `xcodebuild test-without-building` on a phone fails at once: "Root install style is not
  supported on this device. To install internal content, the device must … be running an internal
  OS build." Without the key the runner installs and runs. A simulator runs either way.
- **After Home**, an app goes on reporting that it is in front for about a second, and its screen
  can still be read. `press` waits until the app the last call was about says otherwise. If it
  does not within four seconds, `press` says that the app is still in front. That was seen once,
  over Wi-Fi, and not in the next six presses; why the app stayed is not known.
- **The runner starts without `xcodebuild`** on a simulator (`devicectl device process launch` of
  its app, with Xcode's library paths in the environment). That was not tried on a phone, where
  published reports disagree, and is not used: `xcodebuild` is Apple's supported way on both.
- A failed action's message from XCUIAutomation carries the whole element tree. Only its first
  line is passed on.
- **What is typed reaches the disk through Xcode.** XCUIAutomation names each action, with the
  text of a `type`, in `xcodebuild`'s output and in the test's result bundle, whose finished form
  `xcresulttool` reads back. The plugin removes the log and the bundle's files once the runner
  answers, after which `xcodebuild` writes to files that have no name, and a shell around
  `xcodebuild` removes the bundle and the session's file when it ends, however that comes about.
  Checked on a simulator: with the runner on, and after it ended by itself, no file under the
  session folder held the typed text.

## A phone's log

Apple has no command that reads a phone's recent log lines cheaply: `log stream` and `log show`
take no device, `log collect --device` needs root, and `devicectl` has no log command. Two routes
are built:

- **`launch` with `console`** starts the app with its output attached, and answers after 5 to 120
  seconds with its standard output, and its standard error with its log lines (`Logger`, `NSLog`;
  not debug-level lines). The app runs on. It covers an app from its start only. The same on a
  simulator.
- **`log`** on a phone fetches a system diagnosis into a private temporary folder, reads the asked
  process's lines out of its log archive with `log show`, and deletes the folder, also when the
  call is stopped by a signal. It reaches any process and what was already logged, and its
  window of minutes is counted back from the call, not from the end of the fetch. A stopped call
  ends Apple's fetch command on the Mac but not the gathering on the phone, which refuses a new
  diagnosis for about two minutes ("sysdiagnose already in flight"); the tool says so. A diagnosis
  holds every app's log, so the phone must be in `phones`; only the asked lines leave the tool.

## Guards

- Inputs are checked in the tool: a bundle id, a URL, an environment name and a process name each
  against a pattern; a path must be absolute and an existing `.app`; a point, a wait and a hold
  within bounds. Arguments go to Apple's commands as a list, never through a shell.
- `erase` and `delete` work only on a simulator that is shut down, named by exactly one device.
- **A phone is someone's real device.** Reading settings, launch, terminate, screenshot,
  orientation, location and opening a URL work on any paired phone. Installing and uninstalling an
  app, reading and driving the screen, and reading the log need the phone named in the plugin's
  setting `phones` (or `IOS_DEVICE_PHONES` for a client that is not Claude Code), which is empty by
  default. Nothing resets, renames or reboots a phone.
- **The runner answers only to its token**: 32 random hexadecimal characters a session, passed to
  it in the environment and kept in a file of mode 0600 in a folder of mode 0700. It listens on
  one address, this Mac's loopback or the phone's tunnel, and gives a peer three seconds to send
  its line. What is typed is not repeated in an answer, and Xcode's own records of it are removed
  (see above).
- **A locked phone is refused** before the runner is started: `xcodebuild` otherwise waits for
  many minutes in silence.
- **Signing.** For a phone the runner is signed by the team in the plugin's `team` setting (or
  `IOS_DEVICE_TEAM`), else by the one team of this Mac's valid Apple Development certificates;
  several teams are refused with their identifiers. `xcodebuild -allowProvisioningUpdates` lets
  Xcode fetch the profile. The runner's bundle identifier ends in the team's identifier, so that
  no other team can have registered it.
- Only an `xcodebuild` that runs tests is ever stopped by its process id.
- Nothing is put back by itself: `set` answers with the old values so that the caller can.

## Depends on

Nothing but Xcode. No other plugin.

## Cost in a session's context

One MCP server with 28 tools: about 1,950 words of names, descriptions and schemas, and 162 words
of server instructions (measured; the 22 tools before the screen tools took 1,200 and 94). No skill and no hook.

## Tests

`swift test` runs 42 tests of the tools against a stand-in that keeps devices, settings, apps and a
runner, and answers as `devicectl`, `simctl`, `xcodebuild` and the runner do. They assert the answer
and the resulting state.
`scripts/live-device` runs 47 steps on a simulator it makes and deletes: it builds the probe app
(`scripts/probe`) and the runner, and reads and drives the probe's screen.
`scripts/live-phone <phone>` runs 19 steps on a paired iPhone, 20 with `--log`: a signed build of the
probe, install, console, the screen, and uninstall of everything it put there.

## The review of 0.5.0

One review of the whole change (2026-12-27; three reviewers, each with one view of it, and one
refuter): 33 findings, of which 21 were confirmed, 10 could not be settled without a device, and 2
were refuted. Fixed: every confirmed one, and of the unsettled ones those a line or two puts
right (a frame that is not a number, a peer that goes away while it is answered, the wait after
Home, a tap's point in an app whose window does not start at the corner). The largest: what is
typed stayed on disk in Xcode's log and result bundle; a session was trusted after its runner had
ended; a second caller took a busy runner for a dead one; a phone's log window lost the two
minutes the fetch takes; the live scripts left a simulator or the phone's apps behind when stopped.
The tests for these fixes were written after the fixes, and so were not seen failing first, except
the one for the result bundle's files.

## Not yet known, and not built

- Scrolling until a named element is in view. `swipe` moves the screen; the caller reads again.
- Waiting for an element to appear or go, beyond the `wait` of a tap. That belongs to `ui-proof`.
- The passcode prompt that iOS shows for UI automation after an update: its message is written from
  `ios-kit`'s record, and was not seen here. Likewise a phone that locks in the middle of a session.
- A team that has no wildcard development profile, such as a free personal team: whether Xcode
  registers the runner's identifier for it without help.
- Volume, Action and Camera buttons: only Home was pressed.
- A second simulator model, and an iPad.

## The skill

`drive-app`, about 300 words when it is loaded, says how the screen tools behave: what is refused, how a
list scrolls without losing rows, and what a phone needs.
