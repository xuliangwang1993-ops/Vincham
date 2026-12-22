import { createRequire } from 'node:module';
import { Ajv2020, type ValidateFunction } from 'ajv/dist/2020.js';
import type { FormatsPlugin } from 'ajv-formats';
import {
  CallbackEnvelopeVerifier,
  CallbackEnvelopeError,
  type CallbackBody,
  type Clock,
  type PostProcessState,
  type ReplayStore,
  type RuntimeSecretProvider,
  type StoreDurability,
} from './callback_envelope.js';

/**
 * True Spectral v1 orchestration client.
 *
 * Persistence is explicit: job records (including verified output metadata)
 * and webhook replay claims are stored through injected JobStateStore and
 * ReplayStore adapters. This module ships no durable backend; using
 * InMemoryJobStateStore/InMemoryReplayStore makes the client process-local and
 * loses state on restart. Production composition must use
 * createProductionTrueSpectralClient(), which rejects stores that do not
 * explicitly declare durability: 'durable'.
 */

export type TrueSpectralOperation = 'spectral_rescue' | 'custom';

export interface PostProcessRequest {
  protocol_version: '1.0';
  recording_id: string;
  input_object_key: string;
  output_object_key: string;
  provider: 'true-spectral';
  operation: TrueSpectralOperation;
  parameters: Record<string, unknown>;
  callback_url?: string | null;
}

export interface PostProcessJob {
  job_id: string;
  provider: 'true-spectral';
  operation: TrueSpectralOperation;
  state: PostProcessState;
  progress: number;
  output_object_key: string | null;
  error_code: string | null;
  updated_at_ms: number;
}

export interface HttpRequest {
  readonly method: 'GET' | 'POST';
  readonly url: string;
  readonly headers: Readonly<Record<string, string>>;
  readonly body?: string;
  readonly timeoutMs: number;
  readonly signal: AbortSignal;
}

export interface HttpResponse {
  readonly status: number;
  readonly body: string;
}

export interface HttpTransport {
  send(request: HttpRequest): Promise<HttpResponse>;
}

export interface VerifiedOutput {
  readonly output_object_key: string;
  readonly sha256: string;
}

export interface PersistedJobRecord {
  readonly job: PostProcessJob;
  readonly expectedOutputKey: string;
  readonly request: PostProcessRequest;
  readonly verifiedOutput: VerifiedOutput | null;
}

export interface JobStateStore {
  /** Production composition requires stores that explicitly declare 'durable'. */
  readonly durability?: StoreDurability;
  get(
    jobId: string,
  ): Promise<PersistedJobRecord | undefined> | PersistedJobRecord | undefined;
  create(record: PersistedJobRecord): Promise<boolean> | boolean;
  update(record: PersistedJobRecord): Promise<boolean> | boolean;
}

/** Process-local job state for tests and single-process development only. */
export class InMemoryJobStateStore implements JobStateStore {
  readonly durability = 'process-local' as const;
  private readonly records = new Map<string, PersistedJobRecord>();

  get(jobId: string): PersistedJobRecord | undefined {
    const record = this.records.get(jobId);
    return record === undefined ? undefined : clonePersistedRecord(record);
  }

  create(record: PersistedJobRecord): boolean {
    if (this.records.has(record.job.job_id)) {
      return false;
    }
    this.records.set(record.job.job_id, clonePersistedRecord(record));
    return true;
  }

  update(record: PersistedJobRecord): boolean {
    if (!this.records.has(record.job.job_id)) {
      return false;
    }
    this.records.set(record.job.job_id, clonePersistedRecord(record));
    return true;
  }
}

export interface DurableReplayStore extends ReplayStore {
  readonly durability: 'durable';
}

export interface DurableJobStateStore extends JobStateStore {
  readonly durability: 'durable';
}

export interface TrueSpectralDependencies {
  readonly transport: HttpTransport;
  readonly secrets: RuntimeSecretProvider;
  readonly clock: Clock;
  readonly replayStore: ReplayStore;
  readonly jobStateStore: JobStateStore;
}

export interface ProductionTrueSpectralDependencies
  extends TrueSpectralDependencies {
  readonly replayStore: DurableReplayStore;
  readonly jobStateStore: DurableJobStateStore;
}

export interface TrueSpectralClientConfig {
  readonly baseUrl: string;
  readonly timeoutMs: number;
  readonly apiKeySecretName: string;
  readonly callbackSecretName: string;
  readonly callbackToleranceMs: number;
  readonly callbackMaxBodyBytes: number;
}

const TS_MESSAGES: Readonly<Record<string, string>> = Object.freeze({
  config_invalid: 'True Spectral client configuration is invalid',
  schema_invalid: 'True Spectral request does not match the locked schema',
  parameters_invalid: 'True Spectral parameters are invalid',
  secret_unavailable: 'required runtime secret is unavailable',
  timeout: 'True Spectral request timed out',
  cancelled: 'True Spectral request was cancelled',
  transport_error: 'True Spectral transport failed',
  http_error: 'True Spectral service returned an error',
  response_invalid: 'True Spectral response is invalid',
  response_too_large: 'True Spectral response is too large',
  job_not_found: 'True Spectral job is unknown',
  job_conflict: 'True Spectral job identifier conflicts with an existing job',
  invalid_transition: 'True Spectral job state transition is not allowed',
  callback_conflict: 'callback conflicts with an existing verified result',
  state_store_error: 'True Spectral job state store operation failed',
  unexpected: 'True Spectral operation failed',
});

export class TrueSpectralError extends Error {
  readonly code: string;
  readonly retryable: boolean;

  constructor(code: string, retryable = false) {
    super(TS_MESSAGES[code] ?? TS_MESSAGES.unexpected);
    this.name = 'TrueSpectralError';
    this.code = code;
    this.retryable = retryable;
  }
}

const TRUE_SPECTRAL_V1_SCHEMA: Record<string, unknown> = {
  $schema: 'https://json-schema.org/draft/2020-12/schema',
  $id: 'soundtitle://contracts/true-spectral-v1.schema.json',
  title: 'SoundTitle True Spectral v1',
  type: 'object',
  properties: {
    protocol_version: { const: '1.0' },
    recording_id: { type: 'string' },
    input_object_key: { type: 'string' },
    output_object_key: { type: 'string' },
    provider: { const: 'true-spectral' },
    operation: { type: 'string', enum: ['spectral_rescue', 'custom'] },
    parameters: { type: 'object', additionalProperties: true },
    callback_url: { type: ['string', 'null'], format: 'uri' },
  },
  required: [
    'protocol_version',
    'recording_id',
    'input_object_key',
    'output_object_key',
    'provider',
    'operation',
    'parameters',
  ],
  additionalProperties: true,
};

const require = createRequire(import.meta.url);
const addFormats = require('ajv-formats') as FormatsPlugin;
const ajv = new Ajv2020({
  allErrors: true,
  strict: true,
  allowUnionTypes: true,
});
addFormats(ajv);
const validateTrueSpectralSchema: ValidateFunction = ajv.compile(
  TRUE_SPECTRAL_V1_SCHEMA,
);

const RECORDING_ID = /^[A-Za-z0-9][A-Za-z0-9._-]{0,127}$/;
const JOB_ID = /^[A-Za-z0-9][A-Za-z0-9._:-]{0,127}$/;
const OBJECT_KEY = /^[A-Za-z0-9][A-Za-z0-9._-]{0,127}(\/[A-Za-z0-9][A-Za-z0-9._-]{0,127}){0,15}$/;
const ERROR_CODE = /^[a-z][a-z0-9_]{0,63}$/;
const SECRET_NAME = /^[A-Za-z][A-Za-z0-9._-]{0,127}$/;
const HEX_64 = /^[0-9a-f]{64}$/;
const STATES = new Set<PostProcessState>([
  'Submitted',
  'Running',
  'Succeeded',
  'Failed',
  'Cancelled',
]);
const TERMINAL_STATES = new Set<PostProcessState>([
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

function isTerminal(state: PostProcessState): boolean {
  return TERMINAL_STATES.has(state);
}

function isAborted(signal: AbortSignal | undefined): boolean {
  return signal?.aborted === true;
}

function isValidSecretName(value: unknown): value is string {
  return typeof value === 'string' && SECRET_NAME.test(value);
}

function isAllowedTransition(from: PostProcessState, to: PostProcessState): boolean {
  if (from === to) {
    return true;
  }
  if (from === 'Submitted') {
    return to === 'Running' || to === 'Cancelled';
  }
  if (from === 'Running') {
    return to === 'Succeeded' || to === 'Failed' || to === 'Cancelled';
  }
  return false;
}

function validateJsonParameters(raw: unknown): Record<string, unknown> {
  if (!isPlainRecord(raw)) {
    throw new TrueSpectralError('parameters_invalid');
  }
  let nodeCount = 0;
  const visit = (value: unknown, depth: number): void => {
    nodeCount += 1;
    if (depth > 16 || nodeCount > 2_048) {
      throw new TrueSpectralError('parameters_invalid');
    }
    if (
      value === null ||
      typeof value === 'string' ||
      typeof value === 'boolean'
    ) {
      return;
    }
    if (typeof value === 'number') {
      if (!Number.isFinite(value)) {
        throw new TrueSpectralError('parameters_invalid');
      }
      return;
    }
    if (Array.isArray(value)) {
      if (value.length > 256) {
        throw new TrueSpectralError('parameters_invalid');
      }
      for (const item of value) {
        visit(item, depth + 1);
      }
      return;
    }
    if (isPlainRecord(value)) {
      const keys = Object.keys(value);
      if (keys.length > 256) {
        throw new TrueSpectralError('parameters_invalid');
      }
      for (const key of keys) {
        if (
          key.length === 0 ||
          key.length > 128 ||
          key === '__proto__' ||
          key === 'constructor' ||
          key === 'prototype'
        ) {
          throw new TrueSpectralError('parameters_invalid');
        }
        visit(value[key], depth + 1);
      }
      return;
    }
    throw new TrueSpectralError('parameters_invalid');
  };
  visit(raw, 0);
  let serialized: string;
  try {
    serialized = JSON.stringify(raw);
  } catch {
    throw new TrueSpectralError('parameters_invalid');
  }
  if (Buffer.byteLength(serialized, 'utf8') > 65_536) {
    throw new TrueSpectralError('parameters_invalid');
  }
  const cloned: unknown = JSON.parse(serialized);
  if (!isPlainRecord(cloned)) {
    throw new TrueSpectralError('parameters_invalid');
  }
  return cloned;
}

function validateRequest(raw: unknown): PostProcessRequest {
  if (!validateTrueSpectralSchema(raw) || !isPlainRecord(raw)) {
    throw new TrueSpectralError('schema_invalid');
  }
  const recordingId = raw.recording_id;
  const inputKey = raw.input_object_key;
  const outputKey = raw.output_object_key;
  const operation = raw.operation;
  const parameters = raw.parameters;
  const callbackUrl = raw.callback_url;
  if (
    raw.protocol_version !== '1.0' ||
    raw.provider !== 'true-spectral' ||
    (operation !== 'spectral_rescue' && operation !== 'custom') ||
    typeof recordingId !== 'string' ||
    !RECORDING_ID.test(recordingId) ||
    typeof inputKey !== 'string' ||
    !isSafeObjectKey(inputKey) ||
    typeof outputKey !== 'string' ||
    !isSafeObjectKey(outputKey) ||
    inputKey === outputKey ||
    (callbackUrl !== undefined &&
      callbackUrl !== null &&
      typeof callbackUrl !== 'string') ||
    (typeof callbackUrl === 'string' && callbackUrl.length > 2_048)
  ) {
    throw new TrueSpectralError('schema_invalid');
  }
  const normalizedParameters = validateJsonParameters(parameters);
  const request: PostProcessRequest = {
    protocol_version: '1.0',
    recording_id: recordingId,
    input_object_key: inputKey,
    output_object_key: outputKey,
    provider: 'true-spectral',
    operation,
    parameters: normalizedParameters,
  };
  if (callbackUrl !== undefined) {
    request.callback_url = callbackUrl;
  }
  return request;
}

function validateResponseJob(
  raw: unknown,
  expected: {
    jobId?: string;
    operation?: TrueSpectralOperation;
    outputObjectKey?: string;
  },
): PostProcessJob {
  if (!isPlainRecord(raw)) {
    throw new TrueSpectralError('response_invalid');
  }
  const jobId = raw.job_id;
  const provider = raw.provider;
  const operation = raw.operation;
  const state = raw.state;
  const progress = raw.progress;
  const outputObjectKey = raw.output_object_key;
  const errorCode = raw.error_code;
  const updatedAtMs = raw.updated_at_ms;
  if (
    typeof jobId !== 'string' ||
    !JOB_ID.test(jobId) ||
    (expected.jobId !== undefined && jobId !== expected.jobId) ||
    provider !== 'true-spectral' ||
    (operation !== 'spectral_rescue' && operation !== 'custom') ||
    (expected.operation !== undefined && operation !== expected.operation) ||
    typeof state !== 'string' ||
    !STATES.has(state as PostProcessState) ||
    typeof progress !== 'number' ||
    !Number.isSafeInteger(progress) ||
    progress < 0 ||
    progress > 100 ||
    (outputObjectKey !== null &&
      (typeof outputObjectKey !== 'string' || !isSafeObjectKey(outputObjectKey))) ||
    (expected.outputObjectKey !== undefined &&
      outputObjectKey !== null &&
      outputObjectKey !== expected.outputObjectKey) ||
    (errorCode !== null &&
      (typeof errorCode !== 'string' || !ERROR_CODE.test(errorCode))) ||
    typeof updatedAtMs !== 'number' ||
    !Number.isSafeInteger(updatedAtMs) ||
    updatedAtMs < 0
  ) {
    throw new TrueSpectralError('response_invalid');
  }
  const typedState = state as PostProcessState;
  if (typedState === 'Succeeded' && outputObjectKey === null) {
    throw new TrueSpectralError('response_invalid');
  }
  if (typedState === 'Failed' && errorCode === null) {
    throw new TrueSpectralError('response_invalid');
  }
  if (
    (typedState === 'Submitted' || typedState === 'Running') &&
    errorCode !== null
  ) {
    throw new TrueSpectralError('response_invalid');
  }
  return {
    job_id: jobId,
    provider: 'true-spectral',
    operation,
    state: typedState,
    progress,
    output_object_key: outputObjectKey,
    error_code: errorCode,
    updated_at_ms: updatedAtMs,
  };
}

function parseJsonBody(body: string): unknown {
  if (Buffer.byteLength(body, 'utf8') > 1_048_576) {
    throw new TrueSpectralError('response_too_large');
  }
  try {
    return JSON.parse(body) as unknown;
  } catch {
    throw new TrueSpectralError('response_invalid');
  }
}

function cloneJob(job: PostProcessJob): PostProcessJob {
  return { ...job };
}

function cloneRequest(request: PostProcessRequest): PostProcessRequest {
  const parameters = JSON.parse(
    JSON.stringify(request.parameters),
  ) as Record<string, unknown>;
  return { ...request, parameters };
}

function clonePersistedRecord(record: PersistedJobRecord): PersistedJobRecord {
  return {
    job: cloneJob(record.job),
    expectedOutputKey: record.expectedOutputKey,
    request: cloneRequest(record.request),
    verifiedOutput:
      record.verifiedOutput === null ? null : { ...record.verifiedOutput },
  };
}

class KeyedLock {
  private readonly tails = new Map<string, Promise<void>>();

  async run<T>(key: string, task: () => Promise<T>): Promise<T> {
    const previous = this.tails.get(key) ?? Promise.resolve();
    let release: () => void = () => undefined;
    const gate = new Promise<void>((resolve) => {
      release = resolve;
    });
    const tail = previous.then(() => gate);
    this.tails.set(key, tail);
    await previous;
    try {
      return await task();
    } finally {
      release();
      if (this.tails.get(key) === tail) {
        this.tails.delete(key);
      }
    }
  }
}

export class FetchHttpTransport implements HttpTransport {
  async send(request: HttpRequest): Promise<HttpResponse> {
    const controller = new AbortController();
    const onAbort = (): void => {
      controller.abort();
    };
    if (request.signal.aborted) {
      controller.abort();
    } else {
      request.signal.addEventListener('abort', onAbort, { once: true });
    }
    let timer: NodeJS.Timeout | undefined;
    const timeoutPromise = new Promise<never>((_resolve, reject) => {
      timer = setTimeout(() => {
        controller.abort();
        reject(new TrueSpectralError('timeout', true));
      }, request.timeoutMs);
    });
    try {
      const fetchPromise = fetch(request.url, {
        method: request.method,
        headers: { ...request.headers },
        body: request.body,
        signal: controller.signal,
        redirect: 'error',
      }).then(async (response) => ({
        status: response.status,
        body: await response.text(),
      }));
      return await Promise.race([fetchPromise, timeoutPromise]);
    } catch (error) {
      if (error instanceof TrueSpectralError) {
        throw error;
      }
      if (request.signal.aborted) {
        throw new TrueSpectralError('cancelled', false);
      }
      throw new TrueSpectralError('transport_error', true);
    } finally {
      if (timer !== undefined) {
        clearTimeout(timer);
      }
      request.signal.removeEventListener('abort', onAbort);
    }
  }
}

/**
 * True Spectral v1 orchestration client.
 *
 * This client has no implicit in-memory fallback: callers must inject an
 * explicit JobStateStore and ReplayStore. Without durable adapters it is
 * process-local. Production callers must use
 * createProductionTrueSpectralClient(), which rejects stores whose durability
 * is not explicitly declared as 'durable'.
 */
export class TrueSpectralClient {
  private readonly config: TrueSpectralClientConfig;
  private readonly transport: HttpTransport;
  private readonly secrets: RuntimeSecretProvider;
  private readonly clock: Clock;
  private readonly verifier: CallbackEnvelopeVerifier;
  private readonly jobStateStore: JobStateStore;
  private readonly jobLocks = new KeyedLock();

  constructor(
    config: TrueSpectralClientConfig,
    dependencies: TrueSpectralDependencies,
  ) {
    if (
      typeof dependencies !== 'object' ||
      dependencies === null ||
      typeof dependencies.transport !== 'object' ||
      dependencies.transport === null ||
      typeof dependencies.transport.send !== 'function' ||
      typeof dependencies.secrets !== 'object' ||
      dependencies.secrets === null ||
      typeof dependencies.secrets.getSecret !== 'function' ||
      typeof dependencies.clock !== 'object' ||
      dependencies.clock === null ||
      typeof dependencies.clock.nowMs !== 'function' ||
      typeof dependencies.replayStore !== 'object' ||
      dependencies.replayStore === null ||
      typeof dependencies.replayStore.claim !== 'function' ||
      typeof dependencies.jobStateStore !== 'object' ||
      dependencies.jobStateStore === null ||
      typeof dependencies.jobStateStore.get !== 'function' ||
      typeof dependencies.jobStateStore.create !== 'function' ||
      typeof dependencies.jobStateStore.update !== 'function'
    ) {
      throw new TrueSpectralError('config_invalid');
    }
    if (
      typeof config !== 'object' ||
      config === null ||
      typeof config.baseUrl !== 'string' ||
      !Number.isSafeInteger(config.timeoutMs) ||
      config.timeoutMs <= 0 ||
      config.timeoutMs > 600_000 ||
      !isValidSecretName(config.apiKeySecretName) ||
      !isValidSecretName(config.callbackSecretName) ||
      config.apiKeySecretName === config.callbackSecretName ||
      !Number.isSafeInteger(config.callbackToleranceMs) ||
      config.callbackToleranceMs <= 0 ||
      config.callbackToleranceMs > 3_600_000 ||
      !Number.isSafeInteger(config.callbackMaxBodyBytes) ||
      config.callbackMaxBodyBytes <= 0 ||
      config.callbackMaxBodyBytes > 16_777_216
    ) {
      throw new TrueSpectralError('config_invalid');
    }
    let base: URL;
    try {
      base = new URL(config.baseUrl);
    } catch {
      throw new TrueSpectralError('config_invalid');
    }
    if (
      (base.protocol !== 'https:' && base.protocol !== 'http:') ||
      base.username.length > 0 ||
      base.password.length > 0 ||
      base.search.length > 0 ||
      base.hash.length > 0
    ) {
      throw new TrueSpectralError('config_invalid');
    }
    const normalizedBase = `${base.protocol}//${base.host}${base.pathname.replace(/\/+$/, '')}`;
    this.config = {
      ...config,
      baseUrl: normalizedBase,
    };
    this.transport = dependencies.transport;
    this.secrets = dependencies.secrets;
    this.clock = dependencies.clock;
    this.jobStateStore = dependencies.jobStateStore;
    this.verifier = new CallbackEnvelopeVerifier(
      {
        secretName: config.callbackSecretName,
        toleranceMs: config.callbackToleranceMs,
        maxBodyBytes: config.callbackMaxBodyBytes,
      },
      {
        secrets: dependencies.secrets,
        clock: dependencies.clock,
        replayStore: dependencies.replayStore,
      },
    );
  }

  async submit(
    rawRequest: unknown,
    options: { signal?: AbortSignal } = {},
  ): Promise<PostProcessJob> {
    const request = validateRequest(rawRequest);
    const payload: Record<string, unknown> = {
      protocol_version: request.protocol_version,
      recording_id: request.recording_id,
      input_object_key: request.input_object_key,
      output_object_key: request.output_object_key,
      provider: request.provider,
      operation: request.operation,
      parameters: request.parameters,
    };
    if (request.callback_url !== undefined) {
      payload.callback_url = request.callback_url;
    }
    const response = await this.sendRequest(
      'POST',
      '/v1/jobs',
      JSON.stringify(payload),
      options.signal,
    );
    if (response.status < 200 || response.status > 299) {
      throw new TrueSpectralError(
        'http_error',
        response.status === 408 ||
          response.status === 429 ||
          response.status >= 500,
      );
    }
    const job = validateResponseJob(parseJsonBody(response.body), {
      operation: request.operation,
      outputObjectKey: request.output_object_key,
    });
    if (job.state !== 'Submitted') {
      throw new TrueSpectralError('response_invalid');
    }
    const record: PersistedJobRecord = {
      job,
      expectedOutputKey: request.output_object_key,
      request: cloneRequest(request),
      verifiedOutput: null,
    };
    return this.jobLocks.run(job.job_id, async () => {
      let created: boolean;
      try {
        created = await this.jobStateStore.create(
          clonePersistedRecord(record),
        );
      } catch {
        throw new TrueSpectralError('state_store_error', true);
      }
      if (typeof created !== 'boolean') {
        throw new TrueSpectralError('state_store_error', true);
      }
      if (!created) {
        throw new TrueSpectralError('job_conflict');
      }
      return cloneJob(job);
    });
  }

  async poll(
    jobId: string,
    options: { signal?: AbortSignal } = {},
  ): Promise<PostProcessJob> {
    const initial = await this.requireJob(jobId);
    if (isTerminal(initial.job.state)) {
      return cloneJob(initial.job);
    }
    const response = await this.sendRequest(
      'GET',
      `/v1/jobs/${encodeURIComponent(jobId)}`,
      undefined,
      options.signal,
    );
    if (response.status < 200 || response.status > 299) {
      throw new TrueSpectralError(
        'http_error',
        response.status === 408 ||
          response.status === 429 ||
          response.status >= 500,
      );
    }
    const remote = validateResponseJob(parseJsonBody(response.body), {
      jobId: initial.job.job_id,
      operation: initial.job.operation,
      outputObjectKey: initial.expectedOutputKey,
    });
    return this.jobLocks.run(jobId, async () => {
      const stored = await this.requireJob(jobId);
      if (isTerminal(stored.job.state)) {
        return cloneJob(stored.job);
      }
      const updated = this.applyTransition(
        stored,
        remote.state,
        remote.progress,
        remote.output_object_key,
        remote.error_code,
        remote.updated_at_ms,
      );
      await this.persistUpdate(updated);
      return cloneJob(updated.job);
    });
  }

  async cancel(
    jobId: string,
    options: { signal?: AbortSignal } = {},
  ): Promise<void> {
    const initial = await this.requireJob(jobId);
    if (initial.job.state === 'Cancelled') {
      return;
    }
    if (isTerminal(initial.job.state)) {
      throw new TrueSpectralError('invalid_transition');
    }
    const response = await this.sendRequest(
      'POST',
      `/v1/jobs/${encodeURIComponent(jobId)}/cancel`,
      undefined,
      options.signal,
    );
    if (response.status < 200 || response.status > 299) {
      throw new TrueSpectralError(
        'http_error',
        response.status === 408 ||
          response.status === 429 ||
          response.status >= 500,
      );
    }
    const nowMs = this.clock.nowMs();
    if (!Number.isSafeInteger(nowMs) || nowMs < 0) {
      throw new TrueSpectralError('unexpected');
    }
    await this.jobLocks.run(jobId, async () => {
      const stored = await this.requireJob(jobId);
      if (stored.job.state === 'Cancelled') {
        return;
      }
      if (isTerminal(stored.job.state)) {
        throw new TrueSpectralError('invalid_transition');
      }
      const updated = this.applyTransition(
        stored,
        'Cancelled',
        stored.job.progress,
        null,
        stored.job.error_code,
        Math.max(stored.job.updated_at_ms, nowMs),
      );
      await this.persistUpdate(updated);
    });
  }

  async handleCallback(
    rawEnvelope: unknown,
    rawBody: string | Uint8Array,
  ): Promise<PostProcessJob> {
    const body: CallbackBody = await this.verifier.verify(rawEnvelope, rawBody);
    return this.jobLocks.run(body.job_id, async () => {
      const stored = await this.requireJob(body.job_id);
      if (
        body.output_object_key !== null &&
        body.output_object_key !== stored.expectedOutputKey
      ) {
        throw new TrueSpectralError('callback_conflict');
      }
      if (isTerminal(stored.job.state)) {
        if (stored.job.state !== body.state) {
          throw new TrueSpectralError('invalid_transition');
        }
        if (body.state === 'Succeeded') {
          if (stored.verifiedOutput !== null) {
            if (
              stored.verifiedOutput.sha256 !== body.sha256 ||
              stored.verifiedOutput.output_object_key !==
                body.output_object_key
            ) {
              throw new TrueSpectralError('callback_conflict');
            }
          } else if (
            body.output_object_key !== null &&
            body.sha256 !== null
          ) {
            const withVerified: PersistedJobRecord = {
              ...stored,
              verifiedOutput: {
                output_object_key: body.output_object_key,
                sha256: body.sha256,
              },
            };
            await this.persistUpdate(withVerified);
          }
        }
        return cloneJob(stored.job);
      }
      if (!isAllowedTransition(stored.job.state, body.state)) {
        throw new TrueSpectralError('invalid_transition');
      }
      const nowMs = this.clock.nowMs();
      if (!Number.isSafeInteger(nowMs) || nowMs < 0) {
        throw new TrueSpectralError('unexpected');
      }
      const transitioned = this.applyTransition(
        stored,
        body.state,
        body.progress,
        body.output_object_key,
        body.error_code,
        Math.max(stored.job.updated_at_ms, nowMs),
      );
      let updated = transitioned;
      if (body.state === 'Succeeded' && body.sha256 !== null) {
        updated = {
          ...transitioned,
          verifiedOutput: {
            output_object_key:
              body.output_object_key ?? transitioned.expectedOutputKey,
            sha256: body.sha256,
          },
        };
      }
      await this.persistUpdate(updated);
      return cloneJob(updated.job);
    });
  }

  async getVerifiedOutput(
    jobId: string,
  ): Promise<VerifiedOutput | undefined> {
    if (typeof jobId !== 'string' || !JOB_ID.test(jobId)) {
      return undefined;
    }
    const stored = await this.readRecord(jobId);
    if (stored === undefined || stored.verifiedOutput === null) {
      return undefined;
    }
    return { ...stored.verifiedOutput };
  }

  private async readRecord(
    jobId: string,
  ): Promise<PersistedJobRecord | undefined> {
    let raw: unknown;
    try {
      raw = await this.jobStateStore.get(jobId);
    } catch {
      throw new TrueSpectralError('state_store_error', true);
    }
    if (raw === undefined) {
      return undefined;
    }
    try {
      if (typeof raw !== 'object' || raw === null || Array.isArray(raw)) {
        throw new Error('invalid state record');
      }
      const cloned = clonePersistedRecord(raw as PersistedJobRecord);
      validateResponseJob(cloned.job, { jobId });
      if (
        cloned.job.job_id !== jobId ||
        typeof cloned.expectedOutputKey !== 'string' ||
        !isSafeObjectKey(cloned.expectedOutputKey) ||
        !isPlainRecord(cloned.request) ||
        cloned.request.protocol_version !== '1.0' ||
        cloned.request.provider !== 'true-spectral' ||
        cloned.request.operation !== cloned.job.operation ||
        typeof cloned.request.recording_id !== 'string' ||
        typeof cloned.request.input_object_key !== 'string' ||
        !isSafeObjectKey(cloned.request.input_object_key) ||
        typeof cloned.request.output_object_key !== 'string' ||
        !isSafeObjectKey(cloned.request.output_object_key) ||
        cloned.request.output_object_key !== cloned.expectedOutputKey
      ) {
        throw new Error('invalid state record');
      }
      if (cloned.verifiedOutput !== null) {
        const verified: unknown = cloned.verifiedOutput;
        if (
          !isPlainRecord(verified) ||
          Object.keys(verified).length !== 2 ||
          typeof verified.output_object_key !== 'string' ||
          !isSafeObjectKey(verified.output_object_key) ||
          verified.output_object_key !== cloned.expectedOutputKey ||
          typeof verified.sha256 !== 'string' ||
          !HEX_64.test(verified.sha256)
        ) {
          throw new Error('invalid state record');
        }
      }
      return cloned;
    } catch {
      throw new TrueSpectralError('state_store_error', true);
    }
  }

  private async requireJob(jobId: string): Promise<PersistedJobRecord> {
    if (typeof jobId !== 'string' || !JOB_ID.test(jobId)) {
      throw new TrueSpectralError('schema_invalid');
    }
    const stored = await this.readRecord(jobId);
    if (stored === undefined) {
      throw new TrueSpectralError('job_not_found');
    }
    return stored;
  }

  private async persistUpdate(record: PersistedJobRecord): Promise<void> {
    let updated: boolean;
    try {
      updated = await this.jobStateStore.update(
        clonePersistedRecord(record),
      );
    } catch {
      throw new TrueSpectralError('state_store_error', true);
    }
    if (updated !== true) {
      throw new TrueSpectralError('state_store_error', true);
    }
  }

  private applyTransition(
    stored: PersistedJobRecord,
    nextState: PostProcessState,
    progress: number,
    outputObjectKey: string | null,
    errorCode: string | null,
    updatedAtMs: number,
  ): PersistedJobRecord {
    if (!isAllowedTransition(stored.job.state, nextState)) {
      throw new TrueSpectralError('invalid_transition');
    }
    if (progress < stored.job.progress) {
      throw new TrueSpectralError('invalid_transition');
    }
    if (isTerminal(stored.job.state)) {
      return stored;
    }
    if (nextState === 'Submitted' && progress !== 0) {
      throw new TrueSpectralError('response_invalid');
    }
    if (nextState === 'Succeeded') {
      if (outputObjectKey === null) {
        throw new TrueSpectralError('response_invalid');
      }
      if (outputObjectKey !== stored.expectedOutputKey) {
        throw new TrueSpectralError('callback_conflict');
      }
    }
    if (nextState === 'Failed' && errorCode === null) {
      throw new TrueSpectralError('response_invalid');
    }
    const updatedJob: PostProcessJob = {
      job_id: stored.job.job_id,
      provider: 'true-spectral',
      operation: stored.job.operation,
      state: nextState,
      progress,
      output_object_key: outputObjectKey,
      error_code: errorCode,
      updated_at_ms: Math.max(stored.job.updated_at_ms, updatedAtMs),
    };
    return {
      ...stored,
      job: updatedJob,
    };
  }

  private async buildHeaders(
    hasBody: boolean,
  ): Promise<Record<string, string>> {
    const headers: Record<string, string> = {
      accept: 'application/json',
    };
    if (hasBody) {
      headers['content-type'] = 'application/json';
    }
    let secret: string | undefined;
    try {
      secret = await this.secrets.getSecret(this.config.apiKeySecretName);
    } catch {
      throw new TrueSpectralError('secret_unavailable', true);
    }
    if (
      typeof secret !== 'string' ||
      secret.length === 0 ||
      /[\r\n]/.test(secret)
    ) {
      throw new TrueSpectralError('secret_unavailable', true);
    }
    headers.authorization = `Bearer ${secret}`;
    return headers;
  }

  private async sendRequest(
    method: 'GET' | 'POST',
    path: string,
    body: string | undefined,
    externalSignal?: AbortSignal,
  ): Promise<HttpResponse> {
    if (isAborted(externalSignal)) {
      throw new TrueSpectralError('cancelled', false);
    }
    const headers = await this.buildHeaders(body !== undefined);
    if (isAborted(externalSignal)) {
      throw new TrueSpectralError('cancelled', false);
    }
    const controller = new AbortController();
    let timedOut = false;
    let cancelled = false;
    let timer: NodeJS.Timeout | undefined;
    let onExternalAbort: (() => void) | undefined;
    const timeoutPromise = new Promise<never>((_resolve, reject) => {
      timer = setTimeout(() => {
        timedOut = true;
        controller.abort();
        reject(new TrueSpectralError('timeout', true));
      }, this.config.timeoutMs);
    });
    const abortPromise = new Promise<never>((_resolve, reject) => {
      onExternalAbort = (): void => {
        cancelled = true;
        controller.abort();
        reject(new TrueSpectralError('cancelled', false));
      };
      if (externalSignal !== undefined) {
        if (externalSignal.aborted) {
          onExternalAbort();
        } else {
          externalSignal.addEventListener('abort', onExternalAbort, {
            once: true,
          });
        }
      }
    });
    try {
      const transportPromise = this.transport.send({
        method,
        url: `${this.config.baseUrl}${path}`,
        headers,
        body,
        timeoutMs: this.config.timeoutMs,
        signal: controller.signal,
      });
      const response = await Promise.race([
        transportPromise,
        timeoutPromise,
        abortPromise,
      ]);
      if (
        !isPlainRecord(response) ||
        typeof response.status !== 'number' ||
        !Number.isSafeInteger(response.status) ||
        response.status < 100 ||
        response.status > 599 ||
        typeof response.body !== 'string'
      ) {
        throw new TrueSpectralError('response_invalid');
      }
      return response;
    } catch (error) {
      if (timedOut) {
        throw new TrueSpectralError('timeout', true);
      }
      if (cancelled) {
        throw new TrueSpectralError('cancelled', false);
      }
      if (error instanceof TrueSpectralError) {
        throw error;
      }
      if (error instanceof CallbackEnvelopeError) {
        throw error;
      }
      if (isAborted(externalSignal)) {
        throw new TrueSpectralError('cancelled', false);
      }
      throw new TrueSpectralError('transport_error', true);
    } finally {
      if (timer !== undefined) {
        clearTimeout(timer);
      }
      if (externalSignal !== undefined && onExternalAbort !== undefined) {
        externalSignal.removeEventListener('abort', onExternalAbort);
      }
    }
  }
}

function hasExplicitDurability(store: unknown): boolean {
  return (
    typeof store === 'object' &&
    store !== null &&
    (store as { durability?: unknown }).durability === 'durable'
  );
}

/**
 * Production composition entry point. Refuses volatile/in-memory stores
 * (including InMemoryReplayStore and InMemoryJobStateStore) and any adapter
 * that has not explicitly declared durability: 'durable'.
 */
export function createProductionTrueSpectralClient(
  config: TrueSpectralClientConfig,
  dependencies: ProductionTrueSpectralDependencies,
): TrueSpectralClient {
  if (
    typeof dependencies !== 'object' ||
    dependencies === null ||
    !hasExplicitDurability(dependencies.replayStore) ||
    !hasExplicitDurability(dependencies.jobStateStore)
  ) {
    throw new TrueSpectralError('config_invalid');
  }
  return new TrueSpectralClient(config, dependencies);
}
