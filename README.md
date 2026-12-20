# atreader — Étagère, a home screen for KOReader

A KOReader plugin that replaces the file browser with a four-tab home screen (Home, Articles, Activity,
Library), a Settings page and book sheets, fed by **atproto**: your [BookHive](https://bookhive.buzz) library,
your follows' activity, your RSS subscriptions and standard.site documents.
Designed for a Kindle Basic (600×800), also tested at 1072×1429.

> **Version 0.1.** Personal project, tested on a Kindle Basic 10th gen (jailbroken) with KOReader v2026.07.1.
> Provided as is, without warranty.

## Features
- Opens automatically when KOReader starts; long-press the clock to quit back to the Kindle.
- A book marked "reading" opens straight in the reader, at the progress recorded on BookHive
  (unless KOReader already has a local position).
- Offline articles (cleaned HTML + images): vertical scrolling with a ▲/▼ rail, horizontal swipe for
  next/previous article, a "Read" check mark, then automatic deletion. Articles are kept out of KOReader's history.
- French / English (also switches the keyboard layout: AZERTY / QWERTY), progress and clock at the bottom of
  the reader, cover as sleep screen, battery and settings icons.

## Install
1. Copy `shelfui.koplugin/` into `koreader/plugins/` on the device and restart KOReader.
2. Generate your data on a computer (no password needed, public data only):
   ```bash
   python3 mac/sync.py your-handle.bsky.social
   ```
   (`sips` is used for thumbnails, so this step currently expects macOS.) Then copy `mac/out/` to
   `koreader/shelfui/` on the device.
3. Optional: Settings > "Refresh now" updates books and activity directly on the device (needs Wi-Fi).
   Articles are only refreshed by `mac/sync.py`.

## Publish your highlights from the device (optional, opt-in, writes to your account)
Settings > "Highlights on atproto" (off by default). Once enabled and confirmed, each new highlight is published
as a public Semble note card from the e-reader itself, over the Wi-Fi connection you already have (it never turns
Wi-Fi on). A note added or edited afterwards updates the same card. Only highlights made after enabling are sent.
It reuses the app password you entered under "Connection".
Each book gets a Semble "page" card (its BookHive page) filed in a collection named after the book; highlights are
attached to that card as notes. Deleting or adjusting a highlight removes its note, and when the last highlight of a
book is gone, the book card and the collection the plugin created are removed too (anything that already existed
on your account is never touched).

## Publish your highlights from a computer (optional, writes to your account)
`mac/annotations.py` reads the highlights KOReader stored on the plugged-in device and publishes them as
[Semble](https://semble.so) note cards (`network.cosmik.card`) on your PDS. Preview by default; nothing is sent
without `--send` and an explicit confirmation. **Cards are public.** Each highlight is published once.
```bash
python3 mac/annotations.py your-handle.bsky.social          # preview only
python3 mac/annotations.py your-handle.bsky.social --send   # publish (asks for an app password)
```

## Settings
- **atproto account**: handle, then sign-in with an *app password* (never your real password).
- **BookHive reader**: configures KOReader's progress sync (KOSync) and OPDS catalogue with your BookHive
  sync password, typed on the device.
- **App**: language, open at startup, sleep-screen cover, 12/24 h clock.

## Controls
- Tabs: bottom bar. Gear icon: settings.
- Home: horizontal swipe for the carousel.
- Articles, Activity, Library, Settings, book sheet: vertical swipe or the ▲ ▼ arrows on the right.
- Tap a book you own to open it in the reader; otherwise its sheet opens.
- Long-press the clock: quit to the Kindle.

## Privacy and security
- Everything read is public. The plugin **never writes** to your atproto account.
- The atproto app password and the BookHive sync password are stored **in clear text** in KOReader's settings
  on the device. Only use revocable passwords.
- `mac/sync.py` downloads articles for **your own offline reading**. Respect authors' rights and do not
  redistribute the generated folder. Paywalled pages are skipped.

## Development
Tests run without KOReader, using stub modules:
`lua tests/harness.lua shelfui.koplugin 600 800` (set `SHELFUI_DIR` to a scratch directory) and
`tests/sync_test.lua` for the on-device sync.

## Uninstall
Delete `koreader/plugins/shelfui.koplugin` (and `koreader/shelfui/` for the cache), then restart KOReader.

## License
AGPL-3.0, like KOReader (see `LICENSE`).
