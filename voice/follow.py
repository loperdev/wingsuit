"""Following a request through: what to say while a job runs, and when a reply isn't the end of it.

Claude sometimes gives up before trying, promises a step and stops, or reports something it never
looked at. The whole reply is known before it's spoken, so such a reply is held back and Claude is
told to carry on instead. Each kind is sent back once a turn ("I can't" twice,
while nothing has really been tried), so a true "I can't" is still heard.
"""

import re

ACTS = {
    "left_click", "double_click", "triple_click", "right_click", "left_click_drag", "type", "key", "page_click", "page_type",
    "page_select", "app_press", "app_type", "app_menu", "press_keys", "type_text", "screen_job", "run_applescript", "run_shell",
}
# Presses whose result says only that they were sent.
BLIND = {"left_click", "double_click", "triple_click", "right_click", "left_click_drag", "type", "key", "press_keys", "type_text"}
LOOKS = {"screenshot", "zoom", "page_read", "app_items"}

_CANT = re.compile(r"\b(?:i|we)(?:'m| am)? (?:can(?:'t|not)|couldn't|could not|won't be able|unable|not able)\b|\bi'm also unable\b|\b(?:add|do|press|click|open|finish) (?:it|that|this) yourself\b", re.I)
# The same about doing something, rather than about not knowing.
_CANT_DO = re.compile(r"\b(?:can(?:'t|not)|couldn't|unable to|able to)(?: \w+){0,2} (?:(?:double|triple|right)-)?(?:add|buy|click|close|do|drag|enter|fill|get|highlight|move|open|press|put|scroll|select|send|switch|tap|type|use the mouse)\b|\byourself\b|\bhelper\b", re.I)
# Asking for an OK to do what they've just asked for. A choice between two things is a real question.
_MAY_I = re.compile(r"\b(?:shall i|should i|do you want me to|would you like me to|want me to|ok(?:ay)? to|just to confirm)\b", re.I)
# Things Wingsuit leaves to the user on purpose.
_THEIRS = re.compile(r"password|passcode|card (?:number|details)|cvv|security code|verification code|one.time|log.?in|sign.?in|captcha|permission|system settings", re.I)
_NOT_YET = re.compile(r"\bhaven't (?:\w+ )?(?:added|checked(?! out)|compared|done|finished|found|looked|opened|picked|read)\b(?! (?:the )?(?:checkout|payment))", re.I)
# "Show me how to…" about something on screen: pointed at, not described.
_SHOW = re.compile(r"\bshow me (?:how|where|which)\b|\bwhere (?:do|can|should) i (?:click|press|tap|find|go)\b|\bpoint (?:to|at|out)\b", re.I)
# Not in view isn't not there.
_NOT_SEEN = re.compile(r"\bi (?:don't|do not|can't|cannot|couldn't|can not) (?:currently |yet )?(?:see|find|spot)\b", re.I)
_DOING = r"(?:add|buy|check|click|close|copy|create|do|enter|fill|find|finish|get|go|look|make|move|open|pick|press|pull|put|read|save|scroll|search|see|select|send|start|switch|take|try|type|use|write)"
_PROMISE = re.compile(rf"\b(?:let me|i'll|i will|i'm going to|i need to|next,? i(?:'ll)?)(?: now| just| quickly| then| first| also)* {_DOING}\b", re.I)
_IF = re.compile(r"\b(?:if|when|once|after|unless|whenever|want|would you|shall|should i|tell me|say the word|let me know|or i)\b", re.I)
# A look claimed for this turn. One from earlier in the conversation is fair to mention.
_LOOKED = re.compile(r"\bi(?:'ve| have)?(?: just| now)? (?:(?:looked|checked)\b.*\b(?:again|screen|page|now)\b|(?:took|taken|had) (?:a|another)(?: \w+)? (?:look|screenshot)\b)", re.I)
_EARLIER = re.compile(r"\b(?:earlier|before|last time|previously|yesterday|when i)\b", re.I)
_HEDGE = re.compile(r"\bshould (?:now )?(?:be|have|show|appear)\b|\blet me know if (?:you (?:can )?see|it|that|there)\b|\b(?:check|see) (?:whether|if) it (?:worked|went)\b", re.I)


def sentences(text: str) -> list[str]:
    return [s.strip() for s in re.split(r"(?<=[.!?])\s+", text.replace("’", "'").strip()) if s.strip()]


def unfinished(reply: str, tools: list[dict], sent_back: set[str], asked: str = "") -> tuple[str, str] | None:
    """(kind, what to tell Claude) when this reply shouldn't be the end of the turn; else None."""
    said = sentences(reply)
    if not said:
        return None
    if "show" not in sent_back and _SHOW.search(asked) and not said[-1].endswith("?") and not any(t.get("name") == "show_me" for t in tools):
        return "show", (
            "They asked to be shown, so telling isn't enough. Call show_me now for the first step, with the exact words on the button or "
            "menu they should press and one short sentence to say, then one call for each step after it. Don't repeat the explanation or mention this note."
        )
    acted = [t for t in tools if t.get("name") in ACTS]
    searched = any(t.get("name") in {"page_scroll", "scroll", "find_files", "web_search"} or (t.get("input") or {}).get("focus") or t.get("name") == "open_url" or t.get("failed") for t in tools)
    if "not seen" not in sent_back and not searched and any(_NOT_SEEN.search(s) for s in said):
        return "not seen", (
            "You only looked at what's in view. Look further before saying it isn't there: page_read with focus set to its name scrolls "
            "the page to it, and if that finds nothing, search the site or app for it by name. Then finish what the user asked. Don't mention this note."
        )
    # The page tools need the Chrome helper; without it the mouse still works, so that isn't a try.
    tried = any((t.get("name") in ACTS or t.get("failed")) and not str(t.get("name")).startswith("page_") for t in tools)
    given_up = [s for s in said if _CANT.search(s) and not _THEIRS.search(s)]
    cant = "cant" if "cant" not in sent_back else "cant again"
    if cant not in sent_back and (cant == "cant" or tools) and not tried and given_up and (not tools or any(_CANT_DO.search(s) for s in given_up)):
        return cant, (
            "You haven't tried yet. If the user asked for something to be done, look at the screen (page_read in Chrome, otherwise "
            "a screenshot) and do it now. Where page_read gives positions like [640, 410], call left_click with that coordinate: it works "
            "there, and page_click doesn't. If they asked a question, look for the answer first. "
            "Only say you can't after a step has failed just now, and don't mention this note."
        )
    if "looked" not in sent_back and not tools and any(_LOOKED.search(s) and not _EARLIER.search(s) for s in said):
        return "looked", (
            "You said you looked, but you haven't since they last spoke, and the screen may have changed. Look now (page_read in Chrome, "
            "otherwise a screenshot), then do what they asked or answer from what it shows. Don't mention this note."
        )
    last = said[-1]
    if "ask" not in sent_back and not tools and last.endswith("?") and _MAY_I.search(" ".join(said[-2:])) and not re.search(r"\bor\b", last, re.I):
        return "ask", (
            "If the user has just asked for this, they've already said yes: do it now. The app itself asks before anything that "
            "sends, pays or deletes; putting something in a basket is none of those. If they hadn't asked for it, ask again. Don't mention this note."
        )
    if "not yet" not in sent_back and tools and any(_NOT_YET.search(s) for s in said):
        return "not yet", (
            "You stopped before the end. You have the tools and the user is waiting: do the part you said you haven't done, now, "
            "from what's on the screen. Then answer as if for the first time: nothing about having stopped, or about this note."
        )
    if "promise" not in sent_back and not last.endswith("?") and _PROMISE.search(last) and not _IF.search(last):
        return "promise", (
            "You said what you'd do next but didn't do it, so nothing is happening. Do it now with a tool, and keep going "
            "until everything the user asked for is done. Don't mention this note."
        )
    if acted and "unseen" not in sent_back and not last.endswith("?"):
        names = [t.get("name") for t in tools]
        press = max(i for i, n in enumerate(names) if n in ACTS)
        blind = names[press] in BLIND and not tools[press].get("seen") and not tools[press].get("failed") and not any(n in LOOKS for n in names[press + 1 :])
        if blind or any(_HEDGE.search(s) for s in said):
            return "unseen", (
                "You haven't seen that it worked. Look now (page_read in Chrome, otherwise a screenshot). If something is in the way "
                "or it isn't finished, carry on until it is; then say what the screen shows. Don't mention this note."
            )
    return None


# What's going on, for a job that takes a while. Anything else is "Still on it."
DOING = {
    "open_url": "Waiting for the page.", "page_read": "Reading the page.", "screenshot": "Having a look.", "page_copy": "Copying it now.",
    "sheet": "Working on the sheet.", "doc": "Working on the document.", "find_files": "Looking through your files.",
    "read_files": "Reading them now.", "organise_files": "Sorting the files.", "web_search": "Searching the web.",
}


# These do their own talking.
SPEAKS = {"show_me", "screen_job"}


class Pace:
    """When to speak up during a silence: "On it" early, then a few words now and then."""

    FIRST, AGAIN, MOST = 2.0, 8.0, 5

    def __init__(self):
        self.reset(0.0)

    def reset(self, now: float):
        self.since = now
        self.count = 0
        self.said = ""

    def due(self, now: float, tool: str) -> str | None:
        if tool in SPEAKS or self.count >= self.MOST or now - self.since < (self.FIRST if self.count == 0 else self.AGAIN):
            return None
        words = "On it." if self.count == 0 else DOING.get(tool, "Still on it.")
        if words == self.said:
            words = "Still on it." if words != "Still on it." else "Nearly there, I think."
        self.count += 1
        self.since = now
        self.said = words
        return words
