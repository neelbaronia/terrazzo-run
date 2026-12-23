# Terrazzo Run

A marble-rolling time-trial game for Apple silicon Macs. Native Swift and Metal with live ray tracing. No engine, no Electron, no network, no asset files: geometry, textures, clouds and sound are all generated in code.

![Clockwork, a level of turntables and sweeping arms](docs/clockwork.jpg)
![Helix, a spiral ramp at dusk](docs/helix.jpg)

## Install

Needs an Apple silicon Mac on macOS 14 or later, and Xcode or its command line tools.

    ./build.sh --install

That builds the app and puts it in Applications, so it opens from Spotlight, Launchpad or the Dock like any other. Plain `./build.sh` leaves the app in this folder.

## Play

| Control | Action |
|---|---|
| W A S D | roll |
| Mouse or arrow keys | look |
| Space | jump |
| E or click | use the power you are carrying |
| R / Shift+R | back to checkpoint / restart level |
| Esc | pause |
| F3 | frame rate and memory |

Game controllers work too: sticks, A to jump, X or right trigger to use.

- `Sources/Levels.swift`: the 12 levels. Each is a few lines of `plat`, `ramp`, `slide`, `prism` and so on, plus a waypoint list for the test bot.
- `Sources/Physics.swift`: rolling, friction and bounce, 240 steps a second.
- `Sources/Shaders.metal`: textures, clouds, ray tracing, denoising, upscaling. Compiled when the game launches.

Tests, passed to `Terrazzo Run.app/Contents/MacOS/TerrazzoRun`: `--selftest` has a bot play every level and fails if any can't be finished; `--keytest` sends key events through the window; `--shot 7 4 out.png` saves a frame of level 7 after 4 seconds.

## License

[MIT](LICENSE)
