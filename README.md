# Sbx Control

A native macOS GUI for the [Docker Sandboxes](https://docs.docker.com/ai/sandboxes/) `sbx` CLI's permissions and settings.

The app only runs `sbx` commands and never edits config files directly, so the CLI's
validation, admin (organization) constraints and precedence rules still apply.
Every command it runs is listed on the **Command Log** page.

![Network Rules: the built-in Balanced policy, one row per host](docs/screenshots/network.png)

<table>
  <tr>
    <td><img src="docs/screenshots/approvals.png" alt="Approvals page with a pending request and response options"></td>
    <td><img src="docs/screenshots/activity.png" alt="Activity page showing allowed and blocked requests"></td>
  </tr>
  <tr>
    <td align="center"><b>Approvals</b>: answer pending access requests</td>
    <td align="center"><b>Activity</b>: right-click a blocked host to allow it</td>
  </tr>
</table>

![Settings page with typed editors for every sbx setting](docs/screenshots/settings.png)

<sub>Network Rules and Settings are from sbx v0.56.0. Approvals and Activity use demo data from <code>dev/fake-sbx</code>.</sub>

| Page | What it does | Underlying commands |
|---|---|---|
| Network Rules | List, add and remove allow/deny rules (global or per sandbox, TCP/UDP, HTTP method/path/query restrictions). Check whether a host is allowed. Set the initial preset or reset all policies. | `sbx policy ls/allow/deny/rm/check/init/reset/refresh` |
| Approvals | Pending access requests from sandboxes, with one-click responses. Checked every 5 seconds. | `sbx policy approval ls/inspect/respond` |
| Activity | Allowed and blocked requests. Right-click a blocked host to allow it. | `sbx policy log` |
| Settings | Every `sbx settings` key, with toggles, pickers and text fields. Reset to default; restart the daemon. | `sbx settings ls/set/unset`, `sbx daemon restart` |

## Requirements

- macOS 14+ on Apple silicon, Xcode / Swift 5.10+
- `sbx`: `brew trust docker/tap && brew install docker/tap/sbx`, then `sbx login`

## Build & run

```sh
./scripts/build-app.sh                 # -> build/Sbx Control.app
open "build/Sbx Control.app"
cp -R "build/Sbx Control.app" /Applications/   # optional
```

For development: `swift run SbxControl` or `swift test`.

The app looks for `sbx` in `/opt/homebrew/bin`, `/usr/local/bin`, `~/.local/bin`, then your login
shell's `PATH`. If it isn't found you can pick the binary from the setup screen.

## Notes

- The JSON output of `sbx policy ls`, `policy log` and `policy approval ls` isn't documented,
  so the parsers in `Sources/SbxKit/Parsers.swift` accept several plausible layouts. If a page
  looks wrong with your `sbx` version, use the **CLI Output** tab (Network Rules) to see the raw
  table, and adjust the field names in the parser.
- `dev/fake-sbx` is a stand-in CLI (Python) for UI work without Docker Sandboxes installed. Its JSON
  shapes are guesses. To use it, choose it on the setup screen, or run
  `defaults write local.sbxcontrol sbxPath "$PWD/dev/fake-sbx"`. Undo with `defaults delete local.sbxcontrol`.
- Launch on a given page: `open "build/Sbx Control.app" --args -initialSection settings`.
