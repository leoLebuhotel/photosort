<img src="images/icon.png" width="96" alt="">

# Photo Sort

A Mac app to clean up your Apple Photos library. You see your photos one at a time and use the arrow keys: left deletes, right keeps, down compresses.

[Version française](README.fr.md)

![Sorting photos](images/sort.jpg)

It can also:

- find duplicates, similar shots, blurry photos, old screenshots, handwritten notes and photos of slides
- go through similar photos one by one or in a grid, and choose which ones to keep, delete or compress
- compress big videos, remove the motion from Live Photos, or keep only the RAW or the JPEG when you have both
- trim videos: only the part you choose is written to the new file, with nothing hidden
- choose another key photo for a Live Photo, then keep its motion or only the picture (the new picture is smaller, about 3 megapixels instead of 12: the app says so before you confirm)
- remove the motion from many Live Photos at once: filter the grid by year, without faces, or by person
- sort by person, or by several people together, with faces recognized on your Mac
- sort by place, from a map where photos are grouped, or from a list of cities and countries
- show the megapixels, camera, lens and place above each photo, so you know what you're about to delete
- look over everything you kept in a grid, and change favorites, albums or decisions
- sort just one year, one album, one type of photo, or start with the biggest files

![Choosing between similar photos](images/similar.jpg)

Nothing is deleted while you sort. You review your choices at the end, macOS asks for confirmation, and deleted photos stay in Recently Deleted for 30 days. Everything happens on your Mac. Only maps are loaded from the internet: Apple Maps sees the area shown, not your photos. I'd still make a backup first.

## Install

[Download Photo Sort](https://github.com/leoLebuhotel/photosort/releases/latest), unzip it and drag the app to your Applications folder. You need macOS 14 or later.

The first time, macOS will refuse to open it, because the app isn't signed with an Apple developer account. Click Done, go to System Settings > Privacy & Security, scroll down and click Open Anyway. Then give it full access to your photos.

To try it with fake photos first:

```bash
open -n "/Applications/Photo Sort.app" --args --demo
```

### Build it yourself

You need a recent version of Apple's command line tools (`xcode-select --install`).

```bash
git clone https://github.com/leoLebuhotel/photosort.git
cd photosort
./build.sh --install
```

This runs the tests and puts the app in your Applications folder. macOS may ask for access to your photos again after each build.

## Keys

| Key | Action |
|---|---|
| ← | Delete |
| → | Keep |
| ↓ | Compress |
| ↑ or ⌘Z | Undo |
| R / J | For RAW + JPEG photos: keep only the RAW, or only the JPEG |
| Space | Zoom, or play a video |
| Drag the ends of the strip | Trim a video |
| F | Favorite |
| A | Add to an album |
| C | Compare with a similar photo |
| S | Go through the similar photos, one by one |
| G | Similar photos: switch between the grid and one by one |
| L | Live Photo: remove the motion and see how much it frees, or hold to watch it with sound |
| Hold the mouse button on a photo | Watch the Live Photo with sound |
| K | Live Photo: choose another key photo |
| I | Info |
| Esc | Back to the home page |

Letters can be changed in the settings.

## Code

Swift and SwiftUI, no dependencies. The app is in English and French, the code and comments are in English.

Photos in the screenshots: [Matthew Wiebe](https://unsplash.com/photos/U5rMrSI7Pn4) and [Philippe Wuyts](https://unsplash.com/photos/_h7aBovKia4), Unsplash.
