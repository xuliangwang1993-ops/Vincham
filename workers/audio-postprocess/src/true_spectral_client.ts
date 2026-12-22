import { createRequire } from 'node:module';
import { Ajv2020, type ValidateFunction } from 'ajv/dist/2020.js';
import type { FormatsPlugin } from 'ajv-formats';
import {
  CallbackEnvelopeVerifier,
  CallbackEnvelopeError,
  InMemoryReplayStore,
  type CallbackBody,
  type Clock,
  type PostProcessState,
  type ReplayStore,
  type RuntimeSecretProvider,
} from './callback_envelope.js';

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

export interface TrueSpectralDependencies {
  readonly transport: HttpTransport;
  readonly secrets: RuntimeSecretProvider;
  readonly clock: Clock;
  readonly replayStore?: ReplayStore;
}

export interface TrueSpectralClientConfig {
  readonly baseUrl: string;
  readonly timeoutMs: number;
  readonly apiKeySecretName?: string;
  readonly callbackSecretName: string;
  readonly callbackToleranceMs: number;
  readonly callbackMaxBodyBytes: number;
  readonly callbackReplayStore?: ReplayStore;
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

interface StoredJob {
  job: PostProcessJob;
  expectedOutputKey: string;
  request: PostProcessRequest;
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

export class TrueSpectralClient {
  private readonly config: TrueSpectralClientConfig;
  private readonly transport: HttpTransport;
  private readonly secrets: RuntimeSecretProvider;
  private readonly clock: Clock;
  private readonly verifier: CallbackEnvelopeVerifier;
  private readonly jobs = new Map<string, StoredJob>();
  private readonly verifiedOutputs = new Map<
    string,
    { output_object_key: string; sha256: string }
  >();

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
      typeof dependencies.clock.nowMs !== 'function'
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
      typeof config.callbackSecretName !== 'string' ||
      config.callbackSecretName.length === 0 ||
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
    if (
      config.apiKeySecretName !== undefined &&
      (typeof config.apiKeySecretName !== 'string' ||
        config.apiKeySecretName.length === 0)
    ) {
      throw new TrueSpectralError('config_invalid');
    }
    const normalizedBase = `${base.protocol}//${base.host}${base.pathname.replace(/\/+$/, '')}`;
    const replayStore =
      config.callbackReplayStore ??
      dependencies.replayStore ??
      new InMemoryReplayStore();
    this.config = {
      ...config,
      baseUrl: normalizedBase,
    };
    this.transport = dependencies.transport;
    this.secrets = dependencies.secrets;
    this.clock = dependencies.clock;
    this.verifier = new CallbackEnvelopeVerifier(
      {
        secretName: config.callbackSecretName,
        toleranceMs: config.callbackToleranceMs,
        maxBodyBytes: config.callbackMaxBodyBytes,
      },
      {
        secrets: dependencies.secrets,
        clock: dependencies.clock,
        replayStore,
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
    if (this.jobs.has(job.job_id)) {
      throw new TrueSpectralError('job_conflict');
    }
    this.jobs.set(job.job_id, {
      job,
      expectedOutputKey: request.output_object_key,
      request,
    });
    return cloneJob(job);
  }

  async poll(
    jobId: string,
    options: { signal?: AbortSignal } = {},
  ): Promise<PostProcessJob> {
    const stored = this.requireJob(jobId);
    if (isTerminal(stored.job.state)) {
      return cloneJob(stored.job);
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
      jobId: stored.job.job_id,
      operation: stored.job.operation,
      outputObjectKey: stored.expectedOutputKey,
    });
    return cloneJob(this.applyTransition(stored, remote.state, remote.progress, remote.output_object_key, remote.error_code, remote.updated_at_ms));
  }

  async cancel(
    jobId: string,
    options: { signal?: AbortSignal } = {},
  ): Promise<void> {
    const stored = this.requireJob(jobId);
    if (stored.job.state === 'Cancelled') {
      return;
    }
    if (isTerminal(stored.job.state)) {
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
    this.applyTransition(
      stored,
      'Cancelled',
      stored.job.progress,
      null,
      stored.job.error_code,
      Math.max(stored.job.updated_at_ms, nowMs),
    );
  }

  async handleCallback(
    rawEnvelope: unknown,
    rawBody: string | Uint8Array,
  ): Promise<PostProcessJob> {
    const body: CallbackBody = await this.verifier.verify(rawEnvelope, rawBody);
    const stored = this.requireJob(body.job_id);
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
        const previous = this.verifiedOutputs.get(stored.job.job_id);
        if (
          previous !== undefined &&
          (previous.sha256 !== body.sha256 ||
            previous.output_object_key !== body.output_object_key)
        ) {
          throw new TrueSpectralError('callback_conflict');
        }
        if (
          previous === undefined &&
          body.output_object_key !== null &&
          body.sha256 !== null
        ) {
          this.verifiedOutputs.set(stored.job.job_id, {
            output_object_key: body.output_object_key,
            sha256: body.sha256,
          });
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
    const updated = this.applyTransition(
      stored,
      body.state,
      body.progress,
      body.output_object_key,
      body.error_code,
      Math.max(stored.job.updated_at_ms, nowMs),
    );
    if (body.state === 'Succeeded' && body.sha256 !== null) {
      this.verifiedOutputs.set(stored.job.job_id, {
        output_object_key: body.output_object_key ?? stored.expectedOutputKey,
        sha256: body.sha256,
      });
    }
    return cloneJob(updated);
  }

  getVerifiedOutput(
    jobId: string,
  ): { output_object_key: string; sha256: string } | undefined {
    const verified = this.verifiedOutputs.get(jobId);
    return verified === undefined ? undefined : { ...verified };
  }

  private requireJob(jobId: string): StoredJob {
    if (typeof jobId !== 'string' || !JOB_ID.test(jobId)) {
      throw new TrueSpectralError('schema_invalid');
    }
    const stored = this.jobs.get(jobId);
    if (stored === undefined) {
      throw new TrueSpectralError('job_not_found');
    }
    return stored;
  }

  private applyTransition(
    stored: StoredJob,
    nextState: PostProcessState,
    progress: number,
    outputObjectKey: string | null,
    errorCode: string | null,
    updatedAtMs: number,
  ): PostProcessJob {
    if (!isAllowedTransition(stored.job.state, nextState)) {
      throw new TrueSpectralError('invalid_transition');
    }
    if (progress < stored.job.progress) {
      throw new TrueSpectralError('invalid_transition');
    }
    if (isTerminal(stored.job.state)) {
      return stored.job;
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
    const updated: PostProcessJob = {
      job_id: stored.job.job_id,
      provider: 'true-spectral',
      operation: stored.job.operation,
      state: nextState,
      progress,
      output_object_key: outputObjectKey,
      error_code: errorCode,
      updated_at_ms: Math.max(stored.job.updated_at_ms, updatedAtMs),
    };
    stored.job = updated;
    return updated;
  }

  private async buildHeaders(hasBody: boolean): Promise<Record<string, string>> {
    const headers: Record<string, string> = {
      accept: 'application/json',
    };
    if (hasBody) {
      headers['content-type'] = 'application/json';
    }
    if (this.config.apiKeySecretName !== undefined) {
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
    }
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
