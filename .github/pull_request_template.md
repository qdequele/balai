## What changes

<!-- For the user, in a few lines. -->

## Checklist

- [ ] `swift build` and `swift run rtc-tests` pass locally ("0 failures")
- [ ] No `@State`, `@Observable`, `#Preview` or other macros (use `@LocalState`)
- [ ] Logic is in `RTCCore`, shared by the app, the CLI and the MCP server
- [ ] Changes users will notice have an entry under "Unreleased" in `CHANGELOG.md` (merging then publishes a release;
      leave it out and nothing is released)

If this adds or changes anything that deletes, moves or excludes data:

- [ ] It goes through `Cleaner` / `Caches` / `Backup`, not around them
- [ ] It writes a journal entry before acting
- [ ] A self-check covers it on throwaway data under `~/Library/Caches/range-ta-chambre/`, including what must be kept
- [ ] The default stays opt-in, with a dry run or a confirmation that says exactly what will go
- [ ] `docs/safety.md` is updated
