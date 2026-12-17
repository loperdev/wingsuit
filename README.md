<p align="center"><img src="assets/wingsuit-icon.png" width="112" alt="The Wingsuit app icon: a black pointer with green wings, on green"></p>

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

<p align="center"><a href="https://github.com/loperdev/wingsuit/releases/latest/download/Wingsuit.dmg"><img src="https://img.shields.io/badge/Download-Wingsuit%20for%20Mac-2f6f6b?style=for-the-badge&logo=apple" alt="Download Wingsuit for Mac"></a></p>

<p align="center"><a href="#try-it">Try it</a> · <a href="#what-you-can-say">What you can say</a> · <a href="#wingsuit-and-openai-skydive-compared">Compare</a> · <a href="#use-any-ai-model">Models</a> · <a href="#safety">Safety</a> · <a href="PRIVACY.md">Privacy</a></p>

<p align="center"><img src="assets/calendar-email-and-flights-by-voice.gif" width="760" alt="From one sentence, Wingsuit moves a meeting in Google Calendar, writes an email about it in Gmail and finds the cheapest direct flight on Google Flights, in 26 seconds."></p>

<p align="center"><img src="assets/sort-invoices-by-voice.gif" width="760" alt="Asked to sort an invoices folder, Wingsuit reads twelve scanned invoices, asks first, then renames each by company and amount and moves the overdue ones into their own folder, in ten seconds."></p>

<p align="center"><img src="assets/make-a-presentation-by-voice.gif" width="760" alt="One sentence, 'Make me a pitch for a dog walking business called Pawsome Walks, and present it', becomes a colourful seven-slide Keynote presentation, playing full screen in eight seconds."></p>

<p align="center"><img src="assets/play-chess-by-voice.gif" width="760" alt="Asked to play the Queen's Gambit in Chess, Wilco flies onto the board and presses the squares to play d4 and then c4."></p>

<p align="center"><sub>Real Mac, real speed. The requests were typed in for filming, the meetings and invoices are made up, and the captions, labels and timer were added afterwards.</sub></p>

Say what you want done. Wilco, the one in the wingsuit, answers with its own name (it's pilot for "will do"), works in your real apps and your real browser, and asks before it sends, pays or deletes anything. There's no subscription and no waiting list, and **it works in the UK and Europe.**

## Try it

You need a Mac with Apple silicon and macOS 26 or later.

**[Download Wingsuit](https://github.com/loperdev/wingsuit/releases/latest/download/Wingsuit.dmg)**, open it, and drag Wingsuit into Applications. It's signed and checked by Apple, so it opens normally.

<details>
<summary><b>Or build it yourself</b></summary>

You need Apple's Command Line Tools (`xcode-select --install`), not the full Xcode.

```bash
git clone https://github.com/loperdev/wingsuit && cd wingsuit
brew install uv        # optional: for the ElevenLabs voice engine
bin/build
open build/Wingsuit.app
```

</details>

Wilco walks you through picking a model, a colour and the permissions. You can skip any of it, or all of it. **No key yet?** Choose *Watch a demo* on the last screen: Wilco sorts a practice folder in front of you, with nothing sent anywhere.

Then **hold ⌃⌥Space, talk, and let go.** Good first tries:

- "Open Safari" *(no key needed)*
- "Put this window on the left" *(no key needed)*
- "In Calculator, work out 128 times 37"
- "Make me a pitch for a dog walking business"

**Esc twice stops everything.**

## What you can say

| | For example | Needs a model? |
|---|---|---|
| **Apps** | "Open Slack" · "Switch to Chrome" · "Quit Spotify" · "Minimise this and open Notes" | No |
| **Windows** | "Put this window on the left" · "Make it bigger" · "Centre this window" | No |
| **Tabs and media** | "Next tab" · "Scroll down" · "Open a new Google Sheet" · "Pause the music" | No |
| **Typing** | "Type hello" · "Copy that" · "Paste it" · "Select all" | No |
| **Documents** | "Sort my Invoices folder: name each one by company and amount, and pull out the overdue ones" | Yes |
| **Files** | "Tidy up the folder called Messy on my desktop" · "Undo that" | Yes |
| **Presentations** | "Make me a pitch for a dog walking business, and present it" | Yes |
| **Jobs inside an app** | "In Calculator, work out 915 minus 78, then divide by 9" · "In Chess, play the Queen's Gambit" | Yes |
| **On the web** | "Move my design crit to tomorrow, email Priya to say so, and find the cheapest flight to Lisbon on Friday" | Yes |
| **Google Sheets and Docs** | "Add 20% VAT to this invoice" · "Write up these notes as a Google Doc" · "Summarise this doc" | Yes |
| **Writing** | "Draft an email to Sam saying I'm running late" (you press send) | Yes |
| **Short videos** *(new, still basic; music needs the voice engine)* | "Make me a 20-second video for my dog walking business, for TikTok" | Yes |
| **Questions** | "What's 15 percent of 80?" · "Summarise this page" | Yes |
| **Your own routines** | "Every weekday at 8, tell me what's on today" · "Watch how I do this" | Yes |

<p align="center"><img src="assets/instant-mac-voice-commands.gif" width="760" alt="A Mac window moves left, right, full size, smaller and away on command, instantly and with no AI model."></p>

### How it works

- **Quick things happen at once.** Everyday commands are recognised on the spot, with no AI model and no cost. Each move above took about a tenth of a second.
- **Longer jobs get a "Wilco".** Wingsuit reads the app's real buttons and fields through macOS Accessibility, plans several presses at a time, and checks what's on screen before it says it's done.
- **You can follow along.** When the app is in front, Wilco flies to whatever he's pressing.
- **It works in the background where the app allows it,** so your pointer and front window stay yours. If a button won't respond that way, it borrows the mouse for a moment and puts it back.
- **You can take it back.** "Undo that" reverses the last job where it can: files, notes, reminders and more. A sent message can't be unsent.
- **You can see who has the mouse.** Your pointer grows wings while Wingsuit is using it, and folds back when it's yours. There's a switch for it in Settings.
- **It reads paper too.** Scans and photos of documents are turned into text on your Mac, and only the words go to your model.
- **It keeps quiet.** If you can see it happened, it doesn't tell you about it. Questions get a spoken answer. You can change this in Settings.
- **It works on web pages** through a small Chrome helper that only talks to Wingsuit on your Mac. Without the helper it reads the Chrome window and uses the mouse instead, which is slower.
- **It remembers, if you let it:** your preferences, your routines, and tasks you've shown it how to do.

## Wingsuit and OpenAI Skydive compared

| | **Wingsuit** | [OpenAI Skydive](https://openai.com/index/meet-skydive/) |
|---|---|---|
| Open source | ✅ MIT | ❌ |
| What you pay | Your model usage | An eligible ChatGPT plan |
| UK, EU and Switzerland | ✅ | Business Premium only, [not Pro](https://help.openai.com/articles/20001745) |
| AI models | Claude, OpenAI, OpenRouter, local | OpenAI's |
| Everyday commands with no model | ✅ | Not mentioned |
| What it sends of your screen | App text, and a picture when it needs one | A live video of your whole desktop |
| Your voice can stay on the Mac | ✅ the default | ❌ |
| Works while you use other apps | ✅ where the app allows | Has its own cursor, but your mouse or typing can pause it |
| Before it sends or deletes something | Waits for your yes (you can relax this for sending) | Asks for review and pauses a few seconds |
| A companion on screen | ✅ Wilco, in ten colours, or none | A bar at the top of the screen |
| Try it with no key | ✅ A demo, and everyday commands | ❌ |
| Other AI tools can drive it (MCP) | ✅ off until you turn it on | Not mentioned |
| Ready-made download | ✅ | ✅ in the ChatGPT app |
| Needs | macOS 26, Apple silicon | macOS 26 |

Skydive details are from OpenAI's own pages on 15 December 2026. Both are moving fast, so check before you rely on it. Spotted a mistake? Please open an issue.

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

### A natural voice, free

| Voice | Cost | Good to know |
|---|---|---|
| **George** | Free, no key | Natural and British, and works offline. Press **Get George** in setup or Settings (a 141 MB download). He takes about a second to start a short sentence. |
| **Your Mac's voice** | Free | Already there. Wingsuit uses the best one you have. |
| **ElevenLabs** | Your key | The quickest to answer, and with `uv` installed you can interrupt it. Their free plan is for personal use, and Wingsuit picks a voice it covers. |

George is the [Kokoro](https://huggingface.co/hexgrad/Kokoro-82M) model, run on your Mac by [sherpa-onnx](https://github.com/k2-fsa/sherpa-onnx). Listening uses Apple's speech recognition on your Mac unless you add an ElevenLabs key.

## Let Claude Code, Codex or Cursor use your Mac

Turn on **Settings → General → Let other AI tools ask Wilco**, press **Copy for Claude Code**, and paste it into a terminal. They can then give Wilco a job and read the answer. It's off by default, only works for programs on your Mac, and you're still asked before anything is sent, paid or deleted.

## Safety

- **Always asks** before it knowingly pays, deletes or fills in a saved secret. No setting turns that off. It goes by a button's English words and known shortcuts, so an unlabelled or foreign-language button could slip through.
- **Asks before sending** too, unless you choose the Trusting setting or save a rule such as "always send messages in Slack".
- **A yes covers only the question it answered.** Click the pop-up or say it out loud.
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

**Is there an open-source alternative to OpenAI Skydive?** Yes, Wingsuit is one. It works through each app's real buttons, sends less of your screen, stays quiet when you can see the result, and runs on the AI model you choose. The [table](#wingsuit-and-openai-skydive-compared) has the rest.

**Can I use it in the UK or Europe?** Yes. You bring your own key, so it works wherever your model provider does.

**Can I control my Mac by voice without sending anything to the cloud?** Everyday commands, yes: Apple's speech recognition works on your Mac and no model is used. For bigger jobs, choose Ollama or LM Studio. That route hasn't been tested yet, so please tell us how it goes.

**Does it need a key?** Not for quick commands. Anything that needs thinking needs a key or a model running on your Mac.

**Why does macOS ask for permissions again after I rebuild?** Without a developer certificate each build looks like a new app to macOS. If you have one, `bin/build` uses it automatically and the permissions stick.

**Is there an iPhone app?** It's in the works.

**Windows or Linux?** Not planned for now.

## Still to come

- A practice mode that shows what it would do without doing it
- Faster checking at the end of a job
- The iPhone app

## Who makes it

Wingsuit is made by [**Fyltre**](https://www.fyltre.ai), which brings your Gmail and Slack together with AI summaries and draft replies. If you like what Wilco does for your Mac, see what Fyltre does for your inbox.

Pull requests are welcome: see [CONTRIBUTING.md](CONTRIBUTING.md). Found a security problem? Please [report it privately](SECURITY.md).

The code is [MIT](LICENSE). Wilco and the names are Fyltre's. [Details and third-party notices](NOTICE.md).
