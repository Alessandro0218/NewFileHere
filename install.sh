#!/bin/bash
# ============================================================
#  install.sh — one-line installer for NewFileHere
#
#  Usage:
#    curl -fsSL https://raw.githubusercontent.com/Alessandro0218/NewFileHere/main/install.sh | bash
#
#  Uninstall:
#    curl -fsSL https://raw.githubusercontent.com/Alessandro0218/NewFileHere/main/install.sh | bash -s -- --uninstall
#
#  Downloads the sources straight from GitHub, builds them locally with the
#  Xcode toolchain and installs into /Applications. No dedicated server, no
#  prebuilt binary: the whole thing is compiled on the machine that runs it,
#  which is also what makes the ad-hoc signature valid there.
#
#  Everything lives inside one function that is only called on the last line,
#  so a download cut halfway through can never execute a partial script.
# ============================================================

set -euo pipefail

REPO="${NEWFILEHERE_REPO:-Alessandro0218/NewFileHere}"
REF="${NEWFILEHERE_REF:-main}"
APP_NAME="NewFileHere"
EXT_NAME="NewFileHereExtension"
BUNDLE_APP="com.yourname.newfilehere"
BUNDLE_EXT="com.yourname.newfilehere.extension"
APP_DIR="/Applications/${APP_NAME}.app"

# ---------- output helpers ----------
if [ -t 1 ]; then
  B=$'\033[1m'; DIM=$'\033[2m'; RED=$'\033[31m'; GREEN=$'\033[32m'; YELLOW=$'\033[33m'; R=$'\033[0m'
else
  B=""; DIM=""; RED=""; GREEN=""; YELLOW=""; R=""
fi
say()  { printf '%s==>%s %s\n' "$B" "$R" "$*"; }
warn() { printf '%s!!%s  %s\n' "$YELLOW" "$R" "$*"; }
die()  { printf '%serror:%s %s\n' "$RED" "$R" "$*" >&2; exit 1; }
note() { printf '    %s%s%s\n' "$DIM" "$*" "$R"; }

# Piped through `bash`, stdin is the script itself: prompts have to be read from
# the terminal directly, and there may not be one (CI, non interactive shell).
ask() {
  local prompt="$1"
  if [ -e /dev/tty ] && [ -r /dev/tty ]; then
    printf '%s' "$prompt" > /dev/tty
    read -r _reply < /dev/tty || return 1
    return 0
  fi
  return 1
}

uninstall() {
  say "Removing ${APP_NAME}..."
  launchctl bootout "gui/$(id -u)/${BUNDLE_APP}.register" 2>/dev/null || true
  rm -f "$HOME/Library/LaunchAgents/${BUNDLE_APP}.register.plist"
  pluginkit -r "${APP_DIR}/Contents/PlugIns/${EXT_NAME}.appex" 2>/dev/null || true
  osascript -e "tell application id \"${BUNDLE_APP}\" to quit" 2>/dev/null || true
  rm -rf "$APP_DIR"
  tccutil reset Accessibility "$BUNDLE_APP" 2>/dev/null || true
  rm -f "$HOME/.newfilehere-rename"
  killall Finder 2>/dev/null || true
  say "${GREEN}Done.${R} ${APP_NAME} is gone."
  note "The switch may linger in System Settings > Finder Extensions until the next login."
}

check_macos() {
  [ "$(uname -s)" = "Darwin" ] || die "macOS only — this installs a Finder extension."
  local major
  major="$(sw_vers -productVersion | cut -d. -f1)"
  if [ "$major" -lt 12 ] 2>/dev/null; then
    die "macOS 12 or later required (you are on $(sw_vers -productVersion))."
  fi
  if [ "$(uname -m)" != "arm64" ]; then
    warn "Intel Mac: built and tested on Apple Silicon only. Carrying on anyway."
  fi
}

# Full Xcode is required: the FinderSync framework and bundle signing are not in
# the Command Line Tools. If Xcode is installed but not selected, offer to point
# xcode-select at it rather than making the user find the command.
check_xcode() {
  say "Checking the toolchain..."

  if ! xcode-select -p 2>/dev/null | grep -q "Xcode.app"; then
    local xcode_app=""
    for candidate in /Applications/Xcode.app /Applications/Xcode-beta.app; do
      [ -d "$candidate" ] && { xcode_app="$candidate"; break; }
    done
    if [ -z "$xcode_app" ]; then
      xcode_app="$(mdfind "kMDItemCFBundleIdentifier == 'com.apple.dt.Xcode'" 2>/dev/null | head -1 || true)"
    fi

    if [ -z "$xcode_app" ] || [ ! -d "$xcode_app" ]; then
      printf '\n'
      die "$(cat <<EOF
full Xcode is required, the Command Line Tools are not enough.

    1) Install Xcode (free) from the App Store:
       ${B}open 'macappstores://apps.apple.com/app/id497799835'${R}
    2) Open it once so it finishes setting itself up.
    3) Run this installer again.
EOF
)"
    fi

    warn "Xcode is installed but not selected. It has to be pointed at ${xcode_app}."
    note "This runs: sudo xcode-select -s ${xcode_app}/Contents/Developer"
    if ask "    Run it now? Your password will be asked. [Y/n] "; then
      case "${_reply}" in
        [nN]*) die "Aborted. Run: sudo xcode-select -s ${xcode_app}/Contents/Developer" ;;
      esac
    fi
    sudo xcode-select -s "${xcode_app}/Contents/Developer" \
      || die "could not select Xcode. Run it by hand: sudo xcode-select -s ${xcode_app}/Contents/Developer"
  fi

  # An Xcode that has never been opened refuses every xcrun call until its
  # licence is accepted.
  if ! xcrun --sdk macosx --show-sdk-path >/dev/null 2>&1; then
    local err
    err="$(xcrun --sdk macosx --show-sdk-path 2>&1 || true)"
    if printf '%s' "$err" | grep -qi "license"; then
      warn "The Xcode licence has not been accepted yet."
      if ask "    Accept it now (sudo xcodebuild -license accept)? [Y/n] "; then
        case "${_reply}" in
          [nN]*) die "Aborted. Run: sudo xcodebuild -license accept" ;;
        esac
      fi
      sudo xcodebuild -license accept || die "licence not accepted."
      xcrun --sdk macosx --show-sdk-path >/dev/null 2>&1 \
        || die "the macOS SDK is still unreachable. Open Xcode once, then retry."
    else
      printf '%s\n' "$err" >&2
      die "the macOS SDK is unreachable. Open Xcode once so it finishes installing its components, then retry."
    fi
  fi

  note "Xcode: $(xcode-select -p)"
}

fetch_sources() {
  say "Downloading ${REPO} (${REF})..."
  TMPDIR_INSTALL="$(mktemp -d -t newfilehere)"
  trap 'rm -rf "$TMPDIR_INSTALL"' EXIT

  local url="https://codeload.github.com/${REPO}/tar.gz/${REF}"
  curl -fsSL --retry 3 --connect-timeout 20 "$url" -o "$TMPDIR_INSTALL/src.tar.gz" \
    || die "download failed from ${url} — check the connection, or the ref '${REF}'."

  tar -xzf "$TMPDIR_INSTALL/src.tar.gz" -C "$TMPDIR_INSTALL" \
    || die "the downloaded archive is not readable."

  SRC="$(find "$TMPDIR_INSTALL" -mindepth 1 -maxdepth 1 -type d -name "*NewFileHere*" | head -1)"
  [ -n "$SRC" ] && [ -f "$SRC/build.sh" ] \
    || die "unexpected archive layout: build.sh not found."

  note "Sources in ${SRC}"
}

build_and_install() {
  # A reinstall produces a new ad-hoc signature, and macOS stops honouring an
  # Accessibility grant issued to the old one while still showing the switch as
  # on. Clearing it up front means the user just flips it once, for real.
  if [ -d "$APP_DIR" ]; then
    say "Existing install found, clearing its stale Accessibility grant..."
    tccutil reset Accessibility "$BUNDLE_APP" >/dev/null 2>&1 || true
  fi

  say "Building — this takes a few seconds..."
  bash "$SRC/build.sh" || die "the build failed. See https://github.com/${REPO}/blob/${REF}/TROUBLESHOOTING.md"
}

open_settings() {
  printf '\n'
  say "Two switches are left, and only you can flip them:"
  printf '\n'
  printf '    %s1.%s Finder Extensions  →  turn on %s%s%s\n' "$B" "$R" "$B" "$EXT_NAME" "$R"
  printf '    %s2.%s Accessibility      →  turn on %s%s%s  %s(starts the rename for you)%s\n' \
    "$B" "$R" "$B" "$APP_NAME" "$R" "$DIM" "$R"
  printf '\n'

  if ask "    Press Return to open System Settings on the first one (or Ctrl-C to skip)... "; then
    open "x-apple.systempreferences:com.apple.ExtensionsPreferences" 2>/dev/null || true
    if ask "    Enabled it? Press Return for the Accessibility pane... "; then
      open "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility" 2>/dev/null || true
      ask "    Enabled that one too? Press Return to finish... " || true
    fi
  else
    note "Open System Settings > General > Login Items & Extensions > Finder Extensions,"
    note "then System Settings > Privacy & Security > Accessibility."
  fi
}

verify() {
  printf '\n'
  local ok=1
  if [ -d "$APP_DIR" ]; then
    printf '    %s✓%s installed at %s\n' "$GREEN" "$R" "$APP_DIR"
  else
    printf '    %s✗%s %s is missing\n' "$RED" "$R" "$APP_DIR"; ok=0
  fi

  if pluginkit -m -i "$BUNDLE_EXT" 2>/dev/null | grep -q "$BUNDLE_EXT"; then
    if pluginkit -m -v -i "$BUNDLE_EXT" 2>/dev/null | grep -q '^+'; then
      printf '    %s✓%s extension registered and enabled\n' "$GREEN" "$R"
    else
      printf '    %s•%s extension registered, still off in Finder Extensions\n' "$YELLOW" "$R"
    fi
  else
    printf '    %s✗%s extension not registered\n' "$RED" "$R"; ok=0
  fi

  printf '\n'
  if [ "$ok" = 1 ]; then
    say "${GREEN}Done.${R} Right click inside any folder: ${B}New File${R}."
  else
    warn "Something did not land. See https://github.com/${REPO}/blob/${REF}/TROUBLESHOOTING.md"
  fi
  note "Uninstall: curl -fsSL https://raw.githubusercontent.com/${REPO}/${REF}/install.sh | bash -s -- --uninstall"
}

main() {
  case "${1:-}" in
    --uninstall|-u) check_macos; uninstall; exit 0 ;;
    --help|-h)
      printf '%s installer\n\n' "$APP_NAME"
      printf '  install:    curl -fsSL .../install.sh | bash\n'
      printf '  uninstall:  curl -fsSL .../install.sh | bash -s -- --uninstall\n\n'
      printf '  NEWFILEHERE_REPO / NEWFILEHERE_REF override the source (default %s / %s).\n' "$REPO" "$REF"
      exit 0 ;;
  esac

  printf '\n%s%s%s — a New File entry in the Finder context menu\n\n' "$B" "$APP_NAME" "$R"
  check_macos
  check_xcode
  fetch_sources
  build_and_install
  open_settings
  verify
}

main "$@"
