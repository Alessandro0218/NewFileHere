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

Install Xcode from the App Store and open it once, then paste this in Terminal:

```bash
curl -fsSL https://raw.githubusercontent.com/Alessandro0218/NewFileHere/main/install.sh | bash
```

That is the whole thing. The script downloads the sources from this repo, points
`xcode-select` at Xcode if it is not already (asking for your password), compiles the
app, installs it into `/Applications`, registers the extension with Finder and adds a
login item that keeps it registered. Nothing is fetched from a server of mine and no
prebuilt binary is involved — everything is compiled on your own machine, which is also
what makes the ad-hoc signature valid there.

Two switches it cannot flip for you, so it opens System Settings on each in turn:

1. **General → Login Items & Extensions → Finder Extensions**: turn on
   `NewFileHereExtension`.
2. **Privacy & Security → Accessibility**: turn on `NewFileHere`. This is what lets it
   start the rename for you. Without it the file is still created, you just press Return
   yourself.

Done. Right click inside a Finder window or on the Desktop and you should see **New
File**.

If it stops with an error, see [TROUBLESHOOTING.md](TROUBLESHOOTING.md).

### Building it by hand

Prefer to read what you run before it runs? The installer is just a wrapper around
[build.sh](build.sh):

```bash
git clone https://github.com/Alessandro0218/NewFileHere.git
cd NewFileHere
sudo xcode-select -s /Applications/Xcode.app/Contents/Developer   # if not already
./build.sh
```

Then flip the same two switches above.

> Every build produces a new ad-hoc signature, and macOS stops trusting the
> Accessibility grant issued to the previous one even though the switch still looks on.
> The installer clears it for you when it finds an existing install; after a bare
> `./build.sh` run `tccutil reset Accessibility com.yourname.newfilehere` yourself and
> turn the switch on again.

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
curl -fsSL https://raw.githubusercontent.com/Alessandro0218/NewFileHere/main/install.sh | bash -s -- --uninstall
```

Or by hand, which is the same thing:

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
