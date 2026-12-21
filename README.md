<div align="center">

<img src="images/icon.png" width="128" alt="">

# Photo Sort

**Your photo library has 14 pictures of the same sunset. You need one.**

[Lire en français](README.fr.md)

</div>

Photo Sort is a small Mac app that helps you tidy your Apple Photos library, one photo at a time.
Left to delete, right to keep, down to make it lighter. That's it, that's the app.

![The home screen](images/home.png)

## What it does

- **Sort fast.** Use the arrow keys, drag the photo, or swipe with two fingers. Changed your mind? Up arrow.
- **Suggests what to let go.** Duplicates, near-identical shots, blurry photos, old screenshots. After a while it
  also learns what *you* usually delete.
- **Frees space without deleting.** Shrink huge videos, turn Live Photos into stills, keep only one file of a RAW + JPEG pair.
- **Starts where you want.** Everything, one year, one album, the heaviest videos first, or what you shot on this day years ago.

![Sorting a photo](images/sort.png)

## Will it eat my photos?

It tries very hard not to:

- Nothing changes in Photos until you confirm, and macOS asks you too.
- Deleted photos stay 30 days in Recently Deleted.
- Before deleting a duplicate, it checks that the copy you keep is still there.
- Compressed files are checked against the original before replacing it. If something would be lost in silence, it refuses.
- Everything runs on your Mac. No account, no server, no tracking.

Still, it's a personal project: have a backup before a big clean-up.

## Try it

You need macOS 14 or newer and Apple's command line tools (`xcode-select --install`, a recent version). No Xcode, no dependencies.

```bash
git clone https://github.com/leoLebuhotel/photosort.git
cd photosort
./construire.sh --rapide
```

Just curious? This opens the app with made-up photos, without touching your library:

```bash
open -n "build/Photo Sort/Photo Sort.app" --args --demo
```

Happy with it? `./construire.sh --installer` builds it, runs the tests and copies it to Applications.
After each rebuild, macOS may ask again for access to your photos: the app isn't signed with an Apple developer account.

## Keys

| Key | |
|---|---|
| ← | Delete |
| → | Keep |
| ↓ | Compress |
| ↑ or ⌘Z | Undo |
| Space | Zoom, or play a video |
| F · A · C · I | Favorite · Add to album · Compare · Details |
| Esc | Back to Home |

## Under the hood

SwiftUI, PhotoKit, Apple's Vision for the suggestions, and SQLite for your choices. The app speaks English and French.
The code speaks French, because that's what its author thinks in.

`./tests/lancer.sh` checks the rules that protect your photos, on invented pictures only.
