# Security

Range ta chambre removes worktrees, branches, folders, caches and Docker images, edits a few configuration files,
changes Time Machine exclusions, and installs updates. Please report privately anything that could:

- delete, overwrite or exclude from backups something it should not (for example uncommitted work, unpushed commits,
  files outside the known regenerable folders, data volumes);
- expose data (paths, file names or contents leaving the machine, through the MCP server, logs or crash reports);
- let a third party run code or install an update that the app would trust.

## How to report

Do not put details in a public issue. Open an issue titled **"Security contact request"** with no details, and the
maintainer will reply with a private channel. Include, once private: the version (`Range ta chambre` > About, or the
release tag), macOS version, what happened or could happen, and steps to reproduce on throwaway data if you can.

Expect a first answer within a week. Fixes for data-loss problems take priority over everything else.

## Supported versions

Only the latest release is supported; updates arrive through the app's updater.
