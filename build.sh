#!/bin/bash
# ============================================================
#  build.sh — builds and installs NewFileHere
#  (container app + Finder Sync extension)
#
#  Needs full Xcode, not just the Command Line Tools: the FinderSync
#  framework and bundle signing are not available without it.
#
#  Usage:   chmod +x build.sh && ./build.sh
# ============================================================

set -euo pipefail

APP_NAME="NewFileHere"
EXT_NAME="NewFileHereExtension"
# Placeholder identifiers — replace with your own. Note that changing them means a
# fresh install: macOS ties the extension registration and the Accessibility grant
# to the bundle id.
BUNDLE_APP="com.yourname.newfilehere"
BUNDLE_EXT="com.yourname.newfilehere.extension"   # must be prefixed by BUNDLE_APP
BUILD_DIR="$(cd "$(dirname "$0")" && pwd)/build"
APP_DIR="/Applications/${APP_NAME}.app"

echo "==> Checking Xcode..."
if ! xcode-select -p | grep -q "Xcode.app"; then
  echo "ERROR: full Xcode required, the Command Line Tools are not enough."
  echo "       Install Xcode, then run:"
  echo "       sudo xcode-select -s /Applications/Xcode.app/Contents/Developer"
  exit 1
fi

rm -rf "$BUILD_DIR"
mkdir -p "$BUILD_DIR/${APP_NAME}.app/Contents/MacOS"
mkdir -p "$BUILD_DIR/${APP_NAME}.app/Contents/PlugIns/${EXT_NAME}.appex/Contents/MacOS"

SRC_DIR="$(cd "$(dirname "$0")" && pwd)"
SDK="$(xcrun --sdk macosx --show-sdk-path)"

# ---------- 1. Container app ----------
echo "==> Building the container app..."
cat > "$BUILD_DIR/main.swift" <<'SWIFT'
import Cocoa

// Minimal container app. It hosts the extension so the system registers it, and
// performs the parts the extension is not allowed to do itself.
let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)

class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ n: Notification) {
        // Silent launch used by build.sh and the LaunchAgent: registers the
        // extension and quits without showing anything.
        if CommandLine.arguments.contains("--register") {
            NSApp.terminate(nil)
            return
        }

        // Launched by the extension after it created and revealed the file: sends
        // the Return key that starts Finder's inline rename.
        //
        // Why here and not in the extension: an .appex is not an application, TCC
        // refuses to register it as an Accessibility client (kLSNotAnApplicationErr,
        // -10811) and the right stays "Auth Right: Unknown (None)" forever.
        //
        // The request arrives as a sentinel file, NOT as an argument:
        // `OpenConfiguration.arguments` is dropped for sandboxed callers, which made
        // the app show its welcome alert on every single "New File".
        if CommandLine.arguments.contains("--rename") || renameFlagState() != nil {
            rename()
            return
        }

        let a = NSAlert()
        a.messageText = "NewFileHere installed"
        a.informativeText = "Enable the extension in System Settings > General > Login Items & Extensions > Finder Extensions.\n\nThen right click inside any folder."
        a.runModal()
        NSApp.terminate(nil)
    }

    /// When the app is already resident `applicationDidFinishLaunching` does not run
    /// again; relaunch requests land here instead.
    func applicationShouldHandleReopen(_ s: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if renameFlagState() != nil { rename() }
        return false
    }

    /// The REAL home: in the sandbox `NSHomeDirectory()` points at this app's
    /// container, while the flag is written by the extension, which has its own.
    private var realHome: String {
        if let pw = getpwuid(getuid()), let dir = pw.pointee.pw_dir {
            return String(cString: dir)
        }
        return NSHomeDirectory()
    }

    private var flagPath: String { realHome + "/.newfilehere-rename" }

    /// First line is the state ("pending" / "ready" / "ready-desktop"),
    /// second line the file path.
    private func renameFlagState() -> (state: String, path: String?)? {
        guard let data = FileManager.default.contents(atPath: flagPath),
              let text = String(data: data, encoding: .utf8) else { return nil }
        let lines = text.components(separatedBy: "\n")
        return (lines[0], lines.count > 1 ? lines[1] : nil)
    }

    private func clearRenameFlag() {
        try? FileManager.default.removeItem(atPath: flagPath)
    }

    /// Selects a file on the Desktop WITHOUT opening any window.
    ///
    /// `NSWorkspace.activateFileViewerSelecting` would open a Finder window even for
    /// a file already sitting in plain sight. AppleScript's `set selection` selects
    /// it in place — note that plain `select` does open a window.
    private func selectOnDesktop(_ path: String) {
        let escaped = path.replacingOccurrences(of: "\\", with: "\\\\")
                          .replacingOccurrences(of: "\"", with: "\\\"")
        let source = """
        tell application "Finder"
            activate
            set selection to {POSIX file "\(escaped)" as alias}
        end tell
        """
        var error: NSDictionary?
        NSAppleScript(source: source)?.executeAndReturnError(&error)
        if let error {
            log("AppleScript failed: \(error)")
        } else {
            log("selected on the Desktop without opening a window")
        }
    }

    /// Staying resident avoids paying the ~0.3s startup on every later "New File".
    private var idleDeadline = Date()
    private var timer: Timer?

    private func rename() {
        let promptKey = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        let trusted = AXIsProcessTrustedWithOptions([promptKey: true] as CFDictionary)
        log(trusted ? "Accessibility permission OK" : "Accessibility permission MISSING")
        // Deliberately not bailing out when missing: the selection still has to
        // happen, so the file is left ready and Return can be pressed by hand.

        idleDeadline = Date().addingTimeInterval(60)
        guard timer == nil else { return }   // loop already running

        // No fixed sleep: Return goes out as soon as the extension signals "ready".
        timer = Timer.scheduledTimer(withTimeInterval: 0.02, repeats: true) { [self] t in
            if let flag = renameFlagState(), flag.state.hasPrefix("ready") {
                clearRenameFlag()
                if flag.state == "ready-desktop", let path = flag.path {
                    selectOnDesktop(path)
                }
                // The reveal is asynchronous: give Finder a moment to apply the
                // selection before pressing Return.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
                    guard AXIsProcessTrusted() else {
                        log("Return skipped, Accessibility missing. File is selected, press Return.")
                        return
                    }
                    sendReturn()
                }
                idleDeadline = Date().addingTimeInterval(60)
            }
            if Date() > idleDeadline {
                t.invalidate()
                timer = nil
                NSApp.terminate(nil)
            }
        }
    }

    private func sendReturn() {
        guard let source = CGEventSource(stateID: .combinedSessionState) else {
            log("CGEventSource unavailable")
            return
        }
        let returnKey: CGKeyCode = 36
        CGEvent(keyboardEventSource: source, virtualKey: returnKey, keyDown: true)?
            .post(tap: .cghidEventTap)
        CGEvent(keyboardEventSource: source, virtualKey: returnKey, keyDown: false)?
            .post(tap: .cghidEventTap)
        log("Return sent")
    }

    /// Sandboxed apps launched this way do not log reliably to the unified log.
    private func log(_ message: String) {
        let line = "\(Date()) [app] \(message)\n"
        let path = NSHomeDirectory() + "/newfilehere.log"
        guard let data = line.data(using: .utf8) else { return }
        if let handle = FileHandle(forWritingAtPath: path) {
            handle.seekToEndOfFile(); handle.write(data); try? handle.close()
        } else {
            try? data.write(to: URL(fileURLWithPath: path))
        }
    }
}
app.run()
SWIFT

swiftc -sdk "$SDK" -target arm64-apple-macos12 \
  -o "$BUILD_DIR/${APP_NAME}.app/Contents/MacOS/${APP_NAME}" \
  "$BUILD_DIR/main.swift" \
  -framework Cocoa 2>/dev/null || \
swiftc -sdk "$SDK" \
  -o "$BUILD_DIR/${APP_NAME}.app/Contents/MacOS/${APP_NAME}" \
  "$BUILD_DIR/main.swift" \
  -framework Cocoa

# ---------- 2. Finder Sync extension ----------
# An .appex has no main() of its own: the entry point must be _NSExtensionMain,
# which is what Xcode passes to the linker for extension targets. Without this the
# binary starts, finds no top-level code, exits immediately, and Finder never gets
# a menu — silently.
echo "==> Building the Finder Sync extension..."
APPEX="$BUILD_DIR/${APP_NAME}.app/Contents/PlugIns/${EXT_NAME}.appex"
swiftc -sdk "$SDK" \
  -o "$APPEX/Contents/MacOS/${EXT_NAME}" \
  "$SRC_DIR/NewFileHereExtension/FinderSync.swift" \
  -framework Cocoa -framework FinderSync -framework Foundation \
  -Xlinker -e -Xlinker _NSExtensionMain

# ---------- 3. App Info.plist ----------
cat > "$BUILD_DIR/${APP_NAME}.app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleExecutable</key><string>${APP_NAME}</string>
  <key>CFBundleIdentifier</key><string>${BUNDLE_APP}</string>
  <key>CFBundleName</key><string>${APP_NAME}</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.0</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>12.0</string>
  <key>LSUIElement</key><true/>
  <key>NSAppleEventsUsageDescription</key>
  <string>Used to select the newly created file on the Desktop without opening a Finder window.</string>
</dict>
</plist>
PLIST

# ---------- 4. Extension Info.plist ----------
cat > "$APPEX/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleExecutable</key><string>${EXT_NAME}</string>
  <key>CFBundleIdentifier</key><string>${BUNDLE_EXT}</string>
  <key>CFBundleName</key><string>${EXT_NAME}</string>
  <key>CFBundlePackageType</key><string>XPC!</string>
  <key>CFBundleShortVersionString</key><string>1.0</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>NSExtension</key>
  <dict>
    <key>NSExtensionPointIdentifier</key>
    <string>com.apple.FinderSync</string>
    <key>NSExtensionPrincipalClass</key>
    <string>FinderSync</string>
  </dict>
</dict>
</plist>
PLIST

# ---------- 5. Signing (ad-hoc, local use) ----------
# The sandbox is MANDATORY for app extensions on macOS: without it pkd refuses to
# register the .appex and the menu entry never shows up. Sign the extension first,
# then the app that contains it.
echo "==> Signing (ad-hoc)..."
codesign --force --sign - --entitlements "$SRC_DIR/ext.entitlements" "$APPEX"
codesign --force --sign - --entitlements "$SRC_DIR/app.entitlements" "$BUILD_DIR/${APP_NAME}.app"

# ---------- 6. Install ----------
echo "==> Installing into /Applications..."
rm -rf "$APP_DIR"
cp -R "$BUILD_DIR/${APP_NAME}.app" "$APP_DIR"

# ---------- 7. Register the extension ----------
# `pluginkit -a` alone is not enough: after a reinstall pkd forgets the extension
# until the container app is actually launched.
echo "==> Registering the extension..."
open -g -a "$APP_DIR" --args --register 2>/dev/null || true
sleep 3
pluginkit -a "$APP_DIR/Contents/PlugIns/${EXT_NAME}.appex" 2>/dev/null || true
pluginkit -e use -i "$BUNDLE_EXT" 2>/dev/null || true

if ! pluginkit -m -i "$BUNDLE_EXT" 2>/dev/null | grep -q "$BUNDLE_EXT"; then
  echo "    WARNING: the extension is not registered."
  echo "    Open /Applications/${APP_NAME}.app manually, then run:"
  echo "      pluginkit -e use -i ${BUNDLE_EXT}"
fi

# ---------- 8. LaunchAgent: re-register at every login ----------
# Insurance rather than a fix: the enablement normally survives a reboot on its own.
echo "==> Installing the LaunchAgent..."
AGENT="$HOME/Library/LaunchAgents/${BUNDLE_APP}.register.plist"
mkdir -p "$HOME/Library/LaunchAgents"
cat > "$AGENT" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key>
  <string>${BUNDLE_APP}.register</string>
  <key>ProgramArguments</key>
  <array>
    <string>/bin/sh</string>
    <string>-c</string>
    <string>/usr/bin/pluginkit -a ${APP_DIR}/Contents/PlugIns/${EXT_NAME}.appex; /usr/bin/pluginkit -e use -i ${BUNDLE_EXT}; /usr/bin/open -g -a ${APP_DIR} --args --register</string>
  </array>
  <key>RunAtLoad</key>
  <true/>
  <key>KeepAlive</key>
  <false/>
</dict>
</plist>
PLIST

launchctl bootout "gui/$(id -u)/${BUNDLE_APP}.register" 2>/dev/null || true
launchctl bootstrap "gui/$(id -u)" "$AGENT" 2>/dev/null || true

# ---------- 9. Restart Finder ----------
echo "==> Restarting Finder..."
killall Finder 2>/dev/null || true

echo ""
echo "==> Done. Now:"
echo "    1) System Settings > General > Login Items & Extensions"
echo "       > Finder Extensions: enable ${EXT_NAME}."
echo "    2) System Settings > Privacy & Security > Accessibility:"
echo "       enable ${APP_NAME} (needed for the automatic rename)."
echo "    3) Right click in any folder: 'New File'."
echo ""
echo "    NOTE: if you had already granted Accessibility before this build, the"
echo "    ad-hoc signature changed and the grant no longer matches. Reset it:"
echo "      tccutil reset Accessibility ${BUNDLE_APP}"
echo ""
echo "    To check the registration:  pluginkit -m | grep -i newfilehere"
