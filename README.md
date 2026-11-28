# Navi

**A tutor that draws on your screen.** Ask about whatever's in front of you and Navi
answers on top of it: it rings the next thing to click, sketches the idea, and teaches
you to do it yourself rather than doing it for you.

Free and open source, running on your own Claude: no Navi account, no Navi servers.
**Beta**: please [report anything odd](https://github.com/remodivito/navi/issues/new).

## Install

Needs macOS 15 or later and a Claude Pro or Max plan (or an Anthropic API key).

1. Download the DMG from the [latest release](https://github.com/remodivito/navi/releases/latest)
   and drag **Navi** onto **Applications**.
2. Open it and follow the setup guide: Accessibility, Screen Recording, then **Connect Claude**.

## Use

- **Ask**: tap **right ⌥** (or **⌃⌥N**) and type. Tap twice to circle something first.
- **Learn**: ask "how do I…". Navi rings each step; click it and Navi shows the next.
- **Practise**: say "let me try".
- **Your material**: drop slides, a PDF or a folder where you type.
- **Stop**: **Esc**.

## Privacy

- Your question, your screen at that moment and any files you give Navi go to Claude,
  only when you ask. Screenshots aren't kept, and Navi doesn't look while a password
  field is focused.
- Conversations and kept lessons are stored as text on your Mac (History for 7 days, a
  kept lesson until 30 days unused). Keys and sign-ins live only in your Keychain.
- Beyond Claude, Navi itself contacts only GitHub (a daily update check) and, for
  sketches, Wikipedia, Wikimedia Commons and PubChem (picture lookups by search words,
  which you can switch off in Settings).

To uninstall, bin the app, then delete `~/Library/Application Support/Navi/`,
`~/Library/Logs/Navi.log` and the Keychain items whose names start with "Navi".

## Build from source

```bash
./make-app.sh
```

builds, signs and installs Navi.app. `swift run Navi --selftest` and
`swift run navi-core-check` run the tests. `Sources/NaviCore` is the teaching logic;
`Sources/NaviMac` draws it on the Mac.

An empty `.dev-build` file beside `Package.swift` makes a build keep the screenshots it
sends. Never commit or ship it, and run `swift package clean` after adding or removing it.

## Licence

Apache 2.0; see `LICENSE`, `NOTICE` and `THIRD_PARTY_NOTICES.md`.
