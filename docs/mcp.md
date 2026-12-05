# MCP server

`rtc mcp` runs a [Model Context Protocol](https://modelcontextprotocol.io) server on stdio (JSON-RPC, one message per
line). It lets coding agents check the machine before heavy work and tidy up after themselves, within the same rules
as the app ([safety model](safety.md)).

## Register it

Claude Code, user scope (use the path of your `rtc` binary):

```sh
claude mcp add --scope user range-ta-chambre -- "/Applications/Range ta chambre.app/Contents/MacOS/rtc" mcp
```

The app's Tips screen ("Give coding agents eyes on the machine") runs that command for you. Other clients:

```json
{
  "mcpServers": {
    "range-ta-chambre": { "command": "/Applications/Range ta chambre.app/Contents/MacOS/rtc", "args": ["mcp"] }
  }
}
```

Keep the app in `/Applications`: the registration points inside the bundle, which updates replace in place.

## Tools

| Tool | Arguments | What it returns or does |
| --- | --- | --- |
| `dev_env_status` | none | Free disk, memory pressure and swap, CPU load, running coding agent sessions (one per session, with folder, memory, CPU and launcher), heaviest processes, the limits from the configuration, `tidied` (everything cleaned so far by the app, the CLI and this server: `total`, `total_bytes`, `cleanups`, `step_reached`, `next_step`), and `warnings` with `ok: false` when one is exceeded. |
| `list_projects` | `refresh`, `name` | Projects with size, regenerable folders, worktrees and their state, and a read-only `backup` object: `recoverable_from_remote` (`recoverable`, `partly`, `local-only`), `local_only_work` reasons, `excluded_from_time_machine`. |
| `cleanup_candidates` | `refresh` | What can be tidied, each with an `id` for `clean` and a `confidence`: `safe` (finished work, folders of untouched projects), `review` (look first), `dependencies` (folders of checkouts still in use; `in_use` when a process runs there). `auto_tidy: true` marks what the automatic mode would take. |
| `list_caches` | none | Machine-wide caches with size, safety (`safe`, `careful`, `info`) and how they are cleaned; ids are `cache:<id>`. |
| `clean` | `ids` (required), `dry_run` (default `true`), `confirm_images` | Cleans candidates or caches by id. Dry run by default; a real run also returns `tidied`, the running total. Worktrees are never force-removed and every branch deletion is journaled. Removing Docker images (`cache:docker-images`, `cache:docker-old-builds`) is refused unless `confirm_images: true`; the dry run lists the images. |
| `optimization_tips` | none | Machine-level settings (shared Cargo target, sccache, Time Machine exclusions, ...) and whether each is applied. Read-only: tips are applied from the app or `rtc tips apply`. |

`refresh: true` rescans the disk (10 to 60 s); otherwise the last scan is used if it is less than an hour old. `clean`
with `dry_run: false` wants a scan less than ten minutes old and rescans afterwards.

The server's instructions ask agents to call `dev_env_status` before heavy builds, and to show the user a dry run
before calling `clean` with `dry_run: false`. No tool changes Time Machine exclusions or configuration files.

## Try it by hand

```sh
printf '%s\n' \
  '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"test","version":"0"}}}' \
  '{"jsonrpc":"2.0","method":"notifications/initialized"}' \
  '{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"dev_env_status","arguments":{}}}' \
  | rtc mcp
```
