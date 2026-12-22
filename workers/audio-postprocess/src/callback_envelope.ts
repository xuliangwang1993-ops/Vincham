import { createHash, createHmac, timingSafeEqual } from 'node:crypto';

export type PostProcessState =
  | 'Submitted'
  | 'Running'
  | 'Succeeded'
  | 'Failed'
  | 'Cancelled';

export interface Clock {
  nowMs(): number;
}

export interface RuntimeSecretProvider {
  getSecret(name: string): Promise<string | undefined> | string | undefined;
}

export interface CallbackEnvelope {
  readonly webhook_id: string;
  readonly timestamp: number;
  readonly body_sha256: string;
  readonly signature: string;
}

export interface CallbackBody {
  readonly job_id: string;
  readonly state: PostProcessState;
  readonly progress: number;
  readonly output_object_key: string | null;
  readonly sha256: string | null;
  readonly error_code: string | null;
}

export interface CallbackVerifierConfig {
  readonly secretName: string;
  readonly toleranceMs: number;
  readonly maxBodyBytes: number;
}

export type StoreDurability = 'process-local' | 'durable';

export interface ReplayStore {
  /** Production composition requires stores that explicitly declare 'durable'. */
  readonly durability?: StoreDurability;
  claim(
    webhookId: string,
    expiresAtMs: number,
    nowMs: number,
  ): Promise<boolean> | boolean;
}

/** Process-local replay state for tests and single-process development only. */
export class InMemoryReplayStore implements ReplayStore {
  readonly durability = 'process-local' as const;
  private readonly seen = new Map<string, number>();
  private readonly maxEntries: number;

  constructor(maxEntries = 10_000) {
    if (!Number.isSafeInteger(maxEntries) || maxEntries <= 0) {
      throw new CallbackEnvelopeError('callback_config_invalid');
    }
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

const CALLBACK_MESSAGES: Readonly<Record<string, string>> = Object.freeze({
  callback_config_invalid: 'callback verifier configuration is invalid',
  callback_invalid_envelope: 'callback envelope is invalid',
  callback_secret_unavailable: 'callback verification key is unavailable',
  callback_signature_invalid: 'callback signature is invalid',
  callback_timestamp_invalid: 'callback timestamp is outside the allowed window',
  callback_body_invalid: 'callback body is invalid',
  callback_replayed: 'callback has already been processed',
  callback_unexpected: 'callback verification failed',
});

export class CallbackEnvelopeError extends Error {
  readonly code: string;
  readonly retryable: boolean;

  constructor(code: string, retryable = false) {
    super(CALLBACK_MESSAGES[code] ?? CALLBACK_MESSAGES.callback_unexpected);
    this.name = 'CallbackEnvelopeError';
    this.code = code;
    this.retryable = retryable;
  }
}

const HEX_64 = /^[0-9a-f]{64}$/;
const WEBHOOK_ID = /^[A-Za-z0-9_-]{8,128}$/;
const JOB_ID = /^[A-Za-z0-9][A-Za-z0-9._:-]{0,127}$/;
const ERROR_CODE = /^[a-z][a-z0-9_]{0,63}$/;
const OBJECT_KEY = /^[A-Za-z0-9][A-Za-z0-9._-]{0,127}(\/[A-Za-z0-9][A-Za-z0-9._-]{0,127}){0,15}$/;
const CALLBACK_KEYS = new Set([
  'job_id',
  'state',
  'progress',
  'output_object_key',
  'sha256',
  'error_code',
]);
const VALID_STATES = new Set<PostProcessState>([
  'Submitted',
  'Running',
  'Succeeded',
  'Failed',
  'Cancelled',
]);

function isPlainRecord(value: unknown): value is Record<string, unknown> {
  if (typeof value !== 'object' || value === null || Array.isArray(value)) {
    return false;
  }
  const prototype = Object.getPrototypeOf(value);
  return prototype === Object.prototype || prototype === null;
}

function isSafeObjectKey(value: string): boolean {
  if (value.length === 0 || value.length > 512) {
    return false;
  }
  if (!OBJECT_KEY.test(value)) {
    return false;
  }
  const segments = value.split('/');
  return segments.every(
    (segment) => segment.length > 0 && segment !== '.' && segment !== '..',
  );
}

function constantTimeHexEquals(expectedHex: string, actualHex: string): boolean {
  if (!HEX_64.test(expectedHex) || !HEX_64.test(actualHex)) {
    return false;
  }
  const expected = Buffer.from(expectedHex, 'hex');
  const actual = Buffer.from(actualHex, 'hex');
  if (expected.length !== actual.length) {
    return false;
  }
  return timingSafeEqual(expected, actual);
}

function decodeBodyBytes(rawBody: string | Uint8Array): Buffer {
  if (typeof rawBody === 'string') {
    return Buffer.from(rawBody, 'utf8');
  }
  if (rawBody instanceof Uint8Array) {
    return Buffer.from(rawBody);
  }
  throw new CallbackEnvelopeError('callback_body_invalid');
}

function parseEnvelope(raw: unknown): CallbackEnvelope {
  if (!isPlainRecord(raw)) {
    throw new CallbackEnvelopeError('callback_invalid_envelope');
  }
  const keys = Object.keys(raw);
  if (
    keys.length !== 4 ||
    !keys.every((key) => ['webhook_id', 'timestamp', 'body_sha256', 'signature'].includes(key))
  ) {
    throw new CallbackEnvelopeError('callback_invalid_envelope');
  }
  const webhookId = raw.webhook_id;
  const timestamp = raw.timestamp;
  const bodySha256 = raw.body_sha256;
  const signature = raw.signature;
  if (
    typeof webhookId !== 'string' ||
    !WEBHOOK_ID.test(webhookId) ||
    typeof timestamp !== 'number' ||
    !Number.isSafeInteger(timestamp) ||
    timestamp < 0 ||
    typeof bodySha256 !== 'string' ||
    !HEX_64.test(bodySha256) ||
    typeof signature !== 'string' ||
    !HEX_64.test(signature)
  ) {
    throw new CallbackEnvelopeError('callback_invalid_envelope');
  }
  return {
    webhook_id: webhookId,
    timestamp,
    body_sha256: bodySha256,
    signature,
  };
}

export function validateCallbackBody(raw: unknown): CallbackBody {
  if (!isPlainRecord(raw)) {
    throw new CallbackEnvelopeError('callback_body_invalid');
  }
  const keys = Object.keys(raw);
  if (keys.length !== CALLBACK_KEYS.size || !keys.every((key) => CALLBACK_KEYS.has(key))) {
    throw new CallbackEnvelopeError('callback_body_invalid');
  }
  const jobId = raw.job_id;
  const state = raw.state;
  const progress = raw.progress;
  const outputObjectKey = raw.output_object_key;
  const sha256 = raw.sha256;
  const errorCode = raw.error_code;
  if (
    typeof jobId !== 'string' ||
    !JOB_ID.test(jobId) ||
    typeof state !== 'string' ||
    !VALID_STATES.has(state as PostProcessState) ||
    typeof progress !== 'number' ||
    !Number.isSafeInteger(progress) ||
    progress < 0 ||
    progress > 100 ||
    (outputObjectKey !== null &&
      (typeof outputObjectKey !== 'string' || !isSafeObjectKey(outputObjectKey))) ||
    (sha256 !== null && (typeof sha256 !== 'string' || !HEX_64.test(sha256))) ||
    (errorCode !== null && (typeof errorCode !== 'string' || !ERROR_CODE.test(errorCode)))
  ) {
    throw new CallbackEnvelopeError('callback_body_invalid');
  }
  const typedState = state as PostProcessState;
  if (typedState === 'Succeeded') {
    if (outputObjectKey === null || sha256 === null || errorCode !== null) {
      throw new CallbackEnvelopeError('callback_body_invalid');
    }
  } else if (typedState === 'Failed') {
    if (errorCode === null || sha256 !== null) {
      throw new CallbackEnvelopeError('callback_body_invalid');
    }
  } else if (typedState === 'Cancelled') {
    if (sha256 !== null) {
      throw new CallbackEnvelopeError('callback_body_invalid');
    }
    if (outputObjectKey !== null) {
      throw new CallbackEnvelopeError('callback_body_invalid');
    }
  } else {
    if (sha256 !== null || errorCode !== null || outputObjectKey !== null) {
      throw new CallbackEnvelopeError('callback_body_invalid');
    }
  }
  return {
    job_id: jobId,
    state: typedState,
    progress,
    output_object_key: outputObjectKey,
    sha256,
    error_code: errorCode,
  };
}

export class CallbackEnvelopeVerifier {
  private readonly config: CallbackVerifierConfig;
  private readonly secrets: RuntimeSecretProvider;
  private readonly clock: Clock;
  private readonly replayStore: ReplayStore;

  constructor(
    config: CallbackVerifierConfig,
    dependencies: {
      secrets: RuntimeSecretProvider;
      clock: Clock;
      replayStore: ReplayStore;
    },
  ) {
    if (
      typeof config.secretName !== 'string' ||
      config.secretName.length === 0 ||
      !Number.isSafeInteger(config.toleranceMs) ||
      config.toleranceMs <= 0 ||
      config.toleranceMs > 3_600_000 ||
      !Number.isSafeInteger(config.maxBodyBytes) ||
      config.maxBodyBytes <= 0 ||
      config.maxBodyBytes > 16_777_216 ||
      typeof dependencies !== 'object' ||
      dependencies === null ||
      typeof dependencies.secrets !== 'object' ||
      dependencies.secrets === null ||
      typeof dependencies.secrets.getSecret !== 'function' ||
      typeof dependencies.clock !== 'object' ||
      dependencies.clock === null ||
      typeof dependencies.clock.nowMs !== 'function' ||
      typeof dependencies.replayStore !== 'object' ||
      dependencies.replayStore === null ||
      typeof dependencies.replayStore.claim !== 'function'
    ) {
      throw new CallbackEnvelopeError('callback_config_invalid');
    }
    this.config = { ...config };
    this.secrets = dependencies.secrets;
    this.clock = dependencies.clock;
    this.replayStore = dependencies.replayStore;
  }

  async verify(rawEnvelope: unknown, rawBody: string | Uint8Array): Promise<CallbackBody> {
    const envelope = parseEnvelope(rawEnvelope);
    const bodyBytes = decodeBodyBytes(rawBody);
    if (bodyBytes.length === 0 || bodyBytes.length > this.config.maxBodyBytes) {
      throw new CallbackEnvelopeError('callback_body_invalid');
    }
    const nowMs = this.clock.nowMs();
    if (!Number.isSafeInteger(nowMs) || nowMs < 0) {
      throw new CallbackEnvelopeError('callback_timestamp_invalid');
    }
    const delta = Math.abs(nowMs - envelope.timestamp);
    if (!Number.isSafeInteger(delta) || delta > this.config.toleranceMs) {
      throw new CallbackEnvelopeError('callback_timestamp_invalid');
    }

    let secret: string | undefined;
    try {
      secret = await this.secrets.getSecret(this.config.secretName);
    } catch {
      throw new CallbackEnvelopeError('callback_secret_unavailable', true);
    }
    if (typeof secret !== 'string' || secret.length === 0) {
      throw new CallbackEnvelopeError('callback_secret_unavailable', true);
    }

    const signingInput = `v1\n${envelope.webhook_id}\n${envelope.timestamp}\n${envelope.body_sha256}`;
    const expectedSignature = createHmac('sha256', secret)
      .update(signingInput, 'utf8')
      .digest('hex');
    if (!constantTimeHexEquals(expectedSignature, envelope.signature)) {
      throw new CallbackEnvelopeError('callback_signature_invalid');
    }

    const actualBodySha = createHash('sha256').update(bodyBytes).digest('hex');
    if (!constantTimeHexEquals(actualBodySha, envelope.body_sha256)) {
      throw new CallbackEnvelopeError('callback_body_invalid');
    }

    const decoder = new TextDecoder('utf-8', { fatal: true });
    let parsed: unknown;
    try {
      parsed = JSON.parse(decoder.decode(bodyBytes));
    } catch {
      throw new CallbackEnvelopeError('callback_body_invalid');
    }
    const body = validateCallbackBody(parsed);

    const claimed = await this.replayStore.claim(
      envelope.webhook_id,
      envelope.timestamp + this.config.toleranceMs,
      nowMs,
    );
    if (!claimed) {
      throw new CallbackEnvelopeError('callback_replayed');
    }
    return body;
  }
}
