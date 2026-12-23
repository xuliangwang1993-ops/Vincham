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

## Read-only status interfaces

Status reads are side-effect free and return defensive copies rather than
references into a store. They never start, cancel, or mutate a job.

- `RxWorker.getJob(jobId)` reads the injected durable `WorkerJobStore` and
  returns a copy of the persisted `RxJobRecord`, or `undefined` for unknown or
  malformed job ids. Corrupted stored records fail closed with
  `internal_error`. Reading status never invokes the process runner.
- `TrueSpectralClient.poll(jobId)` returns a copy of the persisted job. Terminal
  jobs are returned from durable state without calling the HTTP transport;
  unknown valid ids fail with `job_not_found` and malformed ids with
  `schema_invalid`.
- `TrueSpectralClient.getVerifiedOutput(jobId)` returns a copy of the verified
  output metadata (`output_object_key` and `sha256`) recorded by a successful
  callback, or `undefined` for unknown or malformed ids and jobs without a
  verified success. It never calls the transport, claims a callback, or changes
  job state.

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
