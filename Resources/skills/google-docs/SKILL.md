---
name: google-docs
description: Work in Google Docs in the user's Chrome. Use for writing, editing, reading or summarising a Google Doc, such as letters, reports, proposals, meeting notes, agendas and CVs.
metadata:
  match: docs.google.com/document
---

Use the `doc` tool for everything inside the document. Never click in its page or type into it with the mouse and keyboard.

**New document:** open_url https://docs.google.com/document/create?title=Meeting%20notes (your own title). Put it in a new tab. Then write to it.
**A Google template:** open_url https://docs.google.com/document/u/0/?ftv=1&tgif=d, then click the template's picture once. It opens as the user's own copy. That takes about six seconds: page_wait 6, then look, and don't click again while it's loading.

**Writing**
1. Write the whole piece in one go with doc write, as Markdown. Start with one # heading for the title, then ## for sections. Use short paragraphs, lists for real lists, and a table only for things with columns.
2. Write it finished. Where something is missing, such as a name, date or amount, put it in square brackets, like [client name], and tell the user which ones to fill in.
3. Never pass off a guess as fact. If you had to make up prices, dates or terms to fill the piece, say so out loud in your reply ("the prices are my guesses, so check them").
4. place end adds to what's there. place all replaces the whole document and asks the user first, so use it only when they want it rewritten.

**Editing**
1. doc read first, every time.
2. Change wording with doc replace: find is the exact words from the document, text is the new words. Pick a find long enough to appear only where you mean. It changes every match, and it can't cross from one paragraph into the next.
3. To add to a section in the middle, replace its last sentence with the same sentence plus the new text.
4. Read once more if the change matters.

**Summarising:** doc read, then say the two or three points that matter and put the rest after ---. Don't change the document.

**Menu commands** (exact names): Page numbers, Table of contents, Word count, Page setup.

Sharing, emailing or publishing a document is the user's decision: do it only when they ask. To take back a mistake: press_keys cmd+z.
