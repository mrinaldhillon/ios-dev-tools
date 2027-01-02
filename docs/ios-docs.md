# Using `ios-docs`

`ios-docs` answers questions about Apple's APIs from what is on your Mac: the iOS SDK inside your Xcode, and Apple's and Swift's own guides. Claude uses it
so that it writes code against APIs that exist, in the form they have today. You can ask it from a terminal as `ios-docs`.

Why it is built as it is: [design/ios-docs.md](design/ios-docs.md).

## Set it up

This page names the command `ios-docs`. In a plain terminal the command is not on your PATH: see [Running the programs](../README.md#running-the-programs).

```
claude plugin install ios-docs@ios-dev-tools
ios-docs update-data      # reads the SDK of your Xcode: half a minute. Again after each Xcode update
ios-docs download-data    # Apple's release notes, list of samples and Style Guide, and Swift's own guides: about 20 MB from Apple and swift.org, half a minute. Again after each Xcode update
```

Both can also be run by Claude; an answer says so when they are due. `ios-docs status` shows what is there.

## What happens by itself

- Before Claude states that a type exists, or writes code with one it has not looked up, it loads the skill `api-facts` and looks it up.
- When Claude asks Xcode's own documentation search, the plugin adds its own findings to the answer and shortens it.
- The plugin's tools and Xcode's documentation search run without a question to you. A rule of yours that denies one still wins.
- For a large plan, with more than about six questions that take reading, Claude can send them all to the agent `ios-docs:researcher`. The
  pages stay out of the main session, and the answers come back with their sources after one to three minutes.

Nothing leaves your Mac, except when you or Claude run `download-data` or `download-sample`, which fetch from Apple and swift.org.

## What to ask Claude

| You want | Say, for example |
|---|---|
| Something new in iOS used well | "What did iOS 27 add to SwiftUI that would help on this screen?" |
| A change checked against the SDK | "Check this branch for deprecated APIs." |
| Words on the screen that read like Apple's | "Check the wording of these buttons and alerts against Apple's guidelines." |
| Apple's own example | "Is there a sample project of Apple's that does this?" |

## From a terminal

`ios-docs --help` lists the tools, and `ios-docs <tool> --help` says what one takes.

| To | Run |
|---|---|
| Ask a question | ``ios-docs look-up "how does `AsyncImage` cache what it loads"`` |
| See one API's declaration, since when it is there, and its deprecation | `ios-docs show-api View/padding` |
| See what a type offers | `ios-docs list-members Gauge` |
| Find an API without its name | `ios-docs search-apis "pick several photos" --framework PhotosUI` |
| Find the right framework | `ios-docs search-frameworks barcode` |
| See what a release added, or deprecated | `ios-docs list-new-apis SwiftUI`, `ios-docs list-deprecated-apis UIKit` |
| Find and read a guide | `ios-docs search-guides "widget button" "interactive widget" "app intent in a widget"`, then `ios-docs read-guide <address>` |
| See a guide's sections, or a framework's table of contents | `ios-docs list-sections /documentation/Vision` |
| Read the Human Interface Guidelines | `ios-docs read-guide /design/Human-Interface-Guidelines/buttons` |
| Read Swift's own guides: the book, the migration guide, what a compiler error means, the API Design Guidelines, the post on the release of your Swift | `ios-docs list-sections /swift.org`, `ios-docs search-guides "typed throws" --framework swift.org`, `ios-docs read-guide <address>`, which takes the web's addresses too |
| Learn why something changed | `ios-docs search-release-notes "scroll position" --kind known` |
| Find a sample, and get its code | `ios-docs search-samples camera`, then `ios-docs download-sample <address>` |
| Check a term or a capital | `ios-docs search-style-guide capitalization` |
| Find an SF Symbol | `ios-docs search-sf-symbols warning` |
| Check a whole change | `ios-docs check-changes --base main`: the new and deprecated types it uses. `ios-docs check-sf-symbols`: names of symbols that do not exist, are old, or are too new |

**Word a question as Apple's documentation would**, with the names of APIs in backticks. The search matches words and not meaning: "loading spinner"
finds less than "progress indicator".

`check-sf-symbols` is worth a line in your project's own checks: a wrong symbol name builds without a warning and draws nothing.

## Settings

| In the environment | What it does |
|---|---|
| `IOS_DOCS_REFINE=0` | Leaves the answers of Xcode's documentation search as they are |
| `IOS_DOCS_HOME` | Keeps the data in another folder than `~/Library/Caches/ios-dev-tools/ios-docs` |

## When something goes wrong

| What you see | What to do |
|---|---|
| A note that the answer is from an earlier SDK | `ios-docs update-data` |
| "the SDK has no such declaration" | Believe it: the name does not exist in your SDK. The answer lists the closest ones |
| A note that Swift's book is for an older Swift | `ios-docs download-data swift-guides`. When the note stays, swift.org has no newer edition yet |
| Nothing found | Use the word Apple would use, once, then `search-guides` |
| Release notes, samples, the Style Guide or Swift's guides are missing | `ios-docs download-data` |

## What it does not do

- It knows iOS only, and names as Swift has them.
- `check-changes` sees new and deprecated types. It misses a new member of an older type, and types of a module that the file does not import.
- Apple's guides are read out of a file in Xcode whose form Apple does not document. After an Xcode update that could stop working; the SDK's facts would not.
