---
name: google-sheets
description: Work in Google Sheets in the user's Chrome. Use for anything in a Google Sheet or an online spreadsheet, such as invoices, budgets, tables, templates, formulas, currency and adding rows.
metadata:
  match: docs.google.com/spreadsheets
---

Use the `sheet` tool for everything inside the grid. Never click cells or type into them with the mouse and keyboard.

**New sheet:** open_url https://docs.google.com/spreadsheets/create?title=Invoice (your own title), then write to it.
**A Google template:** open_url https://docs.google.com/spreadsheets/u/0/?ftv=1&tgif=d, then click the template's picture once. It opens as the user's own copy, so editing it is safe. That takes about six seconds: page_wait 6, then look, and don't click again while it's loading.

1. **Read first.** sheet read with no range lists every filled cell with its address. Read again with formulas true before changing any sum.
2. **Write in blocks.** sheet write puts a whole block in from one cell: rows is a list of rows, each a list of cells. Formulas start with =. An empty string clears a cell, so write only the cells you mean to change. The result shows what's there now: check it.
3. **Numbers are plain numbers.** Write 200, never £200 or $200: with a symbol it can become text and break the sums. Set the currency with sheet format.

**Change the currency:** read, find every cell showing a price or total, then sheet format each block (range, format GBP, USD, EUR, or a pattern like [$£]#,##0.00). Also rewrite any label that names the old currency. Do not convert the amounts unless asked.

**Add VAT or tax to an invoice:** it goes between the last line before the total and the total, never above the subtotal.
1. Read with formulas true. Find the subtotal, any discount or adjustments, and the total, which is the last sum.
2. sheet insert, range = the label cell of the row just before the total, rows = one row with the label and the formula. With a subtotal in G24, adjustments in G25 and the total in row 26: range F25, rows [["VAT (20%)", "=(G24+G25)*20%"]].
3. sheet write the total so it adds the new row. It has moved down one. Here it was in F26, so write F27: =G24+G25+G26. Keep it in the cell it was in: a total often sits in a merged cell that starts a column to the left.
4. The write shows the new total. Check it and finish.

If no rate was given, use 20% for the UK and say so. VAT is worked out after any discount or adjustment.

**Any other new row:** sheet insert under the row it should follow.

**Order of work:** set the currency first, then add rows. Do not repeat a read you have just had.

**When you reply:** say what changed and the new total in one or two short sentences. No cell addresses, formulas or columns unless asked.

**Menu commands** (exact names): Bold, Delete row, Insert 1 column right, Freeze 1 row, Wrap text. Select with range first.

If a step fails, read the sheet and try once more another way. To take back a mistake: press_keys cmd+z.
