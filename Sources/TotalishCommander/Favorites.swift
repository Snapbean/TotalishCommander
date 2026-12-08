import AppKit
import TotalishCore

// MARK: - Favorites (⌘D)

extension MainWindowController {
    /// The directory hotlist as a menu at the active panel.
    @objc func showFavorites(_ sender: Any?) {
        let view = active.view
        let top = view.isFlipped ? 30 : view.bounds.height - 30 // just below the path header
        favoritesMenu().popUp(positioning: nil, at: NSPoint(x: 8, y: top), in: view)
    }

    /// The favorites, then adding and removing the active panel's folder.
    func favoritesMenu() -> NSMenu {
        let menu = NSMenu(title: "Favorites")
        for path in loadFavorites().paths {
            let title = path.hasPrefix("/") ? (path as NSString).abbreviatingWithTildeInPath : path
            menu.addItem(withTitle: title, action: #selector(goToFavorite(_:)), keyEquivalent: "").representedObject = path
        }
        if menu.items.isEmpty { menu.addItem(withTitle: "No Favorites", action: nil, keyEquivalent: "") }
        menu.addItem(.separator())
        menu.addItem(withTitle: "Add Current Folder", action: #selector(addFavorite(_:)), keyEquivalent: "")
        menu.addItem(withTitle: "Remove Current Folder", action: #selector(removeFavorite(_:)), keyEquivalent: "")
        for item in menu.items where item.action != nil { item.target = self }
        return menu
    }

    /// Takes the active panel to the favorite; a locked tab opens it in a new tab, like any navigation.
    @objc func goToFavorite(_ sender: NSMenuItem) {
        guard let path = sender.representedObject as? String else { return }
        let url = Location.parse(path, relativeTo: FileManager.default.homeDirectoryForCurrentUser)
        var isDirectory: ObjCBool = false
        // A remote folder that is gone says so when it is listed.
        if !url.isRemote, !FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) || !isDirectory.boolValue {
            if Dialogs.confirm(title: "The favorite folder \(path) no longer exists.",
                               message: "It may have been moved, renamed or deleted, or its volume is not connected.",
                               confirm: "Remove Favorite") {
                var favorites = loadFavorites()
                favorites.remove(path)
                save(favorites)
            }
            return
        }
        active.navigate(to: url)
    }

    @objc func addFavorite(_ sender: Any?) {
        guard let path = favoritePath else { return }
        var favorites = loadFavorites()
        favorites.add(path)
        save(favorites)
    }

    @objc func removeFavorite(_ sender: Any?) {
        guard let path = favoritePath else { return }
        var favorites = loadFavorites()
        favorites.remove(path)
        save(favorites)
    }

    /// Add needs a folder that is not a favorite yet, Remove one that is.
    func validateFavorites(_ menuItem: NSMenuItem) -> Bool {
        let isFavorite = favoritePath.map(loadFavorites().contains) ?? false
        switch menuItem.action {
        case #selector(addFavorite(_:)): return favoritePath != nil && !isFavorite
        case #selector(removeFavorite(_:)): return isFavorite
        default: return window?.attachedSheet == nil // the menu itself: not over a sheet
        }
    }

    /// The active panel's folder as a favorite is stored. The inside of an archive and search results are no favorites.
    private var favoritePath: String? {
        let directory = active.directory
        return directory.isArchive || directory.isSearch ? nil : directory.displayPath
    }

    /// The file may be edited by hand, so it is re-read before every use and written back after every change.
    private func loadFavorites() -> Favorites {
        Favorites(text: (try? String(contentsOf: favoritesFile, encoding: .utf8)) ?? "")
    }

    private func save(_ favorites: Favorites) {
        do {
            try FileManager.default.createDirectory(at: favoritesFile.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            try favorites.text.write(to: favoritesFile, atomically: true, encoding: .utf8)
        } catch {
            NSLog("Cannot save favorites: \(error.localizedDescription)")
        }
    }
}
