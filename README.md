# FlashDrop

A lightweight macOS menu-bar flashcard app that pops up a non-intrusive floating pill throughout the day so you can review cards without leaving what you're doing.

## Features

- **Non-intrusive floating pill:** Drops down at the top-center of your active display without stealing keyboard focus, even over full-screen apps.
- **Simple 2-button review:** Click to reveal the answer and hint/reading, then mark **Again (`✕`)** or **Good (`✓`)**—with a quick **Undo (`↺`)** window if you misclick.
- **Spaced repetition (SRS):** Built-in learning steps (`1m` → `10m`) and expanding review intervals (`1d` → `6d` → ease-scaled) stored locally in SQLite.
- **Native macOS Settings (`⌘,`):** Adjust your reminder interval (`Paused` or `5–120 min`), choose how many cards to review per popup (`1–10`), and record custom hotkeys.
- **Built-in Collection Manager:** Click **Manage Collection…** in the menu bar to open a local browser UI for organizing decks, adding/editing/resetting cards, and bulk-importing TSV or JSON.
- **Zero dependencies & no Xcode required:** Compiles directly with `swiftc` into a self-contained `.app` bundle.

## Requirements

- macOS 14 (Sonoma) or later
- Apple Command Line Tools (`xcode-select --install`)

## Build & Run

```sh
./build.sh run
```

You can also specify a version number:

```sh
VERSION=0.2.1 ./build.sh
```

The compiled app is placed at `build/FlashDrop.app`. Copy it to `/Applications` if you want to keep it installed.

## Getting Started

1. **Launch FlashDrop** — look for the card stack icon in your macOS menu bar (with your current due card count next to it).
2. **Add or import cards** — click the menu bar icon → **Manage Collection…** (`⌘M`) to open the local web UI (`http://127.0.0.1:48321`).
   - Create decks, add cards individually, or click **Bulk Import** to paste tab-separated lines (`front[TAB]back` or `front[TAB]hint[TAB]back`) or a JSON array.
   - A starter 300-word German C1 deck is included at [`decks/german-c1.json`](decks/german-c1.json). You can paste its contents into **Bulk Import** or import it from the terminal while the app is running:
     ```sh
     curl -X POST http://127.0.0.1:48321/api/import \
       -H 'Content-Type: application/json' \
       --data-binary @decks/german-c1.json
     ```
3. **Customize schedule & shortcuts** — click the menu bar icon → **Settings…** (`⌘,`).

## Default Hotkeys

All hotkeys can be customized or cleared in **Settings…** (`⌘,`).

| Action | Default | Scope |
| :--- | :--- | :--- |
| Trigger Review Popup | `⌥⌘R` | Global (any app) |
| Reveal Answer | `⌥Space` | Only while popup is showing front |
| Mark Again (`✕`) | `⌥1` | Only while popup is revealed |
| Mark Good (`✓`) | `⌥2` | Only while popup is revealed |
| Undo Review (`↺`) | `⌥Z` | Only during post-review feedback |

## Data Location

All decks, cards, review history, and settings are stored locally in a single SQLite database:

```text
~/Library/Application Support/FlashDrop/flashdrop.db
```

You can jump straight to it via the menu bar → **Show Database in Finder**.
