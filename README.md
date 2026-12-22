<img src="docs/screenshots/icon.png" width="112" align="right" alt="Switchboard app icon">

# Switchboard

A tiny macOS menu bar app that starts and stops your local services (web servers, notebooks, workers)
from one YAML file. No Terminal window needed.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/menu-dark.png">
  <img src="docs/screenshots/menu-light.png" width="620" alt="The Switchboard menu open below the menu bar: Docs site and Jupyter Lab running with browser buttons, Frontend failed with exit code 1, Redis stopped, and Start All, Stop All and settings at the bottom">
</picture>

Click the <picture><source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/menubar-dark.png"><img src="docs/screenshots/menubar-light.png" height="26" align="absmiddle" alt="terminal icon with a count of 2"></picture> icon in the menu bar. It shows how many services are running.

| In the menu | Does |
|---|---|
| Switch | Starts or stops the service |
| Compass button | Opens the service's `port` or `url` in your browser (while running) |
| Dot | Yellow starting (waiting for its `port` or `url` to answer), green running, red failed (with the exit code), grey stopped |
| Right-click a service | Restart, Open in Browser, Show Log, Copy Command |
| ⚙ | Edit Config, Reload Config, Show Logs in Finder, Launch at Login, Quit |

Screenshots are rendered by the app itself on macOS in CI (`Switchboard --screenshots <dir>`), using sample services.

- Native SwiftUI `MenuBarExtra`: system switches, SF Symbols, materials, light and dark mode
- No dependencies, no network access, no root helper, no Dock icon
- Edits to the config file are picked up when you save

## Install

Requires macOS 13+. Builds run on both Apple silicon and Intel.

### Install or upgrade (recommended)

Needs the [GitHub CLI](https://cli.github.com), signed in (`brew install gh && gh auth login`).

```sh
curl -fsSL https://raw.githubusercontent.com/dynamatt/switchboard/main/scripts/install.sh | bash
```

| Step | |
|---|---|
| Download | Latest release zip, with `gh release download` |
| Verify | `gh attestation verify`: installs nothing unless this repo's workflow built it |
| Upgrade | Skips if the latest is installed (`bash -s -- --force` to reinstall); otherwise quits Switchboard (its services stop) and replaces it |
| Launch | Opens the app. No macOS "unidentified developer" block, because files fetched with `gh` aren't marked as downloaded |

Run the same line again to upgrade. Set `SWITCHBOARD_DIR=~/Applications` to install somewhere other than `/Applications`.

### Download a release by hand

1. Download `Switchboard-<version>.zip` from [Releases](../../releases).
2. Check it was built by this repo's GitHub workflow:
   ```sh
   gh attestation verify Switchboard-<version>.zip --repo dynamatt/switchboard
   ```
3. Unzip it and move `Switchboard.app` to Applications.
4. The app has a GitHub signature but no Apple Developer ID, so macOS blocks the first launch. Either
   open it once, then allow it in **System Settings › Privacy & Security › Open Anyway**, or run:
   ```sh
   xattr -dr com.apple.quarantine /Applications/Switchboard.app
   ```

### Build from source

Needs the Swift toolchain (`xcode-select --install`).

```sh
./scripts/build-app.sh --install    # builds build/Switchboard.app and copies it to /Applications
```

### Releasing

Push a tag such as `v0.1.0`. CI tests, builds a universal app, signs the zip and the executable with a
[GitHub artifact attestation](https://docs.github.com/actions/security-for-github-actions/using-artifact-attestations),
and publishes a GitHub Release. Every other push uploads the build as a workflow artifact. Attestations
need the repository to be public; CI won't publish a release without one.

Then open the ⚙︎ menu and turn on **Launch at Login** if you want it at startup.

## Configure

The first launch creates `~/.config/switchboard/services.yaml`. Open it from ⚙︎ › **Edit Config…**.

```yaml
services:
  - name: Python web server
    command: python3 -m http.server 8000
    port: 8000                      # adds a browser button for http://localhost:8000

  - name: Jupyter
    command: jupyter lab --no-browser --port 8888
    url: http://localhost:8888/lab  # custom address instead of port
    cwd: ~/notebooks
    env: { PYTHONUNBUFFERED: "1" }
    autostart: true

  - name: Worker
    command: celery -A app worker
    cwd: ~/projects/app
```

| Key | Required | Meaning |
|---|---|---|
| `name` | ✅ | Label in the menu. Must be unique |
| `command` | ✅ | Run with your login shell (`$SHELL -l -c`), so your usual `PATH` works |
| `port` | | Shows a browser button for `http://localhost:<port>`, and the service turns green only once it answers there |
| `url` | | Same, with a full `http(s)://` address. Use either `port` or `url` |
| `cwd` | | Folder to run in. `~` allowed. Default: your home folder |
| `env` | | Extra environment variables |
| `autostart` | | `true` to start when Switchboard launches |

Supported YAML: indented maps and lists, quoted strings, `#` comments, and one-line `{ }` / `[ ]`.
Not supported: tabs, `|` / `>` blocks, anchors. Errors are shown in the menu with a line number.

## How it behaves

| | |
|---|---|
| Start | Each service runs in its own process group |
| Ready | With a `port` or `url`, the dot stays yellow until a request there gets an answer (any HTTP status except 502, 503 and 504; a non-HTTP service counts once it accepts the connection). Redirects are not followed |
| Stop | `SIGTERM` to the whole group, `SIGKILL` after 5 s |
| Quit | Stops every service before exiting |
| Logs | `~/Library/Logs/Switchboard/<name>.log`, owner-only, rotated at 10 MB. Right-click a service › **Show Log** |
| Failures | Red dot and the exit code; right-click › **Show Log** for details |
| Removed from config while running | Stays listed until you stop it |

A command that detaches itself (for example `redis-server --daemonize yes`) leaves the process group, so
Switchboard can't stop it. Run such programs in the foreground instead.

## Develop

```sh
swift test        # YAML and config tests (also run on Linux)
swift run         # run without building the .app (Launch at Login needs the .app)
```

| Path | Contents |
|---|---|
| `Sources/SwitchboardCore` | YAML parser and config model (Foundation only) |
| `Sources/Switchboard` | Menu bar UI and process management |
| `Support/Info.plist` | App bundle metadata (`LSUIElement` hides the Dock icon) |
| `Support/AppIcon.svg` | App icon source. After editing, run `node scripts/make-icon.mjs` (needs Playwright) to rebuild `AppIcon.icns` |
