# atreader: a simple home screen for KOReader

A KOReader plugin that gives your e-reader a clean home screen, a simple reading bar and plain settings.
It works on its own with the books on your device. With an optional [atproto](https://atproto.com) account, it also
shows your [BookHive](https://bookhive.buzz) library, your articles and recommendations.

> **Beta.** Used daily on one device: a jailbroken Kindle Basic (10th gen, 600×800) with KOReader v2026.07.1.
> Other screen sizes (up to 1404×1872) were only checked in the KOReader emulator. Kobo, PocketBook and others are
> untested: reports are welcome. Provided as is, without warranty.
>
> **Kindles with buttons and no touchscreen** (2, 3, 4, DX): supported since 0.2.1, but **experimental**. It was only
> tested in the emulator, never on a real device. See [Without a touchscreen](#without-a-touchscreen).

## Install
1. Download the zip from the [latest release](https://github.com/matlfb/atreader/releases) and unzip it.
2. Copy the `shelfui.koplugin` folder into `koreader/plugins/` on your device.
3. Restart KOReader. The first screen asks what atreader may change.

Nothing in KOReader is changed before you choose:
- **Use the atreader interface**: a simple reading bar instead of KOReader's menus, new icons, wider margins, a short
  bottom line, and your current book's cover as sleep screen
  (or the Atmosphere @ when there is no cover to show).
- **Keep KOReader as it is**: only the atreader pages are added.

Each change can be switched off in Settings > System > KOReader integration.

## Without an account
No account and no network connection are needed.
- **Home**: the books you are reading and the last ones you copied.
- **Library**: every book on the device that KOReader can open, with progress, titles and covers. Titles and covers are
  read from the files in the background, up to 40 books each time you open atreader.
- **While reading**: tap the top or bottom of the screen for text size, font, line spacing, margins, contents, search,
  light and dark mode.

## Without a touchscreen
A black frame shows where you are.

| Button | Action |
|---|---|
| D-pad | move the frame, scroll lists, move the reading slider |
| Center button | open what is framed; while reading, show the reading bar |
| Page buttons | scroll, or turn pages in a book |
| Menu | settings; while reading, show or hide the reading bar |
| Back | go back |

## With an atproto account (optional)
- **BookHive**: your library and reading progress, recommendations based on the genres you read, and a "To read" button.
- **Articles**: your RSS subscriptions (from Skyreader records), the latest posts of the standard.site publications you
  follow (pckt, leaflet, offprint and others), and standard.site documents you read or recommended.
  The list refreshes on its own, at most once an hour, or when you tap the arrows icon. Text is downloaded when you
  open an article, then kept on the device. Feeds that have been quiet for a few days are
  checked once or twice a day, so a new article there can take up to a day to appear.
- **Margin**: bookmark an article or a book, with an optional comment.
- **Semble**: publish your highlights (off by default).

Without Wi-Fi, these actions wait on the device and are sent later with their original date.

### What is written to your account
Everything below is **public**, and only happens after you act.

| Action | Record |
|---|---|
| Add or remove a book in "To read" | `buzz.bookhive.book` |
| Close a book from your BookHive library, if you accepted progress sync (asked once) | progress in `buzz.bookhive.book` |
| Tap "Save" in the Margin panel | `at.margin.note` |
| Highlight a passage, if you turned publishing on | `network.cosmik.*` |

## Passwords and privacy
- **Use an app password, never your real password.** It is used once to sign in and is not stored. atreader keeps a
  session instead, renewed automatically. "Stay signed in" can limit it to 1 day, 1 week or 1 month.
- **That session gives write access to your account**, so treat it like a password. On Kindle it is stored in
  `/var/local/atreader`, which is not visible over USB. On other devices it is in KOReader's settings folder, which
  anyone who plugs in the device can read.
- **Your BookHive sync password is stored in clear text**, because KOReader itself stores catalog passwords that way.
- **Lost device?** Delete its app password in your account settings, and change your BookHive sync password.
- atreader has no server and no analytics. It contacts your PDS, plc.directory, BookHive, Bluesky's public API and the
  sites you subscribe to.

## Uninstall
1. Settings > System > KOReader integration > **Restore KOReader**. This puts back the menus, icons and settings from
   before atreader. Margins already applied to books you opened stay as they are.
2. In Settings > Accounts, sign out if you had added an account.
3. Delete `koreader/plugins/shelfui.koplugin`, and `koreader/shelfui/` for the cache.

## If something goes wrong
If atreader hits a display error, it closes itself and KOReader takes over. Details are in `koreader/crash.log`; remove
anything personal before sharing it. To disable atreader without opening it, delete its folder over USB.

## Development
Tests run without KOReader, using stub modules (Lua 5.3+):
```bash
SHELFUI_DIR=$(mktemp -d) lua tests/harness.lua shelfui.koplugin 600 800
lua tests/session_test.lua shelfui.koplugin
lua tests/highlights_test.lua shelfui.koplugin
lua tests/collections_test.lua shelfui.koplugin
```
The scripts in `mac/` are older tools and are no longer needed: the device now fetches everything itself.

## License
AGPL-3.0, like KOReader (see `LICENSE`). Icons: [Phosphor](https://phosphoricons.com), MIT
(see `shelfui.koplugin/icons/LICENSE-Phosphor.txt`). The @ on the sleep screen is the
Atmosphere logo, from [atmosphereaccount.com](https://atmosphereaccount.com).
