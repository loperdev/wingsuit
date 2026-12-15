<h1 align="center">Wingsuit: open-source voice control for your Mac</h1>

<p align="center"><b>Don't just fall. Fly.</b><br>
An AI agent that uses your Mac for you when you ask out loud.<br>
An open-source alternative to OpenAI Skydive that works with Claude, OpenAI, OpenRouter or a model on your own Mac.</p>

<p align="center"><img src="assets/wingsuit-voice-agent-for-mac.gif" width="288" alt="Wilco, the knitted Wingsuit mascot, jumps out of a plane, freefalls, opens a wingsuit and flies. A knitted wing sweeps across to show the name Wingsuit by Fyltre."></p>

<p align="center"><i>"Wilco, you're clear to skydive." "Wilco!" "Er, Wilco? You're in freefall." "Not for long."</i></p>

<p align="center">
  <img src="https://img.shields.io/badge/macOS-26%2B-black?logo=apple" alt="macOS 26 or later">
  <img src="https://img.shields.io/badge/Apple%20silicon-required-black" alt="Apple silicon">
  <a href="LICENSE"><img src="https://img.shields.io/badge/code-MIT-blue" alt="Code: MIT"></a>
  <a href="https://www.fyltre.ai"><img src="https://img.shields.io/badge/by-Fyltre-2f6f6b" alt="By Fyltre"></a>
</p>

<p align="center"><a href="#try-it">Try it</a> · <a href="#what-you-can-say">What you can say</a> · <a href="#wingsuit-freefall-and-openai-skydive-compared">Compare</a> · <a href="#use-any-ai-model">Models</a> · <a href="#safety">Safety</a> · <a href="PRIVACY.md">Privacy</a></p>

<p align="center"><img src="assets/make-a-presentation-by-voice.gif" width="720" alt="One sentence, 'Make a Keynote pitch for a dog walking business', becomes a seven-slide Keynote presentation in ten seconds."></p>

<p align="center"><img src="assets/tidy-mac-files-by-voice.gif" width="720" alt="Asked to tidy a messy folder, Wingsuit asks first, then sorts 16 files into folders in 6.6 seconds."></p>

<p align="center"><sub>Recorded on a real Mac at real speed. Requests were typed in for the recordings.</sub></p>

Say what you want done. Wilco, the one in the wingsuit, answers with its own name (it's pilot for "will do"), works in your real apps and your real browser, and asks before it sends, pays or deletes anything. There's no subscription and no waiting list, and **it works in the UK and Europe.**

## Try it

You need a Mac with Apple silicon, macOS 26 or later, and Apple's Command Line Tools (`xcode-select --install`). You don't need the full Xcode.

```bash
git clone https://github.com/loperdev/wingsuit && cd wingsuit
brew install uv        # optional: for the natural voice engine
bin/build
open build/Wingsuit.app
```

Wilco walks you through picking a model, a colour and the permissions. You can skip any of it, or all of it.

Then **hold ⌃⌥Space, talk, and let go.** Good first tries:

- "Open Safari" *(no key needed)*
- "Put this window on the left" *(no key needed)*
- "In Calculator, work out 128 times 37"
- "Make a Keynote pitch for a dog walking business"

**Esc twice stops everything.**

## What you can say

| | For example | Needs a model? |
|---|---|---|
| **Apps** | "Open Slack" · "Switch to Chrome" · "Quit Spotify" · "Minimise this and open Notes" | No |
| **Windows** | "Put this window on the left" · "Make it bigger" · "Centre this window" | No |
| **Tabs and media** | "Next tab" · "Scroll down" · "Open a new Google Sheet" · "Pause the music" | No |
| **Typing** | "Type hello" · "Copy that" · "Paste it" · "Select all" | No |
| **Presentations** | "Make a Keynote pitch for a dog walking business" | Yes |
| **Files** | "Tidy up the folder called Messy on my desktop" | Yes |
| **Jobs inside an app** | "In Calculator, work out 915 minus 78, then divide by 9" | Yes |
| **On the web** | "Find flights to Lisbon next Friday and tell me the cheapest" | Yes |
| **Writing** | "Draft an email to Sam saying I'm running late" (you press send) | Yes |
| **Questions** | "What's 15 percent of 80?" · "Summarise this page" | Yes |
| **Your own routines** | "Every weekday at 8, tell me what's on today" · "Watch how I do this" | Yes |

<p align="center"><img src="assets/instant-mac-voice-commands.gif" width="720" alt="A Mac window moves left, right, full size, smaller and away on command, instantly and with no AI model."></p>

### How it works

- **Quick things happen at once.** Everyday commands are recognised on the spot, with no AI model and no cost. Each move above took about a tenth of a second.
- **Longer jobs get a "Wilco".** Wingsuit reads the app's real buttons and fields through macOS Accessibility, plans several presses at a time, and checks what's on screen before it says it's done.
- **It works in the background where the app allows it,** so your pointer and front window stay yours.
- **It keeps quiet.** If you can see it happened, it doesn't tell you about it. Questions get a spoken answer. You can change this in Settings.
- **It works on web pages** through a small Chrome helper that only talks to Wingsuit on your Mac.
- **It remembers, if you let it:** your preferences, your routines, and tasks you've shown it how to do.

## Wingsuit, Freefall and OpenAI Skydive compared

| | **Wingsuit** | [Freefall](https://github.com/walidboulanouar/freefall) | [OpenAI Skydive](https://openai.com/index/meet-skydive/) |
|---|---|---|---|
| Open source | ✅ MIT | ✅ MIT | ❌ |
| What you pay | Your model usage | Your model usage | An eligible ChatGPT plan |
| UK, EU and Switzerland | ✅ | ✅ | Business Premium only, [not Pro](https://help.openai.com/articles/20001745) |
| AI models | Claude, OpenAI, OpenRouter, local | Claude, OpenAI, Gemini, OpenRouter, local | OpenAI's |
| Everyday commands with no model | ✅ | ✅ | Not mentioned |
| What it sends of your screen | App text, and a picture when it needs one | A stream of your screen, or of one app | A live video of your whole desktop |
| Your voice can stay on the Mac | ✅ the default | Depends on the keys you add | ❌ |
| Works while you use other apps | ✅ where the app allows | ✅ Background mode | Has its own cursor, but your mouse or typing can pause it |
| Before it sends or deletes something | Waits for your yes | Asks you first | Asks for review and pauses a few seconds |
| A companion on screen | ✅ Wilco, in ten colours, or none | ✅ | A bar at the top of the screen |
| Try it with no key | Everyday commands only | ✅ Demo mode | ❌ |
| Other AI tools can drive it (MCP) | ❌ not yet | ✅ | Not mentioned |
| Ready-made download | ❌ not yet | ❌ not yet | ✅ in the ChatGPT app |
| Needs | macOS 26, Apple silicon | macOS 14 | macOS 26 |

Taken from each project's own pages on 15 December 2026. All three are moving fast, so check before you rely on it. Spotted a mistake? Please open an issue.

## Use any AI model

<p align="center"><img src="assets/choose-your-ai-model.png" width="480" alt="Choosing between Claude, OpenAI, OpenRouter, Ollama, LM Studio or another service in Wingsuit's setup."></p>

Pick one in **Settings → Models** and paste a key. Keys go in your Mac's keychain.

| Provider | Key | Tested |
|---|---|---|
| **Claude** (default: Haiku 5.5) | Anthropic | Yes, the most |
| **OpenRouter** | One key, most models | Yes, with GPT-6.2 Sol and DeepSeek 4.1 Flash |
| **OpenAI** | OpenAI | Only through OpenRouter so far |
| **Ollama, LM Studio** | None, runs on your Mac | Not yet. Reports welcome. |
| **Anything with an OpenAI-style address** | Yours | Not yet |

Five jobs, run twice each on one Mac in December 2026. Middle time from request to finished:

| Job | Claude Haiku 5.5 | GPT-6.2 Sol | DeepSeek 4.1 Flash |
|---|---|---|---|
| 128 × 37 in Calculator | 2.2 s | 3.0 s | 2.0 s |
| A longer sum | 2.8 s | 3.4 s | 2.6 s |
| Look up a word in Dictionary | 9.0 s | 8.9 s | 8.5 s |
| Search in a test app | 5.4 s | 10.9 s | 17.8 s |
| Search, then open the second result | 7.4 s | 12.3 s | 14.9 s |

Every run put the right result on screen. DeepSeek kept going afterwards in the test app until it ran out of steps. It's a small test, so treat it as a feel for the speed rather than a benchmark.

**Voice:** with no extra key, Wingsuit uses your Mac's own speech recognition and voice. Add an [ElevenLabs](https://elevenlabs.io) key and `uv` for a more natural voice that you can interrupt.

## Safety

- **Always asks** before sending, paying, deleting or filling in a saved secret, with a pop-up you can click or answer out loud. A yes covers only the question it answered.
- **Asks once per app** before working in it.
- **Never types** passwords, card numbers or one-time codes itself.
- **Leaves password managers out** of any picture it takes.
- **Esc twice** stops everything.

It's still an AI pressing real buttons, and it will sometimes get things wrong. Jobs on web pages are the newest part and the least tested. Watch it at first, and don't start with anything you can't undo.

## What leaves your computer

There's no Wingsuit server, no account and no telemetry. What you ask, plus what's needed from the app it's working in (sometimes a picture of the window or screen), goes to the model you picked. Your voice goes to ElevenLabs only if you add that key. Reading your mail, notes and calendar overnight is **off** unless you turn it on. [The full list is here.](PRIVACY.md)

## Make it yours

<p align="center"><img src="assets/choose-a-companion.png" width="560" alt="Choosing a companion: Wilco in ten colours, or no character"></p>

Wilco comes in ten colours. If you'd rather have no character at all, choose that and Wingsuit lives in the menu bar.

## Questions

**Is there an open-source alternative to OpenAI Skydive?** Yes, Wingsuit is one, and so is [Freefall](https://github.com/walidboulanouar/freefall). Freefall streams your screen to a planning model, has a demo mode and lets other AI tools drive it. Wingsuit works through each app's real buttons, sends less of your screen, and stays quiet when you can see the result. The [table](#wingsuit-freefall-and-openai-skydive-compared) has the rest.

**Can I use it in the UK or Europe?** Yes. You bring your own key, so it works wherever your model provider does.

**Can I control my Mac by voice without sending anything to the cloud?** Everyday commands, yes: Apple's speech recognition works on your Mac and no model is used. For bigger jobs, choose Ollama or LM Studio. That route hasn't been tested yet, so please tell us how it goes.

**Does it need a key?** Not for quick commands. Anything that needs thinking needs a key or a model running on your Mac.

**Why does macOS ask for permissions again after I rebuild?** Without a developer certificate each build looks like a new app to macOS. If you have one, `bin/build` uses it automatically and the permissions stick.

**Is there an iPhone app?** It's in the works.

**Windows or Linux?** Not planned for now.

## Still to come

- A signed download, so you don't have to build it
- Demo and dry-run modes
- Control from other AI tools (MCP)
- Faster checking at the end of a job
- The iPhone app

## Who makes it

Wingsuit is made by [**Fyltre**](https://www.fyltre.ai), which brings your Gmail and Slack together with AI summaries and draft replies. If you like what Wilco does for your Mac, see what Fyltre does for your inbox.

Pull requests are welcome: see [CONTRIBUTING.md](CONTRIBUTING.md). Found a security problem? Please [report it privately](SECURITY.md).

The code is [MIT](LICENSE). Wilco and the names are Fyltre's. [Details and third-party notices](NOTICE.md).
