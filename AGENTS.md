## Project

- `PROJECT.md` is the specification. Its "Rules the implementation must
  preserve" are requirements, not suggestions. Read the relevant section
  before changing behavior.
- Change `PROJECT.md` only when the user agrees to change the plan.

## Branches, commits and PRs

- `shrek` is the permanent default and production branch. Never rename or replace it.
- The name for a Branch, or PR should follow character name from Shrek, any, random.
- If no PR is requested, work directly on `shrek`.
- If a PR is requested, create a task branch from `shrek` and Check that the PR includes no unrelated commits.
- Do not commit, push, merge a PR unless requested.
- Never refer to work by its roadmap label in commit messages, PR titles or
  descriptions, or code comments. The roadmap in `PROJECT.md` labels phases
  with numbers and planned versions ("Phase 2", "the `0.0.2` work"). Those
  labels mean nothing to someone reading the history or the code. Describe
  the change or the missing behavior instead. Release versions are fine in
  release commits and the changelog.
- Use conventional commit messages and PR titles: `fix: summary` or `fix(scope): summary`. Valid types are `feat`, `fix`, `docs`, `chore`, `refactor`, and `test`. Use the affected package or area as the scope when helpful.

## General Principles

- If the repo uses `docs/book.md`, update it when a completed change alters
  behavior, architecture, setup, or operation, if there's no `book.md`, create it.
- Explain significant changes and tradeoffs.
- Skip routine tool use, dead ends, and trivial edits in the write-up. Report
  failed checks that affect confidence in the result.
- Add a decision record for significant architectural decisions as
  `docs/decisions/NNNN-short-title.md`, numbered in order.
- Preserve user work and avoid unrelated edits.
- Prefer straightforward code and avoid premature abstractions.
- Extract functions when they clarify responsibility, isolate side effects,
  or remove meaningful duplication.
- Do not split code merely to reduce function length.
- When you are writing code, you shouldn't repeat what the code is doing, but explaining why it was made this way, never more than 4 lines of comments maximum.
- Before adding complexity for a speculative or vanishingly unlikely race or security edge case, explain the concrete failure mode, likelihood, and complexity cost to the user and get their buy-in. Do not silently expand scope for theoretical robustness.
- Stop every server, app, and display you start before you finish. Never
  detach them (`setsid`, `nohup`, `disown`) so they outlive your session. If
  one stops while you work, including because the user stopped it, ask before
  starting it again. Use the kick cli for handling all of that.
- The code readability should follow the `LSP` and be `breathable` so make sure it's pleasant to read the code, by that, do not hesitate to bring some space between lines when it is fine, to improve readability, never forget a human is reading the code behind you.

## Testing

- Only add a test if its failure would tell you something is actually broken.
  Assertions on styling values, colors, or internal structure fail on harmless
  changes and pass on real bugs, so leave them out.
- Test actual implementation, do not duplicate logic into tests.

## Deterministic Simulation Testing (DST)

- Prefer pure, deterministic core logic.
- Abstract all I/O, time, network, randomness, and scheduling behind interfaces.
- Make the real code runnable inside a seeded simulator.
- Design so any bug found with a seed can be perfectly replayed.

## Project workflow

- Toolchain: Zig `0.17.1` (pinned in `build.zig.zon`)
- Dependencies (standard library first): `zig fetch --save <url>`
- Run CLI: `zig build run -- <args>`
- Check formatting: `zig fmt --check .` (format in place with `zig fmt .`)
- Check compilation and syntax: `zig build check`
- Run tests: `zig build test`
- Build: `zig build` (use `zig build -Doptimize=safe` for safety-checked release builds and `zig build -Doptimize=fast` for benchmarks; always report the chosen optimize mode)

- Run the checks relevant to the change.
- Report which checks passed, failed, or were not run.
- Do not claim something works unless it was verified.
