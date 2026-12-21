# LazySpace

Automatic window tiling for the Mac you already have.

Open LazySpace and keep working. The windows in each Space line up on their own, and Spaces, Mission Control, and full screen stay exactly as they are. There is nothing new to learn and nothing to configure. LazySpace just takes window arrangement off your hands.

[日本語](README.ja.md) · [Guide](docs/guide.md) · [Releases](https://github.com/mssoftjp/LazySpace/releases)

![LazySpace tiles four apps as you open them. Drag to resize or swap windows, then move Safari to another Space.](docs/demo.gif)

## Why LazySpace

LazySpace was inspired by AeroSpace. Once your windows are tiled, there is no going back to dragging and resizing them by hand, and AeroSpace does tiling very well. It also asks a fair amount in return: its own workspaces, a set of shortcuts to learn, and a way of working that can take some getting used to.

LazySpace keeps the good part and lowers the bar. It runs on top of the Spaces macOS already gives you, so Mission Control, full screen, and Split View keep working as they always have. Windows are tiled on their own, and you can keep using the mouse all day. The shortcuts are there whenever you want them.

## Install

```bash
brew install --cask mssoftjp/tap/lazyspace
```

Or download the DMG from [Releases](https://github.com/mssoftjp/LazySpace/releases) and drag LazySpace.app to Applications.

1. Open LazySpace and click **Open System Settings…** in the setup window.
2. On macOS 27.3 or later, click **+** in **System & App Protection Override** and select LazySpace.app under **Recently Requested**. If a file picker opens, choose LazySpace.app from Applications.
3. To arrange windows across all apps, choose **Override System Protections**. This gives LazySpace full control of your Mac and access to all your data.
4. If you agree to all five items, **click OK to the right of each one.**
5. Click **Allow System & App Protection Override** at the bottom left and authenticate on your Mac.

On macOS 27.0–27.2, after step 1, turn on LazySpace in **Device Control and Data Access**.

Return to LazySpace. If prompted, click **Restart LazySpace**. If the guide reports a configuration error, correct the file in Settings and return to the guide. Click **Start Automatic Arrangement** to tile windows in the current Space. Per-app access alone cannot start arrangement.

**Updating from 0.7.0?**

Keep your configuration file as it is. Click **Start Automatic Arrangement** the first time you open LazySpace after updating. Manual moves now always switch to the destination Space, even if the old setting was off.

LazySpace needs macOS 27 or later and Apple Silicon. To build it yourself, see [Build from source](docs/guide.md#build-from-source).

## What it does while you work

**Windows are tiled on their own.** Work in a Space as usual, and the windows there are arranged to share the work area. A new window joins beside the one you were using. When you close a window, the others take over its place.

**Keep wide windows easy to read.** In Settings › Arrangement, you can limit each tiled window to twice the screen height. You can also set a maximum number of windows per row. LazySpace then adds new windows at the end and rebuilds the rows in order. Windows that arrive together join from top to bottom, then left to right. Horizontal accordions keep their neighboring strips visible. Press `⌥Z` when you need the full width.

**Each Space has its own layout.** To leave a Space alone, uncheck **Automatically Arrange This Space** in the menu. To leave an app alone, add it in Settings › Apps.

**Find Spaces by display.** The menu groups Spaces by display name. On macOS 27.3, you can switch to a Space on another display, but you can move windows only between Spaces on the same display.

## What it never does

- It never creates workspaces of its own, and it never hides windows off screen.
- It never changes how your Mac switches Spaces. It uses the macOS shortcut **Switch to Desktop N**, a window or app that is already on the destination, or the Mission Control shortcuts for moving one Space left or right. It reads those settings and does not write them.
- It never saves window titles, and it never records what you type.
- It never sends a notification unless you turn notifications on in Settings › General.
- It never connects to the network, except to check GitHub for updates (once a day, unless you turn that off, or when you ask) and to download an update you choose to install.

## Keyboard, mouse, or command line

The mouse is enough for everyday use. Drag the edge between two windows to resize them, or drop a window onto another to swap their places. Within the same split, each window keeps its share of the width or height.

When you want more, the shortcuts are ready. Many of the defaults are the same as AeroSpace's, so your fingers may already know them. Hold ⌥, the modifier of the default shortcuts, for about a second to see the full list, and change them in Settings › Shortcuts.

| Keys | Action |
|---|---|
| `⌥H` `⌥J` `⌥K` `⌥L` | Focus the window on the left, below, above, or right |
| `⌥⇧H` `⌥⇧J` `⌥⇧K` `⌥⇧L` | Move the window in that direction |
| `⌥Z` | Zoom the window to fill the work area, or restore it |
| `⌥F` | Take the window out of tiling, or put it back |
| `⌥1` … `⌥9` | Switch to Desktop 1–9 |
| `⌥⇧1` … `⌥⇧9` | Move the window to Desktop 1–9 and switch to that desktop |
| `⌥⇥` | Go back to the previous Space |

For numbers that do not change, turn off **Automatically rearrange Spaces based on most recent use** in System Settings › Desktop & Dock.

Everything the shortcuts do is also a command:

```bash
lazyspace focus left
lazyspace space 2
lazyspace move-to-space 3
lazyspace list-windows      # which windows are tiled here, and why not
lazyspace status            # what LazySpace is doing, and the latest result
```

Add `--json` for structured results that scripts and AI agents can read. Each result says whether the operation finished or stopped partway, and why. See [Scripting and agents](docs/scripting.md).

## Learn more

The [guide](docs/guide.md) covers the menu bar, every shortcut, Settings, app rules and hooks in the configuration file, binding modes, updates, differences from AeroSpace, troubleshooting, and privacy.

## License

[MIT](LICENSE)
