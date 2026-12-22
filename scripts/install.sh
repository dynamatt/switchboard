#!/bin/bash
# Installs the latest Switchboard release, or upgrades an older copy.
#
#   curl -fsSL https://raw.githubusercontent.com/dynamatt/switchboard/main/scripts/install.sh | bash
#
# Downloads with the GitHub CLI and checks the zip's GitHub artifact attestation before installing.
# Files fetched this way aren't marked as downloaded from the internet, so macOS doesn't block the first launch.
#
# Options (after "| bash -s --" when piped):
#   --force   reinstall even if the latest version is already installed
# Set SWITCHBOARD_DIR to install somewhere other than /Applications (for example ~/Applications).
set -euo pipefail

REPO="dynamatt/switchboard"
work=""

main() {
    local force=false
    for arg in "$@"; do
        case "$arg" in
            --force) force=true ;;
            *) fail "Unknown option: $arg" ;;
        esac
    done

    [[ "$(uname -s)" == "Darwin" ]] || fail "Switchboard runs on macOS only."
    command -v gh >/dev/null || fail "Needs the GitHub CLI: install it with 'brew install gh', then run 'gh auth login'."
    gh auth token >/dev/null 2>&1 || fail "The GitHub CLI isn't signed in: run 'gh auth login', then try again."

    local dir="${SWITCHBOARD_DIR:-/Applications}"
    local app="$dir/Switchboard.app"
    [[ -d "$dir" && -w "$dir" ]] || fail "Can't write to $dir. Set SWITCHBOARD_DIR to a folder you own, such as ~/Applications."

    local tag latest installed=""
    tag="$(gh release view --repo "$REPO" --json tagName --jq .tagName)" || fail "Couldn't find a release of $REPO."
    latest="${tag#v}"
    if [[ -d "$app" ]]; then
        installed="$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$app/Contents/Info.plist" 2>/dev/null || true)"
    fi

    if [[ "$installed" == "$latest" ]] && ! $force; then
        say "Switchboard $latest is already installed and up to date."
        return
    fi
    if [[ -n "$installed" ]]; then
        say "Upgrading Switchboard $installed to $latest"
    else
        say "Installing Switchboard $latest"
    fi

    work="$(mktemp -d)"  # global: the EXIT trap runs after main has returned
    trap 'rm -rf "$work"' EXIT

    gh release download "$tag" --repo "$REPO" --pattern "Switchboard-*.zip" --dir "$work"
    local zip
    zip="$(find "$work" -maxdepth 1 -name 'Switchboard-*.zip' | head -n 1)"
    [[ -n "$zip" ]] || fail "Release $tag has no Switchboard zip."

    say "Checking the build's attestation"
    gh attestation verify "$zip" --repo "$REPO" >/dev/null ||
        fail "The download is not a verified build of $REPO. Nothing was installed."

    ditto -x -k "$zip" "$work/unzipped"
    [[ -d "$work/unzipped/Switchboard.app" ]] || fail "The zip doesn't contain Switchboard.app."

    if pgrep -xq Switchboard; then
        say "Quitting the running Switchboard (this stops its services)"
        osascript -e 'quit app "Switchboard"' >/dev/null 2>&1 || true
        for _ in $(seq 50); do pgrep -xq Switchboard || break; sleep 0.2; done
        pgrep -xq Switchboard && fail "Switchboard didn't quit. Quit it from its menu, then run this again."
    fi

    # Copy next to the old app first, then swap, so a failed copy leaves the old version in place.
    rm -rf "$app.new"
    ditto "$work/unzipped/Switchboard.app" "$app.new"
    xattr -dr com.apple.quarantine "$app.new" 2>/dev/null || true
    rm -rf "$app"
    mv "$app.new" "$app"

    say "Installed $app ($latest)"
    open "$app"
}

say() { printf '==> %s\n' "$*"; }
fail() { printf 'Error: %s\n' "$*" >&2; exit 1; }

# Everything runs from here, so a download cut off halfway through runs nothing.
main "$@"
