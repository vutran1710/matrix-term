# Matrix Terminal

A native macOS terminal where the text and the falling code are one world. It must be a terminal someone can use all day first, and a spectacle second.

`reference/lab.html` is the approved design: a working browser prototype with a simulated shell. Open it, press every Play button, and match it. When this file and the lab disagree on how something looks or moves, the lab wins. `reference/shaders/` holds its GLSL and `reference/presets.json` its tuned values.

## Decisions already made

- **Not a fork.** A new app in Swift (AppKit) and Metal on **libghostty-vt**, which is MIT licensed and has had a stable C ABI since 1.0. It provides emulation, not PTY, fonts or drawing. Those are ours. If this proves unworkable, the fallback is forking Ghostty; ask first.
- **One scene per window.** One Metal view draws every tab, pane and agent window. Tab zoom and shared rain depend on this, so never give each pane its own layer, and don't use native window tabs.
- **One grid, one font.** Rain and text use the same font, size and cells, aligned on both axes, also while scrolling. The lab uses HackGen (SIL OFL). Rain glyphs are its half-width katakana (U+FF71 to U+FF9D), digits and a few symbols, mirrored horizontally. Bundle the font with its licence. **Settle the font first:** the HackGen file used in the lab has none of the accented Vietnamese letters. Check the current HackGen release and UDEV Gothic (JetBrains Mono plus Japanese in one file) for half-width katakana and full Vietnamese at one fixed width. If neither has both, render text in a font that covers Vietnamese and only the katakana from the other, matched in size and weight, and show the options side by side.
- **Input always wins.** A keystroke is on screen in the next frame. No effect may delay, block or reorder input or output.

Look these up before coding, because APIs move: https://lib.ghostty.org/ (docs, XCFramework, stability), https://github.com/ghostty-org/ghostling (a minimal terminal in C on this library), and the Swift XCFramework example in the Ghostty repository. Pin exact versions. Prefer upstream's XCFramework over third-party wrappers.

## Architecture

    PTY (forkpty, login shell) -> parser thread -> libghostty-vt terminal
      -> render state (use its dirty rows) -> diff into the cell buffer -> Metal

**Threading:** treat each terminal handle as owned by one serial queue. Copy a snapshot to the render thread; never let the renderer wait on the parser.

**Cell buffer:** the heart of the design. For each cell: glyph, colour, previous glyph, previous colour, start time, duration, mode, heat. A change moves current to previous and stamps a start time; the fragment shader works out everything else from the time. In the lab this is the `D` array, `put()`, `shift()` and `compose()`.

| Mode | Use | Behaviour |
|---|---|---|
| 0 | typing | new glyph at once, with an afterglow |
| 1 | output | scrambles through code glyphs, then settles |
| 2 | rain wipe | a falling front passes, then the new glyph shows |
| 3 | after clear | like 1, but the old glyph is not shown |

**Passes:** (1) `glow-per-cell`: random glow at half-character resolution; keep it per cell, the per-pixel version was far too slow. (2) `scene`: text, rain, cursor, zones, agent windows, tab zoom. (3) `bloom`: quarter-resolution blur.

**Heavy output:** above about 12 new lines in a frame, skip decode and smooth scroll and just draw.

**Rest:** draw only when something moves. Rain alone runs at 30 fps. Hidden or occluded windows draw nothing. Honour Reduce Motion with the `Still` preset, and drop to a calmer preset in Low Power Mode.

## What the browser prototype never had to face

- **Program colours.** Claude Code and others send truecolour. Default to a tint that maps colours into the green palette by luminance but keeps reds recognisably red and yellows distinct, plus a setting for original colours. Cell backgrounds, inverse, bold, dim, italic, underline and strikethrough must all work. Rain never draws over a cell with a background colour.
- **Full-screen apps** (alternate screen: vim, less, htop). Decode effects off, rain at a low level by default.
- **Redraw-heavy UIs.** Claude Code repaints the same rows constantly. Only cells that really changed may animate, and a cell changing repeatedly within about 150 ms must not scramble. Test this early: it is the likeliest thing to look wrong.
- **Unicode.** Wide characters, emoji (needs a colour atlas), combining marks, CoreText font fallback.
- **Vietnamese and other input methods.** Implement `NSTextInputClient` with marked text. Test Telex and VNI. Test with real Vietnamese text in every style.
- **Basics:** selection, copy and paste (bracketed), scrollback, resize with reflow, mouse reporting, links, Cmd+C/V/T/W/D/K/F, key encoding through the library's encoder.

## Behaviour to match

- **Tabs.** Next tab zooms in: the cursor opens into a glowing rectangle and the camera dives through it. Previous tab is the exact reverse, shrinking into that tab's cursor. Opening zooms in, closing zooms out.
- **Typing.** Each key sends a streak down its column and a ripple through the grid. The cursor is the ever-changing head of a standing stream.
- **Rain and text share light.** A passing drop brightens letters; it never covers them. Rain dims between words.
- **Random glow** spreads up and down its own column only, never sideways.
- **Zones.** Random blocks of cells with strongly flaring glyphs inside a thin, dim border that blinks 4 to 5 times a second. Padding: 2 columns and 1 row, so the border runs between lines of text.
- **Error** (non-zero exit): short red glitch in whole-cell steps.

## Agent mode

    @agent [--name NAME] command args...

Runs the command as usual and shows a small window (22 x 11 cells) at the top right on every tab: a flat 2D robot face drawn with the rain's own glyphs, kept lit and glowing. No rotation, no 3D. Clicking it zooms into that agent's tab. Up to three stack; extras fold to a label.

| State | Source for any command | Face |
|---|---|---|
| working | output in the last 0.9 s | eyes ahead, mouth and antenna flicker |
| thinking | silence | eyes glance left and right |
| needs you | Claude Code hook | big eyes, blinking antenna, pulsing frame |
| finished | exit 0 | `^ ^` eyes |
| failed | other exit | red, X eyes |

- Provide `@agent` through shell integration (zsh first, then bash and fish) that tells the app about start, name and exit status with a private escape sequence. Verify that the name is legal in each shell.
- Backticks around the command would make the shell run it first and pass on its output. Document the plain form, and show a helpful message if the command is missing.
- For Claude Code, use its hooks for exact states. Read the current hooks documentation. Supply hooks for that run only; **never edit the user's own Claude settings.**
- Silence is not proof of thinking for ordinary commands. Label it "quiet" for anything that is not a known agent.

## Milestones

Stop after each one, say how to run it, report the measurements, and wait for approval.

1. **A real terminal, plain.** One window, login shell, correct colours, input, resize, scrollback, selection, copy and paste, Vietnamese input. Claude Code, vim, htop and less all work. No effects yet.
2. **The world.** Cell buffer, rain, lit text, decode, cursor, key drops, bloom, glow, zones, presets. Claude Code must stay comfortable to read for an hour.
3. **Tabs and panes** with zoom, splits and clear.
4. **Agent mode** with Claude Code hooks.
5. **Finish:** settings window, icon, signing, crash safety.

Measure on the real machine and report, don't assume: key-to-screen latency compared with Terminal.app; `cat` of a 100 MB file compared with Ghostty if installed; GPU and energy use with rain on, idle and hidden. Target 60 fps or the display's rate during transitions. Offer to cut an effect before missing the latency goal.

## Working rules

- Ask before installing anything system-wide or changing files outside this folder.
- Write tests for the cell diff, scroll shift and colour tint. Run a terminal conformance check such as vttest in milestone 1.
- Names, quotes and logos from the film stay out of the app; the look is our own.
