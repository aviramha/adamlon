# Adamlon

Hear the words on your Mac's screen, in Hebrew and English. Tap **Shift** twice, draw a box around some text, and
Adamlon reads it aloud. Everything runs on the Mac: the picture and its words are never sent anywhere or saved.

- Reads Hebrew with or without nikud, English, and both mixed. Numbers and dates are spoken as words.
- The box need not be exact: words it cuts are completed, and bits of other words are left out.
- Shows the words in large letters with nikud, and marks each word and syllable as it is heard, to learn reading along.
- Closes by itself after the last word. Until then, click a sentence to hear it, pause, start again, or change the speed.
- 15 voices, and a shortcut of your choice, in **Settings** (the speech bubble in the menu bar).

## Install

Needs macOS 14 or later, on Apple silicon or Intel, with about 1.5 GB of free memory while it reads.

1. Run `./build.sh` and move `build/Adamlon.app` to **Applications**.
2. Open it and follow the two steps: download the voice and the vowel points (816 MB, once), and allow it to read the screen.

## Build

Needs Xcode, `cmake` (`brew install cmake`) and [Rust](https://rustup.rs). The first build also fetches and compiles
the libraries into `Vendor/`, which adds the Rust targets for both kinds of Mac.

```sh
./build.sh     # build/Adamlon.app
swift test
```

Without a certificate the app is signed for this Mac only. On another Mac, open it once, then allow it under
**System Settings > Privacy & Security**. To share it widely, build with `SIGN="Developer ID Application: …"` and
notarize it.

To check the parts without the interface:

```sh
K=build/Adamlon.app/Contents/MacOS/Adamlon
$K --read picture.png
$K --speak "שלום ילדים" out.wav noa
```

## How it works

| Step | With |
|---|---|
| Find the text | Tesseract for Hebrew, which Apple's reader does not know, and Apple's Vision for the rest |
| Numbers to words | heb-tts-normalizer |
| Letters to sounds | KolAI-Nikud for Hebrew, polyg2p for English |
| Nikud | DictaBERT-large-char-menaked. Where it and the voice read a word differently, the less sure one gives in |
| Sounds to speech | BlueV3, a 44.1 kHz voice model, on ONNX Runtime |
| Marking what is heard | The voice model's own attention to the text, which tells the time of each sound |

`Sources/AdamlonCore` has these steps, `Sources/Adamlon` the app, `Sources/CNative` and `Native` the bridges to C++ and
Rust.

## Licence

The code is under the [MIT License](LICENSE). The models and libraries it uses have licences of their own, listed in
[CREDITS.md](CREDITS.md); note the use restrictions on the vocoder.
