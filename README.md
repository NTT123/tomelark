# Tomelark

[![Tests](https://github.com/NTT123/tomelark/actions/workflows/tests.yml/badge.svg)](https://github.com/NTT123/tomelark/actions/workflows/tests.yml)

An iPhone app that reads novels aloud with its own text-to-speech voice, on the phone itself.

<img src="docs/screenshots.png" width="480" alt="The library, and a chapter in which the sentences being read are marked">

**[Listen to the voice](https://github.com/NTT123/tomelark/raw/main/docs/sample.mp3)** (40 seconds)

- **Made for listening.** It reads on with the phone locked, goes to the next chapter by itself, marks what it is reading
  and remembers your place.
- **A voice of its own.** A small neural network speaks on the iPhone's Neural Engine: no connection, no account, no key.
  You can [train one yourself](training/README.md), from half an hour of recordings, or in another language.
- **Thousands of free novels and stories** from [Project Gutenberg](https://www.gutenberg.org) and the
  [SCP Foundation](https://scp-wiki.wikidot.com), and your own from a folder on the web.

The app is written in Swift and SwiftUI and needs no other packages. It has no sleep timer yet, and it doesn't open EPUB or
PDF files.

## Try it on a Mac

You don't need a phone for this, only a Mac with an Apple chip, macOS 15 or later, and Xcode 16.4 or later:

```bash
git clone https://github.com/NTT123/tomelark.git
cd tomelark
curl -LO https://github.com/NTT123/tomelark/releases/latest/download/voice.zip
unzip -o voice.zip
swift run
```

`voice.zip` (59 MB) is the app's voice, an English one. `unzip` puts it into `App/Voice/Model`, and examples for the tests
into `Tests/Fixtures/voice`; git ignores both. Without it, the system's own voices read.

If the build can't find a macro, such as `SwiftUIMacros.StateMacro`, your Mac uses Apple's command line tools instead of
Xcode. This changes it: `sudo xcode-select -s /Applications/Xcode.app`

## Install it on your iPhone

You also need an iPhone with iOS 18 or later, a cable and an Apple Account (Apple ID). A free one will do.

1. Get the code and the voice as above, but instead of `swift run`, open `Tomelark.xcodeproj` in Xcode.
2. Connect the iPhone, unlock it and tap **Trust**. Choose it at the top of the Xcode window. If Xcode offers to pair it or
   to download something for it, accept.
3. On the iPhone, turn on **Settings > Privacy & Security > Developer Mode**, at the very bottom. It only appears after step
   2. The iPhone restarts and asks once more: tap **Enable**.
4. In Xcode, add your account under **Xcode > Settings > Accounts**.
5. Click the blue **Tomelark** icon at the top left, then **Signing & Capabilities**, and choose your name as **Team**. Leave
   the bundle identifier as it is: it contains the ID of your team, so nobody else has the same.
6. Press **Run** (▶). The first time this takes a few minutes.
7. The iPhone refuses to open the app the first time. Go to **Settings > General > VPN & Device Management** on the iPhone,
   tap your account and choose **Trust**. Then open Tomelark there.

With a free account the app stops opening after 7 days. Press Run again; your bookmarks and places stay.

After an installation, iOS needs a few minutes to prepare the app's voice. Until then it is slower, but it already speaks.

This version was tested on a Mac, and an earlier one on an iPhone 16e. If something is wrong on your iPhone, please
[open an issue](https://github.com/NTT123/tomelark/issues).

**To update,** run `git pull --autostash`, get `voice.zip` once more as above, and press Run.

## Add your own novels

The app also shows the novels in a folder on the web: [`novels/`](novels) of this project, or another one whose address you
enter under **Settings > Novels from**. A public GitHub repository will do: enter the address of its page, such as
`github.com/you/my-novels`. The folder has a file `index.json`:

```json
[
  {
    "folder": "my-novel",
    "title": "My Novel",
    "language": "en-US",
    "chapters": ["Chapter 1: The Beginning", "Chapter 2: The End"]
  }
]
```

`author`, `summary`, `genres`, `complete` and `cover` (a picture in the folder of the novel) are optional.

The chapters are the files `my-novel/01.md`, `my-novel/02.md` and so on. They are Markdown: the title after a `#`, then the
paragraphs, with an empty line between them. *Italics* are shown. Links, lists and smaller headings are read like the rest
of the text, and pictures are left out.

The language is a code such as `en-US` or `fr`. It decides who reads: the app's voice if it speaks that language, otherwise
the best voice that the iPhone has for it. You can get better ones on the iPhone under **Settings > Accessibility > Read &
Speak > Voices**, or **Spoken Content** before iOS 26. It has none for some languages, such as Latin; then its usual voice
does what it can.

To try your novels before you upload them, enter the path of the folder in the app on the Mac, such as `~/my-novels`. Mind
upper and lower case in the names of files: the Mac doesn't, but GitHub does.

The app looks for changes once an hour. To see one at once, pull down on the page **Discover**, or press ⌘R there on the Mac.
GitHub itself can take five minutes to show it.

## Development

[docs/architecture.md](docs/architecture.md) shows on one page how the parts work together, and where to change what. A good
place to start reading is `listen` in `App/Playback/Player.swift`: it is what a tap on **Listen** does.

```bash
swift run                              # opens the app in a window on the Mac
swift test                             # less than a minute; to do it in Xcode, open Package.swift
LIVE=1 swift test --filter LiveTests   # with the real websites
swift format -i -r App Tests           # before a pull request

# The little that is only for the iPhone, such as calls and headphones, is only compiled by this:
xcodebuild -scheme Tomelark -destination generic/platform=iOS CODE_SIGNING_ALLOWED=NO -quiet build
```

**To make the app your own,** change

- its name and its ID in `Config.xcconfig`, which also says how to keep your team out of git,
- its picture, `App/Assets.xcassets/AppIcon.appiconset/icon.png`,
- its colour, `jade` in `App/Views/Theme.swift` and `AccentColor` in `App/Assets.xcassets`,
- where it loads its novels from, `defaultAddress` in `App/Novels/NovelLoader.swift`,
- your address for Project Gutenberg, `contact` in the same file: it wants to know how to reach the makers of an app.

**To add a website,** write a type like the one in `Tests/SmallSite.swift` and add it to `websites` in
`App/Novels/Website.swift`. Please choose one whose texts may be shared.

**To find out what happened on a phone,** read the log of playback events that the app keeps there.
`App/Support/EventLog.swift` says how to copy it to the Mac.

Problems, questions or ideas? [Open an issue](https://github.com/NTT123/tomelark/issues).

## Where the texts and the voice come from

- Project Gutenberg's books are in the public domain in the USA. Elsewhere, check the laws of your country. Project Gutenberg
  is a registered trademark. It plans to end the feed in which the app finds the books in 2027; then the app needs an update.
- The stories of the SCP Foundation belong to their authors, who share them under
  [CC BY-SA 3.0](https://creativecommons.org/licenses/by-sa/3.0/). The app names the authors of every story and links to the
  original. The search uses the [SCP Data API](https://scp-data.tedivm.com).
- This project is not affiliated with any of them. Their websites are for people, not for robots, so the app only loads the
  pages you open, and once a day a list of all SCP stories if you search there.
- The voice in the releases learned from [LibriTTS-R](https://www.openslr.org/141/) (Koizumi et al. 2023, CC BY 4.0),
  English audiobooks read by volunteers. It looks up how words are spoken in
  [CMUdict](https://github.com/cmusphinx/cmudict) (© Carnegie Mellon University). Its last step, from the spectrogram to
  sound, is [Vocos](https://github.com/gemelo-ai/vocos) (Siuzdak 2023, MIT).
- *The Last Ferry to Lower Hask*, the short novel in this project, was written for it by an AI, Claude.

## Licence

The code, the novel and the voice in the releases are under the [MIT licence](LICENSE). If you pass on the voice, or one
that you made from it, keep its `CREDITS.txt`: the recordings, Vocos and CMUdict ask for that.
