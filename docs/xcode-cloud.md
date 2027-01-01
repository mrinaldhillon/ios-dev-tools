# The `xcode-cloud` plugin

Xcode Cloud's builds, through Apple's App Store Connect API: an MCP server and the shell command `ios-cloud`, with the same five
tools. Built on 2027-01-01 against version 4.6.1 of Apple's specification of the API. **Not yet tried with a real key**: see the end.

## How to use it

**Setup, once:**

1. In App Store Connect, under Users and Access > Integrations > App Store Connect API > Team Keys, make a key. Give it the smallest role
   that may use Xcode Cloud. A team key reaches every app of the team, whatever its role.
2. Download its file. Apple offers it once. Put it where Apple's own `altool` looks too, readable by you alone:

   ```
   mkdir -p -m 700 ~/.appstoreconnect/private_keys
   mv ~/Downloads/AuthKey_*.p8 ~/.appstoreconnect/private_keys/
   chmod 600 ~/.appstoreconnect/private_keys/AuthKey_*.p8
   ```

3. Give the plugin the key ID and the issuer ID, which that page shows: Claude Code asks for them when the plugin is installed, and
   `/plugin configure xcode-cloud@ios-dev-tools` asks again. For the shell command set `IOS_CLOUD_KEY_ID` and `IOS_CLOUD_ISSUER_ID`:
   Claude Code gives a plugin's settings to its server and not to a shell.

**One example a task:**

| To | Run |
|---|---|
| See how the newest build went, and why it failed | `ios-cloud build` |
| The same for one workflow, or for one build | `ios-cloud build --workflow Verify`, `ios-cloud build 42` |
| List the newest builds | `ios-cloud builds --limit 5` |
| See which files a build left | `ios-cloud artifacts 42` |
| Download its logs | `ios-cloud artifacts 42 --contains "log bundle" --folder ~/Downloads/build-42` |
| See the workflows, and whether each is on | `ios-cloud workflows` |
| Start a build | `ios-cloud start Verify --branch main`, or `--tag 1.0` |

To have Xcode Cloud print the failed tests into the build's log, copy `plugins/xcode-cloud/templates/ci_post_xcodebuild.sh` into the
folder `ci_scripts` beside the Xcode project, and commit it with its executable bit.

Good to know: `[ci skip]` in the title or message of the last commit of a push starts no build. Xcode Cloud sets `CI` to `TRUE`, so a test
that cannot run there can skip itself. Each action runs in a fresh, temporary environment.

## The gap it fills

Nothing of Apple's on a Mac reads Xcode Cloud from a shell or an agent: none of Xcode's MCP tools reaches it, `xcodebuild` has no command
for it, and `altool` uploads builds. The App Store Connect API does, for whoever signs its tokens.

It is a plugin of its own because it needs the network and a secret, which no other tool of the suite's servers does.

## The tools

| Tool | Answers with | Changes something |
|---|---|---|
| `build` | One build: its state, each action, the action's issues, and its failed tests with the devices they failed on. By number, by id, or the newest. After a failure, two lines on what differs on Xcode Cloud | no |
| `builds` | The newest builds, of one workflow or of all products | no |
| `artifacts` | A build's files with their kind and size. With `folder`, downloads them | writes into that folder |
| `workflows` | The workflows under their product, on or off | no |
| `start` | The build it started, with the commit it builds | yes |

- There is no tool that waits. A running build is answered as running.
- A build number that two products share, and a workflow name that two have, is refused with the ids to choose from.
- A failed test that Apple reports both as an issue and as a test result is told once.
- `start` needs a branch or a tag, so that its answer says what is built. When the request fails on the way, it says that the build may
  have started.
- `artifacts` is not marked as only reading, because of `folder`: plan mode refuses it.
- Context cost: 59 words of server instructions and the five tools' descriptions. No skill.

## The key

- **Where:** the folders that `altool --help` names, in its order: `./private_keys`, `~/private_keys`, `~/.private_keys`,
  `~/.appstoreconnect/private_keys`, `$API_PRIVATE_KEYS_DIR`. The file is `AuthKey_<key ID>.p8`.
- **Refused** when anyone but its owner may read it, with the `chmod` to run.
- **Team keys only.** An individual key's token is made differently, and is not built.
- **Tokens** are signed with CryptoKit (ES256), one for each request, and live two minutes, which Apple calls appropriate for one request.
  For a GET the token's `scope` allows that one request alone. Apple has no scope for other methods, so that of `start` has none.
- **Never shown:** neither key nor token is printed, logged or written. The two identifiers are marked `sensitive`, so Claude Code keeps
  them in the Keychain and not in `settings.json`. Every answer and refusal passes one function that takes out the identifiers and
  anything of a token's form.
- Not `altool --generate-jwt`: a secret should not pass through another program's output. Not the Keychain for the key itself: programs
  signed ad hoc change with each build, and macOS would probably ask each time.

## The guards

- **A token goes to `https://api.appstoreconnect.apple.com/v1/` alone.** A `next` link to another place is refused, and no redirect of a
  request with a token is followed.
- **A download link is asked without the token**, over https only, its redirects too. The link itself is not printed, since it lets whoever
  has it download. Apple does not document its host, so `plugin.json` declares no list of hosts.
- **A downloaded file** gets the last part of its name only, without leading dots. It replaces nothing, and arrives whole or not at all.
  One over 500 MB is left out with a word on how to raise the limit.
- **Text from a build is data.** Whoever can write to the repository chooses test names and messages. They are put on one line, without control
  and invisible characters, cut at 500 characters, and announced as data. An answer shows 30 issues and 30 failed tests of an action.
- **Limits:** 30 seconds without a byte, 60 for a request, two minutes for all reading of one call, 30 minutes for a file, 32 MB for an
  answer, 50 pages for a list.

## What it asks Apple, and where Apple documents it

Each path, parameter and field was compared on 2027-01-01 with the page named here (all under
`https://developer.apple.com/documentation/appstoreconnectapi/`) and with Apple's
[OpenAPI specification](https://developer.apple.com/sample-code/app-store-connect/app-store-connect-openapi-specification.zip).

| Request | Parameters | Page |
|---|---|---|
| `GET /v1/ciProducts` | `limit` | `get-v1-ciproducts` |
| `GET /v1/ciProducts/{id}/workflows` | `limit` | `get-v1-ciproducts-_id_-workflows` |
| `GET /v1/ciProducts/{id}/buildRuns` | `limit`, `include`, `sort=-number` | `get-v1-ciproducts-_id_-buildruns` |
| `GET /v1/ciWorkflows/{id}/buildRuns` | `limit`, `include`, `sort=-number` | `get-v1-ciworkflows-_id_-buildruns` |
| `GET /v1/ciBuildRuns/{id}` | `include` | `get-v1-cibuildruns-_id_` |
| `GET /v1/ciBuildRuns/{id}/actions` | `limit` | `get-v1-cibuildruns-_id_-actions` |
| `GET /v1/ciBuildActions/{id}/issues` | `limit` | `get-v1-cibuildactions-_id_-issues` |
| `GET /v1/ciBuildActions/{id}/testResults` | `limit` | `get-v1-cibuildactions-_id_-testresults` |
| `GET /v1/ciBuildActions/{id}/artifacts` | `limit` | `get-v1-cibuildactions-_id_-artifacts` |
| `GET /v1/ciWorkflows/{id}/repository` | | `get-v1-ciworkflows-_id_-repository` |
| `GET /v1/scmRepositories/{id}/gitReferences` | `limit` | `get-v1-scmrepositories-_id_-gitreferences` |
| `POST /v1/ciBuildRuns` | the body `CiBuildRunCreateRequest` | `post-v1-cibuildruns` |

`include` is `workflow,product,sourceBranchOrTag`. The fields are those of `CiBuildRun`, `CiBuildAction`, `CiIssue`, `CiTestResult`,
`CiArtifact`, `CiWorkflow`, `CiProduct`, `ScmGitReference` and `ErrorResponse`, each with a page `<name>/attributes-data.dictionary`. The token is from
`generating-tokens-for-api-requests`, the limit of requests from `identifying-rate-limits`, paging from `pageddocumentlinks`. `[ci skip]` is on
Xcode's page "Configuring start conditions", `CI` on "Environment variable reference", the script on "Writing custom build scripts".

## What was not tried

No App Store Connect key was at hand, so no answer of Apple's with a build in it has been read. The tests run against a stand-in that checks a
token's signature and scope, pages, and includes as Apple documents it. One request with a made-up key was sent to Apple, which answered 401 as
documented. With a real key, look at these first:

- **The token's scope.** Apple's page does not say how `include` in a scope has to be written. The plugin writes it as in the request, unencoded.
  If every reading call answers 401 or 403 while the key is right, this is the cause.
- **A build's commit.** Apple's page says that it is given for builds from pull requests only, while its example shows it for another.
  Without it the line has no commit.
- Whether a file's size is in bytes, which Apple does not say, and where a download link leads.
- Which role a key needs, and whether a workflow that is off can be started.
