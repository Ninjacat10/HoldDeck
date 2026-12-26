# HoldDeck

Hold a key and your Mac's trackpad becomes a DJ deck for whatever is playing, in any app or browser. Let go and it is a trackpad again. A sibling of [HoldPad](https://github.com/Ninjacat10/HoldPad).

![The deck, mid-scratch](docs/deck-scratch.png)

While you hold right ⌥ (or after tapping it twice; tap once more to leave):

- **The record.** Rest a finger to stop the music, circle to scratch, flick back for a backspin.
- **Loops, along the bottom.** Hold to repeat the last beat, or ½, ¼ or ⅛ of it. Slide to change length.
- **Filter, left edge.** Down leaves the bass, up leaves the treble. Tap twice to reset.
- **Volume, right edge.**
- **Buttons, along the top.** Back, Play and Next act when you lift. Echo, Brake and Reverse work while held.

![The minimized deck](docs/deck-mini.png)

Prefer less on screen? **Minimize Deck** in the menu shows this strip instead; the trackpad works the same.

Use both hands: filter with one, scratch with the other. Touching the record, a loop, Brake or Reverse pauses the real player; turning the record moves it, and letting go plays on from there. Releasing the key resets every effect.

## Download

For Apple silicon and Intel Macs with macOS 14.4 or later.

1. Download the `HoldDeck` zip from the [latest release](https://github.com/Ninjacat10/HoldDeck/releases/latest) and unzip it.
2. Drag **HoldDeck** into your **Applications** folder.
3. Open it once. macOS will say it cannot check the app. Click **Done**, not Move to Trash.
4. Open **System Settings > Privacy & Security**, scroll down to **Security**, and click **Open Anyway** next to HoldDeck.
5. In HoldDeck's window, click **Allow Effects**, then **Allow**.

Play something, hold right ⌥ and circle a finger in the middle of the trackpad.

**Why does macOS block it?** Notarizing an app takes a paid Apple developer account, and HoldDeck does not have one, so Apple has not checked this download. Only continue if you trust it. The code is all here to read, and you can build it yourself instead.

## Build

macOS 14.4 or later and Apple's Command Line Tools.

```bash
./scripts/build-app.sh
```

Move `dist/HoldDeck.app` to Applications, open it and choose **Allow Effects**. The build is signed ad hoc, so macOS asks again after each rebuild.

## Good to know

- Effects need the **System Audio Recording** permission. Sound is processed in memory (the last 20 seconds) and never saved or sent. HoldDeck has no network code.
- Audio connects when the deck comes on and lets go 45 seconds after you last used it. **Keep Audio Connected** in the menu avoids the small gap at the start. macOS shows its recording dot while connected.
- Pushing the record forward past what you have heard moves the song but is silent: that part has not been played yet.
- Live streams, and players that do not take part in macOS's playback controls, cannot be moved. The effects still work on their sound.
- Loop lengths come from a live tempo estimate, which needs about 5 seconds of music. Until then it assumes 120 BPM.
- Three- and four-finger swipes still belong to macOS.
- Touches come from the private `MultitouchSupport` framework and playback control from `MediaRemote`. A macOS update could break either, and the App Store does not allow them.

## Development

```bash
swift run -c release HoldDeckChecks
```

`HoldDeck --render <folder>` redraws the pictures. `HoldDeck --selftest <sound> <report>` runs a sound file through the real audio path. `HoldDeck --rehearse <folder>` plays the whole deck with pretend fingers on whatever media is current.

## License

[MIT](LICENSE)
