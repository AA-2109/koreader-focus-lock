# Focus Lock — KOReader plugin

Folder-selective reading restriction for self-control. During a
**Sleep** or **Study** schedule — or a manual focus session — books
in your *blocked* folders refuse to open, while books in
*always-allowed* folders (textbooks, references) open normally.

Built for the exact failure mode of: "I should be sleeping/studying,
but the slop is right there on the same Kindle as my textbooks."

## Install

1. Copy the `focuslock.koplugin` folder into `koreader/plugins/`
   on your device (Kindle: `/mnt/us/koreader/plugins/`).
2. Restart KOReader.
3. Open **Tools → Focus lock**.

## Setup

1. **Blocked folders… → Add…** — pick the folder with your slop
   (browse, type the path, or "Block current folder" while browsing
   it in the file manager). Example: `/mnt/us/books/slop`.
2. **Always-allowed folders… → Add…** — your textbooks folder,
   e.g. `/mnt/us/books/textbooks`. These open even mid-block.
3. **Schedules…** — two disabled examples are seeded: *Sleep*
   (daily 23:00–07:00) and *Study* (weekdays 09:00–17:00). Enable,
   edit, delete, or add your own. Days accept `daily`, `weekdays`,
   `weekends`, `Mon-Fri`, `Mon,Wed,Fri`; windows may cross midnight
   and belong to the day they start (Fri 23:00–07:00 covers early
   Saturday).
4. Or skip schedules: **Start focus session…** blocks for the next
   N minutes, starting now.

Folder matching is a directory-boundary prefix match,
case-insensitive, trailing slashes ignored. When folders nest, the
longest match wins and allowed beats blocked on a tie — so
blocked `/books` + allowed `/books/textbooks` works, and so does
allowed `/books` + blocked `/books/slop`.

## What happens during a block

- Opening a blocked book is refused with a dialog: which window is
  active, until when, a button to the file manager / your allowed
  folder, and the emergency override.
- If a window starts while a blocked book is already open, you get
  a warning and a **grace period** (default 5 min, configurable
  0–120) to finish the page, then the book closes.
- **Status…** shows whether blocking is active, until when, the
  next window, and how many emergency overrides you used today.

## Anti-self-sabotage

It's your device, so this is friction, not a prison — but the
friction is placed exactly where 1 a.m. you would cheat:

- **Strictness** (default: friction): loosening settings while a
  block is active — removing a blocked folder, adding an allowed
  one, disabling/deleting/editing a schedule, ending a session
  early, lowering strictness — requires either waiting out a
  60-second countdown (*friction*) or entering a PIN (*PIN* mode,
  salted iterated SHA-256, never stored in plain text). *Off*
  disables the gate. Tightening settings is always free.
- **Emergency override**: opens blocked folders for 10 minutes,
  always costs the friction/PIN, is counted (today + total, shown
  in Status), and cannot be repeated for 60 minutes.
- Manual sessions keep a monotonic deadline in memory, so changing
  the clock mid-session doesn't end them early (until KOReader
  restarts; schedules follow the wall clock).

## Honest limits

- You can disable the plugin, delete it, or edit
  `focuslock_settings` in KOReader's settings over USB. Nothing on
  a device you own can stop that; the goal is to make cheating a
  deliberate act instead of a reflex.
- Changing the device clock moves schedule windows.
- Enforcement hooks book opening (`ReaderUI:showReader`, with an
  `onReaderReady` fallback) and re-checks every 30 s while reading
  and on resume. A book already open gets the grace period, not an
  instant close (unless grace is 0).
- **Not yet verified on a real Paperwhite.** The logic is unit
  tested off-device (40 tests); the on-device hooks — showReader
  interception, folder picker, book closing, suspend/resume — are
  pcall-guarded but need a device check.

## Related plugins

- **Time Block** — reading windows with a PIN, but whole-device:
  textbooks are blocked too.
- **Go To Bed** — locks the device at bedtime; again, everything.
- **ScreenLockPin** — PIN-locks the screen.

None of those distinguish *which* books may open. Focus Lock's
whole point is that distinction: slop closed, textbooks open.

## Development

Pure logic lives in `focuslock.koplugin/core.lua` (paths,
schedules, sessions, overrides, grace, PIN) and is tested
off-device; `main.lua` is KOReader glue.

```sh
lua tests/run_tests.lua   # 40 tests, no dependencies
```

English-only UI, deliberately.

## License

MIT — see [LICENSE](LICENSE).
