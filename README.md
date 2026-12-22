# LazySpace

Automatic window tiling for the Mac you already have.

Once you grant access and start LazySpace, just keep working. It automatically arranges your windows side by side in the Space you are using, while leaving Spaces, Mission Control, and full screen untouched. There are no new workflows to learn and no configuration files you have to edit—LazySpace quietly takes window arrangement off your hands.

[日本語](README.ja.md) · [Guide](docs/guide.md) · [Releases](https://github.com/mssoftjp/LazySpace/releases)

![LazySpace tiles four apps as you open them. Drag to resize or swap windows, then move Safari to another Space.](docs/demo.gif)

## Why LazySpace

Dragging and resizing overlapping windows by hand gets old fast. Once you get used to windows arranging themselves automatically, it is hard to go back.

LazySpace was inspired by AeroSpace, which does automatic tiling remarkably well—but asks you to adopt its own workspaces, learn a set of shortcuts, and change how you work. LazySpace keeps the convenience of automatic tiling while lowering the barrier to entry. Because it runs directly on top of macOS's native Spaces, Mission Control, full screen, and Split View all continue to behave as you expect. Windows line up on their own, the mouse works for everyday use, and keyboard shortcuts are ready whenever you want them.

## Install

Requires **macOS 27 or later** on **Apple Silicon**.

- **Download the app:** Grab the DMG from [Releases](https://github.com/mssoftjp/LazySpace/releases) and drag `LazySpace.app` to Applications.
- **Or install with Homebrew** (includes both `LazySpace.app` and the `lazyspace` command):

```bash
brew install --cask mssoftjp/tap/lazyspace
```

To build it yourself, see [Build from source](docs/guide.md#build-from-source).

### First-time setup

Open LazySpace and click **Open System Settings…** in the setup window.

**On macOS 27.3 or later:**

1. In **System & App Protection Override**, click **+** and select `LazySpace.app` under **Recently Requested** (or choose it from Applications if a file picker opens).
2. Choose **Override System Protections**. macOS requires this broad permission so LazySpace can move and resize windows across all apps—per-app access (**Choose Apps**) cannot start arrangement. It technically grants full control of your Mac and access to your data; see [What it never does](#what-it-never-does) for what LazySpace actually touches and never collects.
3. Review all five items. If you agree to each one, **click OK to the right of every item**.
4. Click **Allow System & App Protection Override** at the bottom left and authenticate.

**On macOS 27.0–27.2:**

- Turn on LazySpace in **Device Control and Data Access**.

Return to LazySpace, follow any remaining prompts in the setup window (such as restarting LazySpace or turning it on in **Input Monitoring**), and click **Start Automatic Arrangement** to tile the windows in your current Space.

## What it does

**Automatic tiling as you work.** Work as you normally do, and LazySpace arranges the windows in your active Space to share the work area. By default, a new window joins beside the one you are using, and closing a window gives its room back to the rest.

**Comfortable layouts on wide screens.** In **Settings › Arrangement**, you can limit tiled window widths to twice your display's height so windows stay easy to read on ultrawide monitors (while respecting each app's minimum width). You can also set a maximum number of windows per row so extra windows wrap into additional rows. Press `⌥Z` anytime to zoom a window to fill the work area.

**Per-Space and per-app control.** Every Space keeps its own layout. To leave a Space unarranged, uncheck **Automatically Arrange This Space** in the menu bar. To exclude specific apps, add them in **Settings › Apps**.

**Multi-display Spaces.** When you use multiple displays, the menu bar groups Spaces by display name so you can see what is where and switch to desktops on other displays. On macOS 27.3, moving windows is limited to Spaces on the same display.

## What it never does

- **No virtual workspaces or hidden windows.** LazySpace never creates its own workspaces and never hides windows off screen.
- **No changes to your macOS shortcuts.** It switches Spaces using your Mac's existing Mission Control and desktop shortcuts—reading those settings without ever modifying them.
- **No saved window titles or logged keystrokes.** LazySpace reads window titles only to match your rules and never saves them to disk, and it detects input activity without recording what you type.
- **No unrequested notifications.** It stays silent unless you turn notifications on in **Settings › General**.
- **No unexpected network connections.** LazySpace itself connects to the network only to check GitHub for updates (once a day by default in release builds, which can be turned off, or when you check manually) and to download an update you choose to install.

## Mouse, keyboard, or command line

While automatic arrangement is on, everyday use works with the mouse alone. Drag the border between two tiled windows to resize them, or drag a window's title bar onto another tiled window to swap their places.

When you want to move faster, keyboard shortcuts are ready—many match AeroSpace's defaults (including Vim-style `H`/`J`/`K`/`L` navigation). With the default shortcuts, hold `⌥` for about a second to view the full list, and customize any binding in **Settings › Shortcuts**.

| Keys | Action |
|---|---|
| `⌥H` `⌥J` `⌥K` `⌥L` | Focus the window on the left, below, above, or right |
| `⌥⇧H` `⌥⇧J` `⌥⇧K` `⌥⇧L` | Move the window in that direction |
| `⌥Z` | Zoom the window to fill the work area, or restore it |
| `⌥F` | Take the window out of tiling, or put it back |
| `⌥1` … `⌥9` | Switch to Desktop 1–9 |
| `⌥⇧1` … `⌥⇧9` | Move the window to Desktop 1–9 and switch to it |
| `⌥Tab` (`⌥⇥`) | Return to the previous Space |

To keep desktop numbers from shifting, turn off **Automatically rearrange Spaces based on most recent use** in **System Settings › Desktop & Dock**.

Everything the shortcuts do is also available from the command line:

```bash
lazyspace focus left
lazyspace space 2
lazyspace move-to-space 3
lazyspace list-windows      # show which windows are eligible for tiling here, and why others aren't
lazyspace status            # show what LazySpace is doing and the latest result
```

Add `--json` for structured output designed for scripts and AI agents, including operation outcomes and stop reasons. See [Scripting and agents](docs/scripting.md).

## Updating from 0.7.0

Keep your existing configuration file as is—`follow-moved-window` (`true` or `false`) is ignored if present, and manual moves now always switch to the destination Space. Click **Start Automatic Arrangement** the first time you open LazySpace after updating.

## Learn more

See the [Guide](docs/guide.md) for the menu bar, full shortcut reference, Settings, app rules and hooks, binding modes, updates, differences from AeroSpace, troubleshooting, and privacy.

## License

[MIT](LICENSE)
