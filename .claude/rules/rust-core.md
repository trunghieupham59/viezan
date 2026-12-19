---
paths:
  - "crates/**"
  - "Cargo.toml"
  - "Cargo.lock"
  - "rust-toolchain.toml"
  - ".cargo/**"
---

# Rust core

- Start from `docs/migration/rust-core/README.md`. Work only on a story from
  `docs/plans/rust-core-backlog.md` and stay inside its file areas.
- `viezan-core` holds logic only: no UI, no operating system API, no FFI types.
  FFI crates convert types and forward calls. Follow
  `docs/plans/rust-core-ffi.md` at the boundary.
- Fixtures in `contracts/native-workbench/` are the oracle. Extend them before
  porting; never edit one to make a test pass.
- A module move changes no user-visible behavior and keeps the existing Swift
  and C++ signatures.
- No secret enters core state, logs, errors, fixtures or reports.
- Do not add, remove or update a crate without Product Owner approval.
- Check with `cargo fmt --check`, `cargo clippy -- -D warnings` and
  `cargo test`, then the Swift and Qt suites the story names. Report each
  platform separately.
