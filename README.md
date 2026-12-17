# How Big

How Big is a macOS menu bar app that shows grey, right-aligned folder sizes in Finder’s Column View and Favorites sidebar.

Download the notarized build for Apple silicon or Intel Macs running macOS 14 or later. [Download How Big 1.1](https://ludicrousdesigns.com/howbig/HowBig-1.1-macOS.zip) · [How Big website](https://ludicrousdesigns.com/howbig/)

- See folder sizes next to their names in Finder’s Column View and Favorites sidebar.
- Revisit a folder to see its saved size right away. How Big refreshes visible folders in the background while Finder is active.
- Pause or refresh sizes from the menu bar.

## Use How Big

1. Unzip the download, drag **How Big.app** into Applications, and open it. You can also [build it from source](#build).
2. Choose **Accessibility Permission Required…** from the menu bar if it appears. In **System Settings → Privacy & Security → Accessibility**, turn on **How Big**. If How Big already appears enabled after an update, remove the old entry and add the copy you just opened.
3. Open a folder in Finder and press **⌘3** for Column View. Sizes also appear beside visible Favorites in other views. Widen a column or the sidebar if a name leaves too little room for a size.
4. Use the folder icon in the menu bar to pause, refresh, or quit.

Sizes represent allocated disk space for the regular files in each folder and its subfolders, including hidden files. A **≥** marks a partial total and **—** means the app could not read enough of the folder to show a total. How Big skips symlinks and counts hard-linked files once per folder total. APFS clones can share blocks, so a folder’s displayed size can exceed the space deleting it would free. macOS may ask for access to protected folders as you browse.

## Saved sizes and privacy

When you revisit a folder, How Big shows the last measured size while it checks the visible folders in the background. A new folder stays blank until its first scan finishes. **Refresh Folder Sizes** checks the visible folders again without clearing the labels.

How Big stores up to 2,048 measurements in `~/Library/Caches/local.howbig.FinderSizes/sizes-v1.plist`. Each entry contains a SHA-256 hash of the path, the total, a partial-result flag, and the measurement time. The app skips entries older than 30 days when loading the cache. To clear it, quit How Big and delete that file.

Finder may omit the URLs of sidebar items. In that case, How Big matches visible Favorites by name against the macOS shared file list. This fallback uses the deprecated `LSSharedFileList` API and may stop working in a future macOS version. How Big skips ambiguous matches and does not mount disconnected volumes to resolve a Favorite.

## Design and research

- **Mac interface.** The utility uses an AppKit menu bar item and a transparent panel that passes clicks through to Finder. It uses the system’s secondary label color for light and dark appearances. [Designing for macOS](https://developer.apple.com/design/human-interface-guidelines/designing-for-macos/) · [The menu bar](https://developer.apple.com/design/human-interface-guidelines/the-menu-bar)
- **Finder integration.** Finder Sync supports badges, contextual commands, and toolbar buttons. The inline overlay instead reads the visible rows, file URLs, and screen positions that Finder exposes to Accessibility. Finder’s built-in Size column is available in List View. [Finder Sync](https://developer.apple.com/documentation/findersync) · [Accessibility API](https://developer.apple.com/documentation/applicationservices/axuielement_h) · [Finder view options](https://support.apple.com/guide/mac-help/change-folders-displayed-finder-mac-mchldaafb302/mac)
- **Foreground-only work.** Workspace activation notifications start and stop Finder observation. At most two utility-priority workers count file blocks for rows currently in view. The app shares measurements between the sidebar and columns and uses FSEvents to refresh changed folders. It cancels work and removes the Finder observers and file watches when focus leaves Finder. [Workspace activation notification](https://developer.apple.com/documentation/appkit/nsworkspace/didactivateapplicationnotification) · [Apple’s energy-efficiency guidance](https://developer.apple.com/library/archive/documentation/Performance/Conceptual/power_efficiency_guidelines_osx/BestPractices.html) · [FSEvents](https://developer.apple.com/documentation/coreservices/file_system_events)

## Build

Open `HowBig.xcodeproj` and build the **HowBig** scheme, or run the following command from this directory. The release build targets macOS 14 or later.

```sh
xcodebuild -project HowBig.xcodeproj -scheme HowBig -configuration Release \
  -destination 'generic/platform=macOS' CONFIGURATION_BUILD_DIR="$PWD/build" build
```

Run the tests with **Product → Test** in Xcode or use the command below.

```sh
xcodebuild test -project HowBig.xcodeproj -scheme HowBig -destination 'platform=macOS'
```

The Xcode project is checked in. If you edit `project.yml` or add source files, regenerate it with `xcodegen generate`.

Local builds are ad hoc signed by default. For updates you distribute, sign with the same Developer ID Application identity and bundle identifier as the previous release so macOS can recognize its Accessibility grant.

## License

How Big’s source is released under the [MIT License](LICENSE).
