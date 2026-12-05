# Agent guide: the iPadOS port

You are porting ShadeTube (C++20 desktop music player) to iPadOS on branch `ipad-port`.

- The work order is `docs/ipad/PLAN.md`. Read its §0 (rules) and §2 (architecture) before anything else.
- Do the tasks of PLAN.md §5 in order, one per session. After each one, update `docs/ipad/PROGRESS.md` with
  evidence (CI run URL, test output, screenshot artifact) and add to `docs/DEVELOPMENT.md` §3.96 "iPadOS port".
- `docs/DEVELOPMENT.md` (7 000+ lines) documents every subsystem. Read only the sections a task names.
- Never change Windows / Linux / macOS behaviour. New code goes in `*_ios.cpp` / `*_ios.mm` / `*_uikit.mm` files
  and small `#if ST_IOS` blocks.
- There is no Mac here: build and test through `.github/workflows/ios.yml` on GitHub Actions
  (`gh workflow run`, `gh run watch`, `gh run download`).
- Ask the user before decisions marked "open" in PLAN.md §1, and whenever a task needs their Apple ID, iPad or
  GitHub fork.
