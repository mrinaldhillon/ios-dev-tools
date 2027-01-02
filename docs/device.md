# Using `device`

`device` works with iOS simulators and paired iPhones: their settings, their apps, and what is on the screen. Claude uses it to try a
change in the running app, and you can use the same tools from a terminal as `ios-device`. It needs Xcode and nothing else.

Why it is built as it is: [design/device.md](design/device.md).

## Set it up

```
claude plugin install device@ios-dev-tools
```

This page names the command `ios-device`. In a plain terminal the command is not on your PATH: see [Running the programs](../README.md#running-the-programs).

A simulator needs nothing more. For your iPhone:

1. Pair it with this Mac in Xcode, and turn on Developer Mode on the phone.
2. Name it in the plugin's setting *Phones that may be changed*, as `ios-device list` shows it: `/plugin configure device@ios-dev-tools`.
   Until then Claude can still take a picture of its screen, change its settings (such as dark mode or VoiceOver), start and quit apps,
   open addresses, set its location and turn it. It cannot install or remove apps, read or touch what is on the screen, or read its log or files.
3. Start a new session. The first time, iOS may ask for the phone's passcode: be near it.

The first use of the screen builds a small test app, the runner, on your Mac. That takes up to a minute, once.

## What happens by itself

- `list`, `get`, `apps` and `models` run without a question to you.
- The runner stops after ten minutes without a call.

## What to ask Claude

| You want | Say, for example |
|---|---|
| A change tried in the app | "Check on the simulator that adding an item works." |
| Proof you can look at later | "Try it, and record the steps in ~/Desktop/proof." |
| A screen that works for everyone | "Is the list usable at the largest text size and in dark mode?" |
| The same on your phone | "Check it on my iPhone." |
| A state that is hard to reach | "Send the app this push", "Refuse the camera permission and try again." |

Before it drives a screen Claude loads the plugin's skill, `drive-app`. It reads the screen as a list of elements and not as a picture, and
names a button by its label. So a control without a label is hard for Claude to use, and hard for someone who uses VoiceOver.

## From a terminal

`ios-device --help` lists the tools, and `ios-device <tool> --help` says what one takes. The device comes first, by its name or its UDID.
`ios-device team` prints the Apple developer team that would sign for a phone.

```
ios-device list
ios-device boot "iPhone 18 Pro"
ios-device install "iPhone 18 Pro" --app ~/build/MyApp.app
ios-device launch "iPhone 18 Pro" --bundle-id com.example.app --then-elements true
ios-device tap "iPhone 18 Pro" --bundle-id com.example.app --label "Add"
ios-device set "iPhone 18 Pro" --appearance dark --text-size accessibility-extra-extra-extra-large
ios-device set "iPhone 18 Pro" --put-back true
```

## The tools

| For | Tools |
|---|---|
| Finding a device | `list`, `models` |
| A simulator's life | `boot`, `shutdown`, `restart`, `create`, `erase`, `delete` |
| Look and accessibility | `get`, `set`, `orientation`, `status_bar` |
| Apps | `apps`, `install`, `launch`, `terminate`, `uninstall`, `open_url` |
| Reading the screen | `elements`, `screenshot`, `wait_for`, `audit` (Apple's accessibility audit) |
| Using the screen | `tap`, `type`, `adjust`, `scroll_to`, `swipe`, `pinch`, `press`, and `stop_runner` at the end |
| What the app gets from outside | `send_push`, `privacy`, `location`, `biometrics`, `add_media` (photos), `add_files` (documents), `pasteboard` |
| What the app leaves behind | `log`, `app_files` |
| Proof | `record_steps` |

These work on a simulator only: a simulator's life, `status_bar`, `send_push`, `privacy`, `biometrics`, `add_media` and `add_files`.
`orientation` with `--hinge` folds or opens an iPhone Duo.

## A recording

`record_steps` with a new folder keeps every step from then on: what was asked, what came back, a picture and the screen's elements. Refused
steps are kept too, so a recording cannot leave out what went wrong. Open `steps.md` in the folder to read it. It shows whatever was on the
screen, so use made-up data if others will see it.

## Checks that stay in your project

What is to be checked again and again belongs in your project's own tests, which run without Claude and without this plugin. Two files help:

```
ios-device support --unit AppTests     # ScreenState.swift: a screen's words, values, traits and order against a recorded list
ios-device support --ui AppUITests     # UITestSupport.swift: what VoiceOver says, and the accessibility audit without known false alarms
```

Each says at its head how a test uses it. After an update of the plugin the same command renews the copies, and with `--check` it only says
whether that is due. With `--force` it also replaces a copy that was edited by hand, or is newer than the plugin's.
`ios-device compare-pictures before.png after.png` says where two pictures differ. With one picture, it compares it with itself as last
committed in Git.

## Settings

| Setting | What it does | For a client that is not Claude Code |
|---|---|---|
| Phones that may be changed (`phones`) | The phones on which apps may be installed, and the screen, the log and an app's files used. Empty: none | `IOS_DEVICE_PHONES` |
| Allow the pasteboard (`pasteboard`) | Off. With Apple's Device Hub open, a simulator shares your Mac's pasteboard, so Claude could read what you last copied. A phone must be named in `phones` too | `IOS_DEVICE_PASTEBOARD=1` |
| Signing team for a phone (`team`) | Needed only when this Mac has development certificates of several teams | `IOS_DEVICE_TEAM` |

Two more variables in the environment move folders: `IOS_DEVICE_HOME`, where the built runner and each device's session are kept (unset:
`~/Library/Application Support/ios-dev-tools/device`), and `IOS_DEVICE_RUNNER`, the folder that holds the runner's source (unset: the
folder `runner` that the plugin ships).

## When something goes wrong

| What you see | What to do |
|---|---|
| The answer names the `phones` setting | Name the phone as above, and start a new session |
| The phone is locked or asks for its passcode | Unlock it. Over Wi-Fi it has to be on the same network as the Mac |
| "is not in front" | The app was left or has crashed: `launch` it, and read `log` with `--errors-only true` |
| "no element labelled …" | Names are matched exactly, and the answer lists the closest ones. A row further down needs `scroll_to` |
| "covered" | Something lies over it, such as a sheet or the keyboard |
| The app is stopped by a debugger | Let it go on in Xcode |
| A simulator behaves strangely | `ios-device restart "<name>"` |
| The look or the text size stayed changed | `ios-device set "<name>" --put-back true` brings back what was there before the plugin changed it |

## What it does not do

- It makes no video, and it never restarts, erases or renames a phone.
- On a phone it cannot grant a permission, send a push, answer Face ID or add photos: Apple offers no way.
- A phone's `log` takes about two minutes. For the lines from an app's start, `launch` with `--console 10` answers after ten seconds.
- It was not tried on an iPad, nor with a free Apple developer account.
