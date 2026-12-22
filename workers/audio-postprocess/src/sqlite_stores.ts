import {
  chmodSync,
  closeSync,
  constants as fsConstants,
  lstatSync,
  mkdirSync,
  openSync,
  statSync,
} from 'node:fs';
import * as path from 'node:path';
import { DatabaseSync } from 'node:sqlite';
import type { ReplayStore } from './callback_envelope.js';
import type {
  RxJobRecord,
  RxJobState,
  RxOutputMetadata,
} from './rx_worker.js';
import type { PersistedJobRecord } from './true_spectral_client.js';
import type {
  StoredWorkerJob,
  WorkerJobStore,
} from './worker_job_store.js';

export class SqliteStoreError extends Error {
  readonly code: 'store_config_invalid' | 'store_unavailable';

  constructor(code: 'store_config_invalid' | 'store_unavailable') {
    super(
      code === 'store_config_invalid'
        ? 'SQLite store configuration is invalid'
        : 'SQLite store operation failed',
    );
    this.name = 'SqliteStoreError';
    this.code = code;
  }
}

const HEX_64 = /^[0-9a-f]{64}$/;
const JOB_ID = /^[A-Za-z0-9][A-Za-z0-9._:-]{0,127}$/;
const RECORDING_ID = /^[A-Za-z0-9][A-Za-z0-9._-]{0,127}$/;
const OBJECT_KEY = /^[A-Za-z0-9][A-Za-z0-9._-]{0,127}(\/[A-Za-z0-9][A-Za-z0-9._-]{0,127}){0,15}$/;
const ERROR_CODE = /^[a-z][a-z0-9_]{0,63}$/;
const RX_OPERATIONS = new Set(['denoise', 'voice_isolation']);
const RX_STATES = new Set<RxJobState>([
  'queued',
  'running',
  'succeeded',
  'failed',
  'cancelled',
]);
const TRUE_SPECTRAL_OPERATIONS = new Set(['spectral_rescue', 'custom']);
const TRUE_SPECTRAL_STATES = new Set([
  'Submitted',
  'Running',
  'Succeeded',
  'Failed',
  'Cancelled',
]);

function hasErrno(error: unknown, code: string): boolean {
  return (
    typeof error === 'object' &&
    error !== null &&
    'code' in error &&
    (error as { code?: unknown }).code === code
  );
}

function isPlainRecord(value: unknown): value is Record<string, unknown> {
  if (typeof value !== 'object' || value === null || Array.isArray(value)) {
    return false;
  }
  const prototype = Object.getPrototypeOf(value);
  return prototype === Object.prototype || prototype === null;
}

function isSafeObjectKey(value: string): boolean {
  if (value.length === 0 || value.length > 512 || !OBJECT_KEY.test(value)) {
    return false;
  }
  return value
    .split('/')
    .every(
      (segment) =>
        segment.length > 0 && segment !== '.' && segment !== '..',
    );
}

function secureDatabaseFiles(dbPath: string): void {
  for (const filePath of [dbPath, `${dbPath}-wal`, `${dbPath}-shm`]) {
    try {
      chmodSync(filePath, 0o600);
    } catch (error) {
      if (!hasErrno(error, 'ENOENT')) {
        throw new SqliteStoreError('store_config_invalid');
      }
    }
  }
}

function openPrivateSqliteDatabase(rawPath: string): {
  db: DatabaseSync;
  dbPath: string;
} {
  if (
    typeof rawPath !== 'string' ||
    rawPath.length === 0 ||
    rawPath.length > 4_096 ||
    rawPath.includes('\0') ||
    /[\r\n]/.test(rawPath) ||
    !path.isAbsolute(rawPath)
  ) {
    throw new SqliteStoreError('store_config_invalid');
  }
  const dbPath = path.resolve(rawPath);
  const directory = path.dirname(dbPath);
  try {
    let directoryStat;
    try {
      directoryStat = lstatSync(directory);
    } catch (error) {
      if (!hasErrno(error, 'ENOENT')) {
        throw error;
      }
      mkdirSync(directory, { recursive: true, mode: 0o700 });
      directoryStat = lstatSync(directory);
    }
    if (directoryStat.isSymbolicLink() || !directoryStat.isDirectory()) {
      throw new Error('invalid database directory');
    }
    try {
      const existing = lstatSync(dbPath);
      if (existing.isSymbolicLink() || !existing.isFile()) {
        throw new Error('invalid database file');
      }
    } catch (error) {
      if (!hasErrno(error, 'ENOENT')) {
        throw error;
      }
    }
    const noFollow =
      typeof fsConstants.O_NOFOLLOW === 'number'
        ? fsConstants.O_NOFOLLOW
        : 0;
    let fd: number | undefined;
    try {
      fd = openSync(
        dbPath,
        fsConstants.O_RDWR | fsConstants.O_CREAT | noFollow,
        0o600,
      );
      closeSync(fd);
      fd = undefined;
    } finally {
      if (fd !== undefined) {
        closeSync(fd);
      }
    }
    const fileStat = statSync(dbPath);
    if (!fileStat.isFile()) {
      throw new Error('invalid database file');
    }
    chmodSync(dbPath, 0o600);
  } catch (error) {
    if (error instanceof SqliteStoreError) {
      throw error;
    }
    throw new SqliteStoreError('store_config_invalid');
  }

  let db: DatabaseSync | undefined;
  try {
    db = new DatabaseSync(dbPath, {
      timeout: 5_000,
      enableForeignKeyConstraints: true,
    });
    db.exec('PRAGMA journal_mode = WAL;');
    db.exec('PRAGMA synchronous = FULL;');
    db.exec('PRAGMA busy_timeout = 5000;');
    db.exec('PRAGMA temp_store = MEMORY;');
    secureDatabaseFiles(dbPath);
    return { db, dbPath };
  } catch (error) {
    if (db !== undefined) {
      try {
        db.close();
      } catch {
        // Ignore close errors while reporting the stable store failure.
      }
    }
    if (error instanceof SqliteStoreError) {
      throw error;
    }
    throw new SqliteStoreError('store_unavailable');
  }
}

function inImmediateTransaction<T>(
  db: DatabaseSync,
  operation: () => T,
): T {
  db.exec('BEGIN IMMEDIATE');
  try {
    const result = operation();
    db.exec('COMMIT');
    return result;
  } catch (error) {
    try {
      db.exec('ROLLBACK');
    } catch {
      // Preserve the original transaction failure.
    }
    throw error;
  }
}

function sanitizeOutputMetadata(
  value: unknown,
  recordingId: string,
  outputObjectKey: string,
): RxOutputMetadata {
  if (!isPlainRecord(value)) {
    throw new SqliteStoreError('store_unavailable');
  }
  if (
    value.recording_id !== recordingId ||
    value.output_object_key !== outputObjectKey ||
    typeof value.sha256 !== 'string' ||
    !HEX_64.test(value.sha256) ||
    typeof value.size_bytes !== 'number' ||
    !Number.isSafeInteger(value.size_bytes) ||
    value.size_bytes <= 0
  ) {
    throw new SqliteStoreError('store_unavailable');
  }
  return {
    recording_id: recordingId,
    output_object_key: outputObjectKey,
    sha256: value.sha256,
    size_bytes: value.size_bytes,
  };
}

function sanitizeRxJob(job: RxJobRecord): RxJobRecord {
  if (typeof job !== 'object' || job === null || Array.isArray(job)) {
    throw new SqliteStoreError('store_unavailable');
  }
  if (
    typeof job.job_id !== 'string' ||
    !JOB_ID.test(job.job_id) ||
    job.provider !== 'rx-cli' ||
    typeof job.operation !== 'string' ||
    !RX_OPERATIONS.has(job.operation) ||
    typeof job.recording_id !== 'string' ||
    !RECORDING_ID.test(job.recording_id) ||
    typeof job.input_object_key !== 'string' ||
    !isSafeObjectKey(job.input_object_key) ||
    typeof job.output_object_key !== 'string' ||
    !isSafeObjectKey(job.output_object_key) ||
    typeof job.state !== 'string' ||
    !RX_STATES.has(job.state as RxJobState) ||
    typeof job.progress !== 'number' ||
    !Number.isSafeInteger(job.progress) ||
    job.progress < 0 ||
    job.progress > 100 ||
    typeof job.updated_at_ms !== 'number' ||
    !Number.isSafeInteger(job.updated_at_ms) ||
    job.updated_at_ms < 0 ||
    (job.error_code !== null &&
      (typeof job.error_code !== 'string' ||
        !ERROR_CODE.test(job.error_code)))
  ) {
    throw new SqliteStoreError('store_unavailable');
  }
  let outputMetadata: RxOutputMetadata | null = null;
  if (job.output_metadata !== null) {
    outputMetadata = sanitizeOutputMetadata(
      job.output_metadata,
      job.recording_id,
      job.output_object_key,
    );
  }
  return {
    job_id: job.job_id,
    provider: 'rx-cli',
    operation: job.operation as RxJobRecord['operation'],
    recording_id: job.recording_id,
    input_object_key: job.input_object_key,
    output_object_key: job.output_object_key,
    state: job.state as RxJobState,
    progress: job.progress,
    output_metadata: outputMetadata,
    error_code: job.error_code,
    updated_at_ms: job.updated_at_ms,
  };
}

function sanitizePersistedRecord(record: PersistedJobRecord): PersistedJobRecord {
  if (typeof record !== 'object' || record === null || Array.isArray(record)) {
    throw new SqliteStoreError('store_unavailable');
  }
  const job = record.job;
  const request = record.request;
  if (
    typeof job !== 'object' ||
    job === null ||
    Array.isArray(job) ||
    typeof job.job_id !== 'string' ||
    !JOB_ID.test(job.job_id) ||
    job.provider !== 'true-spectral' ||
    typeof job.operation !== 'string' ||
    !TRUE_SPECTRAL_OPERATIONS.has(job.operation) ||
    typeof job.state !== 'string' ||
    !TRUE_SPECTRAL_STATES.has(job.state) ||
    typeof job.progress !== 'number' ||
    !Number.isSafeInteger(job.progress) ||
    job.progress < 0 ||
    job.progress > 100 ||
    (job.output_object_key !== null &&
      (typeof job.output_object_key !== 'string' ||
        !isSafeObjectKey(job.output_object_key))) ||
    (job.error_code !== null &&
      (typeof job.error_code !== 'string' ||
        !ERROR_CODE.test(job.error_code))) ||
    typeof job.updated_at_ms !== 'number' ||
    !Number.isSafeInteger(job.updated_at_ms) ||
    job.updated_at_ms < 0 ||
    typeof record.expectedOutputKey !== 'string' ||
    !isSafeObjectKey(record.expectedOutputKey) ||
    typeof request !== 'object' ||
    request === null ||
    Array.isArray(request) ||
    request.protocol_version !== '1.0' ||
    request.provider !== 'true-spectral' ||
    request.operation !== job.operation ||
    typeof request.recording_id !== 'string' ||
    !RECORDING_ID.test(request.recording_id) ||
    typeof request.input_object_key !== 'string' ||
    !isSafeObjectKey(request.input_object_key) ||
    request.output_object_key !== record.expectedOutputKey ||
    !isPlainRecord(request.parameters) ||
    (request.callback_url !== undefined &&
      request.callback_url !== null &&
      typeof request.callback_url !== 'string')
  ) {
    throw new SqliteStoreError('store_unavailable');
  }
  let parametersJson: string;
  try {
    parametersJson = JSON.stringify(request.parameters);
  } catch {
    throw new SqliteStoreError('store_unavailable');
  }
  if (parametersJson === undefined) {
    throw new SqliteStoreError('store_unavailable');
  }
  let verifiedOutput: PersistedJobRecord['verifiedOutput'] = null;
  if (record.verifiedOutput !== null) {
    const verified: unknown = record.verifiedOutput;
    if (
      !isPlainRecord(verified) ||
      Object.keys(verified).length !== 2 ||
      verified.output_object_key !== record.expectedOutputKey ||
      typeof verified.sha256 !== 'string' ||
      !HEX_64.test(verified.sha256)
    ) {
      throw new SqliteStoreError('store_unavailable');
    }
    verifiedOutput = {
      output_object_key: record.expectedOutputKey,
      sha256: verified.sha256,
    };
  }
  const normalizedRequest: PersistedJobRecord['request'] = {
    protocol_version: '1.0',
    recording_id: request.recording_id,
    input_object_key: request.input_object_key,
    output_object_key: record.expectedOutputKey,
    provider: 'true-spectral',
    operation: job.operation as PersistedJobRecord['request']['operation'],
    parameters: JSON.parse(parametersJson) as Record<string, unknown>,
  };
  if (
    request.callback_url !== undefined &&
    request.callback_url !== null
  ) {
    normalizedRequest.callback_url = request.callback_url;
  }
  return {
    job: {
      job_id: job.job_id,
      provider: 'true-spectral',
      operation: job.operation as PersistedJobRecord['job']['operation'],
      state: job.state as PersistedJobRecord['job']['state'],
      progress: job.progress,
      output_object_key: job.output_object_key,
      error_code: job.error_code,
      updated_at_ms: job.updated_at_ms,
    },
    expectedOutputKey: record.expectedOutputKey,
    request: normalizedRequest,
    verifiedOutput,
  };
}

function requireString(
  row: Record<string, unknown>,
  key: string,
): string {
  const value = row[key];
  if (typeof value !== 'string') {
    throw new SqliteStoreError('store_unavailable');
  }
  return value;
}

function optionalString(
  row: Record<string, unknown>,
  key: string,
): string | null {
  const value = row[key];
  if (value === null) {
    return null;
  }
  if (typeof value !== 'string') {
    throw new SqliteStoreError('store_unavailable');
  }
  return value;
}

function requireInteger(
  row: Record<string, unknown>,
  key: string,
): number {
  const value = row[key];
  if (typeof value !== 'number' || !Number.isSafeInteger(value)) {
    throw new SqliteStoreError('store_unavailable');
  }
  return value;
}

export class SqliteReplayStore implements ReplayStore {
  readonly durability = 'durable' as const;
  private readonly db: DatabaseSync;
  private readonly dbPath: string;
  private closed = false;

  constructor(dbPath: string) {
    const opened = openPrivateSqliteDatabase(dbPath);
    this.db = opened.db;
    this.dbPath = opened.dbPath;
    try {
      this.db.exec(`
        CREATE TABLE IF NOT EXISTS webhook_replay_claims (
          webhook_id TEXT PRIMARY KEY,
          expires_at_ms INTEGER NOT NULL
        );
      `);
      secureDatabaseFiles(this.dbPath);
    } catch {
      this.close();
      throw new SqliteStoreError('store_unavailable');
    }
  }

  async claim(
    webhookId: string,
    expiresAtMs: number,
    nowMs: number,
  ): Promise<boolean> {
    if (
      typeof webhookId !== 'string' ||
      webhookId.length === 0 ||
      webhookId.length > 128 ||
      !Number.isSafeInteger(expiresAtMs) ||
      expiresAtMs < 0 ||
      !Number.isSafeInteger(nowMs) ||
      nowMs < 0
    ) {
      return false;
    }
    try {
      const claimed = inImmediateTransaction(this.db, () => {
        this.db
          .prepare(
            'DELETE FROM webhook_replay_claims WHERE expires_at_ms <= ?',
          )
          .run(nowMs);
        const result = this.db
          .prepare(
            'INSERT OR IGNORE INTO webhook_replay_claims (webhook_id, expires_at_ms) VALUES (?, ?)',
          )
          .run(webhookId, expiresAtMs);
        return Number(result.changes) === 1;
      });
      secureDatabaseFiles(this.dbPath);
      return claimed;
    } catch (error) {
      if (error instanceof SqliteStoreError) {
        throw error;
      }
      throw new SqliteStoreError('store_unavailable');
    }
  }

  close(): void {
    if (!this.closed) {
      this.closed = true;
      this.db.close();
    }
  }
}

export class SqliteWorkerJobStore implements WorkerJobStore<RxJobRecord> {
  readonly durability = 'durable' as const;
  private readonly db: DatabaseSync;
  private readonly dbPath: string;
  private closed = false;

  constructor(dbPath: string) {
    const opened = openPrivateSqliteDatabase(dbPath);
    this.db = opened.db;
    this.dbPath = opened.dbPath;
    try {
      this.db.exec(`
        CREATE TABLE IF NOT EXISTS rx_jobs (
          job_id TEXT PRIMARY KEY,
          provider TEXT NOT NULL,
          operation TEXT NOT NULL,
          recording_id TEXT NOT NULL,
          input_object_key TEXT NOT NULL,
          output_object_key TEXT NOT NULL,
          state TEXT NOT NULL,
          progress INTEGER NOT NULL,
          output_metadata_json TEXT,
          error_code TEXT,
          updated_at_ms INTEGER NOT NULL,
          version INTEGER NOT NULL
        );
      `);
      secureDatabaseFiles(this.dbPath);
    } catch {
      this.close();
      throw new SqliteStoreError('store_unavailable');
    }
  }

  async create(job: RxJobRecord): Promise<boolean> {
    const stored = sanitizeRxJob(job);
    const metadataJson =
      stored.output_metadata === null
        ? null
        : JSON.stringify(stored.output_metadata);
    try {
      const created = inImmediateTransaction(this.db, () => {
        const result = this.db
          .prepare(
            `INSERT OR IGNORE INTO rx_jobs (
              job_id, provider, operation, recording_id, input_object_key,
              output_object_key, state, progress, output_metadata_json,
              error_code, updated_at_ms, version
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, 0)`,
          )
          .run(
            stored.job_id,
            stored.provider,
            stored.operation,
            stored.recording_id,
            stored.input_object_key,
            stored.output_object_key,
            stored.state,
            stored.progress,
            metadataJson,
            stored.error_code,
            stored.updated_at_ms,
          );
        return Number(result.changes) === 1;
      });
      secureDatabaseFiles(this.dbPath);
      return created;
    } catch (error) {
      if (error instanceof SqliteStoreError) {
        throw error;
      }
      throw new SqliteStoreError('store_unavailable');
    }
  }

  async get(jobId: string): Promise<StoredWorkerJob<RxJobRecord> | undefined> {
    if (typeof jobId !== 'string' || !JOB_ID.test(jobId)) {
      return undefined;
    }
    try {
      const row = this.db
        .prepare('SELECT * FROM rx_jobs WHERE job_id = ?')
        .get(jobId) as Record<string, unknown> | undefined;
      if (row === undefined) {
        return undefined;
      }
      const id = requireString(row, 'job_id');
      if (id !== jobId) {
        throw new SqliteStoreError('store_unavailable');
      }
      const metadataJson = optionalString(row, 'output_metadata_json');
      let outputMetadata: RxOutputMetadata | null = null;
      if (metadataJson !== null) {
        let parsed: unknown;
        try {
          parsed = JSON.parse(metadataJson);
        } catch {
          throw new SqliteStoreError('store_unavailable');
        }
        outputMetadata = sanitizeOutputMetadata(
          parsed,
          requireString(row, 'recording_id'),
          requireString(row, 'output_object_key'),
        );
      }
      const job: RxJobRecord = sanitizeRxJob({
        job_id: id,
        provider: requireString(row, 'provider') as 'rx-cli',
        operation: requireString(
          row,
          'operation',
        ) as RxJobRecord['operation'],
        recording_id: requireString(row, 'recording_id'),
        input_object_key: requireString(row, 'input_object_key'),
        output_object_key: requireString(row, 'output_object_key'),
        state: requireString(row, 'state') as RxJobState,
        progress: requireInteger(row, 'progress'),
        output_metadata: outputMetadata,
        error_code: optionalString(row, 'error_code'),
        updated_at_ms: requireInteger(row, 'updated_at_ms'),
      });
      const version = requireInteger(row, 'version');
      if (version < 0) {
        throw new SqliteStoreError('store_unavailable');
      }
      return { record: job, version };
    } catch (error) {
      if (error instanceof SqliteStoreError) {
        throw error;
      }
      throw new SqliteStoreError('store_unavailable');
    }
  }

  async update(
    job: RxJobRecord,
    expectedVersion: number,
  ): Promise<boolean> {
    if (
      !Number.isSafeInteger(expectedVersion) ||
      expectedVersion < 0
    ) {
      return false;
    }
    const stored = sanitizeRxJob(job);
    const metadataJson =
      stored.output_metadata === null
        ? null
        : JSON.stringify(stored.output_metadata);
    try {
      const updated = inImmediateTransaction(this.db, () => {
        const result = this.db
          .prepare(
            `UPDATE rx_jobs SET
              provider = ?, operation = ?, recording_id = ?,
              input_object_key = ?, output_object_key = ?, state = ?,
              progress = ?, output_metadata_json = ?, error_code = ?,
              updated_at_ms = ?, version = version + 1
             WHERE job_id = ? AND version = ?`,
          )
          .run(
            stored.provider,
            stored.operation,
            stored.recording_id,
            stored.input_object_key,
            stored.output_object_key,
            stored.state,
            stored.progress,
            metadataJson,
            stored.error_code,
            stored.updated_at_ms,
            stored.job_id,
            expectedVersion,
          );
        return Number(result.changes) === 1;
      });
      secureDatabaseFiles(this.dbPath);
      return updated;
    } catch (error) {
      if (error instanceof SqliteStoreError) {
        throw error;
      }
      throw new SqliteStoreError('store_unavailable');
    }
  }

  close(): void {
    if (!this.closed) {
      this.closed = true;
      this.db.close();
    }
  }
}

export class SqliteTrueSpectralJobStore implements WorkerJobStore<PersistedJobRecord> {
  readonly durability = 'durable' as const;
  private readonly db: DatabaseSync;
  private readonly dbPath: string;
  private closed = false;

  constructor(dbPath: string) {
    const opened = openPrivateSqliteDatabase(dbPath);
    this.db = opened.db;
    this.dbPath = opened.dbPath;
    try {
      this.db.exec(`
        CREATE TABLE IF NOT EXISTS true_spectral_jobs (
          job_id TEXT PRIMARY KEY,
          provider TEXT NOT NULL,
          operation TEXT NOT NULL,
          state TEXT NOT NULL,
          progress INTEGER NOT NULL,
          output_object_key TEXT,
          error_code TEXT,
          updated_at_ms INTEGER NOT NULL,
          expected_output_key TEXT NOT NULL,
          recording_id TEXT NOT NULL,
          input_object_key TEXT NOT NULL,
          request_parameters_json TEXT NOT NULL,
          request_callback_url TEXT,
          verified_output_key TEXT,
          verified_sha256 TEXT,
          version INTEGER NOT NULL
        );
      `);
      secureDatabaseFiles(this.dbPath);
    } catch {
      this.close();
      throw new SqliteStoreError('store_unavailable');
    }
  }

  async get(jobId: string): Promise<StoredWorkerJob<PersistedJobRecord> | undefined> {
    if (typeof jobId !== 'string' || !JOB_ID.test(jobId)) {
      return undefined;
    }
    try {
      const row = this.db
        .prepare('SELECT * FROM true_spectral_jobs WHERE job_id = ?')
        .get(jobId) as Record<string, unknown> | undefined;
      if (row === undefined) {
        return undefined;
      }
      const id = requireString(row, 'job_id');
      if (id !== jobId) {
        throw new SqliteStoreError('store_unavailable');
      }
      const expectedOutputKey = requireString(row, 'expected_output_key');
      const parametersJson = requireString(row, 'request_parameters_json');
      let parsedParameters: unknown;
      try {
        parsedParameters = JSON.parse(parametersJson);
      } catch {
        throw new SqliteStoreError('store_unavailable');
      }
      if (!isPlainRecord(parsedParameters)) {
        throw new SqliteStoreError('store_unavailable');
      }
      const callbackUrl = optionalString(row, 'request_callback_url');
      const verifiedOutputKey = optionalString(row, 'verified_output_key');
      const verifiedSha = optionalString(row, 'verified_sha256');
      if (
        (verifiedOutputKey === null) !== (verifiedSha === null)
      ) {
        throw new SqliteStoreError('store_unavailable');
      }
      const request: PersistedJobRecord['request'] = {
        protocol_version: '1.0',
        recording_id: requireString(row, 'recording_id'),
        input_object_key: requireString(row, 'input_object_key'),
        output_object_key: expectedOutputKey,
        provider: 'true-spectral',
        operation: requireString(
          row,
          'operation',
        ) as PersistedJobRecord['request']['operation'],
        parameters: parsedParameters,
      };
      if (callbackUrl !== null) {
        request.callback_url = callbackUrl;
      }
      const record = sanitizePersistedRecord({
        job: {
          job_id: id,
          provider: 'true-spectral',
          operation: requireString(
            row,
            'operation',
          ) as PersistedJobRecord['job']['operation'],
          state: requireString(
            row,
            'state',
          ) as PersistedJobRecord['job']['state'],
          progress: requireInteger(row, 'progress'),
          output_object_key: optionalString(row, 'output_object_key'),
          error_code: optionalString(row, 'error_code'),
          updated_at_ms: requireInteger(row, 'updated_at_ms'),
        },
        expectedOutputKey,
        request,
        verifiedOutput:
          verifiedOutputKey === null || verifiedSha === null
            ? null
            : {
                output_object_key: verifiedOutputKey,
                sha256: verifiedSha,
              },
      });
      const version = requireInteger(row, 'version');
      if (version < 0) {
        throw new SqliteStoreError('store_unavailable');
      }
      return { record, version };
    } catch (error) {
      if (error instanceof SqliteStoreError) {
        throw error;
      }
      throw new SqliteStoreError('store_unavailable');
    }
  }

  async create(record: PersistedJobRecord): Promise<boolean> {
    const stored = sanitizePersistedRecord(record);
    try {
      const created = inImmediateTransaction(this.db, () => {
        const result = this.db
          .prepare(
            `INSERT OR IGNORE INTO true_spectral_jobs (
              job_id, provider, operation, state, progress,
              output_object_key, error_code, updated_at_ms,
              expected_output_key, recording_id, input_object_key,
              request_parameters_json, request_callback_url,
              verified_output_key, verified_sha256, version
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, 0)`,
          )
          .run(
            stored.job.job_id,
            stored.job.provider,
            stored.job.operation,
            stored.job.state,
            stored.job.progress,
            stored.job.output_object_key,
            stored.job.error_code,
            stored.job.updated_at_ms,
            stored.expectedOutputKey,
            stored.request.recording_id,
            stored.request.input_object_key,
            JSON.stringify(stored.request.parameters),
            stored.request.callback_url ?? null,
            stored.verifiedOutput?.output_object_key ?? null,
            stored.verifiedOutput?.sha256 ?? null,
          );
        return Number(result.changes) === 1;
      });
      secureDatabaseFiles(this.dbPath);
      return created;
    } catch (error) {
      if (error instanceof SqliteStoreError) {
        throw error;
      }
      throw new SqliteStoreError('store_unavailable');
    }
  }

  async update(
    nextRecord: PersistedJobRecord,
    expectedVersion: number,
  ): Promise<boolean> {
    if (!Number.isSafeInteger(expectedVersion) || expectedVersion < 0) {
      return false;
    }
    const stored = sanitizePersistedRecord(nextRecord);
    const jobId = stored.job.job_id;
    if (!JOB_ID.test(jobId)) {
      return false;
    }
    try {
      const updated = inImmediateTransaction(this.db, () => {
        const result = this.db
          .prepare(
            `UPDATE true_spectral_jobs SET
              provider = ?, operation = ?, state = ?, progress = ?,
              output_object_key = ?, error_code = ?, updated_at_ms = ?,
              expected_output_key = ?, recording_id = ?,
              input_object_key = ?, request_parameters_json = ?,
              request_callback_url = ?, verified_output_key = ?,
              verified_sha256 = ?, version = version + 1
             WHERE job_id = ? AND version = ?`,
          )
          .run(
            stored.job.provider,
            stored.job.operation,
            stored.job.state,
            stored.job.progress,
            stored.job.output_object_key,
            stored.job.error_code,
            stored.job.updated_at_ms,
            stored.expectedOutputKey,
            stored.request.recording_id,
            stored.request.input_object_key,
            JSON.stringify(stored.request.parameters),
            stored.request.callback_url ?? null,
            stored.verifiedOutput?.output_object_key ?? null,
            stored.verifiedOutput?.sha256 ?? null,
            stored.job.job_id,
            expectedVersion,
          );
        return Number(result.changes) === 1;
      });
      secureDatabaseFiles(this.dbPath);
      return updated;
    } catch (error) {
      if (error instanceof SqliteStoreError) {
        throw error;
      }
      throw new SqliteStoreError('store_unavailable');
    }
  }

  close(): void {
    if (!this.closed) {
      this.closed = true;
      this.db.close();
    }
  }
}
