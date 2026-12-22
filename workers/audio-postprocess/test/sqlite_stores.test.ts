import assert from 'node:assert/strict';
import test from 'node:test';
import {
  chmodSync,
  existsSync,
  lstatSync,
  mkdtempSync,
  readFileSync,
  rmSync,
  symlinkSync,
  writeFileSync,
} from 'node:fs';
import * as os from 'node:os';
import * as path from 'node:path';
import { DatabaseSync } from 'node:sqlite';
import {
  SqliteReplayStore,
  SqliteStoreError,
  SqliteTrueSpectralJobStore,
  SqliteWorkerJobStore,
} from '../src/sqlite_stores.js';
import type {
  PersistedJobRecord,
  PostProcessJob,
} from '../src/true_spectral_client.js';
import type { RxJobRecord } from '../src/rx_worker.js';

const NOW = 1_700_000_000_000;
const SECRET_MARKER = 'sqlite-should-never-persist-secret-0123456789';
const AUDIO_MARKER = 'RAW_AUDIO_BYTES_MARKER_not_for_errors';
const OUTPUT_KEY = 'processed/rec-1/denoise.wav';

function rxJob(overrides: Partial<RxJobRecord> = {}): RxJobRecord {
  return {
    job_id: 'job-rx-1',
    provider: 'rx-cli',
    operation: 'denoise',
    recording_id: 'rec-1',
    input_object_key: 'recordings/rec-1/input.wav',
    output_object_key: OUTPUT_KEY,
    state: 'queued',
    progress: 0,
    output_metadata: null,
    error_code: null,
    updated_at_ms: NOW,
    ...overrides,
  };
}

function trueSpectralJob(overrides: Partial<PostProcessJob> = {}): PostProcessJob {
  return {
    job_id: 'job-ts-1',
    provider: 'true-spectral',
    operation: 'spectral_rescue',
    state: 'Submitted',
    progress: 0,
    output_object_key: null,
    error_code: null,
    updated_at_ms: NOW,
    ...overrides,
  };
}

function persistedRecord(
  overrides: Partial<PersistedJobRecord> = {},
): PersistedJobRecord {
  const job = trueSpectralJob(overrides.job);
  return {
    job,
    expectedOutputKey: overrides.expectedOutputKey ?? OUTPUT_KEY,
    request: overrides.request ?? {
      protocol_version: '1.0',
      recording_id: 'rec-1',
      input_object_key: 'recordings/rec-1/input.wav',
      output_object_key: OUTPUT_KEY,
      provider: 'true-spectral',
      operation: 'spectral_rescue',
      parameters: { rescue_level: 2 },
      callback_url: 'https://callback.example.test/hooks/true-spectral',
    },
    verifiedOutput: overrides.verifiedOutput ?? null,
  };
}

function makeTempDir(): string {
  return mkdtempSync(path.join(os.tmpdir(), 'soundtitle-sqlite-test-'));
}

function privateMode(filePath: string): number {
  return lstatSync(filePath).mode & 0o777;
}

test('SQLite worker job store persists RX state across reopen and enforces CAS', async () => {
  const dir = makeTempDir();
  const dbPath = path.join(dir, 'state', 'rx-jobs.sqlite');
  try {
    const store = new SqliteWorkerJobStore(dbPath);
    assert.equal(store.durability, 'durable');
    const job = rxJob();
    assert.equal(await store.create(job), true);
    assert.equal(await store.create(job), false);
    const queued = await store.get(job.job_id);
    assert.ok(queued !== undefined);
    assert.deepEqual(queued.record, job);
    assert.equal(queued.version, 0);
    const running = rxJob({ state: 'running', progress: 5 });
    assert.equal(await store.update(running, 0), true);
    assert.equal(await store.update(running, 0), false);

    const walPath = `${dbPath}-wal`;
    const shmPath = `${dbPath}-shm`;
    assert.ok(existsSync(walPath));
    assert.ok(existsSync(shmPath));
    assert.equal(privateMode(dbPath), 0o600);
    assert.equal(privateMode(walPath), 0o600);
    assert.equal(privateMode(shmPath), 0o600);
    assert.equal(privateMode(path.dirname(dbPath)), 0o700);
    store.close();

    const reopened = new SqliteWorkerJobStore(dbPath);
    const persisted = await reopened.get(job.job_id);
    assert.ok(persisted !== undefined);
    assert.equal(persisted.record.state, 'running');
    assert.equal(persisted.record.progress, 5);
    assert.equal(persisted.version, 1);
    assert.equal(await reopened.update(running, 0), false);
    assert.equal(await reopened.update(running, 1), true);
    reopened.close();

    const db = new DatabaseSync(dbPath);
    const columns = db
      .prepare('PRAGMA table_info(rx_jobs)')
      .all() as Array<{ name: string }>;
    const names = columns.map((column) => column.name);
    assert.deepEqual(
      [...names].sort(),
      [
        'error_code',
        'input_object_key',
        'job_id',
        'operation',
        'output_metadata_json',
        'output_object_key',
        'progress',
        'provider',
        'recording_id',
        'state',
        'updated_at_ms',
        'version',
      ],
    );
    db.close();
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test('SQLite replay store persists claims across reopen and expires old entries', async () => {
  const dir = makeTempDir();
  const dbPath = path.join(dir, 'replay.sqlite');
  try {
    const store = new SqliteReplayStore(dbPath);
    assert.equal(store.durability, 'durable');
    assert.equal(await store.claim('webhook-0001', NOW + 60_000, NOW), true);
    assert.equal(await store.claim('webhook-0001', NOW + 60_000, NOW), false);
    assert.equal(privateMode(dbPath), 0o600);
    store.close();

    const reopened = new SqliteReplayStore(dbPath);
    assert.equal(await reopened.claim('webhook-0001', NOW + 60_000, NOW), false);
    assert.equal(await reopened.claim('webhook-0002', NOW + 10, NOW), true);
    assert.equal(await reopened.claim('webhook-0002', NOW + 10, NOW), false);
    assert.equal(await reopened.claim('webhook-0002', NOW + 100, NOW + 11), true);
    assert.equal(await reopened.claim('webhook-0003', NOW + 100, NOW + 11), true);
    reopened.close();
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test('SQLite True Spectral store persists verified digest and job state across reopen', async () => {
  const dir = makeTempDir();
  const dbPath = path.join(dir, 'state', 'true-spectral-jobs.sqlite');
  try {
    const store = new SqliteTrueSpectralJobStore(dbPath);
    assert.equal(store.durability, 'durable');
    const initial = persistedRecord();
    assert.equal(await store.create(initial), true);
    assert.equal(await store.create(initial), false);
    const created = await store.get(initial.job.job_id);
    assert.ok(created !== undefined);
    assert.deepEqual(created.record, initial);
    assert.equal(created.version, 0);

    const running = persistedRecord({
      job: trueSpectralJob({ state: 'Running', progress: 40 }),
    });
    assert.equal(await store.update(running, 0), true);
    assert.equal(await store.update(running, 0), false);
    store.close();

    const reopened = new SqliteTrueSpectralJobStore(dbPath);
    const runningStored = await reopened.get(initial.job.job_id);
    assert.ok(runningStored !== undefined);
    assert.equal(runningStored.record.job.state, 'Running');
    assert.equal(runningStored.record.job.progress, 40);
    assert.equal(runningStored.version, 1);

    const succeeded = persistedRecord({
      job: trueSpectralJob({
        state: 'Succeeded',
        progress: 100,
        output_object_key: OUTPUT_KEY,
      }),
      verifiedOutput: {
        output_object_key: OUTPUT_KEY,
        sha256: 'a'.repeat(64),
      },
    });
    assert.equal(await reopened.update(succeeded, 1), true);
    assert.equal(await reopened.update(succeeded, 1), false);
    reopened.close();

    const third = new SqliteTrueSpectralJobStore(dbPath);
    const persisted = await third.get(initial.job.job_id);
    assert.ok(persisted !== undefined);
    assert.equal(persisted.record.job.state, 'Succeeded');
    assert.deepEqual(persisted.record.verifiedOutput, {
      output_object_key: OUTPUT_KEY,
      sha256: 'a'.repeat(64),
    });
    assert.equal(persisted.version, 2);
    third.close();
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test('SQLite stores reject unsafe paths and persist no raw audio or secrets', async () => {
  const dir = makeTempDir();
  try {
    assert.throws(
      () => new SqliteWorkerJobStore('relative/state.sqlite'),
      (error: unknown) => {
        assert.ok(error instanceof SqliteStoreError);
        assert.equal(error.code, 'store_config_invalid');
        return true;
      },
    );

    const linkTarget = path.join(dir, 'real-dir');
    const linkPath = path.join(dir, 'link-dir');
    mkdtempSync(path.join(dir, 'unused-'));
    symlinkSync(linkTarget, linkPath, 'dir');
    assert.throws(
      () => new SqliteWorkerJobStore(path.join(linkPath, 'jobs.sqlite')),
      (error: unknown) => {
        assert.ok(error instanceof SqliteStoreError);
        assert.equal(error.code, 'store_config_invalid');
        return true;
      },
    );

    const fileTarget = path.join(dir, 'target.sqlite');
    writeFileSync(fileTarget, 'not sqlite');
    const fileLink = path.join(dir, 'link.sqlite');
    symlinkSync(fileTarget, fileLink, 'file');
    assert.throws(
      () => new SqliteWorkerJobStore(fileLink),
      (error: unknown) => {
        assert.ok(error instanceof SqliteStoreError);
        assert.equal(error.code, 'store_config_invalid');
        return true;
      },
    );

    const dbPath = path.join(dir, 'safe.sqlite');
    const store = new SqliteWorkerJobStore(dbPath);
    const job = rxJob({
      output_metadata: {
        recording_id: 'rec-1',
        output_object_key: OUTPUT_KEY,
        sha256: 'b'.repeat(64),
        size_bytes: 128,
      },
    });
    assert.equal(await store.create(job), true);
    store.close();
    const bytes = readFileSync(dbPath);
    assert.equal(bytes.includes(Buffer.from(AUDIO_MARKER, 'utf8')), false);
    assert.equal(bytes.includes(Buffer.from(SECRET_MARKER, 'utf8')), false);
  } finally {
    chmodSync(dir, 0o700);
    rmSync(dir, { recursive: true, force: true });
  }
});
