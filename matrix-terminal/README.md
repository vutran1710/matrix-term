# Matrix Terminal

A native macOS terminal where the text and the falling code are one world. Swift, Metal and
[libghostty-vt](https://lib.ghostty.org/) 1.1.0. Needs macOS 14 and Apple's Command Line Tools.

    scripts/build.sh                    # makes build/MatrixTerminal.app
    open build/MatrixTerminal.app
    swift test

## Agents

    @agent [--name NAME] command args...
    @agent --name scout claude "fix the tests"

Runs the command as usual and shows a small window with its state on every tab. Click it to go there.
Works in zsh and bash. Write the command plainly: with backticks around it, the shell would run it
first and hand `@agent` its output.

| State | Meaning |
|---|---|
| working | it printed something in the last second, or Claude Code is using a tool |
| thinking / quiet | silence from a known agent / from anything else |
| ready | Claude Code finished its turn |
| needs you | Claude Code asks for permission or an answer |
| finished / failed | it exited with 0 / with anything else |

Claude Code reports its states through hooks passed with `--settings` for that one run
(`Resources/shell/agent-hooks.json`). Your own Claude settings are not changed. If you pass your own
`--settings`, put `@agent` aside for that run: Claude Code takes only one.

## Measuring

`MATRIX_STATS=1 build/MatrixTerminal.app/Contents/MacOS/MatrixTerminal` prints key-to-screen time,
frames and GPU time. `scripts/build.sh Probe` builds a developer tool that drives the window from a script.
