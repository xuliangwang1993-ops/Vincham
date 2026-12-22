import { spawn } from 'node:child_process';
import { createHash } from 'node:crypto';
import {
  constants as fsConstants,
  promises as fsPromises,
} from 'node:fs';
import { createRequire } from 'node:module';
import * as path from 'node:path';
import { Ajv2020, type ValidateFunction } from 'ajv/dist/2020.js';
import type { FormatsPlugin } from 'ajv-formats';
import type {
  StoredWorkerJob,
  WorkerJobStore,
} from './worker_job_store.js';

export type { StoredWorkerJob, WorkerJobStore } from './worker_job_store.js';

export type RxOperation = 'denoise' | 'voice_isolation';

export const RX_OPERATIONS: readonly RxOperation[] = Object.freeze([
  'denoise',
  'voice_isolation',
]);

export type RxJobState =
  | 'queued'
  | 'running'
  | 'succeeded'
  | 'failed'
  | 'cancelled';

export interface RxOutputMetadata {
  recording_id: string;
  output_object_key: string;
  sha256: string;
  size_bytes: number;
}

export interface RxJobRecord {
  job_id: string;
  provider: 'rx-cli';
  operation: RxOperation;
  recording_id: string;
  input_object_key: string;
  output_object_key: string;
  state: RxJobState;
  progress: number;
  output_metadata: RxOutputMetadata | null;
  error_code: string | null;
  updated_at_ms: number;
}

export interface RxCommandTemplate {
  readonly executable: string;
  readonly argv: readonly string[];
}

export interface RxWorkerConfig {
  readonly commands: Readonly<Record<RxOperation, RxCommandTemplate>>;
  readonly storageRoot: string;
  readonly timeoutMs: number;
  readonly maxOutputBytes: number;
  readonly maxStdoutBytes: number;
  readonly maxStderrBytes: number;
  readonly maxConcurrentJobs?: number;
}

export interface RxFileStat {
  readonly kind: 'file' | 'directory' | 'symlink' | 'other';
  readonly size: number;
}

export interface RxFileSystem {
  lstat(targetPath: string): Promise<RxFileStat | null>;
  realpath(targetPath: string): Promise<string>;
  readFileBounded(targetPath: string, maxBytes: number): Promise<Uint8Array>;
}

export interface RxProcessSpec {
  readonly executable: string;
  readonly args: readonly string[];
  readonly timeoutMs: number;
  readonly maxStdoutBytes: number;
  readonly maxStderrBytes: number;
}

export interface RxProcessResult {
  readonly exitCode: number | null;
  readonly signal: string | null;
  readonly stdout: string;
  readonly stderr: string;
  readonly timedOut: boolean;
  readonly stdoutTruncated: boolean;
  readonly stderrTruncated: boolean;
}

export interface RxProcessRunner {
  run(spec: RxProcessSpec, signal: AbortSignal): Promise<RxProcessResult>;
}

export interface RxClock {
  nowMs(): number;
}

export type StoredRxJob = StoredWorkerJob<RxJobRecord>;
export type RxWorkerJobStore = WorkerJobStore<RxJobRecord>;

export interface RxWorkerDependencies {
  readonly fs: RxFileSystem;
  readonly runner: RxProcessRunner;
  readonly jobStore: RxWorkerJobStore;
  readonly clock?: RxClock;
}

export interface RxRunOptions {
  readonly jobId?: string;
  readonly signal?: AbortSignal;
}

const RX_MESSAGES: Readonly<Record<string, string>> = Object.freeze({
  config_invalid: 'RX worker configuration is invalid',
  schema_invalid: 'RX request does not match the locked schema',
  unsupported_operation: 'RX operation is not allowed',
  parameter_invalid: 'RX parameters are invalid',
  unsafe_path: 'storage path is unsafe',
  input_missing: 'input audio object is missing',
  output_invalid: 'RX output object is invalid',
  output_too_large: 'RX output exceeds the configured size limit',
  timeout: 'RX process timed out',
  cancelled: 'RX job was cancelled',
  process_failed: 'RX process failed',
  process_resource_limit: 'RX process exceeded a resource limit',
  spawn_failed: 'RX process could not be started',
  job_conflict: 'RX job identifier conflicts with an existing job',
  job_not_found: 'RX job is unknown',
  concurrency_limit: 'RX worker concurrency limit is exhausted',
  internal_error: 'RX worker failed',
});

export class RxWorkerError extends Error {
  readonly code: string;
  readonly retryable: boolean;

  constructor(code: string, retryable = false) {
    super(RX_MESSAGES[code] ?? RX_MESSAGES.internal_error);
    this.name = 'RxWorkerError';
    this.code = code;
    this.retryable = retryable;
  }
}

const RX_WORKER_V1_SCHEMA: Record<string, unknown> = {
  $schema: 'https://json-schema.org/draft/2020-12/schema',
  $id: 'soundtitle://contracts/rx-worker-v1.schema.json',
  title: 'SoundTitle RX Worker v1',
  type: 'object',
  properties: {
    protocol_version: { const: '1.0' },
    recording_id: { type: 'string' },
    input_object_key: { type: 'string' },
    output_object_key: { type: 'string' },
    provider: { const: 'rx-cli' },
    operation: { type: 'string', enum: ['denoise', 'voice_isolation'] },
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

const RX_PARAMETERS_SCHEMA: Record<string, unknown> = {
  type: 'object',
  additionalProperties: false,
  properties: {
    preset: { type: 'string', pattern: '^[a-z][a-z0-9-]{0,31}$' },
    strength: { type: 'number', minimum: 0, maximum: 1 },
  },
};

const require = createRequire(import.meta.url);
const addFormats = require('ajv-formats') as FormatsPlugin;
const ajv = new Ajv2020({
  allErrors: true,
  strict: true,
  allowUnionTypes: true,
});
addFormats(ajv);
const validateRxSchema: ValidateFunction = ajv.compile(RX_WORKER_V1_SCHEMA);
const validateRxParameters: ValidateFunction = ajv.compile(RX_PARAMETERS_SCHEMA);

const RECORDING_ID = /^[A-Za-z0-9][A-Za-z0-9._-]{0,127}$/;
const JOB_ID = /^[A-Za-z0-9][A-Za-z0-9._:-]{0,127}$/;
const OBJECT_KEY = /^[A-Za-z0-9][A-Za-z0-9._-]{0,127}(\/[A-Za-z0-9][A-Za-z0-9._-]{0,127}){0,15}$/;
const PLACEHOLDERS = new Set(['{input}', '{output}', '{preset}', '{strength}']);
const HEX_64 = /^[0-9a-f]{64}$/;
const RX_ERROR_CODE = /^[a-z][a-z0-9_]{0,63}$/;
const RX_STATES = new Set<RxJobState>([
  'queued',
  'running',
  'succeeded',
  'failed',
  'cancelled',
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

interface ValidatedRxRequest {
  protocol_version: '1.0';
  recording_id: string;
  input_object_key: string;
  output_object_key: string;
  provider: 'rx-cli';
  operation: RxOperation;
  parameters: { preset?: string; strength?: number };
  callback_url?: string | null;
}

function validateRxRequest(raw: unknown): ValidatedRxRequest {
  if (!validateRxSchema(raw) || !isPlainRecord(raw)) {
    throw new RxWorkerError('schema_invalid');
  }
  if (raw.protocol_version !== '1.0' || raw.provider !== 'rx-cli') {
    throw new RxWorkerError('schema_invalid');
  }
  const operation = raw.operation;
  if (operation !== 'denoise' && operation !== 'voice_isolation') {
    throw new RxWorkerError('unsupported_operation');
  }
  const recordingId = raw.recording_id;
  const inputKey = raw.input_object_key;
  const outputKey = raw.output_object_key;
  const parameters = raw.parameters;
  const callbackUrl = raw.callback_url;
  if (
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
    throw new RxWorkerError('schema_invalid');
  }
  if (!isPlainRecord(parameters) || !validateRxParameters(parameters)) {
    throw new RxWorkerError('parameter_invalid');
  }
  const normalized: { preset?: string; strength?: number } = {};
  if ('preset' in parameters) {
    if (typeof parameters.preset !== 'string') {
      throw new RxWorkerError('parameter_invalid');
    }
    normalized.preset = parameters.preset;
  }
  if ('strength' in parameters) {
    if (
      typeof parameters.strength !== 'number' ||
      !Number.isFinite(parameters.strength) ||
      parameters.strength < 0 ||
      parameters.strength > 1
    ) {
      throw new RxWorkerError('parameter_invalid');
    }
    normalized.strength = parameters.strength;
  }
  const request: ValidatedRxRequest = {
    protocol_version: '1.0',
    recording_id: recordingId,
    input_object_key: inputKey,
    output_object_key: outputKey,
    provider: 'rx-cli',
    operation,
    parameters: normalized,
  };
  if (callbackUrl !== undefined) {
    request.callback_url = callbackUrl;
  }
  return request;
}

function validateConfig(config: RxWorkerConfig): RxWorkerConfig {
  if (
    !isPlainRecord(config) ||
    typeof config.storageRoot !== 'string' ||
    !path.isAbsolute(config.storageRoot) ||
    config.storageRoot.includes('\0') ||
    config.storageRoot.includes('\n') ||
    config.storageRoot.includes('\r') ||
    !Number.isSafeInteger(config.timeoutMs) ||
    config.timeoutMs <= 0 ||
    config.timeoutMs > 3_600_000 ||
    !Number.isSafeInteger(config.maxOutputBytes) ||
    config.maxOutputBytes <= 0 ||
    config.maxOutputBytes > 2_147_483_647 ||
    !Number.isSafeInteger(config.maxStdoutBytes) ||
    config.maxStdoutBytes <= 0 ||
    config.maxStdoutBytes > 16_777_216 ||
    !Number.isSafeInteger(config.maxStderrBytes) ||
    config.maxStderrBytes <= 0 ||
    config.maxStderrBytes > 16_777_216 ||
    (config.maxConcurrentJobs !== undefined &&
      (!Number.isSafeInteger(config.maxConcurrentJobs) ||
        config.maxConcurrentJobs <= 0 ||
        config.maxConcurrentJobs > 64)) ||
    !isPlainRecord(config.commands)
  ) {
    throw new RxWorkerError('config_invalid');
  }
  const validatedCommands = {} as Record<RxOperation, RxCommandTemplate>;
  for (const operation of RX_OPERATIONS) {
    const template = config.commands[operation];
    if (
      !isPlainRecord(template) ||
      typeof template.executable !== 'string' ||
      template.executable.length === 0 ||
      !path.isAbsolute(template.executable) ||
      template.executable.includes('\0') ||
      template.executable.includes('\n') ||
      template.executable.includes('\r') ||
      !Array.isArray(template.argv)
    ) {
      throw new RxWorkerError('config_invalid');
    }
    if (PLACEHOLDERS.has(template.executable) || /[{}]/.test(template.executable)) {
      throw new RxWorkerError('config_invalid');
    }
    const argv: string[] = [];
    const counts = new Map<string, number>();
    for (const item of template.argv) {
      if (
        typeof item !== 'string' ||
        item.length === 0 ||
        item.length > 4_096 ||
        item.includes('\0') ||
        item.includes('\n') ||
        item.includes('\r')
      ) {
        throw new RxWorkerError('config_invalid');
      }
      if (PLACEHOLDERS.has(item)) {
        counts.set(item, (counts.get(item) ?? 0) + 1);
      } else if (/[{}]/.test(item)) {
        throw new RxWorkerError('config_invalid');
      }
      argv.push(item);
    }
    if (
      counts.get('{input}') !== 1 ||
      counts.get('{output}') !== 1 ||
      (counts.get('{preset}') ?? 0) > 1 ||
      (counts.get('{strength}') ?? 0) > 1
    ) {
      throw new RxWorkerError('config_invalid');
    }
    validatedCommands[operation] = Object.freeze({
      executable: template.executable,
      argv: Object.freeze(argv),
    });
  }
  return Object.freeze({
    commands: Object.freeze(validatedCommands),
    storageRoot: config.storageRoot,
    timeoutMs: config.timeoutMs,
    maxOutputBytes: config.maxOutputBytes,
    maxStdoutBytes: config.maxStdoutBytes,
    maxStderrBytes: config.maxStderrBytes,
    maxConcurrentJobs: config.maxConcurrentJobs ?? 2,
  });
}

function sha256Hex(bytes: Uint8Array): string {
  return createHash('sha256').update(bytes).digest('hex');
}

function deterministicJobId(request: ValidatedRxRequest): string {
  const material = [
    request.provider,
    request.operation,
    request.recording_id,
    request.input_object_key,
    request.output_object_key,
  ].join('\n');
  return `rx-${createHash('sha256').update(material, 'utf8').digest('hex').slice(0, 32)}`;
}

function copyJob(job: RxJobRecord): RxJobRecord {
  return {
    ...job,
    output_metadata:
      job.output_metadata === null ? null : { ...job.output_metadata },
  };
}

export class NodeRxFileSystem implements RxFileSystem {
  async lstat(targetPath: string): Promise<RxFileStat | null> {
    try {
      const stat = await fsPromises.lstat(targetPath);
      if (stat.isSymbolicLink()) {
        return { kind: 'symlink', size: stat.size };
      }
      if (stat.isFile()) {
        return { kind: 'file', size: stat.size };
      }
      if (stat.isDirectory()) {
        return { kind: 'directory', size: stat.size };
      }
      return { kind: 'other', size: stat.size };
    } catch (error) {
      if (
        typeof error === 'object' &&
        error !== null &&
        'code' in error &&
        (error as { code?: unknown }).code === 'ENOENT'
      ) {
        return null;
      }
      throw new RxWorkerError('unsafe_path');
    }
  }

  async realpath(targetPath: string): Promise<string> {
    try {
      return await fsPromises.realpath(targetPath);
    } catch {
      throw new RxWorkerError('unsafe_path');
    }
  }

  async readFileBounded(
    targetPath: string,
    maxBytes: number,
  ): Promise<Uint8Array> {
    const noFollow =
      typeof fsConstants.O_NOFOLLOW === 'number' ? fsConstants.O_NOFOLLOW : 0;
    let handle: fsPromises.FileHandle | undefined;
    try {
      handle = await fsPromises.open(
        targetPath,
        fsConstants.O_RDONLY | noFollow,
      );
      const stat = await handle.stat();
      if (!stat.isFile()) {
        throw new RxWorkerError('output_invalid');
      }
      if (stat.size <= 0) {
        throw new RxWorkerError('output_invalid');
      }
      if (stat.size > maxBytes) {
        throw new RxWorkerError('output_too_large');
      }
      const buffer = Buffer.alloc(stat.size);
      let offset = 0;
      while (offset < buffer.length) {
        const { bytesRead } = await handle.read(
          buffer,
          offset,
          buffer.length - offset,
          offset,
        );
        if (bytesRead === 0) {
          break;
        }
        offset += bytesRead;
      }
      if (offset !== stat.size) {
        throw new RxWorkerError('output_invalid');
      }
      const extra = Buffer.alloc(1);
      const { bytesRead: extraBytes } = await handle.read(
        extra,
        0,
        1,
        offset,
      );
      if (extraBytes !== 0) {
        throw new RxWorkerError('output_too_large');
      }
      return Uint8Array.from(buffer);
    } catch (error) {
      if (error instanceof RxWorkerError) {
        throw error;
      }
      throw new RxWorkerError('output_invalid');
    } finally {
      if (handle !== undefined) {
        try {
          await handle.close();
        } catch {
          handle = undefined;
        }
      }
    }
  }
}

export class NodeSpawnRxProcessRunner implements RxProcessRunner {
  run(spec: RxProcessSpec, signal: AbortSignal): Promise<RxProcessResult> {
    return new Promise<RxProcessResult>((resolve, reject) => {
      if (signal.aborted) {
        reject(new RxWorkerError('cancelled'));
        return;
      }
      let child;
      try {
        child = spawn(spec.executable, [...spec.args], {
          shell: false,
          stdio: ['ignore', 'pipe', 'pipe'],
          env: {
            PATH: '/usr/bin:/bin',
            LANG: 'C',
            LC_ALL: 'C',
          },
          windowsHide: true,
        });
      } catch {
        reject(new RxWorkerError('spawn_failed'));
        return;
      }

      let settled = false;
      let timedOut = false;
      let cancelled = false;
      let stdoutTruncated = false;
      let stderrTruncated = false;
      let stdoutBytes = 0;
      let stderrBytes = 0;
      const stdoutChunks: Buffer[] = [];
      const stderrChunks: Buffer[] = [];

      const cleanup = (): void => {
        if (timer !== undefined) {
          clearTimeout(timer);
        }
        signal.removeEventListener('abort', onAbort);
      };
      const finishError = (error: RxWorkerError): void => {
        if (settled) {
          return;
        }
        settled = true;
        cleanup();
        reject(error);
      };
      const kill = (): void => {
        try {
          child.kill('SIGKILL');
        } catch {
          // The process may already have exited.
        }
      };
      const onAbort = (): void => {
        cancelled = true;
        kill();
      };
      const timer = setTimeout(() => {
        timedOut = true;
        kill();
      }, spec.timeoutMs);

      signal.addEventListener('abort', onAbort, { once: true });

      if (child.stdout === null || child.stderr === null) {
        kill();
        finishError(new RxWorkerError('spawn_failed'));
        return;
      }

      child.stdout.on('data', (chunk: Buffer) => {
        if (settled || stdoutTruncated) {
          return;
        }
        stdoutBytes += chunk.length;
        if (stdoutBytes > spec.maxStdoutBytes) {
          stdoutTruncated = true;
          kill();
          return;
        }
        stdoutChunks.push(Buffer.from(chunk));
      });
      child.stderr.on('data', (chunk: Buffer) => {
        if (settled || stderrTruncated) {
          return;
        }
        stderrBytes += chunk.length;
        if (stderrBytes > spec.maxStderrBytes) {
          stderrTruncated = true;
          kill();
          return;
        }
        stderrChunks.push(Buffer.from(chunk));
      });
      child.on('error', () => {
        finishError(new RxWorkerError('spawn_failed'));
      });
      child.on('close', (code, closeSignal) => {
        if (settled) {
          return;
        }
        settled = true;
        cleanup();
        if (cancelled) {
          reject(new RxWorkerError('cancelled'));
          return;
        }
        resolve({
          exitCode: code,
          signal: closeSignal ?? null,
          stdout: Buffer.concat(stdoutChunks).toString('utf8'),
          stderr: Buffer.concat(stderrChunks).toString('utf8'),
          timedOut,
          stdoutTruncated,
          stderrTruncated,
        });
      });
    });
  }
}

interface Waiter {
  readonly resolve: () => void;
  readonly reject: (error: RxWorkerError) => void;
  readonly signal: AbortSignal;
  readonly onAbort: () => void;
}

export class RxWorker {
  private readonly config: RxWorkerConfig;
  private readonly fileSystem: RxFileSystem;
  private readonly runner: RxProcessRunner;
  private readonly clock: RxClock;
  private readonly jobStore: RxWorkerJobStore;
  private readonly active = new Map<string, AbortController>();
  private readonly waiters: Waiter[] = [];
  private runningCount = 0;

  constructor(config: RxWorkerConfig, dependencies: RxWorkerDependencies) {
    this.config = validateConfig(config);
    if (
      typeof dependencies !== 'object' ||
      dependencies === null ||
      typeof dependencies.fs !== 'object' ||
      dependencies.fs === null ||
      typeof dependencies.fs.lstat !== 'function' ||
      typeof dependencies.fs.realpath !== 'function' ||
      typeof dependencies.fs.readFileBounded !== 'function' ||
      typeof dependencies.runner !== 'object' ||
      dependencies.runner === null ||
      typeof dependencies.runner.run !== 'function' ||
      typeof dependencies.jobStore !== 'object' ||
      dependencies.jobStore === null ||
      dependencies.jobStore.durability !== 'durable' ||
      typeof dependencies.jobStore.create !== 'function' ||
      typeof dependencies.jobStore.get !== 'function' ||
      typeof dependencies.jobStore.update !== 'function'
    ) {
      throw new RxWorkerError('config_invalid');
    }
    this.fileSystem = dependencies.fs;
    this.runner = dependencies.runner;
    this.jobStore = dependencies.jobStore;
    this.clock = dependencies.clock ?? { nowMs: () => Date.now() };
  }

  async getJob(jobId: string): Promise<RxJobRecord | undefined> {
    if (typeof jobId !== 'string' || !JOB_ID.test(jobId)) {
      return undefined;
    }
    const stored = await this.readStoredJob(jobId);
    return stored === undefined ? undefined : copyJob(stored.record);
  }

  cancel(jobId: string): boolean {
    const controller = this.active.get(jobId);
    if (controller === undefined) {
      return false;
    }
    if (controller.signal.aborted) {
      return true;
    }
    controller.abort();
    return true;
  }

  async run(
    rawRequest: unknown,
    options: RxRunOptions = {},
  ): Promise<RxJobRecord> {
    const request = validateRxRequest(rawRequest);
    const jobId = options.jobId ?? deterministicJobId(request);
    if (typeof jobId !== 'string' || !JOB_ID.test(jobId)) {
      throw new RxWorkerError('schema_invalid');
    }
    const template = this.config.commands[request.operation];
    this.validateParameterTemplate(template, request.parameters);

    const existing = await this.readStoredJob(jobId);
    if (existing !== undefined) {
      return this.resolveDuplicateJob(existing.record, request);
    }

    const nowMs = this.clock.nowMs();
    if (!Number.isSafeInteger(nowMs) || nowMs < 0) {
      throw new RxWorkerError('internal_error');
    }
    const initialJob: RxJobRecord = {
      job_id: jobId,
      provider: 'rx-cli',
      operation: request.operation,
      recording_id: request.recording_id,
      input_object_key: request.input_object_key,
      output_object_key: request.output_object_key,
      state: 'queued',
      progress: 0,
      output_metadata: null,
      error_code: null,
      updated_at_ms: nowMs,
    };
    let created: boolean;
    try {
      created = await this.jobStore.create(copyJob(initialJob));
    } catch {
      throw new RxWorkerError('internal_error', true);
    }
    if (typeof created !== 'boolean') {
      throw new RxWorkerError('internal_error', true);
    }
    if (!created) {
      const raced = await this.readStoredJob(jobId);
      if (raced === undefined) {
        throw new RxWorkerError('internal_error', true);
      }
      return this.resolveDuplicateJob(raced.record, request);
    }

    let job = initialJob;
    let jobVersion = 0;
    const transition = async (
      nextState: RxJobState,
      progress: number,
      metadata: RxOutputMetadata | null,
      errorCode: string | null,
    ): Promise<RxJobRecord> => {
      const next = this.buildTransition(
        job,
        nextState,
        progress,
        metadata,
        errorCode,
      );
      let updated: boolean;
      try {
        updated = await this.jobStore.update(copyJob(next), jobVersion);
      } catch {
        throw new RxWorkerError('internal_error', true);
      }
      if (updated !== true) {
        throw new RxWorkerError('internal_error', true);
      }
      job = next;
      jobVersion += 1;
      return job;
    };

    const controller = new AbortController();
    const externalSignal = options.signal;
    const onExternalAbort = (): void => {
      controller.abort();
    };
    if (externalSignal !== undefined) {
      if (externalSignal.aborted) {
        controller.abort();
      } else {
        externalSignal.addEventListener('abort', onExternalAbort, {
          once: true,
        });
      }
    }
    this.active.set(jobId, controller);

    let slotAcquired = false;
    try {
      await this.acquireSlot(controller.signal);
      slotAcquired = true;
      if (controller.signal.aborted) {
        throw new RxWorkerError('cancelled');
      }
      await transition('running', 1, null, null);

      const inputPath = await this.resolveSafePath(
        request.input_object_key,
        'input',
      );
      const outputPath = await this.resolveSafePath(
        request.output_object_key,
        'output',
      );
      const inputStat = await this.fileSystem.lstat(inputPath);
      if (
        inputStat === null ||
        inputStat.kind !== 'file' ||
        inputStat.size <= 0
      ) {
        throw new RxWorkerError('input_missing');
      }
      const args = this.buildArgs(
        template,
        request.parameters,
        inputPath,
        outputPath,
      );
      const spec: RxProcessSpec = {
        executable: template.executable,
        args,
        timeoutMs: this.config.timeoutMs,
        maxStdoutBytes: this.config.maxStdoutBytes,
        maxStderrBytes: this.config.maxStderrBytes,
      };
      const result = await this.invokeRunner(spec, controller.signal);
      if (controller.signal.aborted) {
        throw new RxWorkerError('cancelled');
      }
      if (result.timedOut) {
        throw new RxWorkerError('timeout', true);
      }
      if (result.stdoutTruncated || result.stderrTruncated) {
        throw new RxWorkerError('process_resource_limit', true);
      }
      if (result.exitCode !== 0 || result.signal !== null) {
        throw new RxWorkerError('process_failed', true);
      }

      const verifiedPath = await this.resolveSafePath(
        request.output_object_key,
        'output',
      );
      if (verifiedPath !== outputPath) {
        throw new RxWorkerError('unsafe_path');
      }
      const outputStat = await this.fileSystem.lstat(verifiedPath);
      if (
        outputStat === null ||
        outputStat.kind !== 'file' ||
        outputStat.size <= 0
      ) {
        throw new RxWorkerError('output_invalid');
      }
      if (outputStat.size > this.config.maxOutputBytes) {
        throw new RxWorkerError('output_too_large');
      }
      const outputBytes = await this.fileSystem.readFileBounded(
        verifiedPath,
        this.config.maxOutputBytes,
      );
      if (outputBytes.byteLength !== outputStat.size) {
        throw new RxWorkerError('output_invalid');
      }
      const digest = sha256Hex(outputBytes);
      if (!HEX_64.test(digest)) {
        throw new RxWorkerError('internal_error');
      }
      if (controller.signal.aborted) {
        throw new RxWorkerError('cancelled');
      }
      const metadata: RxOutputMetadata = {
        recording_id: request.recording_id,
        output_object_key: request.output_object_key,
        sha256: digest,
        size_bytes: outputBytes.byteLength,
      };
      await transition('succeeded', 100, metadata, null);
      return copyJob(job);
    } catch (error) {
      const mapped =
        error instanceof RxWorkerError
          ? error
          : new RxWorkerError('internal_error');
      if (job.state === 'queued' || job.state === 'running') {
        try {
          if (mapped.code === 'cancelled' || controller.signal.aborted) {
            await transition('cancelled', job.progress, null, 'cancelled');
          } else {
            await transition('failed', job.progress, null, mapped.code);
          }
        } catch {
          throw new RxWorkerError('internal_error', true);
        }
      }
      throw mapped;
    } finally {
      this.active.delete(jobId);
      if (externalSignal !== undefined) {
        externalSignal.removeEventListener('abort', onExternalAbort);
      }
      if (slotAcquired) {
        this.releaseSlot();
      }
    }
  }

  private async readStoredJob(
    jobId: string,
  ): Promise<StoredWorkerJob<RxJobRecord> | undefined> {
    let raw: unknown;
    try {
      raw = await this.jobStore.get(jobId);
    } catch {
      throw new RxWorkerError('internal_error', true);
    }
    if (raw === undefined) {
      return undefined;
    }
    try {
      if (typeof raw !== 'object' || raw === null || Array.isArray(raw)) {
        throw new Error('invalid stored job');
      }
      const stored = raw as StoredWorkerJob<RxJobRecord>;
      if (!Number.isSafeInteger(stored.version) || stored.version < 0) {
        throw new Error('invalid stored job');
      }
      const jobRaw: unknown = stored.record;
      if (
        typeof jobRaw !== 'object' ||
        jobRaw === null ||
        Array.isArray(jobRaw)
      ) {
        throw new Error('invalid stored job');
      }
      const job = jobRaw as RxJobRecord;
      if (
        typeof job.job_id !== 'string' ||
        job.job_id !== jobId ||
        !JOB_ID.test(job.job_id) ||
        job.provider !== 'rx-cli' ||
        (job.operation !== 'denoise' &&
          job.operation !== 'voice_isolation') ||
        typeof job.recording_id !== 'string' ||
        !RECORDING_ID.test(job.recording_id) ||
        typeof job.input_object_key !== 'string' ||
        !isSafeObjectKey(job.input_object_key) ||
        typeof job.output_object_key !== 'string' ||
        !isSafeObjectKey(job.output_object_key) ||
        !RX_STATES.has(job.state) ||
        !Number.isSafeInteger(job.progress) ||
        job.progress < 0 ||
        job.progress > 100 ||
        !Number.isSafeInteger(job.updated_at_ms) ||
        job.updated_at_ms < 0 ||
        (job.error_code !== null &&
          (typeof job.error_code !== 'string' ||
            !RX_ERROR_CODE.test(job.error_code)))
      ) {
        throw new Error('invalid stored job');
      }
      let outputMetadata: RxOutputMetadata | null = null;
      if (job.output_metadata !== null) {
        if (!isPlainRecord(job.output_metadata)) {
          throw new Error('invalid stored job');
        }
        const metadata = job.output_metadata;
        if (
          metadata.recording_id !== job.recording_id ||
          typeof metadata.output_object_key !== 'string' ||
          metadata.output_object_key !== job.output_object_key ||
          typeof metadata.sha256 !== 'string' ||
          !HEX_64.test(metadata.sha256) ||
          typeof metadata.size_bytes !== 'number' ||
          !Number.isSafeInteger(metadata.size_bytes) ||
          metadata.size_bytes <= 0
        ) {
          throw new Error('invalid stored job');
        }
        outputMetadata = {
          recording_id: job.recording_id,
          output_object_key: job.output_object_key,
          sha256: metadata.sha256,
          size_bytes: metadata.size_bytes,
        };
      }
      return {
        record: {
          ...job,
          output_metadata: outputMetadata,
        },
        version: stored.version,
      };
    } catch {
      throw new RxWorkerError('internal_error', true);
    }
  }

  private resolveDuplicateJob(
    existing: RxJobRecord,
    request: ValidatedRxRequest,
  ): RxJobRecord {
    if (
      existing.provider !== 'rx-cli' ||
      existing.operation !== request.operation ||
      existing.recording_id !== request.recording_id ||
      existing.input_object_key !== request.input_object_key ||
      existing.output_object_key !== request.output_object_key
    ) {
      throw new RxWorkerError('job_conflict');
    }
    return copyJob(existing);
  }

  private validateParameterTemplate(
    template: RxCommandTemplate,
    parameters: { preset?: string; strength?: number },
  ): void {
    const hasPreset = template.argv.includes('{preset}');
    const hasStrength = template.argv.includes('{strength}');
    if (
      hasPreset !== (parameters.preset !== undefined) ||
      hasStrength !== (parameters.strength !== undefined)
    ) {
      throw new RxWorkerError('parameter_invalid');
    }
  }

  private buildArgs(
    template: RxCommandTemplate,
    parameters: { preset?: string; strength?: number },
    inputPath: string,
    outputPath: string,
  ): string[] {
    return template.argv.map((item) => {
      if (item === '{input}') {
        return inputPath;
      }
      if (item === '{output}') {
        return outputPath;
      }
      if (item === '{preset}') {
        if (parameters.preset === undefined) {
          throw new RxWorkerError('parameter_invalid');
        }
        return parameters.preset;
      }
      if (item === '{strength}') {
        if (parameters.strength === undefined) {
          throw new RxWorkerError('parameter_invalid');
        }
        return String(parameters.strength);
      }
      return item;
    });
  }

  private async resolveSafePath(
    objectKey: string,
    role: 'input' | 'output',
  ): Promise<string> {
    if (!isSafeObjectKey(objectKey)) {
      throw new RxWorkerError('unsafe_path');
    }
    const rootInfo = await this.fileSystem.lstat(this.config.storageRoot);
    if (rootInfo === null || rootInfo.kind !== 'directory') {
      throw new RxWorkerError('unsafe_path');
    }
    const realRoot = await this.fileSystem.realpath(this.config.storageRoot);
    if (!path.isAbsolute(realRoot)) {
      throw new RxWorkerError('unsafe_path');
    }
    if (path.resolve(realRoot) !== path.resolve(this.config.storageRoot)) {
      throw new RxWorkerError('unsafe_path');
    }
    const segments = objectKey.split('/');
    let current = realRoot;
    for (let index = 0; index < segments.length; index += 1) {
      const segment = segments[index];
      if (segment === undefined || segment.length === 0) {
        throw new RxWorkerError('unsafe_path');
      }
      current = path.join(current, segment);
      if (!current.startsWith(`${realRoot}${path.sep}`)) {
        throw new RxWorkerError('unsafe_path');
      }
      const stat = await this.fileSystem.lstat(current);
      const last = index === segments.length - 1;
      if (stat === null) {
        if (role === 'input') {
          throw new RxWorkerError('input_missing');
        }
        if (!last) {
          throw new RxWorkerError('output_invalid');
        }
        return current;
      }
      if (stat.kind === 'symlink') {
        throw new RxWorkerError('unsafe_path');
      }
      if (!last) {
        if (stat.kind !== 'directory') {
          throw new RxWorkerError('unsafe_path');
        }
        continue;
      }
      if (role === 'input') {
        if (stat.kind !== 'file') {
          throw new RxWorkerError('input_missing');
        }
      } else if (stat.kind !== 'file') {
        throw new RxWorkerError('output_invalid');
      }
    }
    return current;
  }

  private buildTransition(
    job: RxJobRecord,
    nextState: RxJobState,
    progress: number,
    metadata: RxOutputMetadata | null,
    errorCode: string | null,
  ): RxJobRecord {
    const allowed =
      (job.state === 'queued' &&
        (nextState === 'running' ||
          nextState === 'cancelled' ||
          nextState === 'failed')) ||
      (job.state === 'running' &&
        (nextState === 'succeeded' ||
          nextState === 'failed' ||
          nextState === 'cancelled'));
    if (!allowed) {
      throw new RxWorkerError('internal_error');
    }
    if (progress < job.progress || progress > 100) {
      throw new RxWorkerError('internal_error');
    }
    const nowMs = this.clock.nowMs();
    if (!Number.isSafeInteger(nowMs) || nowMs < 0) {
      throw new RxWorkerError('internal_error');
    }
    return {
      ...job,
      state: nextState,
      progress,
      output_metadata: metadata === null ? null : { ...metadata },
      error_code: errorCode,
      updated_at_ms: Math.max(job.updated_at_ms, nowMs),
    };
  }

  private invokeRunner(
    spec: RxProcessSpec,
    signal: AbortSignal,
  ): Promise<RxProcessResult> {
    if (signal.aborted) {
      return Promise.reject(new RxWorkerError('cancelled'));
    }
    const localController = new AbortController();
    let onAbort: (() => void) | undefined;
    let timer: NodeJS.Timeout | undefined;
    let timedOut = false;
    let cancelled = false;
    const abortPromise = new Promise<never>((_resolve, reject) => {
      onAbort = (): void => {
        cancelled = true;
        reject(new RxWorkerError('cancelled'));
        localController.abort();
      };
      signal.addEventListener('abort', onAbort, { once: true });
    });
    const timeoutPromise = new Promise<never>((_resolve, reject) => {
      timer = setTimeout(() => {
        timedOut = true;
        reject(new RxWorkerError('timeout', true));
        localController.abort();
      }, spec.timeoutMs);
    });
    return Promise.race([
      this.runner.run(spec, localController.signal),
      abortPromise,
      timeoutPromise,
    ])
      .then((result) => result)
      .catch((error: unknown) => {
        if (timedOut) {
          throw new RxWorkerError('timeout', true);
        }
        if (cancelled) {
          throw new RxWorkerError('cancelled');
        }
        if (error instanceof RxWorkerError) {
          throw error;
        }
        throw new RxWorkerError('process_failed', true);
      })
      .finally(() => {
        if (timer !== undefined) {
          clearTimeout(timer);
        }
        if (onAbort !== undefined) {
          signal.removeEventListener('abort', onAbort);
        }
      });
  }

  private acquireSlot(signal: AbortSignal): Promise<void> {
    if (signal.aborted) {
      return Promise.reject(new RxWorkerError('cancelled'));
    }
    const max = this.config.maxConcurrentJobs ?? 2;
    if (this.runningCount < max) {
      this.runningCount += 1;
      return Promise.resolve();
    }
    return new Promise<void>((resolve, reject) => {
      const waiter: Waiter = {
        resolve: () => {
          signal.removeEventListener('abort', waiter.onAbort);
          resolve();
        },
        reject: (error) => {
          signal.removeEventListener('abort', waiter.onAbort);
          reject(error);
        },
        signal,
        onAbort: () => {
          const index = this.waiters.indexOf(waiter);
          if (index >= 0) {
            this.waiters.splice(index, 1);
          }
          waiter.reject(new RxWorkerError('cancelled'));
        },
      };
      signal.addEventListener('abort', waiter.onAbort, { once: true });
      this.waiters.push(waiter);
    });
  }

  private releaseSlot(): void {
    const next = this.waiters.shift();
    if (next !== undefined) {
      if (next.signal.aborted) {
        next.reject(new RxWorkerError('cancelled'));
        this.releaseSlot();
        return;
      }
      next.resolve();
      return;
    }
    this.runningCount = Math.max(0, this.runningCount - 1);
  }
}
