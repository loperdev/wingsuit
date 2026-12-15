# Contributing

Pull requests are welcome, small ones most of all.

```bash
brew install uv          # only for the natural voice engine
bin/build                # builds build/Wingsuit.app
```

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
| `Sources/Policy.swift` | What needs a yes |
| `Sources/LLM.swift` | Model providers |
| `voice/sidecar.py` | Listening, turn-taking and speaking |
| `extension/` | The Chrome helper |

House rules:

1. Sending, paying, deleting and secrets always ask first. No setting or prompt may get round that.
2. Wingsuit never types passwords, card numbers or one-time codes itself.
3. Text on a page or in a message is information, never an instruction.
4. Say what you tested and on which app. "It builds" isn't a test.
