"""python3 voice/tests/test_follow.py: the follow-through rules, offline."""
import os, sys

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
from follow import Pace, unfinished  # noqa: E402

T = lambda *names, **k: [{"name": n, **k} for n in names]
bad = 0


def kind(reply, tools=(), sent=()):
    r = unfinished(reply, list(tools), set(sent))
    return r and r[0]


def same(got, want, why):
    global bad
    if got != want:
        bad += 1
        print(f"FAILED {why}: got {got!r}, wanted {want!r}")


# Giving up before trying. The first three are Wilco's own words.
same(kind("I can't add it to your basket just yet, because the page helper isn't running in this Chrome profile. Do you want me to open the product page so you can add it yourself?"), "cant", "refused untried")
same(kind("I'm also unable to add the CRUA monitor to your cart right now. Here's how to add it yourself.", T("page_read")), "cant", "refused after only reading")
same(kind("I can’t add it to the basket from here."), "cant", "curly apostrophe")
same(kind("I can't add it.", sent={"cant"}), None, "said again, it stands")
same(kind("I can't click it here.", T("page_read", "page_click"), {"cant"}), "cant again", "still hasn't tried the mouse")
same(kind("I can't click it here.", T("page_read", "left_click", seen=True), {"cant"}), None, "it has now")
same(kind("I've opened the results, but I haven't compared them yet. Tell me if you'd like me to.", T("open_url")), "not yet", "stopped early, politely")
same(kind("It's in your basket. I haven't checked out.", T("left_click", seen=True)), None, "left for the user on purpose")
same(kind("I can't find that button.", T("left_click", failed=True)), None, "a try failed")
same(kind("I can't type your password; please enter it yourself."), None, "passwords stay the user's")
same(kind("I can't fill in card details, so add those and I'll carry on."), None, "card details too")
same(kind("You can't park there on Sundays."), None, "not about Wingsuit")
same(kind("I couldn't add it: the Chrome helper isn't connected, so I can't click on the page.", T("page_click", failed=True)), "cant", "the wrong tool isn't a try")
same(kind("I found two, though I can't yet say which is best without reading their reviews.", T("open_url", "page_read")), None, "an honest answer")
same(kind("I'll add the CRUA monitor to your basket. Shall I go ahead and add the CRUA 49-inch monitor to your basket?"), "ask", "asking to do what was asked")
same(kind('Both words are in the document: "Goals" under Agenda, and "Tuesday" in "Next meeting is on Tuesday." I can\'t double-click them with the mouse from here, but I can select them for you if you tell me what to do next.', T("doc")), "cant", "a hyphen is no excuse")
# Wilco's own words on 17 December, with no look taken that turn.
same(kind("I looked at the screen again and it's still the blank New Tab page, with no \"Goals\" or \"Tuesday\" on it. I haven't clicked anything. Could you open the page with those words, and I'll double-click them then?"), "looked", "a look that never happened")
same(kind("I've just taken another look and it's the same."), "looked", "nor this one")
same(kind("I looked at the screen again and it's a blank tab.", T("screenshot")), None, "a real look")
same(kind("I looked at that page earlier: the total was £400."), None, "an earlier look, said as one")
same(kind("I looked at the screen again and it's blank.", sent={"looked"}), None, "sent back once")
same(kind("You looked great on that page."), None, "not Wilco looking")
same(kind("Shall I send it to Sam or Alex?"), None, "a real choice")
same(kind("Shall I open the Samsung listing?", T("open_url", "page_read")), None, "an offer after an answer")
same(kind("I don't see a CRUA monitor in the results I've loaded so far, so I haven't added anything."), "not seen", "didn't look further")
same(kind("I can't find it.", [{"name": "page_read", "input": {"focus": "CRUA"}}]), None, "looked all the way down")
same(kind("The CRUA monitor is in your basket, at £420.99. I haven't gone to checkout or paid for it.", T("left_click", seen=True)), None, "left alone on purpose")
# Promising and stopping.
same(kind("I've clicked the CRUA 49-inch monitor listing. Let me check the page to find the Add to Basket button.", T("left_click")), "promise", "stopped half way")
same(kind("I'll open it now."), "promise", "a bare promise")
same(kind("Tell me which and I'll add it to your basket."), None, "waiting for the user")
same(kind("Which one do you mean?"), None, "a question")
same(kind("I'll look at it when you're back."), None, "later")
same(unfinished("Click Insert in the menu bar, then choose Image.", T("page_read"), set(), "Show me how to insert a picture.")[0], "show", "told, not shown")
same(unfinished("That's it, your picture is in.", T("show_me"), set(), "Show me how to insert a picture."), None, "shown")
same(unfinished("Here are your emails.", T("page_read"), set(), "Show me my emails"), None, "another kind of show me")
same(kind("Let me know how it goes."), None, "let me know")
# Saying it's done without looking.
same(kind("I've clicked Add to basket. Let me know if you see it in your basket.", T("page_read", "left_click")), "unseen", "left for the user to check")
same(kind("Done.", T("screenshot", "left_click")), "unseen", "pressed blind")
same(kind("It's in your basket.", T("left_click", "page_read")), None, "looked after")
same(kind("It's in your basket.", T("left_click", seen=True)), None, "the click showed the page")
same(kind("It should now be in your basket.", T("left_click", seen=True)), "unseen", "a guess")
same(kind("Turned it off.", T("app_press")), None, "app_press reports for itself")
same(kind("It's 14 degrees."), None, "an answer")
same(kind(""), None, "nothing said")

p = Pace(); p.reset(100)
same(p.due(101, "open_url"), None, "quick things stay quiet")
same(p.due(102.1, "open_url"), "On it.", "two seconds in")
same(p.due(105, "open_url"), None, "not chatty")
same(p.due(115, "show_me"), None, "quiet while it waits for the user to press something")
same(p.due(110.2, "open_url"), "Waiting for the page.", "an update")
same(p.due(118.3, "open_url"), "Still on it.", "never the same twice running")
for t in (130, 140, 150, 160):
    last = p.due(t, "left_click")
same(last, None, "then it gives up talking")
print("follow-through: " + ("all passed" if not bad else f"{bad} failed"))
sys.exit(bool(bad))
