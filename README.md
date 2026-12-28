<p align="center"><img src="docs/icon.png" width="128" alt=""></p>
<h1 align="center">Matrix Terminal</h1>
<p align="center"><b>A real macOS terminal where your text and the falling code are one world.</b></p>
<p align="center">
  <a href="https://github.com/vutran1710/matrix-term/actions/workflows/ci.yml"><img src="https://github.com/vutran1710/matrix-term/actions/workflows/ci.yml/badge.svg" alt="CI"></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-2ea043" alt="MIT licence"></a>
  <img src="https://img.shields.io/badge/macOS-14%2B-2ea043" alt="macOS 14 or later">
</p>

<p align="center">Turn the sound on.</p>

https://github.com/user-attachments/assets/e5057375-60b0-494b-ad1d-5e586cdc3d20

The rain is not a background. It falls through the same grid, in the same font, as your text. A passing drop
lights up the letters it touches, every key you press sends a streak down its column, a click sends a ripple through the rain, and output decodes itself
out of the code. Underneath is a proper terminal, built to be used all day.

- **Dive between tabs.** The cursor opens into a glowing doorway and the camera flies through it.
- **Feel it when something fails.** A command that exits with an error shakes the screen red, with a sound to match.
- **Agents with a face.** A robot shows what each agent is doing, on every tab. Click it to dive into its tab.
- **Search that focuses you.** Everything but the match steps back.
- **Fast where it counts.** On an M2: about 17 ms from key to screen, `cat` of 100 MB in about 0.6 s, motion at
  60 fps, and nothing drawn when nothing moves.

## Install

Download the zip from the [latest release](https://github.com/vutran1710/matrix-term/releases/latest), unzip it and
move the app to Applications. It runs on Apple silicon and Intel, on macOS 14 or later.

The app is not notarized by Apple, so macOS blocks the first start. To allow it, open System Settings, Privacy &
Security, and choose **Open Anyway**.

### Updates

Once a day the app asks GitHub for the latest version. If there is a newer one, an **Update** button appears in the title
bar; one click installs it and restarts. The app only accepts updates signed with this project's key. The daily check can
be turned off in the settings, and **Check for Updates…** in the app menu asks at any time. Versions before 0.1.6 have to
be replaced by hand once. A copy you build yourself does not check on its own.

### Build it yourself

You need Apple's Command Line Tools (`xcode-select --install`); Xcode is not required.

```sh
git clone https://github.com/vutran1710/matrix-term.git
cd matrix-term/matrix-terminal
scripts/build.sh
open build/MatrixTerminal.app
```

## Keys

| | |
|---|---|
| <kbd>⌘T</kbd> / <kbd>⌘W</kbd> | New tab / close pane or tab |
| <kbd>⌘⇧[</kbd> <kbd>⌘⇧]</kbd>, <kbd>⌘1</kbd>–<kbd>⌘9</kbd> | Switch tabs |
| <kbd>⌘D</kbd> / <kbd>⌘⇧D</kbd> | Split / split down |
| <kbd>⌘⌥←</kbd> <kbd>⌘⌥→</kbd> | Move between panes |
| <kbd>⌘F</kbd>, <kbd>⌘G</kbd> | Find, find next |
| <kbd>⌘K</kbd> | Clear; the old text falls away |
| <kbd>⌘,</kbd> | Settings |
| <kbd>⌘</kbd>-click | Open a link |

The left Option key acts as Alt. The right one types symbols as usual.

## Agents

```sh
@agent [--name NAME] command args...
@agent --name scout claude "fix the tests"
```

This runs the command as usual and shows its robot on every tab. It works in zsh and bash, with any command.
Write the command plainly: with backticks around it, the shell would run it first and hand `@agent` its output.

| State | Meaning |
|---|---|
| working | It printed something in the last second, or Claude Code is using a tool |
| thinking / quiet | Silence from a known agent / from anything else |
| ready | Claude Code finished its turn |
| needs you | Claude Code asks for permission or an answer |
| finished / failed | It exited with 0 / with anything else |

Claude Code reports its states through [hooks](matrix-terminal/Resources/shell/agent-hooks.json) passed for that
one run. Your own Claude settings are never changed. Passing your own `--settings` as well is untested.

## Look

Settings (<kbd>⌘,</kbd>) has the font, any monospaced one you have installed, how dense the rain is, and the main
colour, from lime through green and blue to violet. Reds and ambers stay, because they carry meaning. Changes show at once.
What a font lacks, such as the rain's katakana, comes from the built-in one.

The Effects menu has four presets: **Daily**, **Cinematic** (the default), **Overload** and **Still**. Program
colours are tinted into the green world, with reds and ambers kept because they carry meaning; **Original Colours**
turns that off. Reduce Motion switches to Still, and Low Power Mode calms the stronger presets.

The app opens on an empty window: rain starts to fall together with a short theme, and the name forms in it as solid
letters that fall apart again, at once if you press a key. After that you hear the code fall, harder when a program
prints a lot, text arriving and the dive between tabs. The rain is heard only while you use the window, and falls silent
after two quiet minutes. **Opening Sound**, **Background Sound** and **Glitch Sound** in the Effects menu turn each off.
The theme and the glitch are made in code, the rest from recordings in the public domain.

## How it works

Swift and Metal on [libghostty-vt](https://lib.ghostty.org/), which does the terminal emulation. One Metal scene
draws every tab, pane and robot. Each cell remembers what it showed before and when it changed, and the shader works
out the rest from the time, so nothing is drawn while nothing moves. Everything that decides something is plain
Swift in `Sources/MatrixCore`, with tests; `Sources/MatrixUI` holds the window and the drawing.

## Development

```sh
swift test                                                            # in matrix-terminal/
MATRIX_STATS=1 build/MatrixTerminal.app/Contents/MacOS/MatrixTerminal   # key-to-screen time, frames, GPU
swift scripts/icon.swift                                              # redraws the icon
```

Pull requests are checked, tested and built. Pushing a version tag such as `v0.2.0` publishes a release, signed with the
repository's secret `UPDATE_KEY`; a suffix,
as in `v0.2.0-beta.1`, makes it a pre-release.

## Licence

[MIT](LICENSE). The app bundles [UDEV Gothic](https://github.com/yuru7/udev-gothic) (SIL Open Font License) and
libghostty-vt (MIT); their licences are in [`matrix-terminal/Resources`](matrix-terminal/Resources). The recorded sounds
are [CC0](matrix-terminal/Resources/Sounds/SOURCES.txt).
Not affiliated with any film or studio.
