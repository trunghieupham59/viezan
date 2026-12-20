---
name: viezan-rust-core
description: Move one Viezan domain module into the shared Rust core with fixture parity, a typed FFI boundary and removal of the duplicated Swift and C++ code.
---

# viezan-rust-core

Start at `docs/migration/rust-core/README.md` and run `npm run check:rust-env`.
Read `docs/plans/rust-core.md`, `docs/plans/rust-core-ffi.md` and the story in
`docs/plans/rust-core-backlog.md` from the repository root. Resolve
`docs/agents/agent/rust-core/rust-core.json` before work.

## Implementing a story

1. Check `git status` and list files other sessions have changed. Leave them
   alone. Set the story to "Đang làm" in the backlog.
2. Read the Swift file, the C++ file and their tests for the module. Note every
   place where the two differ in behavior.
3. Extend the fixture in `contracts/native-workbench/` first, including invalid
   inputs. Make both existing implementations pass it. If they disagree, stop
   and ask the Product Owner.
4. Implement in `crates/viezan-core` and test against the same fixture file.
5. Expose it through the FFI crate following the FFI contract. Add no logic
   there.
6. Switch the body of the existing Swift or C++ function to call the core. Keep
   its signature so UI code does not change.
7. Run the story's checks. Then delete the replaced implementation and run them
   again.
8. Write `docs/migration/rust-core/RC-NN.md` from `TEMPLATE.md` in that folder,
   add it to the list in the folder's README and set the story to "Xong".

## Reviewing a story

- The diff stays inside the story's file areas and changes no behavior.
- The fixture was extended, not weakened.
- No secret, user path or personal setting appears in tests, logs or the report.
- The old implementation is gone, with no dead code left behind.
- Each claimed check was actually run; re-run them outside the sandbox.

## Report

State the story ID, changed files, commands run with their real results per
platform, checks not run and why, measurements when the story asks for them,
any new crate with purpose and licence, and the next story.

Do not install toolchains or crates, commit, push or publish unless the Product
Owner asked for it in this session.
