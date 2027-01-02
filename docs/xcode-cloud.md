# Using `xcode-cloud`

`xcode-cloud` reads the builds that Apple's Xcode Cloud made of your project: how they went, which tests failed, and the files they left. It can also start one.
Claude uses it after a push, and you can use the same tools from a terminal as `ios-cloud`.

**It is not offered for installation yet**, because it was never tried with a real key. To offer it: add `ios-cloud:xcode-cloud` to `programs` in
`scripts/build`, run that script, and add the plugin to `.claude-plugin/marketplace.json`. If every call then answers 401 or 403 although the key is
right, that is a fault of this plugin. Until it is offered, the plugin's folder holds no built `ios-cloud` program.

Why it is built as it is: [design/xcode-cloud.md](design/xcode-cloud.md).

## Set it up

Once it is offered, as above:

```
claude plugin install xcode-cloud@ios-dev-tools
```

1. In App Store Connect, under Users and Access > Integrations > App Store Connect API > Team Keys, make a key. Give it the smallest role
   that may use Xcode Cloud. A team key reaches every app of the team, whatever its role.
2. Download its file. Apple offers it once. Put it where Apple's own `altool` looks too, readable by you alone:

   ```
   mkdir -p -m 700 ~/.appstoreconnect/private_keys
   mv ~/Downloads/AuthKey_*.p8 ~/.appstoreconnect/private_keys/
   chmod 600 ~/.appstoreconnect/private_keys/AuthKey_*.p8
   ```

   The plugin looks where `altool` does: `./private_keys`, `~/private_keys`, `~/.private_keys`, `~/.appstoreconnect/private_keys` and the
   folder that `API_PRIVATE_KEYS_DIR` names.

3. Give the plugin the key ID and the issuer ID, which that page shows: Claude Code asks for them when the plugin is installed, and
   `/plugin configure xcode-cloud@ios-dev-tools` asks again. For the shell command set `IOS_CLOUD_KEY_ID` and `IOS_CLOUD_ISSUER_ID`:
   Claude Code gives a plugin's settings to its server and not to a shell.

## What to ask Claude

| You want | Say, for example |
|---|---|
| To know whether the push was good | "How did the last Xcode Cloud build go?" |
| The reason of a failure | "Why did build 42 fail? Fix it." |
| A build for testers | "Start the Release workflow on main." This does all that the workflow does, a release to testers too |

## From a terminal

In a plain terminal the command is not on your PATH: see [Running the programs](../README.md#running-the-programs).

| To | Run |
|---|---|
| See how the newest build went, and why it failed | `ios-cloud build` |
| The same for one workflow, or for one build | `ios-cloud build --workflow Verify`, `ios-cloud build 42` |
| List the newest builds | `ios-cloud builds --limit 5` |
| See which files a build left | `ios-cloud artifacts 42` |
| Download its logs | `ios-cloud artifacts 42 --contains "log bundle" --folder ~/Downloads/build-42` |
| See the workflows, and whether each is on | `ios-cloud workflows` |
| Start a build | `ios-cloud start Verify --branch main`, or `--tag 1.0` |

`build` shows 30 issues and 30 failed tests of an action; `--limit` changes that, up to 500. `artifacts` leaves out a file over 500 MB;
`--largest-megabytes` changes that.

To have Xcode Cloud print the failed tests into the build's log, copy `plugins/xcode-cloud/templates/ci_post_xcodebuild.sh` into the
folder `ci_scripts` beside the Xcode project, and commit it with its executable bit.

Good to know: `[ci skip]` in the title or message of the last commit of a push starts no build. Xcode Cloud sets `CI` to `TRUE`, so a test
that cannot run there can skip itself. Each action runs in a fresh, temporary environment.

## When something goes wrong

| What you see | What to do |
|---|---|
| The key's file is not found | It has to be named `AuthKey_<key ID>.p8` and lie in one of the folders that the answer lists |
| The file is refused because others can read it | Run the `chmod` command in the answer |
| Two products share a build number, or two have a workflow of that name | Use one of the ids in the answer |
| A build is still running | Ask again later: there is no tool that waits |

## What it does not do

- It does not make or change workflows: do that in Xcode or App Store Connect.
- It works with a team's key, not with a person's own ("individual") key.
