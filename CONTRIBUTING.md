# Contributing

Thanks for helping. Range ta chambre deletes files on people's machines, so changes are judged first on safety.

## Build and check

Xcode is not required; the Command Line Tools are enough (`xcode-select --install`).

```sh
swift build              # debug build of the app, the CLI and the self-checks
swift run rtc-tests      # self-checks: must end with "0 failures"
scripts/bundle.sh        # build/Range ta chambre.app, ad-hoc signed
```

Run the app on invented data, with every action disabled, while you work on the UI:

```sh
"build/Range ta chambre.app/Contents/MacOS/RangeTaChambre" --demo --section tidy
```

More in [docs/development.md](docs/development.md).

## Constraints

- **No `@State`, `@Observable`, `#Preview` or other macros.** Their compiler plugins ship with Xcode only, and the
  project must build with the Command Line Tools. Use `@LocalState` (an alias of `SwiftUI.State`), `@StateObject`,
  `@Published`, `@EnvironmentObject`, `@AppStorage`, `@Environment`.
- **No Swift Testing or XCTest** (also Xcode-only). Add checks to `Sources/rtc-tests/main.swift`.
- **Logic lives in `RTCCore`**, so the app, the CLI and the MCP server share one implementation of every rule.
- CI also builds with the newer Xcode SDK on GitHub's runners: guard APIs newer than macOS 14 with `#available`.

## Rules for anything that deletes

A pull request that adds or changes a way to delete, move or exclude something must:

1. go through the existing safety layers (`Cleaner`, `Caches`, `Backup`), not around them;
2. write a journal entry (`Journal`) before acting, with what is needed to undo it where possible;
3. come with a self-check that runs on throwaway data under `~/Library/Caches/range-ta-chambre/`
   (never on real projects), covering both what is deleted and what must be kept;
4. keep the default conservative: opt-in, a dry run or a confirmation that states exactly what will go;
5. update [docs/safety.md](docs/safety.md).

## Pull requests

Keep them focused, describe what changes for the user, and fill in the checklist of the pull request template.
Commit messages: a short summary line, then the why.
