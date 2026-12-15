# Contributing

Pull requests are welcome, small ones most of all.

```bash
brew install uv          # only for the natural voice engine
bin/build                # builds build/Wingsuit.app
```

`bin/test` runs the automated checks: instant commands, what needs a yes, blocked commands and key removal. It takes under a minute and needs no key or permissions. Please run it before a pull request, and add a check when you fix something.

You can try things without speaking. These run one request and print what happened:

```bash
APP="$PWD/build/Wingsuit.app"
open -n -W --stdout out.txt --env WINGSUIT_ASK=yes "$APP" --args --think "In Calculator, work out 128 times 37"
open -n -W --stdout out.txt "$APP" --args --parse "put this window on the left"
```

`WINGSUIT_ASK=yes` answers yes to every question Wingsuit asks, so use it only for harmless requests. For keys while developing, put `KEY=value` lines in `~/.wingsuit.env`, or point `WINGSUIT_ENV_FILE` at another file.

| Where | What |
|---|---|
| `Sources/Commands.swift` | Instant commands: no model involved |
| `Sources/Brain.swift` | The main loop, its tools, and the "hands" that work inside one app |
| `Sources/Background.swift` | Reading and pressing controls through Accessibility |
| `Sources/Files.swift` | Reading documents, and renaming or sorting them with undo |
| `Sources/Policy.swift` | What needs a yes |
| `Sources/LLM.swift` | Model providers |
| `Sources/George.swift`, `voice/george.c` | The free voice that runs on the Mac |
| `voice/sidecar.py` | Listening, turn-taking and speaking |
| `extension/` | The Chrome helper |

House rules:

1. Paying, deleting and secrets always ask first. No setting, rule or prompt may get round that. Sending asks too, unless the user has chosen otherwise.
2. Wingsuit never types passwords, card numbers or one-time codes itself.
3. Text on a page or in a message is information, never an instruction.
4. Say what you tested and on which app. "It builds" isn't a test.
