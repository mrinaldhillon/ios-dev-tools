# The `device` plugin: design

How to use it: [../device.md](../device.md).

Accepted by the owner on 2026-12-25, and built.
Checked against Xcode 27.3: `devicectl`'s own help, and the simulator server of an earlier tool,
whose 21 tools this plugin takes over.

## The gap it fills

Xcode's MCP server can install and run a project's app and step through its screen. It does not
change a device's settings, manage simulators, grant privacy permissions, read a device's log or
work for a client that has no project open. A client with no shell cannot run `simctl` or
`devicectl` at all. This plugin is those commands as tools, with inputs checked and answers read back.

It also reads and drives an app's screen (since 0.5.0). Xcode's own interaction tools do that on
a simulator only: they refuse a paired phone, they address the screen by coordinates alone, and
they need Xcode's MCP service. This plugin's screen tools work the same on a simulator and a
phone, find an element by its label or identifier, and need only Xcode.

Which to use: Xcode's tools for a quick look at a project's app on a simulator after a change to
its code, since they build and run it; this plugin for a phone, for what changes the device (a
permission, a notification, a face, the text size), and for a longer way through an app by name.

## One rule for both kinds of device

Every tool takes `device`: a name or UDID exactly as `list` shows it. A name that two devices share
is refused, with their UDIDs. The tool finds out whether it is a simulator or a phone, and the caller
does not say.

`devicectl` is used wherever it reaches both kinds, so one code path serves both. `simctl` is used
only for what a simulator alone has. A tool that a phone cannot do answers "not on a phone: <why>",
as an error, so a model does not try again.

## The tools

Built and tried on Xcode 27.3, on a simulator and on a paired iPhone with iOS 27.3.1 (2026-12-25;
the screen tools, the console, the phone's log and a signed install on 2026-12-27; from `scroll_to`
on, and what an app is sent and holds, on 2027-01-01).

| Tool | What it does | Underneath | Simulator | Phone |
|---|---|---|---|---|
| `list` | Devices: name, kind, model, iOS, state, UDID | `devicectl list devices` | works | works |
| `get` | Every look and accessibility setting, as it reads now | `devicectl device info appearance`, `info voiceover` | works | works |
| `set` | Change settings; answers `name: was X, now Y`, an error if one does not read as asked | `devicectl device settings appearance`, `settings voiceover` | works | works |
| `screenshot` | The screen, as a JPEG no longer than 1568 pixels | `simctl io screenshot`; on a phone `devicectl device capture screenshot`; scaled with ImageIO | works | works |
| `orientation` | Which way up the device is; with `to`, turn it; with `hinge`, fold or open an iPhone Duo | `devicectl device orientation get`, `set`; for the hinge, the runner | works | works |
| `apps` | Installed apps: name, bundle id, version | `devicectl device info apps` | works | works |
| `install` | Install a built `.app` | `devicectl device install app` | works | works, guarded, with a build signed for the phone |
| `uninstall` | Remove an app and its data | `simctl uninstall`; on a phone `devicectl device uninstall app` | works | works, guarded |
| `launch` | Launch an app with arguments and environment; quits a running copy unless told to keep it. With `console`, answers after that many seconds with what the app printed and logged | `devicectl device process launch`, with `--console` | works | works |
| `terminate` | Quit a running app | `simctl terminate`; on a phone the app's process is found, then `devicectl device process terminate` | works | works |
| `open_url` | Open a URL or a deep link | `devicectl device process openURL` | works | works |
| `location` | Set or clear a simulated location | `devicectl device simulate location` | works | works |
| `elements` | The elements on an app's screen, one a line: type, label, identifier, value, frame, state | the runner: `XCUIApplication.snapshot()` | works | works, guarded |
| `tap` | Tap an element by label or identifier, or a point; long press and double tap. On a switch it answers with what it reads then | the runner: `XCUIElement.tap()`, `press(forDuration:)`, `doubleTap()` | works | works, guarded |
| `scroll_to` | Bring an element into view, also one the screen does not hold yet; or go to an end of a list | the runner: drags, and `XCUIApplication.snapshot()` after each | works | works, guarded |
| `wait_for` | Wait until an element is there, or is gone | the runner: `snapshot()`, again and again | works | works, guarded |
| `adjust` | Set a switch, a slider or a picker's wheel, and read it back | the runner: a tap, `adjust(toNormalizedSliderPosition:)`, `adjust(toPickerWheelValue:)` | works | works, guarded |
| `pinch` | Zoom with two fingers, on the screen or an element | the runner: `pinch(withScale:velocity:)` | works | works, guarded |
| `type` | Type into the field with the keyboard, or into a named field; with `replace`, in place of what it holds | the runner: `XCUIApplication.typeText(_:)` | works | works, guarded |
| `swipe` | Flick one way, or drag slowly between two points, with a hold before it to pick something up | the runner: `swipeUp()` and the others; `press(forDuration:thenDragTo:withVelocity:thenHoldForDuration:)` | works | works, guarded |
| `audit` | Apple's accessibility audit of the app's screen: each issue with its element | the runner: `XCUIApplication.performAccessibilityAudit` | works | guarded |
| `press` | Press Home, Action, Camera or a volume button | the runner: `XCUIDevice.press(_:)` | Home works; no volume buttons | Home works; the others were not pressed |
| `stop_runner` | Stop the runner; with `remove`, uninstall its app | the runner's `end`, then `devicectl` or `simctl` | works | works |
| `record_steps` | Keep every step from now on in a folder: what was asked, the answer, a picture, the elements; with `stop`, end it | the tools above, after each step | works | works, guarded |
| `app_files` | The files in an app's data folder: list them, copy a file or a folder to this Mac, put a file there | `simctl get_app_container`, then the Mac's own files; on a phone `devicectl device info files`, `copy from`, `copy to` | works | works, guarded, for an app built for development |
| `pasteboard` | The text on the pasteboard; with `text`, put that there | `devicectl device pasteboard paste`, `copy` | works, once the user allows it | works, once the user allows it, guarded |
| `send_push` | Send an app a push notification | `simctl push` | works | no: a phone takes them from Apple's push service alone |
| `add_media` | Add pictures, videos or contacts | `simctl addmedia` | works | no: Apple has no such command |
| `add_files` | Put documents into the Files app | `simctl get_app_container`, then the Mac's own files | works | no: the Files app of a phone takes nothing from a Mac |
| `biometrics` | Whether a face or finger is enrolled; change that, or answer an app that asks for it | `devicectl device settings biometrics`, `simulate biometrics` | works | no: it takes its owner's own |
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

Left out on purpose: screen recording, a low-memory warning, reboot, rename, and resetting a phone.
Each can be added when a use for it appears.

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
stopped and replaced. One call at a time reaches a device's runner: a second caller, of this session or
another, waits for the first, since the runner serves one connection at a time and a busy one would look dead. In the same way one
call at a time changes a device's settings or adds to its recording, and one builds the runner. Nothing else waits, and the
order of calls made at once is left open: a recorded step's picture can then show what another step did.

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
An element that is covered or outside the screen is refused, and `scroll_to` named. `scroll_to` and
`wait_for` also take `contains`, since the exact label of what is not there yet may not be known.

**Scrolling to an element.** A list's tree holds only the rows near the screen, so a row that is not
there is searched for: the largest list on the screen, or the one around the element that `inside`
names, is dragged a page at a time (85 in 100 of what is in view) to its nearer end and then to the
other; `toward` saves the wrong half. A list that moves sideways is searched to the right and then to the
left. An element that is in the tree is brought in by the distance its frame says, in every list it
is inside. The search ends at the end of the list or after `seconds`, and the refusal says which, and
with which `toward` to go on. A list has moved when most of what it holds is elsewhere: a clock in it
would otherwise look like movement for ever. An element that no list holds and that lies outside the
screen is refused.
What was learned on iOS 27.3, and the runner keeps to:

- At 400 points a second a list follows the finger and stops with it (525 of 535 points). Faster, or
  in a drag of less than about 0.6 seconds, it slides on and rows pass unseen. It is no faster either:
  Apple's call returns when the list has stopped, 1.8 s after the slow drag of 535 points, and 2.8 s
  after one at 1,000 points a second, which moved 816. So a search goes at that speed, and a short
  drag goes slower.
- With the keyboard open iOS can move a list back a moment after a drag, to keep the field that has the
  keyboard in view. So the runner looks again once the list is still, scrolls again, and after the third
  time refuses with those words. The bar of suggestions above the keys covers rows too.
- To an end of a list nothing has to be seen on the way: flicks at 5,000 points a second go there, 2,800
  points in 3.4 s.
- The first 10 points or so of a drag are lost: a list does not follow a shorter one at all.
- `scroll(byDeltaX:deltaY:)`, which needs no finger, answers on an iPhone "Pointer events are not
  supported for this device".
- A scroll bar is an element right inside its list with a percentage as its value. It says when the
  list is at its start, where one more drag down would close a sheet or refresh.
- A bar that floats over a list (the search field of Settings) can report the whole screen as its
  frame, and takes a finger that comes down up to some 30 points above its control. A drag starts
  44 points clear of it, and on no slider, wheel, map, inner list or button.

**What `elements` leaves out.** Elements with no label, identifier, value or placeholder; a text
that repeats the label of the element it is inside; a picture with no label; a keyboard's keys.
`type` and `contains` narrow the list, and `type: Image` shows every picture.

Measured on 2026-12-27 (Xcode 27.3):

| | Simulator | An iPhone, iOS 27.3.1, on a cable |
|---|---|---|
| First call ever on this Mac, runner never built | 19 s | not timed apart |
| First call, runner's source changed | about 7 s | not timed apart |
| First call, runner built | 3 s | 4 to 5 s |
| `elements` | 0.2 s | under 1 s |
| `tap` | about 1 s | 1 s |
| `type` into a named field | about 2 s | 2 to 3 s |
| `press` Home | 1 s | 1 s |
| `scroll_to`, a drag of about ten rows | 2.2 s | 1.8 s |
| `scroll_to` an end, over 4,000 points | 6 to 7 s | 7 to 8 s |

**What it waits for.** A wait ends with the state it is for, and its seconds are only the most it may
take: an element that is there, a value that changed, a screen where everything is in its place in two
looks, an app that has left the front.

An app that a debugger has stopped cannot answer, and only whoever holds the debugger can let it go on.
So the Mac looks at the app before a request, and twice a second while the runner has not answered, and
refuses at once (until 0.18.1 such a call took two minutes and a new runner). A simulator's app is a
process of this Mac: it is stopped when a debugger is attached (`PROC_FLAG_TRACED`), it is suspended
(`suspend_count` of `task_info`) in two looks, and the time it has run on the processor is the same in
both. One look is not enough: a breakpoint that logs and goes on suspends the app for a moment too,
and a fifth of all looks met one that was passed twenty times a second. iOS suspends an app in the
background as well, so the answer names the debugger alone only when the runner says that the app is in
front. On a phone none of this can be read from the Mac, and the call ends after its most seconds.

The runner ends a wait or a search as soon as the app has left the front, or the Mac has hung up. So
after a stop the same runner goes on, if it ends its call within the five seconds it has to answer the
next one; otherwise it is replaced. A call about another app while one is stopped starts a new runner.

What trying it showed:

- **The install root.** Xcode 27.3 writes `DSTROOTPath` into the test run file. With it,
  `xcodebuild test-without-building` on a phone fails at once: "Root install style is not
  supported on this device. To install internal content, the device must … be running an internal
  OS build." Without the key the runner installs and runs. A simulator runs either way.
- **After Home**, an app goes on reporting that it is in front for about a second, and its screen
  can still be read. `press` waits until the app in front says otherwise. The Home Screen's own
  tree names that app, in an element `card:<bundle identifier>:sceneID:…` that is gone once the app
  is (seen on iOS 27.3, documented nowhere); should the name change, the app of the last call is
  watched. If the app does not within four seconds, `press` says that the app is still in front. That was seen once,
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

**Emptying a field.** `type` with `replace` selects all (⌘A) and deletes, reads the field, and deletes
what is left key by key: a simulator just made has been seen to ignore the first ⌘A. A field that
still holds something then is refused, and nothing is typed.

## A recording of the steps

`record_steps` keeps proof of what was done, for someone who was not there: a person, or an agent
that reviews the change. From the call on, every step adds to a page, `steps.md` in the folder that
was named: what was asked, what was answered, the time, a picture at its full size and the elements
of the app that was in front after it. `record_steps` with `stop` ends it.

- **The program writes it, not the caller.** A step that was refused is in it and is counted, so a
  recording cannot leave out what went wrong.
- **What a step is:** every call that does something to the device, and `wait_for`. What only looks is
  none: `elements`, `screenshot`, `get`, `log`, `apps`, and `orientation`, `biometrics`, `app_files` or
  `pasteboard` asked to change nothing. Nor is a call with an argument the tool does not have, which is
  refused before it reaches the tool.
- **A step without a picture:** after `boot`, `shutdown`, `restart`, `erase`, `delete` and `stop_runner`; on a
  device that is shut down or out of reach; and on a phone that was taken out of `phones` since.
- **A step without its elements:** once the runner has been stopped or has ended by itself, since a
  recording never starts it again; and while it is still at a call that a debugger cut short. The
  file says so.
- **Each answer says that it was recorded, and as which step.** A recording goes on until it is
  stopped, also in another session, so a forgotten one is seen at the next step.
- **The folder is a new or an empty one**, and nothing in it is ever replaced. A recording whose
  folder is gone ends by itself; the step is done all the same.
- **Not in it:** a text that was typed or put on the pasteboard (its length is), and the values of a
  launch's environment variables. Everything else is kept as it is: the screen, a launch's arguments
  and what its `console` showed, a URL, a notification. The files are the user's alone (mode 600), and a
  recording for others needs made-up data.
- **Which app was in front** the Home Screen's own tree says, and it is read until two looks agree
  and, but for an iPad, name one app: while one app gives way to another, both say that they are in front.
- It adds one to three seconds a step (iPhone 17 simulator, 2027-01-01).
- Two callers at once on one device: a picture shows the screen as it was taken, which can hold what
  the other did.
- **No comparison with an earlier recording, and no audit**: a flow that is to be checked again and
  again belongs in a UI test, which `xcodebuild` runs without an agent.

## What an app is sent, and its files

- **A push** reaches the app as its server would send it, without a server or a certificate: the
  tool takes a title and a body, or the whole JSON of at most 4,096 bytes. iOS shows it only for an
  app that asked to send notifications and was allowed to; `simctl` says nothing when it is not shown.
- **A face.** `answer` counts only while an app asks. After a failed match iOS shows an alert of its
  own, which is neither in the app nor on the Home Screen but in
  `com.apple.LocalAuthenticationUIService`: the answer says so, and the screen tools read and tap
  it with that `bundleId`.
- **Files.** A path is inside the app's data folder: one that begins with `/` or holds `..` is
  refused, and so is one that a link in the app's folder leads out of it. A file on this Mac is never
  replaced. One in the app is replaced in a single step, so a copy that fails leaves the old one.
  A link on this Mac is followed, and the file it leads to is copied: a link in a simulator's app
  would let the app write into the Mac's own file.
- **The pasteboard** of a simulator can be this Mac's own. With Xcode 27.3's Device Hub open, a text
  put on a simulator's pasteboard was on the Mac's two seconds later (tried on 2027-01-01), and the two
  then held the same. Apple documents neither this nor a way to read whether it is on. So the tool is
  off until the user switches it on with the setting `pasteboard` (or `IOS_DEVICE_PASTEBOARD=1`), and a
  phone must be in `phones` as well. The live scripts never read or write one.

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

For debug-level lines of an app on a phone, Apple's Instruments records them from its start, without this plugin:
`xcrun xctrace record --instrument os_log --device <phone> --time-limit 30s --output run.trace --launch -- <bundle id>`.

## Test files for a picker on a phone

Nothing on the Mac can put a file into a phone's Photos or Files. `app_files` copies into the app's own container, and the
Files app and a document picker show its Documents only in a build that says so: for a test build, add
`UIFileSharingEnabled` to a copy of the app's Info.plist, name that copy with `INFOPLIST_FILE=<copy>`, and pass
`INFOPLIST_KEY_LSSupportsOpeningDocumentsInPlace=YES`, both to `xcodebuild`. On a simulator `add_files` needs none of this.

## Test files for a project

`ios-device support` copies two Swift files into a project's test targets; each says at its head how a test uses it.

- `ScreenState.swift`, for a unit test that runs in the app: shows one screen, reads its accessibility elements in the app's own
  process, and compares them with a recorded list, so a changed word, value, trait or order fails. No picture, and no launch.
- `UITestSupport.swift`, for a UI test: what VoiceOver says from a screen's first element to its last, and the accessibility audit
  with a file of the findings that were judged false alarms.

`ios-device support --check` in a project's own checks says whether a copy is the installed version's and unedited.
`ios-device compare-pictures` says where two pictures differ, or one from its last commit.

## Guards

- Inputs are checked in the tool: a bundle id, a URL, an environment name and a process name each
  against a pattern; a path must be absolute and an existing `.app`; a point, a wait and a hold
  within bounds. Arguments go to Apple's commands as a list, never through a shell.
- `erase` and `delete` work only on a simulator that is shut down, named by exactly one device.
- **A phone is someone's real device.** Reading settings, launch, terminate, screenshot,
  orientation, location and opening a URL work on any paired phone. Installing and uninstalling an
  app, reading and driving the screen, reading the log, an app's files and the pasteboard (which is off
  on every device until the user allows it) need the phone named in the plugin's
  setting `phones` (or `IOS_DEVICE_PHONES` for a client that is not Claude Code), which is empty by
  default. Nothing resets, renames or reboots a phone.
  Claude Code hands its settings to a plugin's hooks by itself, and to its server only those that the
  manifest names, as `${user_config.phones}` in the server's `env` (Claude Code's plugin manifest
  reference, "Where each variable resolves"). Up to 0.18.0 `device` named none, so none of its settings
  had any effect. What a setting without a value becomes there is not documented; in 2.1.358 it is empty.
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

One MCP server with 40 tools: about 3,090 words of names, descriptions and schemas, and 220 words
of server instructions (measured; the 28 tools before `scroll_to` and the eight after it took 1,950 and
162). Claude Code loads a server's tools by name when they are wanted, and then pays for those alone.
One skill (below), and one hook, which allows `list`, `get`, `apps` and `models` without a question.

## Tests

`swift test` runs tests of the tools against a stand-in that keeps devices, settings, apps and a
runner, and answers as `devicectl`, `simctl`, `xcodebuild` and the runner do. They assert the answer
and the resulting state.
`scripts/live-device` runs on simulators it makes and deletes: the other tools, and then it builds the
probe app (`scripts/probe`) and the runner, and reads and drives the probe's screen.
`scripts/live-phone <phone>` runs on a paired iPhone: a signed build of the probe, install, console, the
screen, the probe's files, with `--log` its log, and uninstall of everything it put there.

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

## The review of 0.18.0

One review of the whole change (2027-01-01, one reviewer, with the runner's scrolling run against a
stand-in screen): eight faults, one suspicion and seven small ones, all put right. The largest: a link
given to `app_files` was copied as a link, so that a simulator's app could write into the Mac's file;
`scroll_to` lost a sideways list inside another of its own kind, called an element under the screen's
edge "in view", and did not end where a text changed by itself; a control that left the screen when it
was set was reported with its old value. The suspicion, a pasteboard shared with the Mac, was true.
Each was seen failing first, but for a control that is gone, a low list under a bar and a field whose
text is its placeholder, which were put right from reading.

## Who takes the touch

Apple's `isHittable` answers for one element, and in SwiftUI what lies around an element often takes the touch
in its place. `isInFront` in the runner is the one place that decides it: the element itself, a control around it that
has its name (a stepper and its text), or the row it stands in (a picture, which then is touched by its
coordinates). Under a sheet neither the row nor the control can be reached, so those are still told as covered. A
new case belongs there, with a row in `scripts/probe` that shows it.

What `set` found first is kept until it is put back, under a lock for each device. A setting that cannot be read is
not changed. Of a colour filter that is on, `devicectl` does not say which it is, so that one cannot be put
back, and the answer says so.

## The review of 0.20.0

One reviewer over the recording (2027-01-01), with probes against the stand-in: four larger findings and seven smaller
ones, no blocker. Fixed, each with a test that failed first: a refused step on a shut-down simulator started the
runner, which boots it; a password or a variable's value given in the wrong form was written down; a phone taken
out of `phones` during a recording was still photographed; an app's output could end the block it is shown in; what
only looks counted as a step; the files of a folder that was there already were readable by others. Fixed without a
test of its own: a step that was being written could undo `stop`. Left, and said above: two callers at once.
The live check found one more: after a debugger cut a call short, the look at the screen started a second runner.

## Not yet known, and not built

- Scrolling a web page, a map, or a list that loads more rows at its end.
- The passcode prompt that iOS shows for UI automation after an update: its message is written from
  an earlier tool's record, and was not seen here. Likewise a phone that locks in the middle of a session.
- A team that has no wildcard development profile, such as a free personal team: whether Xcode
  registers the runner's identifier for it without help.
- Volume, Action and Camera buttons: only Home was pressed.
- A second simulator model, and an iPad.

## The skill

`drive-app`, about 400 words when it is loaded, says how the screen tools behave: what is refused, which
tool finds a row or waits, and what a phone needs.
