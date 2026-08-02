# NewFileHere

Adds a **New File** entry to the Finder context menu. Right click inside any folder and
the file is created right there, with the inline rename already started — you just type
the name and hit Return.

Basically Windows' "New → Text Document", which macOS never got.

## Requirements

- macOS 26 (Tahoe) or later, Apple Silicon — what it was built and tested on.
- **Full Xcode**, not just the Command Line Tools. It is a free download from the App
  Store. The extension cannot be built without it.

## Install

**1. Install Xcode** from the App Store, open it once so it finishes setting itself up,
then run this in Terminal (it asks for your password):

```bash
sudo xcode-select -s /Applications/Xcode.app/Contents/Developer
```

**2. Download the project and build it.** In Terminal:

```bash
git clone https://github.com/Alessandro0218/NewFileHere.git
cd NewFileHere
chmod +x build.sh
./build.sh
```

This compiles the app, installs it into `/Applications`, registers the extension with
Finder and adds a login item that keeps it registered. It takes a few seconds. If it stops with an error, see
[TROUBLESHOOTING.md](TROUBLESHOOTING.md).

**3. Enable the Finder extension.** Open System Settings → General → Login Items &
Extensions → **Finder Extensions**, and turn on `NewFileHereExtension`.

**4. Enable Accessibility.** Open System Settings → Privacy & Security →
**Accessibility**, and turn on `NewFileHere`. This is what lets it start the rename for
you. Without it the file is still created, you just press Return yourself.

Done. Right click inside a Finder window or on the Desktop and you should see **New
File**.

> If you ever run `./build.sh` again, macOS stops trusting the Accessibility permission
> even though the switch still looks on. Run
> `tccutil reset Accessibility com.yourname.newfilehere` and turn it on again.

## Customising

In [NewFileHereExtension/FinderSync.swift](NewFileHereExtension/FinderSync.swift):

- `defaultFileName` — the starting name, currently `Untitled.txt`
- `directoryURLs` — where the entry shows up. Currently `/`, so everywhere
- `menuIcon(tint:)` — the icon. Hardcoded white, so it is invisible in light mode:
  change the tint or drop it

The bundle id is at the top of [build.sh](build.sh). Changing it means starting fresh,
since macOS ties both the extension registration and the Accessibility grant to it.

## Uninstall

```bash
launchctl bootout "gui/$(id -u)/com.yourname.newfilehere.register"
rm ~/Library/LaunchAgents/com.yourname.newfilehere.register.plist
rm -rf /Applications/NewFileHere.app
tccutil reset Accessibility com.yourname.newfilehere
rm -f ~/.newfilehere-rename
```

## Known limits

- In protected system folders the creation fails on plain Unix permissions.
- External volumes are untested. They should work, the entitlement is there.
- The inline rename is started with a synthetic Return key, since Finder exposes no API
  for it. It works, but if Apple ever changes the rename shortcut it stops working.

## Something not working?

[TROUBLESHOOTING.md](TROUBLESHOOTING.md) covers every failure I ran into, with the log
files to check and the exact error strings to look for.

## License

MIT — see [LICENSE](LICENSE).
