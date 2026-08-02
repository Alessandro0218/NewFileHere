# Troubleshooting

Everything below was hit for real while building this. Almost all of these failures
are silent, so the fastest route is usually to grep the logs for the exact strings
quoted here.

## The menu entry does not appear

First, find out whether Finder loaded the extension at all. With a Finder window open
on a monitored folder:

```bash
pgrep -fl NewFileHereExtension
```

No output means Finder never loaded it, which is a completely different problem from
"the entry is not visible". The usual causes:

**Wrong entry point.** An `.appex` has no `main()` and must be linked with
`-Xlinker -e -Xlinker _NSExtensionMain`, which is what Xcode does for extension
targets. Without it the binary starts, finds no top-level code and exits right away.
Nothing is logged, and `pluginkit` still reports the extension as enabled. Check with:

```bash
nm -m /Applications/NewFileHere.app/Contents/PlugIns/NewFileHereExtension.appex/Contents/MacOS/NewFileHereExtension | grep NSExtensionMain
```

**Missing sandbox.** App extensions on macOS *must* be sandboxed. Sign without
`com.apple.security.app-sandbox` and pkd rejects the `.appex` outright — it stops
appearing in `pluginkit -m` entirely. Watch out for app groups too: without a real
Team ID they are invalid, so leave them out.

**Monitored folder inside the container.** In the sandbox `NSHomeDirectory()` and
`homeDirectoryForCurrentUser` both return `~/Library/Containers/<bundle-id>/Data`
instead of `/Users/you`. Registering that in `directoryURLs` means monitoring a path
Finder never displays: the extension runs fine and the menu shows up nowhere. Use
`getpwuid` — see `realHome` in `FinderSync.swift`.

## The extension vanishes from `pluginkit -m` after a rebuild

After a reinstall pkd forgets it until the container app is actually *launched*.
`build.sh` handles this on its own with `open -g -a ... --args --register`.

To force it manually:

```bash
pluginkit -m | grep -i newfilehere                      # should list it
pluginkit -e use -i com.yourname.newfilehere.extension   # force enable
killall Finder
```

## The rename does not start

Read the app log first:

```bash
cat ~/Library/Containers/com.yourname.newfilehere/Data/newfilehere.log
```

`Accessibility permission MISSING` means the grant is not in effect. If you are sure
you enabled it in the pane, check what `tccd` actually decided:

```bash
log show --last 10m --predicate 'process == "tccd"' --info --debug --style compact \
  | grep -i "com.yourname.newfilehere,"
```

- `Auth Right: Unknown (None)` — no record at all, the switch was never turned on.
- `Failed to match existing code requirement` — the record exists but was created for
  a different binary. This is the ad-hoc signature problem: every build changes the
  hash, the stored requirement no longer matches, and the pane keeps showing the
  switch as enabled. Fix:

```bash
tccutil reset Accessibility com.yourname.newfilehere
```

then enable it again.

## Accessibility cannot be granted to the extension

Do not try. The permission belongs on `NewFileHere.app`, never on
`NewFileHereExtension`. TCC refuses `.appex` bundles because they are not applications,
and says so:

```
Failed to create LSApplicationRecord for ...NewFileHereExtension.appex/:
  'OSStatus error -10811'          ← kLSNotAnApplicationErr
Handling access request to kTCCServiceAccessibility ...
  ReqResult(Auth Right: Unknown (None))
```

Flipping that switch in the pane does nothing at all. This is exactly why the
extension hands the Return key off to the container app.

## AppleScript returns -600 while Finder is running

```
NSAppleScriptErrorNumber = -600
"Finder got an error: Application isn't running."
```

From a sandboxed app, `com.apple.security.automation.apple-events` on its own is not
enough: the target must be listed in `temporary-exception.apple-events`, otherwise the
sandbox hides Finder and the call dies before it ever reaches TCC — so no permission
prompt appears either, which makes it look like the code never ran.

## Desktop: selecting without opening a window

`NSWorkspace.activateFileViewerSelecting` opens a Finder window even for a file
already visible on the Desktop.

Note that AppleScript's `select file X of desktop` opens a window too. The one that
selects in place is:

```applescript
set selection to {POSIX file "/path/to/file" as alias}
```

Verified by counting windows before and after: it stays at zero.

## Clicking the menu entry seems to do nothing

If you added UI (an alert, a dialog) to the extension, it opens *behind* the Finder
window, because a Finder Sync extension is a background process. The log says:

```
Window <_NSAlertPanel: ...> ordered front from a non-active application
and may order beneath the active application's windows
```

`NSApp.activate` plus `window.level = .modalPanel` before `runModal()` fixes it. The
current version has no dialogs at all, which sidesteps the issue entirely.

## The menu icon is invisible on the dark theme

Travelling to Finder over XPC, the menu loses the `isTemplate` flag on SF Symbols, so
the glyph stays black. It has to be rasterized pre-tinted — see `menuIcon(tint:)`.

Also, the image must be drawn into an explicit `NSBitmapImageRep`.
`NSImage.lockFocus()` produces a snapshot representation that breaks the XPC encoding,
and then the entire menu fails to arrive: the entry disappears completely, which looks
like a totally unrelated bug.

## Logs

`NSLog` from an `.appex` never reaches the unified log. Both components write to files
in their own containers instead:

```bash
cat ~/Library/Containers/com.yourname.newfilehere/Data/newfilehere.log            # app
cat ~/Library/Containers/com.yourname.newfilehere.extension/Data/newfilehere.log  # extension
```

For everything else, the unified log still works:

```bash
log show --last 5m --predicate 'process == "NewFileHereExtension"' --info --style compact
```

## Signing and Gatekeeper

Ad-hoc signing (`-`) is fine for personal use. Distributing to other Macs needs a
Developer ID and notarization — and would incidentally fix the TCC churn described
above, since the requirement would then be keyed on the certificate.
