# NewFileHere

Adds a **New File** entry to the Finder context menu. Right click in any folder, the
file is created right there with a placeholder name and the inline rename starts
immediately — you just type the name and hit Return.

Basically Windows' "New → Text Document", which macOS never got.

## Why this is harder than it looks

macOS gives you no way to add entries to the Finder context menu. The only supported
route is a Finder Sync extension, built for something else entirely (Dropbox-style
sync badges), which happens to allow a couple of menu items.

Everything else here was found by reading system logs, because almost every way this
can fail, fails silently. The main traps, if you ever touch this code:

- An `.appex` has no `main()`. It has to be linked with `-e _NSExtensionMain` or the
  binary starts, finds nothing to run and exits. No error, no log, the extension
  reports itself as enabled and the menu simply never appears.
- Inside the sandbox `NSHomeDirectory()` returns the container, not `/Users/you`. Use
  it for the monitored directories and you are watching a path Finder never displays.
- Accessibility cannot be granted to an extension. TCC rejects `.appex` bundles
  because they are not applications, and it does so quietly: you can flip the switch
  in the pane, it just does nothing. That is why the Return key is sent by the
  container app instead.
- Talking to Finder over AppleScript from a sandboxed app needs more than the generic
  automation entitlement — the target has to be listed explicitly, or you get
  `-600 "Application isn't running"` while Finder is sitting right there.

Full details, with the exact error strings to grep for, are in
[TROUBLESHOOTING.md](TROUBLESHOOTING.md).

## How it works

Two pieces passing the ball to each other.

The **extension** draws the menu entry, creates the file and asks Finder to reveal
it. On the Desktop it skips the reveal, which would open a useless window.

The **container app** sends the Return key that starts the rename, and on the Desktop
selects the file via AppleScript. It exists for this reason alone: it is the only one
of the two that can hold the Accessibility permission.

They talk through a sentinel file at `~/.newfilehere-rename`, because command line
arguments get dropped when the caller is sandboxed. The flag has two states:
`pending` starts the app, `ready` tells it Finder is done and Return can go out. It
is a handshake rather than a fixed sleep, which keeps the whole round trip under
300ms instead of over a second. The app then stays resident for a minute, so
subsequent uses skip the startup cost entirely.

## Requirements

Full Xcode, not just the Command Line Tools — the FinderSync framework and bundle
signing need it.

```bash
sudo xcode-select -s /Applications/Xcode.app/Contents/Developer
```

Built and tested on macOS 26 (Tahoe), Apple Silicon.

## Install

```bash
./build.sh
```

That compiles, signs, installs into `/Applications`, registers the extension and sets
up a LaunchAgent that re-registers it at every login. Two permissions still have to
be granted by hand — there is no way around that, and rightly so:

1. **System Settings → General → Login Items & Extensions → Finder Extensions**:
   enable `NewFileHereExtension`.
2. **System Settings → Privacy & Security → Accessibility**: enable `NewFileHere`.
   Without it the file is still created and selected, you just press Return yourself.

## Read this before you rebuild

The signature is ad-hoc, meaning no certificate. Every build changes the binary hash,
TCC stops recognising it, and Accessibility silently stops working while still showing
as enabled in the pane — which is the annoying part. The logs say
`Failed to match existing code requirement`.

So after every `./build.sh`:

```bash
tccutil reset Accessibility com.yourname.newfilehere
```

then flip the switch again. With a real developer certificate this would not happen,
since TCC would key the requirement on the certificate instead of the hash.

## Customising

In `NewFileHereExtension/FinderSync.swift`:

- `defaultFileName` — the starting name, currently `Untitled.txt`
- `directoryURLs` — where the entry shows up. Currently `/`, so everywhere. Narrow it
  to the home directory if you prefer something less invasive
- `menuIcon(tint:)` — the icon. It is hardcoded white, so it is invisible on the light
  theme: change the tint or drop it if you use light mode

The bundle id is at the top of `build.sh`. Change it to your own — but note that
doing so means starting fresh, since macOS ties both the extension registration and
the Accessibility grant to it.

## Debugging

`NSLog` from an `.appex` never reaches the unified log, so both components write to
files instead:

```bash
cat ~/Library/Containers/com.yourname.newfilehere/Data/newfilehere.log            # app
cat ~/Library/Containers/com.yourname.newfilehere.extension/Data/newfilehere.log  # extension
```

If the menu entry is missing, first check whether Finder loaded the extension at all.
With a Finder window open:

```bash
pgrep -fl NewFileHereExtension
```

Empty output means Finder never loaded it, which is a different problem from "the
entry does not show".

## Uninstall

```bash
launchctl bootout "gui/$(id -u)/com.yourname.newfilehere.register"
rm ~/Library/LaunchAgents/com.yourname.newfilehere.register.plist
rm -rf /Applications/NewFileHere.app
tccutil reset Accessibility com.yourname.newfilehere
rm -f ~/.newfilehere-rename
```

## Known limits

In protected system folders the creation fails on plain Unix permissions: the sandbox
has the exception, the filesystem does not. The log shows `could not create`.

External volumes are untested — I had no drive on hand when I wrote this. It should
work, the entitlement is there.

The inline rename relies on a synthetic Return key, since Finder exposes no API to
start one. It works well, but it is a trick: if Apple ever changes the rename
shortcut, it stops working.

## License

MIT — see [LICENSE](LICENSE). Do whatever you want with it.
