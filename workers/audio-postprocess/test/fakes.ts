import { createHash, createHmac } from 'node:crypto';
import assert from 'node:assert/strict';
import type {
  Clock,
  PostProcessState,
  ReplayStore,
  RuntimeSecretProvider,
} from '../src/callback_envelope.js';
import type { PersistedJobRecord } from '../src/true_spectral_client.js';
import type { RxJobRecord } from '../src/rx_worker.js';
import type { WorkerJobStore } from '../src/worker_job_store.js';

export class ManualClock implements Clock {
  private now: number;

  constructor(initialMs = 1_700_000_000_000) {
    this.now = initialMs;
  }

  nowMs(): number {
    return this.now;
  }

  set(nowMs: number): void {
    this.now = nowMs;
  }

  advance(deltaMs: number): void {
    this.now += deltaMs;
  }
}

export class MemorySecretProvider implements RuntimeSecretProvider {
  private readonly secrets = new Map<string, string>();
  readonly reads: string[] = [];
  failReads = false;

  setSecret(name: string, value: string): void {
    this.secrets.set(name, value);
  }

  deleteSecret(name: string): void {
    this.secrets.delete(name);
  }

  getSecret(name: string): string | undefined {
    this.reads.push(name);
    if (this.failReads) {
      throw new Error('secret provider unavailable');
    }
    return this.secrets.get(name);
  }
}

function cloneValue<T>(value: T): T {
  return JSON.parse(JSON.stringify(value)) as T;
}

/** Explicit test-only deterministic replay fake; not for production use. */
export class TestOnlyMemoryReplayStore implements ReplayStore {
  readonly durability = 'durable' as const;
  private readonly seen = new Map<string, number>();
  private readonly maxEntries: number;

  constructor(maxEntries = 10_000) {
    this.maxEntries = maxEntries;
  }

  claim(webhookId: string, expiresAtMs: number, nowMs: number): boolean {
    for (const [key, expiry] of this.seen) {
      if (expiry <= nowMs) {
        this.seen.delete(key);
      }
    }
    if (this.seen.has(webhookId)) {
      return false;
    }
    if (this.seen.size >= this.maxEntries) {
      return false;
    }
    this.seen.set(webhookId, expiresAtMs);
    return true;
  }
}

/** Test-only fake reused across client restarts to model durable replay state. */
export class TestOnlyPersistentReplayStore extends TestOnlyMemoryReplayStore {}

/** Explicit test-only deterministic True Spectral job store fake. */
export class TestOnlyMemoryJobStore
  implements WorkerJobStore<PersistedJobRecord>
{
  readonly durability = 'durable' as const;
  private readonly records = new Map<
    string,
    { record: PersistedJobRecord; version: number }
  >();

  async create(record: PersistedJobRecord): Promise<boolean> {
    const jobId = record.job.job_id;
    if (this.records.has(jobId)) {
      return false;
    }
    this.records.set(jobId, {
      record: cloneValue(record),
      version: 0,
    });
    return true;
  }

  async get(
    jobId: string,
  ): Promise<
    { record: PersistedJobRecord; version: number } | undefined
  > {
    const current = this.records.get(jobId);
    if (current === undefined) {
      return undefined;
    }
    return {
      record: cloneValue(current.record),
      version: current.version,
    };
  }

  async update(
    nextRecord: PersistedJobRecord,
    expectedVersion: number,
  ): Promise<boolean> {
    const jobId = nextRecord.job.job_id;
    const current = this.records.get(jobId);
    if (current === undefined || current.version !== expectedVersion) {
      return false;
    }
    this.records.set(jobId, {
      record: cloneValue(nextRecord),
      version: expectedVersion + 1,
    });
    return true;
  }
}

/** Test-only fake reused across client restarts to model durable job state. */
export class TestOnlyPersistentJobStore extends TestOnlyMemoryJobStore {}

/**
 * Explicit test-only volatile replay fake. It intentionally does not declare
 * durable persistence so production factory rejection paths stay covered.
 */
export class TestOnlyVolatileReplayStore {
  readonly durability = 'process-local' as const;
  claim(_webhookId: string, _expiresAtMs: number, _nowMs: number): boolean {
    return true;
  }
}

/**
 * Explicit test-only volatile job store fake. It intentionally does not
 * declare durable persistence so production factory rejection paths stay covered.
 */
export class TestOnlyVolatileJobStore {
  readonly durability = 'process-local' as const;
  async create(_record: never): Promise<boolean> {
    return true;
  }
  async get(_jobId: string): Promise<undefined> {
    return undefined;
  }
  async update(_record: never, _expectedVersion: number): Promise<boolean> {
    return false;
  }
}

/** Explicit test-only deterministic RX worker job store fake. */
export class TestOnlyWorkerJobStore implements WorkerJobStore<RxJobRecord> {
  readonly durability = 'durable' as const;
  private readonly records = new Map<
    string,
    { record: RxJobRecord; version: number }
  >();

  async create(record: RxJobRecord): Promise<boolean> {
    if (this.records.has(record.job_id)) {
      return false;
    }
    this.records.set(record.job_id, {
      record: cloneValue(record),
      version: 0,
    });
    return true;
  }

  async get(
    jobId: string,
  ): Promise<{ record: RxJobRecord; version: number } | undefined> {
    const current = this.records.get(jobId);
    if (current === undefined) {
      return undefined;
    }
    return {
      record: cloneValue(current.record),
      version: current.version,
    };
  }

  async update(
    nextRecord: RxJobRecord,
    expectedVersion: number,
  ): Promise<boolean> {
    const current = this.records.get(nextRecord.job_id);
    if (current === undefined || current.version !== expectedVersion) {
      return false;
    }
    this.records.set(nextRecord.job_id, {
      record: cloneValue(nextRecord),
      version: expectedVersion + 1,
    });
    return true;
  }
}

/** Test-only fake reused across worker restarts to model durable RX state. */
export class TestOnlyPersistentWorkerJobStore extends TestOnlyWorkerJobStore {}

export interface CallbackBodyInput {
  job_id: string;
  state: PostProcessState;
  progress: number;
  output_object_key: string | null;
  sha256: string | null;
  error_code: string | null;
}

export function signedEnvelope(
  secret: string,
  webhookId: string,
  timestamp: number,
  rawBody: string,
): {
  webhook_id: string;
  timestamp: number;
  body_sha256: string;
  signature: string;
} {
  const bodySha256 = createHash('sha256')
    .update(Buffer.from(rawBody, 'utf8'))
    .digest('hex');
  const signingInput = `v1\n${webhookId}\n${timestamp}\n${bodySha256}`;
  const signature = createHmac('sha256', secret)
    .update(signingInput, 'utf8')
    .digest('hex');
  return {
    webhook_id: webhookId,
    timestamp,
    body_sha256: bodySha256,
    signature,
  };
}

export function callbackJson(body: CallbackBodyInput): string {
  return JSON.stringify(body);
}

export function sha256Text(value: string): string {
  return createHash('sha256').update(value, 'utf8').digest('hex');
}

export async function assertRejectsCode(
  operation: Promise<unknown>,
  expectedCode: string,
): Promise<Error & { code?: unknown }> {
  try {
    await operation;
  } catch (error: unknown) {
    assert.ok(error instanceof Error);
    const coded = error as Error & { code?: unknown };
    assert.equal(coded.code, expectedCode);
    return coded;
  }
  assert.fail('operation should have rejected');
}
