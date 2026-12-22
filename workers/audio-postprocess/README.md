# Audio postprocess workers

Durable persistence is mandatory for both worker clients. There is no
in-memory fallback in production code.

## Shared durable job store contract

`src/worker_job_store.ts` defines the injected `WorkerJobStore<TRecord>`
contract with async `create`, `get`, and `update(record, expectedVersion)`
compare-and-swap semantics. Implementations declare `durability: 'durable'` and
must persist records across process restarts.

- `RxWorker` requires a `WorkerJobStore<RxJobRecord>` at construction. Missing
  or non-durable stores fail with `config_invalid`. Duplicate `job_id` values
  are idempotent when the request matches and fail with `job_conflict`
  otherwise. Queued/running/terminal transitions are persisted through CAS.
- `TrueSpectralClient` and `createProductionTrueSpectralClient()` require a
  durable `WorkerJobStore<PersistedJobRecord>` and a durable `ReplayStore`.
  Verified output digests and webhook replay claims survive restarts.

## SQLite adapters

`src/sqlite_stores.ts` provides production SQLite adapters using the injected
`node:sqlite` database path:

- `SqliteWorkerJobStore` for RX job records.
- `SqliteTrueSpectralJobStore` for True Spectral job records and verified
  output digest metadata.
- `SqliteReplayStore` for durable webhook replay claims.

The adapters create private files (`0600` files, `0700` directories), enable
`journal_mode=WAL` with `synchronous=FULL`, reject symlinked or relative paths,
and run writes inside `BEGIN IMMEDIATE` transactions. Only identifiers, state,
object keys, bounded metadata, and error codes are persisted; raw audio, API
keys, signatures, and secrets are never written.

## Production composition

`apiKeySecretName` is required and validated; every request loads the bearer
secret from the injected `RuntimeSecretProvider` and rejects before network
I/O when the secret is missing. Callback verification always loads the
runtime signing secret from the same provider.

Production composition must inject SQLite-backed durable stores, for example:

```ts
const jobStore = new SqliteWorkerJobStore('/var/lib/soundtitle/state/jobs.sqlite');
const replayStore = new SqliteReplayStore('/var/lib/soundtitle/state/replay.sqlite');
```

Tests use explicitly named test-only deterministic fakes from `test/fakes.ts`.
