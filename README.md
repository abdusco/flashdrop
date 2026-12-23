# FlashDrop

A lightweight macOS menu-bar flashcard app that pops up a non-intrusive floating pill throughout the day so you can review cards without leaving what you're doing.

## Features

- **Non-intrusive floating pill:** Slides down at the top-center of your active display without stealing keyboard focus, even over full-screen apps—with pointer and scroll pass-through outside the pill bounds.
- **Simple 2-button review:** Click to reveal the answer and hint/reading, then mark **Again (`✕`)** or **Good (`✓`)**—with a quick **Undo (`↺`)** window if you misclick. Hold **`⌥` (Option)** while a card is visible to reveal a quick **Edit (`✎`)** button that opens the card directly in the Collection Manager.
- **Spaced repetition (SRS):** Built-in learning steps (`1m` → `10m`) and expanding review intervals (`1d` → `6d` → ease-scaled) stored locally in SQLite. Short-term learning and relearning cards pop up automatically when due.
- **Native macOS Settings (`⌘,`):** Tabbed **General** and **Shortcuts** preferences to adjust your reminder interval (`Paused` or `5–120 min`), choose how many cards to review per popup (`1–10`), reveal the SQLite database in Finder, and record custom hotkeys.
- **Built-in Collection Manager:** Click **Manage Collection…** in the menu bar to open a local browser UI with a slide-over card editor, search, deck/status filters, sorting, pagination, keyboard shortcuts (press `?` in the web UI), and bulk import via paste or drag-and-drop (TSV or JSON).
- **Zero dependencies & no Xcode required:** Compiles directly with `swiftc` into a self-contained `.app` bundle.

## Requirements

- macOS 14 (Sonoma) or later
- Apple Command Line Tools (`xcode-select --install`)

## Build & Install

Build and run directly from `build/FlashDrop.app`:

```sh
./build.sh run
```

Or build, install to `/Applications/FlashDrop.app`, and launch in one step:

```sh
./deploy.sh
```

Both scripts honor an optional `VERSION` environment variable:

```sh
VERSION=0.2.1 ./deploy.sh
```

## Getting Started

1. **Launch FlashDrop** — look for the card stack icon in your macOS menu bar (with your current due card count next to it).
2. **Add or import cards** — click the menu bar icon → **Manage Collection…** (`⌘M`) to open the local web UI (`http://127.0.0.1:48321`).
   - Create decks, add cards individually in the slide-over drawer, or click **Bulk Import** to paste or drag-and-drop tab-separated lines (`front[TAB]back` or `front[TAB]hint[TAB]back`) or a JSON array.
   - Three starter 300-card German decks are included in `decks/`:
     - [`decks/german-c1.json`](decks/german-c1.json) — contextual German C1 phrases
     - [`decks/german-b2-c1-daily.json`](decks/german-b2-c1-daily.json) — daily-life German B2–C1 verb-noun phrases
     - [`decks/german-b2-c1-expressions.json`](decks/german-b2-c1-expressions.json) — daily-life German B2–C1 expressions
   - You can drop any deck file into **Bulk Import** or import it from the terminal while the app is running:
     ```sh
     curl -X POST http://127.0.0.1:48321/api/import \
       -H 'Content-Type: application/json' \
       --data-binary @decks/german-c1.json
     ```
3. **Customize schedule & shortcuts** — click the menu bar icon → **Settings…** (`⌘,`).

## Default Hotkeys

All app hotkeys can be customized or cleared in **Settings…** (`⌘,`) → **Shortcuts**.

| Action | Default | Scope |
| :--- | :--- | :--- |
| Trigger Review Popup | `⌥⌘R` | Global (any app) |
| Reveal Answer | `⌥Space` | Only while popup is showing front |
| Mark Again (`✕`) | `⌥1` | Only while popup is revealed |
| Mark Good (`✓`) | `⌥2` | Only while popup is revealed |
| Undo Review (`↺`) | `⌥Z` | Only during post-review feedback |
| Quick Edit Card (`✎`) | Hold `⌥` | Reveals edit button on visible popup |

In the **Collection Manager** web UI, press `?` at any time to view keyboard shortcuts (`/` search, `n` new card, `i` bulk import, `p` trigger popup, `j`/`k` navigate, `e`/`Enter` edit, `[`/`]` paginate).

## Data Location

All decks, cards, review history, and settings are stored locally in a single SQLite database:

```text
~/Library/Application Support/FlashDrop/flashdrop.db
```

You can jump straight to it via **Settings…** (`⌘,`) → **General** → **Show in Finder**.
