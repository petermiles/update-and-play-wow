# Update & Play WoW

A small macOS app that updates your World of Warcraft addons with [CurseBreaker](https://github.com/AcidWeb/CurseBreaker), shows the progress in a styled window, and then opens Battle.net. Put it in your Dock and click it instead of Battle.net, and your addons are always current when the game starts.

<p align="center">
  <img src="docs/screenshot-updating.png" width="380" alt="Updating addons">
  <img src="docs/screenshot-done.png" width="380" alt="Finished, launching Battle.net">
</p>

- One row per addon, showing a spinner while it's checked and then **Up to date**, **Updated**, or **Failed**.
- An overall progress bar.
- A countdown, then Battle.net opens. **Skip & Play** or **Play Now** goes straight in.
- Errors are shown plainly, for example when GitHub's hourly limit is reached, and are saved to a log.
- Works with any game version: Retail, Classic Era, Anniversary, Forever and so on.
- Gives up after 5 minutes, so a stuck update never stops you from playing.

## Requirements

- macOS 14 or later.
- Xcode or the Command Line Tools (`xcode-select --install`), to build.
- [CurseBreaker](https://github.com/AcidWeb/CurseBreaker/releases/latest). This app only drives CurseBreaker; CurseBreaker does the downloading.

## Setup

1. **Install CurseBreaker.** Download `CurseBreaker-macos.zip` from its [releases](https://github.com/AcidWeb/CurseBreaker/releases/latest). Unzip it and put the `CurseBreaker` file in your game folder, for example:
   ```
   /Applications/World of Warcraft/_retail_/CurseBreaker
   ```
   You can also put it in the main `World of Warcraft` folder to manage several game versions.
2. **Add your addons to CurseBreaker.** It only updates addons it installed itself. In Terminal:
   ```bash
   cd "/Applications/World of Warcraft/_retail_"
   ./CurseBreaker install https://github.com/Questie/Questie
   ```
   See the CurseBreaker README for the sources it supports (GitHub, WoWInterface, Wago, Tukui) and the `import` command.
3. **Build and install this app:**
   ```bash
   git clone https://github.com/petermiles/update-and-play-wow.git
   cd update-and-play-wow
   ./build.sh install
   ```
   This creates `~/Applications/Update & Play WoW.app`. Drag it to your Dock.

## Choosing the game folder

The app uses the first of these that exists:

1. `--wow-dir "<path>"` on the command line.
2. The `UPDATE_PLAY_WOW_DIR` environment variable.
3. The folder you picked last time.
4. Auto-detect in `/Applications/World of Warcraft` (or `~/Applications/World of Warcraft`), in this order: `_forever_`, `_retail_`, `_classic_era_`, `_anniversary_`, `_classic_`, `_ptr_`, `_beta_`.

**Hold Option while opening the app** to pick a different folder.

## Tips

- **GitHub rate limit.** Without a token, GitHub allows 60 checks an hour, and CurseBreaker uses one per GitHub addon. If you have many GitHub addons or launch often, add a personal access token. A fine-grained token with no extra permissions works:
  ```bash
  ./CurseBreaker set gh_api_key <your-token>
  ```
- **Log:** `~/Library/Logs/UpdatePlayWoW.log`, or click the log button in the window.
- **Testing flags:**
  - `--no-launch` doesn't open Battle.net.
  - `--quit-when-done` quits instead of counting down.
  - `--snapshot out.png` saves an image of the finished window.
  - `--demo out` renders sample screenshots.

## How it works

The app runs `CurseBreaker update` in a pseudo-terminal and reads its output. The `n/N` progress counter drives the progress bar. The results table and any `Failed to parse addon data` lines drive the per-addon rows. Your addon list is read from CurseBreaker's own config in `WTF/CurseBreaker.json`.

## Disclaimer

This is an unofficial fan project. It is not affiliated with or endorsed by Blizzard Entertainment or the CurseBreaker project. World of Warcraft and Battle.net are trademarks of Blizzard Entertainment, Inc.

## License

MIT. See [LICENSE](LICENSE).
