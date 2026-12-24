# SoundTitle

SoundTitle protocol contracts and Rust core workspace. The repository is at T0: engineering scaffold and contract schemas only.

## Layout

- `core/soundtitle-core/`: Rust core crate with the locked public contract types, traits, and bridge function signatures.
- `contracts/`: independent JSON Schema Draft 2020-12 protocol contracts.

## T0 scope

- Root Cargo workspace and core crate skeleton.
- Locked public structs, enums, traits, and bridge function signatures with safe stub bodies.
- Seven independent protocol schemas with `additionalProperties: true`.

Flutter, native adapters, workers, CI, and business logic are deferred to later work orders.

## iOS Widget / ControlWidget

See [docs/ios-widget.md](docs/ios-widget.md) for the `SoundTitleWidgetExtension` target, App Group entitlements, local macOS build commands, and items unverified on Linux.
