# Builds, signs and releases this fork with Xcode's Swift, where upstream's scripts need swiftly.

repo := "mangas/AeroSpace"
branch := "tabs"
identity := env("AEROSPACE_SIGN_IDENTITY", "Developer ID Application")
out := justfile_directory() / ".release"
app := out / "AeroSpace.app"

_default:
    @just --list

# Run the unit tests.
test:
    swift test

# Build .release/AeroSpace.app, unsigned, with the command line client in Contents/Helpers.
build version="0.0.0-SNAPSHOT":
    #!/usr/bin/env bash
    set -euo pipefail
    # During a release the build tools would inherit it.
    unset ASC_KEY
    rm -rf "{{ out }}"
    mkdir "{{ out }}"
    info="{{ out }}/build-info.txt"
    printf '%s\n%s\n%s\n' "{{ version }}" "$(git rev-parse HEAD)" "$(git rev-parse --short HEAD)" > "$info"
    # The project names swiftly's toolchain, which Xcode alone does not have.
    echo 'TOOLCHAINS = com.apple.dt.toolchain.XcodeDefault' > "{{ out }}/toolchain.xcconfig"
    # NUKE_PATH skips the part of script/setup.sh that requires swiftly.
    NUKE_PATH=1 XCODE_XCCONFIG_FILE="{{ out }}/toolchain.xcconfig" ./script/build-release-app.sh \
        --build-info-file "$info" --build-version "{{ version }}" --codesign-identity -
    source ./versions.sh
    export SWIFTPM_MACOS_MIN_DEPLOYMENT_TARGET=$MACOS_MIN_DEPLOYMENT_TARGET
    cli=(build -c release --arch arm64 --arch x86_64 --product aerospace)
    swift "${cli[@]}" -Xlinker -sectcreate -Xlinker __TEXT -Xlinker __aero_build -Xlinker "$info"
    # Not Contents/MacOS: "aerospace" and "AeroSpace" are one name on a case-insensitive disk.
    mkdir "{{ app }}/Contents/Helpers"
    cp "$(swift "${cli[@]}" --show-bin-path)/aerospace" "{{ app }}/Contents/Helpers/aerospace"
    # -L: LICENSE.txt is a link out of the folder.
    cp -RL legal "{{ app }}/Contents/Resources/legal"

# Sign the built app with AEROSPACE_SIGN_IDENTITY. The hardened runtime keeps other programs from using the app's permission by injecting code into it.
sign:
    #!/usr/bin/env bash
    set -euo pipefail
    sign=(codesign --force --sign "{{ identity }}" --options runtime --timestamp)
    "${sign[@]}" "{{ app }}"/Contents/Frameworks/*.dylib "{{ app }}/Contents/Helpers/aerospace"
    "${sign[@]}" --entitlements resources/AeroSpace.entitlements "{{ app }}"
    codesign --verify --deep --strict "{{ app }}"

# Build, sign and install to /Applications, then restart AeroSpace. The layout is kept.
install version="0.0.0-SNAPSHOT": (build version) sign
    #!/usr/bin/env bash
    set -euo pipefail
    casks=$(brew list --cask --full-name)
    if grep -qxF nikitabobko/tap/aerospace <<< "$casks"; then
        echo "upstream's cask is installed: brew uninstall --cask nikitabobko/tap/aerospace" >&2
        exit 1
    fi
    # AeroSpace saves its layout on SIGTERM and restores it at the next start.
    pkill -TERM -x AeroSpace || true
    for _ in $(seq 40); do pgrep -x AeroSpace > /dev/null || break; sleep 0.25; done
    if pgrep -x AeroSpace > /dev/null; then echo "AeroSpace is still running" >&2; exit 1; fi
    rm -rf /Applications/AeroSpace.app
    ditto "{{ app }}" /Applications/AeroSpace.app
    ln -sf /Applications/AeroSpace.app/Contents/Helpers/aerospace "$(brew --prefix)/bin/aerospace"
    open /Applications/AeroSpace.app

# Build, sign, notarize and publish a GitHub release, e.g. `just release 0.23.0-tabs.1`. Needs ASC_KEY (the App Store Connect API key itself), ASC_KEY_ID and ASC_ISSUER_ID.
release version: (_release-check version) (build version) sign
    #!/usr/bin/env bash
    set -euo pipefail
    zip="{{ out }}/AeroSpace-v{{ version }}.zip"
    ditto -c -k --keepParent "{{ app }}" "$zip"
    mkdir -p "$HOME/.cache"
    key_dir=$(mktemp -d "$HOME/.cache/aerospace-notary.XXXXXX")
    trap 'rm -rf "$key_dir"' EXIT
    printf '%s\n' "$ASC_KEY" > "$key_dir/key.p8"
    auth=(--key "$key_dir/key.p8" --key-id "$ASC_KEY_ID" --issuer "$ASC_ISSUER_ID")
    # The submission's status, not notarytool's exit code, is the verdict.
    result=$(xcrun notarytool submit "$zip" "${auth[@]}" --wait --output-format json) || true
    if [ "$(jq -r '.status // empty' <<< "$result")" != Accepted ]; then
        echo "notarization failed: $result" >&2
        id=$(jq -r '.id // empty' <<< "$result")
        if [ -n "$id" ]; then xcrun notarytool log "$id" "${auth[@]}" >&2; fi
        exit 1
    fi
    xcrun stapler staple "{{ app }}"
    # A zip cannot carry the ticket, so it is made again from the stapled app.
    rm "$zip"
    ditto -c -k --keepParent "{{ app }}" "$zip"
    built=$(sed -n 2p "{{ out }}/build-info.txt")
    if [ "$(git rev-parse HEAD)" != "$built" ] || [ -n "$(git status --porcelain)" ]; then
        echo "the checkout changed since the build of $built" >&2
        exit 1
    fi
    gh release create "v{{ version }}" "$zip" --repo "{{ repo }}" --target "$built" \
        --title "v{{ version }}" --notes "Upstream AeroSpace with the tabs layout."
    echo "For the cask:"
    echo "  version \"{{ version }}\""
    echo "  sha256 \"$(shasum -a 256 "$zip" | cut -d' ' -f1)\""

_release-check version:
    #!/usr/bin/env bash
    set -euo pipefail
    die() { echo "$1" >&2; exit 1; }
    [[ "{{ version }}" =~ ^[0-9]+\.[0-9]+\.[0-9]+-tabs\.[0-9]+$ ]] || die "{{ version }} is not X.Y.Z-tabs.N"
    [ -n "${ASC_KEY:-}" ] && [ -n "${ASC_KEY_ID:-}" ] && [ -n "${ASC_ISSUER_ID:-}" ] || die "ASC_KEY, ASC_KEY_ID and ASC_ISSUER_ID must be set"
    [ -z "$(git status --porcelain)" ] || die "the working tree is not clean"
    pushed=$(gh api "repos/{{ repo }}/commits/{{ branch }}" --jq .sha)
    [ "$(git rev-parse HEAD)" = "$pushed" ] || die "HEAD is not the pushed {{ branch }}"
    tags=$(gh api "repos/{{ repo }}/releases" --paginate --jq '.[].tag_name')
    if grep -qxF "v{{ version }}" <<< "$tags"; then die "v{{ version }} is already released"; fi
