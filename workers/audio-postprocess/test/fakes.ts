import { createHash, createHmac } from 'node:crypto';
import assert from 'node:assert/strict';
import type {
  Clock,
  PostProcessState,
  ReplayStore,
  RuntimeSecretProvider,
} from '../src/callback_envelope.js';
import type {
  JobStateStore,
  PersistedJobRecord,
} from '../src/true_spectral_client.js';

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

export class PersistentFakeReplayStore implements ReplayStore {
  readonly durability = 'durable' as const;
  private readonly claims = new Map<string, number>();

  claim(webhookId: string, expiresAtMs: number, nowMs: number): boolean {
    for (const [key, expiry] of this.claims) {
      if (expiry <= nowMs) {
        this.claims.delete(key);
      }
    }
    if (this.claims.has(webhookId)) {
      return false;
    }
    this.claims.set(webhookId, expiresAtMs);
    return true;
  }
}

export class PersistentFakeJobStateStore implements JobStateStore {
  readonly durability = 'durable' as const;
  private readonly records = new Map<string, string>();

  get(jobId: string): PersistedJobRecord | undefined {
    const raw = this.records.get(jobId);
    return raw === undefined
      ? undefined
      : (JSON.parse(raw) as PersistedJobRecord);
  }

  create(record: PersistedJobRecord): boolean {
    const jobId = record.job.job_id;
    if (this.records.has(jobId)) {
      return false;
    }
    this.records.set(jobId, JSON.stringify(record));
    return true;
  }

  update(record: PersistedJobRecord): boolean {
    const jobId = record.job.job_id;
    if (!this.records.has(jobId)) {
      return false;
    }
    this.records.set(jobId, JSON.stringify(record));
    return true;
  }
}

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
