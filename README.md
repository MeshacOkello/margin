# Margin

An iPad app for studying lecture PDFs with Apple Pencil. Circle anything on the page, tap **Ask AI**, and read the answer beside the page.

## Run it

Simulator: open `Margin.xcodeproj` in Xcode, choose an iPad, press Run. iPadOS 17 or later. There are no packages to install.

Your iPad: connect it, select the Margin target, open Signing & Capabilities, choose your team, and change the bundle identifier (`dev.margin.notes`) if Xcode says it is taken. Then choose the iPad and press Run.

## Turn on Ask AI

Circle something and tap Ask AI. The panel asks for a Gemini API key once ([create one here](https://aistudio.google.com/apikey)) and keeps it in the iPad's Keychain. Answers come from Google's `gemini-3.8-flash` through the Interactions API. Nothing is sent before that. Usage is billed to that key's account. The panel's "…" menu changes or removes it.

Each question sends the circled image, your question, earlier turns of that conversation, and the tutor instructions. The rest of the PDF is never sent. Tap the thumbnail in the panel to see the exact image.

Requests set `store: false`, so Google doesn't keep the conversation for later retrieval. [Google's terms](https://aistudio.google.com/docs/terms) still apply: with an unpaid key, Google may use what you send to improve its products and people may review it; with a billed project it doesn't use it that way, but logs it for a limited time for abuse checks. The terms require users to be 18 or older, and people in the EEA, UK or Switzerland may only be offered an app that uses the paid service.

## What it does

- Pen, highlighter (drawn under the print), eraser, layers, undo, pinch zoom. The imported PDF is never modified.
- Lasso: cut, copy, duplicate, move, resize, restyle, change layer, delete, copy image. **Ask AI** and **Explain this** also work when the lasso holds only print.
- The answer streams beside the page with typeset math, and the outline stays visible. Follow-ups keep the full conversation.
- **Saved answers** are pinned to the page and reopen with their full conversation.
- **Add to chat** puts another circled region, from any page, into the same conversation.
- **Study actions**: Simpler, Worked example, Quiz me, Check my work.
- **Review cards** from an answer or straight from a lasso, with spaced repetition.
- **Search** across the lecture's text and your saved answers.
- **Export** an annotated PDF with selectable text.

## Limits

One lasso stays on one page. Search doesn't read handwriting or scanned pages. There are no text boxes, inserted images, shapes, audio recording, stickers, grouping, or sync.

## Where things are

| Folder | Holds |
|---|---|
| `Margin/Canvas` | Page view, ink input, lasso, selection bar |
| `Margin/Rendering` | One page renderer for screen, capture and export; the lasso capture; search |
| `Margin/Ask` | Gemini client and conversation |
| `Margin/Model` | Ink, notebook storage, saved answers, cards |
| `Margin/UI` | Library, editor, Ask panel, study views |
| `Tools/stub_server.py` | Local stand-in for the API, used for testing. Not an AI |

See [docs/noteful-findings.md](docs/noteful-findings.md) and [docs/verification.md](docs/verification.md).
