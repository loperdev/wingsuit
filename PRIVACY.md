# What leaves your computer

There is no Wingsuit server, no account and no telemetry. Wingsuit talks straight to the services you pick, with your keys.

| What | Goes to | When |
|---|---|---|
| Your request, the recent conversation, and a short note of what's in front (app, window title, selected text, the Chrome page you're on, files selected in Finder) | Your model | Each request that needs a model |
| The short profile of what Wingsuit knows about you | Your model | With each of those requests |
| Text and button names of the app or page it's working in | Your model | While it does a job there |
| The words in documents you ask it to read, sort or name | Your model | When you ask. Scans are turned into text on your Mac first. Files that hold keys or passwords are refused. |
| A picture of the window or the screen | Your model | When a job needs to see. It isn't a continuous stream. Password managers are left out of the picture. |
| Your voice | ElevenLabs | Only if you add an ElevenLabs key, and only while you're talking to Wingsuit |
| What Wingsuit says | ElevenLabs | Same |
| What you and Wingsuit said in a session | Your model | Afterwards, to update your profile. Turn off **Memory → Keep memory** to stop it. |

**George**, the free voice, is downloaded from GitHub once, when you press the button. After that he runs on your Mac and nothing he says is sent anywhere.

**Instant commands** such as "open Safari" or "put this window on the left" don't go to a model. If you use ElevenLabs, your voice still goes there to be recognised.

While Wingsuit is listening it hears the room, other people included. With ElevenLabs on, that sound goes there too. Tap ⌃⌥Space again to stop.

## Off until you turn it on

- **Learn overnight** reads the sources you choose (Notes, Mail, Calendar, Messages, notifications) and prepares a morning summary. Short pieces go to Apple's on-device model when it's available. Anything else goes to your model.
- **Remember where I've been** notes the app, window title and web page in front through the day. It's kept on your Mac until you ask about it.
- **"Hey Wilco"** keeps the microphone open so it can hear its name. Apple's speech recognition does this on the Mac wherever it supports your language.

## What stays here

- Keys are in your login keychain.
- Memory and settings are in `~/Library/Application Support/Wingsuit`. Delete that folder to forget everything.
- With the voice engine on, Wingsuit learns what your voice sounds like so it can ignore other people. That profile is in the same folder and isn't sent anywhere.
- `~/Library/Logs/Wingsuit-commands.log` lists the actions Wingsuit took and what you allowed. Other logs include what you said only when debug logging is on.

## Keeping everything on your Mac

Pick Ollama or LM Studio as your model and don't add an ElevenLabs key. We have not tested this route yet.
