# Changelog

## 0.4.2

### Patch Changes

- 4c10ee5: Speed up hand-drawn ellipse rendering and reuse the committed canvas layer while drawing, marquee selecting, or placing text. Bound path and decoded-image caches, expose native adjustable style sliders, and correct Gallery selection action labels for accessibility. Make PNG export and Copy as Image shortcuts work before opening Share, and explicitly clear export bitmaps so background-free PNG padding stays transparent.
- d02d64c: Fix a crash when creating a canvas with the global shortcut or the menu bar while the sketch store is sending change notifications.

## 0.4.1

### Patch Changes

- 90dfbd6: Show a download badge on the menu bar icon when an update is available, including updates downloaded silently and waiting for Quikanva to quit. Open the update from the versioned Install menu item.

## 0.4.0

### Minor Changes

- cc1b97c: Add opt-in iCloud sketch sync for builds provisioned with CloudKit, preserving local copies on sign-out. Store images once, reload remote edits in idle canvas windows, and synchronize sketch deletion.

## 0.3.5

### Patch Changes

- 7d5bb74: Publish a Homebrew cask to the `mikr13/quikanva` tap with each release.

## 0.3.4

### Patch Changes

- 5c54ed2: Add a signed and notarized DMG installer to releases, with a direct download button in the README.

## 0.3.3

### Patch Changes

- 03a5533: Prepare Developer ID signing and Apple notarization for direct-download releases, preserving existing in-app update signatures.

## 0.3.2

### Patch Changes

- aa71045: Quikanva can now update itself. Choose Check for Updates… from the menu bar, or let it check GitHub releases once a day. It asks before turning automatic checks on, and each update is verified with a signature before it installs.

## 0.3.1

### Patch Changes

- afe0f73: Fix canvas tool bugs: rotated shapes and images now rotate instead of distorting, toolbar and menu style edits stick and apply to mixed selections, resize handles no longer jump or snap lines to the wrong end, clicks beside strokes no longer select them, undo keeps the current view, background changes are undoable, the note selection highlight stays inside the note, and quitting saves open canvases.

## 0.3.0

### Minor Changes

- 920990b: Rebuild canvas text as multi-line notes: text wraps at the visible canvas edge or a width you drag out, Return adds a line, double-click or Return edits existing text in place, side handles rewrap and corner handles scale, selection fits the text, and pasted plain text becomes a note.

## 0.2.1

### Patch Changes

- 3a5032a: Add the open-source README, user documentation, community files, and release guidance.

## 0.2.0

### Minor Changes

- 44f030e: Add a General setting that keeps canvas windows above other apps for presentations and laser mode.
- ecffa6f: Give every new canvas a memorable two-word name such as `Cosmic Ladle`, followed by its creation date and time.
- 4be4259: Add a General setting for choosing system-style or sortable date and time formatting in new canvas titles.
- e416959: Add reduced-motion-aware fluid transitions for canvas tool selection, the style inspector, and gallery card hover.
- b3de097: Adopt native Liquid Glass for the canvas toolbar, Settings, and Gallery with accessible fallbacks on older macOS versions.
- 386b5b4: Add a checked Canvas menu command and configurable global shortcut for keeping canvas windows on top.
- dca85bb: Add smart element, viewport, and grid snapping with visible alignment guides and an Option-drag bypass.

### Patch Changes

- d6e0382: Add automated macOS build, test, unsigned-package, and tag-driven GitHub release workflows.
- 9d92667: Keep Bring to Front and Send to Back changes visible on the live canvas when elements overlap.
- 87087d8: Make gallery cards open or toggle selection when activated with VoiceOver or the keyboard.
- a93171b: Verify PNG and JPEG exports in Preview and complete native accessibility QA across light, dark, and Increased Contrast modes.
- a09d7c3: Restore native opaque Settings surfaces so the window no longer samples Gallery colors behind its forms.

All notable changes to Quikanva are documented here. Pending changes are recorded
as Markdown files in `.changeset/` and folded into this changelog when a release is
versioned.

## 0.1.0

### Added

- Native macOS menu-bar app with instant canvas windows, vector drawing tools,
  sketch-style rendering, autosave, gallery management, and PNG/JPEG export.
- Global keyboard shortcut, URL routes, Raycast commands, configurable canvas
  defaults, and unsigned direct-download packaging.
