---
name: xcode-tools
description: "How Xcode's MCP tools behave from a terminal session. Load before the first RenderPreview, DeviceInteraction or project-changing call, and when a call is refused or finds no file."
allowed-tools: Bash(ios-xcode status), Bash(ios-xcode tools), Bash(ios-xcode skills list), Bash(ios-xcode skills path *)
---

# Xcode's MCP tools from a terminal

`ios-xcode` is a shell command of this plugin; if it does not resolve, call
`${CLAUDE_PLUGIN_ROOT}/bin/ios-xcode`.

## Every call

- Leave `workspaceIdentifier` out. A hook fills in this project's workspace, and a git worktree
  gets its own. `XcodeOpenWorkspace` is not needed, whatever the server's instructions say.
- Refused while the workspace opens: repeat the call after about 40 seconds. Still refused:
  `ios-xcode open` says why, and `ios-xcode status` shows what is set up.
- A project that is open in Xcode.app is refused. Its window must be closed, or use `xcodebuild`.
  So do not open Xcode.app yourself.
- "isn't approved to use Xcode": run `ios-xcode open`, and ask the user to answer Xcode's dialog.
- "File not found in project structure": paths are the project navigator's, not the disk's. They
  begin with the project's or package's name, with any group before it: `Libraries/Kit/Sources/…`.
  When the whole package is missing, run `ios-xcode restart`.

## RenderPreview

- Pass `displayMode: "interactive"`. A static render can fail with `CompileDylibError` on code
  that is right.
- Pass `timeout: 300` on the first call, which builds.
- `previewDefinitionIndexInFile` counts from 0. `displayName` in the answer says which was drawn.
- Dark, contrast and text size are `previewVariantOverrides`: take the names from the answer's
  `supportedOverrides`.
- For a new or changed screen render the default, dark and the largest text size, one a call; for text
  that grew, the largest alone.
- The picture is a file at `snapshot.path`, in a temporary folder outside the project: reading it
  may need the user's permission.
- A blank picture is often a preview whose data had not arrived. It shows the first screenful only.

## Calls that change the project

`AddInfoPlist`, `AddEntitlement` and `LocalizationPlanner` can change more than was asked: read
`git diff` after each. With `GENERATE_INFOPLIST_FILE` on, a key that has a build setting goes into
the project file as `INFOPLIST_KEY_*`, and not into the plist.

## Apple's skills

`ios-xcode skills list` shows the skills inside the selected Xcode, `ios-xcode skills path NAME` where
to read one, and `ios-xcode skills install NAME` copies one for the user, after asking them. Where one
differs from the tools' schemas, the schema is right:

- The session key is `interactSessionKey` on `DeviceInteractionSynthesize`, and `interactionSessionKey`
  on `DeviceInteractionInstallAndRun` and `DeviceInteractionEndSession`.
- `XcodeRead`, `XcodeGlob`, `XcodeGrep`, `XcodeLS`, `XcodeUpdate` and `XcodeWrite` are Xcode's own
  agent's. Use the session's file tools.

Before the first `DeviceInteraction` call, and when its session fails: `references/device-interaction.md`.
