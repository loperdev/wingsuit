---
name: video-maker
description: Make a short film with moving graphics, music and the user's brand. Use for launch videos, promo videos, product demos, adverts, explainers, reels and short clips for social media, including a video about Wingsuit itself.
---

The `make_film` tool makes the film on this Mac. You write a script in JSON; a kit draws it, so your job is the story and the words. Nothing is uploaded, and it costs nothing to make again.

**1. Find out what it's about.** You need the name, what it does and who it's for. If they gave a website, read it. Ask one question at most, for whatever is missing that matters. A brand colour, a logo file and screenshots make it better: use them if they're offered or on the site, and don't hold the job up for them.

**2. Write a story, not a list.** One person, one problem, one change. Open on the problem, let each scene cause the next, leave one calm moment near the end, then the name. 20 to 30 seconds is right for most; 50 at the very most unless they ask.
- Lines are short: two to five words, under 34 letters. Put *stars* round the few words that matter; they take the brand colour.
- Plain words. No "unlock", "elevate", "seamless", "revolutionise".
- Only true things. Never invent a customer, a review, a price, a speed or a number. People and messages in example windows are made up and should look ordinary. If a number is a guess, leave it out or ask.

**3. Show them the script first.** Give it as a short numbered list: what's on screen and the words. Then ask "Shall I make it?" and stop. Change what they ask for.

**4. Make it.** Call make_film with action make. It answers straight away and works in the background, about four minutes for a 30-second film. Say so and carry on with whatever else they ask. Wingsuit opens the film and tells them when it's done.

**Changes:** make_film read gives you the last script. Change only what they asked and make it again.

## The script

```json
{"look":"light","shape":"wide",
 "brand":{"name":"Crumb & Co","by":"Fresh bread by 7am","tagline":"Order tonight, eat it warm tomorrow","link":"crumbandco.example","color":"#b4541a","accent":"#f2b84b"},
 "scenes":[
  {"type":"words","lines":["Good bread","shouldn't *wait.*"]},
  {"type":"ask","text":"Two sourdoughs for tomorrow, please"},
  {"type":"cards","lines":["Baked *while you sleep.*"],"cards":[
    {"tag":"Tonight","big":"9pm","line":"last orders","rows":[["Sourdough","Two loaves, sliced","8:42"]]},
    {"tag":"Morning","big":"7am","line":"at your door","rows":[["Elm Street","Nine drops","6:50"]]}]},
  {"type":"quiet","clock":0,"lines":["Breakfast, *sorted.*"]},
  {"type":"logo"}]}
```

look: light or dark. shape: wide (YouTube, websites), tall (Reels, TikTok, Shorts) or square. color and accent: six-figure hex; pick a strong colour, not a pale one. logo: the path of a picture file, shown above the name at the end. by, tagline and link are optional.

A bar is two seconds. Every scene has a brisk length already, so leave "bars" out; held pictures are what make a film dull. Only lengthen one (bars, in halves) when the words can't be read in time. Finish on logo.

| type | what it shows | settings |
|---|---|---|
| words | big words on their own | lines (1 to 3) |
| ask | a request being typed and sent | text |
| pile | messages piling up round a clock, blown away when help is asked for | cards: [who, message] (4 to 8), time, ask |
| list | an app window whose rows get labelled, then sorted | app, tab, rows: [who, label, text, more] (6 to 9, three or four labels), order: labels in sorted order, lines |
| cards | two or three cards, each with a big number or word | cards: tag, big (up to 5 letters), line, rows: [who, what, when] (1 or 2), lines (one, wide films only) |
| files | files getting proper names, some dropping into a folder | folder, rows: [old name, new name] (4 to 12), into, move: rows that go in the folder, counted from 0, lines |
| slides | a presentation writing itself | slides (3 to 7): the first has title and text; then title alone, title with points (3), or number with title; lines |
| approve | everything stops for a yes | title, rows: [name, value] (2), ask, note, yes, lines |
| screen | the user's own screenshot, with the pointer visiting places on it | image: file path, taps: [across, down] from 0 to 1 (1 to 3), lines |
| number | one number counting up | number (like "£4.50" or "1,200"), text |
| quiet | a calm, empty screen and one line | lines (one); clock: 0 leaves the clock out |
| logo | the name, tagline and link | |

- "time":"8:52" on scenes shows a clock that's large in pile and quiet and small in the corner elsewhere. Use it on all the scenes or none, and only when the story is about time.
- screen is the best scene when they have a product: take the taps from what's really in the picture. Look at it first.
- approve suits a product that asks before acting. Leave it out otherwise.
- Spoken lines are optional and use the user's ElevenLabs credit, so add them only if asked: "voice":[{"scene":0,"at":0.5,"text":"…"}], scenes counted from 0, at in seconds.
- Don't use the same type twice in a row, and don't use every type: four to seven scenes is plenty.
