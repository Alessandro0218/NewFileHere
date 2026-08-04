//
//  FinderSync.swift
//  NewFileHereExtension
//
//  Finder Sync extension adding a "New File" entry to the Finder context menu.
//

import Cocoa
import FinderSync

@objc(FinderSync)
class FinderSync: FIFinderSync {

    /// The user's REAL home directory.
    ///
    /// Inside the sandbox both `NSHomeDirectory()` and `homeDirectoryForCurrentUser`
    /// return the container (`~/Library/Containers/<bundle-id>/Data`). Using either
    /// one here would register a monitored path Finder never displays, and the menu
    /// entry would not show up anywhere. `getpwuid` bypasses the redirection.
    private static var realHome: URL {
        if let pw = getpwuid(getuid()), let dir = pw.pointee.pw_dir {
            return URL(fileURLWithPath: String(cString: dir))
        }
        return URL(fileURLWithPath: NSHomeDirectory())
    }

    static let desktopURL = realHome.appendingPathComponent("Desktop")

    override init() {
        super.init()
        // Monitored directories: the menu only appears inside these. Root means
        // everywhere, external drives included.
        FIFinderSyncController.default().directoryURLs = [URL(fileURLWithPath: "/")]
    }

    // MARK: - Menu

    override func menu(for menuKind: FIMenuKind) -> NSMenu {
        let menu = NSMenu(title: "")

        switch menuKind {
        case .contextualMenuForItems,
             .contextualMenuForContainer,
             .contextualMenuForSidebar:
            let item = NSMenuItem(title: "New File",
                                  action: #selector(createNewFile(_:)),
                                  keyEquivalent: "")
            item.image = FinderSync.icon(dark: FinderSync.systemIsDark)
            menu.addItem(item)
        default:
            break
        }

        return menu
    }

    // MARK: - Icon

    /// Rasterizing on every right click would be wasteful, but a single cached image
    /// would freeze the colour picked at launch: the extension process is long-lived
    /// and survives theme switches. So one image per appearance, built on first use.
    private static var iconCache: [Bool: NSImage] = [:]
    private static let iconCacheLock = NSLock()

    private static func icon(dark: Bool) -> NSImage? {
        iconCacheLock.lock()                    // `menu(for:)` runs on an XPC thread
        defer { iconCacheLock.unlock() }

        if let cached = iconCache[dark] { return cached }
        guard let image = menuIcon(tint: dark ? .white : .black) else { return nil }
        iconCache[dark] = image
        return image
    }

    /// Whether the menu will be drawn dark.
    ///
    /// `NSAppearance.currentDrawing()` is useless here: there is no UI in this process,
    /// so it always answers Aqua. The appearance has to be read from the preference
    /// that Finder itself follows — absent in light mode, "Dark" in dark mode, and kept
    /// up to date by the system when the appearance is set to Auto.
    ///
    /// `CFPreferences` rather than `UserDefaults` because the value is written by
    /// another process: without the explicit synchronize the copy cached in this
    /// process stays stale, and the icon would keep the colour of the previous theme
    /// until Finder restarts the extension.
    private static var systemIsDark: Bool {
        CFPreferencesAppSynchronize(kCFPreferencesAnyApplication)
        let style = CFPreferencesCopyAppValue("AppleInterfaceStyle" as CFString,
                                              kCFPreferencesAnyApplication) as? String
        return style?.lowercased().contains("dark") ?? false
    }

    /// SF Symbols are template images and would adapt to the theme on their own, but
    /// the menu travels to Finder over XPC and `isTemplate` does not survive the trip:
    /// the glyph ends up drawn in black, invisible against a dark menu. So it is
    /// rasterized pre-tinted, once per appearance.
    ///
    /// It must be drawn into an explicit `NSBitmapImageRep`. `NSImage.lockFocus()`
    /// produces a snapshot representation that breaks the XPC encoding, and then the
    /// whole menu fails to arrive — the entry disappears entirely.
    private static func menuIcon(tint: NSColor) -> NSImage? {
        guard let symbol = NSImage(systemSymbolName: "doc.badge.plus",
                                   accessibilityDescription: "New File") else { return nil }

        let side = 16
        let size = NSSize(width: side, height: side)
        let scale = 2   // @2x, so the glyph is not blurry on Retina displays

        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil,
                                         pixelsWide: side * scale,
                                         pixelsHigh: side * scale,
                                         bitsPerSample: 8,
                                         samplesPerPixel: 4,
                                         hasAlpha: true,
                                         isPlanar: false,
                                         colorSpaceName: .deviceRGB,
                                         bytesPerRow: 0,
                                         bitsPerPixel: 0) else { return symbol }
        rep.size = size

        guard let ctx = NSGraphicsContext(bitmapImageRep: rep) else { return symbol }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = ctx
        let rect = NSRect(origin: .zero, size: size)
        symbol.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1.0)
        tint.set()
        rect.fill(using: .sourceAtop)   // recolors the glyph pixels only
        NSGraphicsContext.restoreGraphicsState()

        let image = NSImage(size: size)
        image.addRepresentation(rep)
        image.isTemplate = false
        return image
    }

    // MARK: - Action

    private static let defaultFileName = "Untitled.txt"

    @objc func createNewFile(_ sender: AnyObject?) {
        let targetFolder = resolveTargetFolder()

        guard let url = createFile(named: FinderSync.defaultFileName, in: targetFolder) else { return }
        FinderSync.log("created \(url.path)")

        // Launch the app right away so its ~0.3s startup overlaps with the wait for
        // Finder instead of adding to it. It sits waiting for the "ready" signal.
        FinderSync.startInlineRename()

        // On the Desktop the file is already in plain sight, and
        // `activateFileViewerSelecting` would pop open a pointless Finder window.
        // There the app selects it via AppleScript instead, which opens nothing.
        if targetFolder.standardizedFileURL == FinderSync.desktopURL.standardizedFileURL {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) {
                FinderSync.writeFlag("ready-desktop\n\(url.path)")
                FinderSync.log("desktop: selection delegated to the app, no window opened")
            }
            return
        }

        // Finder discovers the new file through FSEvents. Revealing immediately may
        // be too early, which costs nothing since we repeat it right after.
        NSWorkspace.shared.activateFileViewerSelecting([url])

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) {
            NSWorkspace.shared.activateFileViewerSelecting([url])
            FinderSync.writeFlag("ready\n\(url.path)")
            FinderSync.log("revealed \(url.lastPathComponent), Return cleared to send")
        }
    }

    /// Hands the inline rename over to the container app.
    ///
    /// There is no public API to start a rename: neither `FIFinderSyncController` nor
    /// Finder's AppleScript dictionary exposes it. The only way is synthesizing the
    /// Return key, which needs the Accessibility permission.
    ///
    /// That permission cannot be obtained here. An `.appex` is not an application and
    /// TCC refuses to register it — `tccd` logs it plainly:
    ///   Failed to create LSApplicationRecord for ...appex: OSStatus error -10811
    ///   (kLSNotAnApplicationErr) → Auth Right: Unknown (None)
    /// No matter which switch you flip in the Accessibility pane, the extension never
    /// gets the right. Hence the handoff to the container app, which is a real app.
    private static func startInlineRename() {
        guard let appURL = containerAppURL() else {
            log("container app not found, rename skipped")
            return
        }

        // The request travels as a sentinel file rather than as arguments:
        // `OpenConfiguration.arguments` is silently dropped for sandboxed callers,
        // which made the app show its welcome alert instead of renaming.
        //
        // Two states: "pending" starts the app, "ready" (written after the reveal)
        // tells it to send Return. A handshake, not a fixed sleep — the app boots
        // while Finder works and acts the moment it is allowed to.
        guard writeFlag("pending") else { return }

        let config = NSWorkspace.OpenConfiguration()
        config.activates = false          // Finder must stay in the foreground
        config.addsToRecentItems = false

        NSWorkspace.shared.openApplication(at: appURL, configuration: config) { _, error in
            if let error {
                log("failed to launch container app: \(error.localizedDescription)")
            } else {
                log("container app launched for rename")
            }
        }
    }

    /// Shared with the container app. It lives in the real home because the two
    /// processes have separate sandbox containers and cannot see each other's.
    static let renameFlagURL = realHome.appendingPathComponent(".newfilehere-rename")

    @discardableResult
    static func writeFlag(_ state: String) -> Bool {
        do {
            try state.data(using: .utf8)?.write(to: renameFlagURL)
            return true
        } catch {
            log("could not write flag (\(state)): \(error.localizedDescription)")
            return false
        }
    }

    /// .../NewFileHere.app/Contents/PlugIns/NewFileHereExtension.appex → up three levels.
    private static func containerAppURL() -> URL? {
        let appURL = Bundle(for: FinderSync.self).bundleURL
            .deletingLastPathComponent()   // PlugIns
            .deletingLastPathComponent()   // Contents
            .deletingLastPathComponent()   // NewFileHere.app
        return appURL.pathExtension == "app" ? appURL : nil
    }

    /// `NSLog` from an `.appex` never reaches the unified log, so it goes to a file
    /// in the container: ~/Library/Containers/<bundle-id>/Data/newfilehere.log
    static func log(_ message: String) {
        let line = "\(Date()) [ext] \(message)\n"
        let path = NSHomeDirectory() + "/newfilehere.log"
        guard let data = line.data(using: .utf8) else { return }
        if let handle = FileHandle(forWritingAtPath: path) {
            handle.seekToEndOfFile()
            handle.write(data)
            try? handle.close()
        } else {
            try? data.write(to: URL(fileURLWithPath: path))
        }
    }

    // MARK: - Helpers

    /// The folder the context menu was opened in.
    ///
    /// Order matters: `targetedURL()` is the folder actually on screen, which is what
    /// "where I opened the menu" means. Checking the selection first would create the
    /// file *inside* a right-clicked folder rather than next to it.
    private func resolveTargetFolder() -> URL {
        let controller = FIFinderSyncController.default()
        let fm = FileManager.default

        if let target = controller.targetedURL() {
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: target.path, isDirectory: &isDir), isDir.boolValue {
                FinderSync.log("target folder (targetedURL): \(target.path)")
                return target
            }
        }

        // Fallback for when Finder does not expose the current folder, e.g. sidebar.
        if let first = controller.selectedItemURLs()?.first {
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: first.path, isDirectory: &isDir) {
                let folder = isDir.boolValue ? first : first.deletingLastPathComponent()
                FinderSync.log("target folder (selection): \(folder.path)")
                return folder
            }
        }

        FinderSync.log("target folder undetermined, falling back to home")
        return FinderSync.realHome
    }

    /// Never overwrites: "note.txt" -> "note 2.txt" -> ...
    /// Returns the created URL, or `nil` if the write fails.
    @discardableResult
    private func createFile(named fileName: String, in folder: URL) -> URL? {
        let fm = FileManager.default

        let nsName = fileName as NSString
        let pathExt = nsName.pathExtension
        let base = pathExt.isEmpty ? fileName : nsName.deletingPathExtension
        let ext = pathExt.isEmpty ? "" : "." + pathExt

        var candidate = folder.appendingPathComponent(fileName)
        var i = 2
        while fm.fileExists(atPath: candidate.path) {
            candidate = folder.appendingPathComponent("\(base) \(i)\(ext)")
            i += 1
        }

        guard fm.createFile(atPath: candidate.path, contents: Data(), attributes: nil) else {
            FinderSync.log("could not create \(candidate.path)")
            return nil
        }
        return candidate
    }
}
