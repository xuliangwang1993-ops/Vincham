import assert from 'node:assert/strict';
import test from 'node:test';
import {
  RX_OPERATIONS,
  RxWorker,
  RxWorkerError,
  type RxClock,
  type RxCommandTemplate,
  type RxFileStat,
  type RxFileSystem,
  type RxJobRecord,
  type RxProcessResult,
  type RxProcessRunner,
  type RxProcessSpec,
  type RxWorkerConfig,
} from '../src/rx_worker.js';
import {
  ManualClock,
  TestOnlyPersistentWorkerJobStore,
  TestOnlyWorkerJobStore,
  assertRejectsCode,
  sha256Text,
} from './fakes.js';

const STORAGE_ROOT = '/srv/soundtitle-rx-test';
const INPUT_KEY = 'recordings/rec-1/input.wav';
const OUTPUT_KEY = 'processed/rec-1/denoise.wav';
const INPUT_PATH = `${STORAGE_ROOT}/${INPUT_KEY}`;
const OUTPUT_PATH = `${STORAGE_ROOT}/${OUTPUT_KEY}`;
const INPUT_BYTES = 'RAW_INPUT_AUDIO_MARKER_not_for_errors';
const OUTPUT_BYTES = 'processed-audio-output-bytes';
const SECRET_MARKER = 'SECRET_RUNTIME_TOKEN_should_never_leak';

interface FakeEntry {
  kind: RxFileStat['kind'];
  bytes?: Uint8Array;
}

class FakeRxFileSystem implements RxFileSystem {
  readonly entries = new Map<string, FakeEntry>();

  constructor(root: string) {
    this.entries.set(root, { kind: 'directory' });
    this.addDir(`${root}/recordings`);
    this.addDir(`${root}/processed`);
  }

  addDir(targetPath: string): void {
    this.entries.set(targetPath, { kind: 'directory' });
  }

  addFile(targetPath: string, bytes: Uint8Array): void {
    this.entries.set(targetPath, {
      kind: 'file',
      bytes: Uint8Array.from(bytes),
    });
  }

  addSymlink(targetPath: string): void {
    this.entries.set(targetPath, { kind: 'symlink' });
  }

  async lstat(targetPath: string): Promise<RxFileStat | null> {
    const entry = this.entries.get(targetPath);
    if (entry === undefined) {
      return null;
    }
    return { kind: entry.kind, size: entry.bytes?.byteLength ?? 0 };
  }

  async realpath(targetPath: string): Promise<string> {
    const entry = this.entries.get(targetPath);
    if (entry === undefined) {
      throw new RxWorkerError('unsafe_path');
    }
    return targetPath;
  }

  async readFileBounded(
    targetPath: string,
    maxBytes: number,
  ): Promise<Uint8Array> {
    const entry = this.entries.get(targetPath);
    if (entry === undefined || entry.kind !== 'file' || entry.bytes === undefined) {
      throw new RxWorkerError('output_invalid');
    }
    if (entry.bytes.byteLength <= 0) {
      throw new RxWorkerError('output_invalid');
    }
    if (entry.bytes.byteLength > maxBytes) {
      throw new RxWorkerError('output_too_large');
    }
    return Uint8Array.from(entry.bytes);
  }
}

class FakeRxProcessRunner implements RxProcessRunner {
  readonly calls: RxProcessSpec[] = [];
  handler: (spec: RxProcessSpec, signal: AbortSignal) => Promise<RxProcessResult>;

  constructor(
    handler: (spec: RxProcessSpec, signal: AbortSignal) => Promise<RxProcessResult>,
  ) {
    this.handler = handler;
  }

  async run(spec: RxProcessSpec, signal: AbortSignal): Promise<RxProcessResult> {
    this.calls.push({ ...spec, args: [...spec.args] });
    return this.handler(spec, signal);
  }
}

function okResult(overrides: Partial<RxProcessResult> = {}): RxProcessResult {
  return {
    exitCode: 0,
    signal: null,
    stdout: '',
    stderr: '',
    timedOut: false,
    stdoutTruncated: false,
    stderrTruncated: false,
    ...overrides,
  };
}

function commandTemplates(
  argv: readonly string[] = [
    '--preset',
    '{preset}',
    '--strength',
    '{strength}',
    '--input',
    '{input}',
    '--output',
    '{output}',
  ],
): Record<'denoise' | 'voice_isolation', RxCommandTemplate> {
  return {
    denoise: {
      executable: '/opt/soundtitle/rx-denoise',
      argv,
    },
    voice_isolation: {
      executable: '/opt/soundtitle/rx-voice-isolation',
      argv,
    },
  };
}

function makeConfig(overrides: Partial<RxWorkerConfig> = {}): RxWorkerConfig {
  return {
    commands: commandTemplates(),
    storageRoot: STORAGE_ROOT,
    timeoutMs: 1_000,
    maxOutputBytes: 1_024,
    maxStdoutBytes: 1_024,
    maxStderrBytes: 1_024,
    maxConcurrentJobs: 4,
    ...overrides,
  };
}

function makeRequest(
  overrides: Record<string, unknown> = {},
): Record<string, unknown> {
  return {
    protocol_version: '1.0',
    recording_id: 'rec-1',
    input_object_key: INPUT_KEY,
    output_object_key: OUTPUT_KEY,
    provider: 'rx-cli',
    operation: 'denoise',
    parameters: { preset: 'dialogue-clean', strength: 0.5 },
    ...overrides,
  };
}

function setup(
  configOverrides: Partial<RxWorkerConfig> = {},
  jobStore = new TestOnlyWorkerJobStore(),
): {
  fs: FakeRxFileSystem;
  runner: FakeRxProcessRunner;
  worker: RxWorker;
  store: TestOnlyWorkerJobStore;
  clock: ManualClock;
} {
  const fs = new FakeRxFileSystem(STORAGE_ROOT);
  fs.addDir(`${STORAGE_ROOT}/recordings/rec-1`);
  fs.addDir(`${STORAGE_ROOT}/processed/rec-1`);
  fs.addFile(INPUT_PATH, Buffer.from(INPUT_BYTES, 'utf8'));
  const runner = new FakeRxProcessRunner(async () => {
    fs.addFile(OUTPUT_PATH, Buffer.from(OUTPUT_BYTES, 'utf8'));
    return okResult();
  });
  const clock = new ManualClock(1_000);
  const worker = new RxWorker(makeConfig(configOverrides), {
    fs,
    runner,
    jobStore,
    clock,
  });
  return { fs, runner, worker, store: jobStore, clock };
}

test('RX allowlist contains only denoise and voice_isolation and rejects schema mismatches', async () => {
  assert.deepEqual([...RX_OPERATIONS], ['denoise', 'voice_isolation']);
  const { worker, runner } = setup();
  const missingRecording = makeRequest();
  delete missingRecording.recording_id;

  const invalidRequests: Array<[unknown, string]> = [
    [makeRequest({ protocol_version: '2.0' }), 'schema_invalid'],
    [makeRequest({ provider: 'true-spectral' }), 'schema_invalid'],
    [makeRequest({ operation: 'spectral_rescue' }), 'schema_invalid'],
    [makeRequest({ operation: 'custom' }), 'schema_invalid'],
    [makeRequest({ operation: 'denoise; rm -rf /' }), 'schema_invalid'],
    [missingRecording, 'schema_invalid'],
    [makeRequest({ parameters: [] }), 'schema_invalid'],
    [
      makeRequest({
        parameters: { preset: 'dialogue-clean; touch /tmp/pwned', strength: 0.5 },
      }),
      'parameter_invalid',
    ],
    [
      makeRequest({
        parameters: { preset: 'dialogue-clean', strength: 0.5, extra: 'x' },
      }),
      'parameter_invalid',
    ],
    [makeRequest({ callback_url: 'not a uri' }), 'schema_invalid'],
    [makeRequest({ recording_id: '../escape' }), 'schema_invalid'],
    [
      makeRequest({ output_object_key: INPUT_KEY }),
      'schema_invalid',
    ],
  ];

  for (const [request, code] of invalidRequests) {
    await assertRejectsCode(worker.run(request), code);
  }
  assert.equal(runner.calls.length, 0);
  assert.equal(await worker.getJob('rx-unknown'), undefined);
});

test('RX parameters enforce schema, boundaries, and fixed-template compatibility', async () => {
  const { worker, runner, fs } = setup();
  const acceptedStrenghs = [0, 0.5, 1];
  for (let index = 0; index < acceptedStrenghs.length; index += 1) {
    const strength = acceptedStrenghs[index];
    assert.ok(strength !== undefined);
    const record = await worker.run(
      makeRequest({ parameters: { preset: 'dialogue-clean', strength } }),
      { jobId: `job-boundary-${index}` },
    );
    assert.equal(record.state, 'succeeded');
  }
  const maxPreset = `a${'b'.repeat(31)}`;
  const maxPresetRecord = await worker.run(
    makeRequest({ parameters: { preset: maxPreset, strength: 0.25 } }),
    { jobId: 'job-preset-max' },
  );
  assert.equal(maxPresetRecord.state, 'succeeded');
  assert.equal(runner.calls.length, 4);

  const badParameters: unknown[] = [
    { preset: 'dialogue-clean', strength: -0.001 },
    { preset: 'dialogue-clean', strength: 1.001 },
    { preset: 'dialogue-clean', strength: Number.POSITIVE_INFINITY },
    { preset: 'dialogue-clean', strength: Number.NaN },
    { preset: 'dialogue-clean', strength: '0.5' },
    { preset: `a${'b'.repeat(32)}`, strength: 0.5 },
    { preset: '', strength: 0.5 },
    { preset: 'Upper-Case', strength: 0.5 },
    { preset: '$(id)', strength: 0.5 },
    {},
    { strength: 0.5 },
    { preset: 'dialogue-clean' },
  ];
  for (let index = 0; index < badParameters.length; index += 1) {
    await assertRejectsCode(
      worker.run(
        makeRequest({ parameters: badParameters[index] }),
        { jobId: `job-bad-param-${index}` },
      ),
      'parameter_invalid',
    );
  }
  assert.equal(runner.calls.length, 4);

  const fixedTemplate = ['--input', '{input}', '--output', '{output}'];
  const fixedConfig = makeConfig({
    commands: commandTemplates(fixedTemplate),
  });
  const fixedRunner = new FakeRxProcessRunner(async () => {
    fs.addFile(OUTPUT_PATH, Buffer.from(OUTPUT_BYTES, 'utf8'));
    return okResult();
  });
  const fixedWorker = new RxWorker(fixedConfig, {
    fs,
    runner: fixedRunner,
    jobStore: new TestOnlyWorkerJobStore(),
    clock: new ManualClock(2_000),
  });
  const fixedResult = await fixedWorker.run(
    makeRequest({ parameters: {} }),
    { jobId: 'job-fixed-empty' },
  );
  assert.equal(fixedResult.state, 'succeeded');
  await assertRejectsCode(
    fixedWorker.run(makeRequest(), { jobId: 'job-fixed-extra' }),
    'parameter_invalid',
  );
  assert.equal(fixedRunner.calls.length, 1);
});

test('RX maps operations to fixed argv arrays and keeps user data out of executable and flags', async () => {
  const { worker, runner, fs, clock } = setup();
  const result = await worker.run(makeRequest({ extra_field: 'ignored' }), {
    jobId: 'job-map-denoise',
  });
  assert.equal(runner.calls.length, 1);
  const call = runner.calls[0];
  assert.ok(call !== undefined);
  assert.equal(call.executable, '/opt/soundtitle/rx-denoise');
  assert.deepEqual(call.args, [
    '--preset',
    'dialogue-clean',
    '--strength',
    '0.5',
    '--input',
    INPUT_PATH,
    '--output',
    OUTPUT_PATH,
  ]);
  assert.equal(result.provider, 'rx-cli');
  assert.equal(result.operation, 'denoise');
  assert.equal(result.state, 'succeeded');
  assert.equal(result.progress, 100);
  assert.equal(result.error_code, null);
  assert.equal(result.updated_at_ms, clock.nowMs());
  assert.deepEqual(result.output_metadata, {
    recording_id: 'rec-1',
    output_object_key: OUTPUT_KEY,
    sha256: sha256Text(OUTPUT_BYTES),
    size_bytes: Buffer.byteLength(OUTPUT_BYTES, 'utf8'),
  });
  assert.equal(JSON.stringify(result).includes(INPUT_BYTES), false);
  assert.equal(JSON.stringify(result).includes(SECRET_MARKER), false);
  assert.deepEqual(await worker.getJob('job-map-denoise'), result);

  fs.addFile(
    `${STORAGE_ROOT}/recordings/rec-1/input.wav`,
    Buffer.from(INPUT_BYTES, 'utf8'),
  );
  const voice = await worker.run(
    makeRequest({ operation: 'voice_isolation' }),
    { jobId: 'job-map-voice' },
  );
  assert.equal(voice.operation, 'voice_isolation');
  const voiceCall = runner.calls[1];
  assert.ok(voiceCall !== undefined);
  assert.equal(voiceCall.executable, '/opt/soundtitle/rx-voice-isolation');
  await assertRejectsCode(
    worker.run(
      makeRequest({
        recording_id: 'rec-1; touch /tmp/pwned',
      }),
      { jobId: 'job-injection-record' },
    ),
    'schema_invalid',
  );
  await assertRejectsCode(
    worker.run(
      makeRequest({ parameters: { preset: '$(touch /tmp/pwned)', strength: 0.5 } }),
      { jobId: 'job-injection-preset' },
    ),
    'parameter_invalid',
  );
  assert.equal(runner.calls.length, 2);
});

test('RX rejects traversal, invalid keys, missing inputs, and symlink paths', async () => {
  const { worker, runner, fs } = setup();
  const unsafeKeys = [
    '../secret.wav',
    'recordings/../../secret.wav',
    '/etc/passwd',
    'recordings//input.wav',
    'recordings/./input.wav',
    'recordings\\input.wav',
    'recordings/rec 1.wav',
    'recordings/%2e%2e/secret.wav',
    'recordings/rec-1/',
  ];
  for (let index = 0; index < unsafeKeys.length; index += 1) {
    await assertRejectsCode(
      worker.run(
        makeRequest({ input_object_key: unsafeKeys[index] }),
        { jobId: `job-unsafe-key-${index}` },
      ),
      'schema_invalid',
    );
  }
  await assertRejectsCode(
    worker.run(
      makeRequest({ input_object_key: 'recordings/missing/input.wav' }),
      { jobId: 'job-missing-input' },
    ),
    'input_missing',
  );

  const symlinkInputParent = `${STORAGE_ROOT}/recordings/link-parent`;
  fs.addSymlink(symlinkInputParent);
  await assertRejectsCode(
    worker.run(
      makeRequest({
        input_object_key: 'recordings/link-parent/input.wav',
        output_object_key: 'processed/rec-1/out-link.wav',
      }),
      { jobId: 'job-symlink-parent' },
    ),
    'unsafe_path',
  );

  const symlinkInput = `${STORAGE_ROOT}/recordings/rec-1/link.wav`;
  fs.addSymlink(symlinkInput);
  await assertRejectsCode(
    worker.run(
      makeRequest({
        input_object_key: 'recordings/rec-1/link.wav',
        output_object_key: 'processed/rec-1/out-link.wav',
      }),
      { jobId: 'job-symlink-input' },
    ),
    'unsafe_path',
  );

  const symlinkOutput = `${STORAGE_ROOT}/processed/rec-1/out-link.wav`;
  fs.addSymlink(symlinkOutput);
  await assertRejectsCode(
    worker.run(
      makeRequest({ output_object_key: 'processed/rec-1/out-link.wav' }),
      { jobId: 'job-symlink-output' },
    ),
    'unsafe_path',
  );
  assert.equal(runner.calls.length, 0);

  const symlinkRoot = '/srv/soundtitle-rx-link-root';
  const rootFs = new FakeRxFileSystem('/srv/other-root');
  rootFs.entries.set(symlinkRoot, { kind: 'symlink' });
  const rootWorker = new RxWorker(
    makeConfig({ storageRoot: symlinkRoot }),
    {
      fs: rootFs,
      runner,
      jobStore: new TestOnlyWorkerJobStore(),
      clock: new ManualClock(3_000),
    },
  );
  await assertRejectsCode(
    rootWorker.run(makeRequest(), { jobId: 'job-symlink-root' }),
    'unsafe_path',
  );
});

test('RX enforces timeout, resource limits, cancellation, and redacted errors', async () => {
  const { worker, runner, clock } = setup({ timeoutMs: 25 });
  runner.handler = async (_spec, signal) =>
    new Promise<RxProcessResult>((_resolve, reject) => {
      signal.addEventListener(
        'abort',
        () => {
          reject(new Error(`${SECRET_MARKER} ${INPUT_BYTES}`));
        },
        { once: true },
      );
    });
  const timeoutError = await assertRejectsCode(
    worker.run(makeRequest(), { jobId: 'job-timeout' }),
    'timeout',
  );
  assert.equal(timeoutError.message.includes(SECRET_MARKER), false);
  assert.equal(timeoutError.message.includes(INPUT_BYTES), false);
  const timeoutJob = await worker.getJob('job-timeout');
  assert.ok(timeoutJob !== undefined);
  assert.equal(timeoutJob.state, 'failed');
  assert.equal(timeoutJob.error_code, 'timeout');

  const { worker: failureWorker, runner: failureRunner } = setup();
  failureRunner.handler = async () =>
    okResult({
      exitCode: 2,
      stdout: `${SECRET_MARKER} ${INPUT_BYTES}`,
      stderr: `${SECRET_MARKER} ${OUTPUT_BYTES}`,
    });
  const processError = await assertRejectsCode(
    failureWorker.run(makeRequest(), { jobId: 'job-process-fail' }),
    'process_failed',
  );
  for (const text of [SECRET_MARKER, INPUT_BYTES, OUTPUT_BYTES]) {
    assert.equal(processError.message.includes(text), false);
    assert.equal(
      JSON.stringify(await failureWorker.getJob('job-process-fail')).includes(text),
      false,
    );
  }

  failureRunner.handler = async () =>
    okResult({ stdoutTruncated: true, stdout: SECRET_MARKER });
  const limitError = await assertRejectsCode(
    failureWorker.run(makeRequest(), { jobId: 'job-stdout-limit' }),
    'process_resource_limit',
  );
  assert.equal(limitError.message.includes(SECRET_MARKER), false);

  const { worker: sizeWorker, runner: sizeRunner, fs: sizeFs } = setup({
    maxOutputBytes: 16,
  });
  sizeRunner.handler = async () => {
    sizeFs.addFile(OUTPUT_PATH, Buffer.alloc(17, 1));
    return okResult();
  };
  const sizeError = await assertRejectsCode(
    sizeWorker.run(makeRequest(), { jobId: 'job-output-large' }),
    'output_too_large',
  );
  assert.equal(sizeError.message.includes('output-audio'), false);

  const missingWorkerSetup = setup();
  missingWorkerSetup.runner.handler = async () => okResult();
  await assertRejectsCode(
    missingWorkerSetup.worker.run(makeRequest(), {
      jobId: 'job-missing-output',
    }),
    'output_invalid',
  );

  let notifyStarted: (() => void) | undefined;
  const started = new Promise<void>((resolve) => {
    notifyStarted = resolve;
  });
  const cancelSetup = setup();
  cancelSetup.runner.handler = async (_spec, signal) => {
    if (notifyStarted !== undefined) {
      notifyStarted();
    }
    return new Promise<RxProcessResult>((_resolve, reject) => {
      signal.addEventListener(
        'abort',
        () => {
          reject(new Error(SECRET_MARKER));
        },
        { once: true },
      );
    });
  };
  const running = cancelSetup.worker.run(makeRequest(), {
    jobId: 'job-cancel',
  });
  await started;
  assert.equal(cancelSetup.worker.cancel('job-cancel'), true);
  const cancelError = await assertRejectsCode(running, 'cancelled');
  assert.equal(cancelError.message.includes(SECRET_MARKER), false);
  const cancelledJob = await cancelSetup.worker.getJob('job-cancel');
  assert.ok(cancelledJob !== undefined);
  assert.equal(cancelledJob.state, 'cancelled');
  assert.equal(cancelledJob.error_code, 'cancelled');
  assert.equal(cancelSetup.worker.cancel('missing-job'), false);

  const truncatedTimeout = setup();
  truncatedTimeout.runner.handler = async () => okResult({ timedOut: true });
  await assertRejectsCode(
    truncatedTimeout.worker.run(makeRequest(), { jobId: 'job-reported-timeout' }),
    'timeout',
  );
  assert.ok(clock.nowMs() >= 1_000);
});

test('RX configuration rejects relative roots, relative binaries, invalid limits, and missing placeholders', () => {
  const { fs, runner } = setup();
  const invalidConfigs: unknown[] = [
    makeConfig({ storageRoot: 'relative/path' }),
    makeConfig({ timeoutMs: 0 }),
    makeConfig({ timeoutMs: 3_600_001 }),
    makeConfig({ maxOutputBytes: 0 }),
    makeConfig({ maxStdoutBytes: 0 }),
    makeConfig({ maxStderrBytes: 0 }),
    makeConfig({ maxConcurrentJobs: 0 }),
    makeConfig({
      commands: {
        denoise: { executable: 'rx-denoise', argv: ['--input', '{input}', '--output', '{output}'] },
        voice_isolation: { executable: '/opt/rx-voice', argv: ['--input', '{input}', '--output', '{output}'] },
      },
    }),
    makeConfig({
      commands: {
        denoise: { executable: '/opt/rx-denoise', argv: ['--input', '{input}'] },
        voice_isolation: { executable: '/opt/rx-voice', argv: ['--input', '{input}', '--output', '{output}'] },
      },
    }),
    makeConfig({
      commands: {
        denoise: {
          executable: '/opt/rx-denoise',
          argv: ['--input', '{input}', '--output', '{output}', '--bad', '{unknown}'],
        },
        voice_isolation: { executable: '/opt/rx-voice', argv: ['--input', '{input}', '--output', '{output}'] },
      },
    }),
    makeConfig({
      commands: {
        denoise: {
          executable: '/opt/rx-denoise',
          argv: ['--flag={input}', '--output', '{output}'],
        },
        voice_isolation: { executable: '/opt/rx-voice', argv: ['--input', '{input}', '--output', '{output}'] },
      },
    }),
  ];
  for (const config of invalidConfigs) {
    assert.throws(
      () =>
        new RxWorker(config as RxWorkerConfig, {
          fs,
          runner,
          jobStore: new TestOnlyWorkerJobStore(),
          clock: new ManualClock(4_000),
        }),
      (error: unknown) => {
        assert.ok(error instanceof RxWorkerError);
        assert.equal(error.code, 'config_invalid');
        return true;
      },
    );
  }
  const clock: RxClock = new ManualClock(4_000);
  assert.equal(clock.nowMs(), 4_000);
});

test('RX worker requires a durable WorkerJobStore and rejects absent or volatile stores', () => {
  const { fs, runner } = setup();
  const invalidStores: unknown[] = [
    undefined,
    null,
    {},
    { durability: 'durable' },
    {
      durability: 'process-local',
      create: async () => true,
      get: async () => undefined,
      update: async () => false,
    },
  ];
  for (const jobStore of invalidStores) {
    assert.throws(
      () =>
        new RxWorker(makeConfig(), {
          fs,
          runner,
          jobStore: jobStore as never,
          clock: new ManualClock(5_000),
        }),
      (error: unknown) => {
        assert.ok(error instanceof RxWorkerError);
        assert.equal(error.code, 'config_invalid');
        return true;
      },
    );
  }
  assert.throws(
    () =>
      new RxWorker(makeConfig(), {
        fs,
        runner,
        clock: new ManualClock(5_000),
      } as never),
    (error: unknown) => {
      assert.ok(error instanceof RxWorkerError);
      assert.equal(error.code, 'config_invalid');
      return true;
    },
  );
});

test('RX job state survives restart and duplicate job ids are idempotent or conflict', async () => {
  const store = new TestOnlyPersistentWorkerJobStore();
  const first = setup({}, store);
  const result = await first.worker.run(makeRequest(), { jobId: 'job-persist' });
  assert.equal(result.state, 'succeeded');
  assert.deepEqual(await first.worker.getJob('job-persist'), result);

  const secondWorker = new RxWorker(makeConfig(), {
    fs: first.fs,
    runner: first.runner,
    jobStore: store,
    clock: new ManualClock(6_000),
  });
  const replayed = await secondWorker.run(makeRequest(), {
    jobId: 'job-persist',
  });
  assert.deepEqual(replayed, result);
  assert.deepEqual(await secondWorker.getJob('job-persist'), result);
  assert.equal(first.runner.calls.length, 1);

  await assertRejectsCode(
    secondWorker.run(makeRequest({ operation: 'voice_isolation' }), {
      jobId: 'job-persist',
    }),
    'job_conflict',
  );
  assert.equal(first.runner.calls.length, 1);
  assert.deepEqual(await secondWorker.getJob('job-persist'), result);
});

test('concurrent duplicate RX submissions create one job and stale CAS updates fail', async () => {
  const store = new TestOnlyPersistentWorkerJobStore();
  const first = setup({}, store);
  const secondWorker = new RxWorker(makeConfig(), {
    fs: first.fs,
    runner: first.runner,
    jobStore: store,
    clock: new ManualClock(7_000),
  });
  const [firstResult, secondResult] = await Promise.all([
    first.worker.run(makeRequest(), { jobId: 'job-concurrent' }),
    secondWorker.run(makeRequest(), { jobId: 'job-concurrent' }),
  ]);
  const states = new Set([firstResult.state, secondResult.state]);
  assert.ok(states.has('succeeded'));
  assert.equal(first.runner.calls.length, 1);
  const stored = await store.get('job-concurrent');
  assert.ok(stored !== undefined);
  assert.equal(stored.record.state, 'succeeded');
  const staleUpdate = await store.update(stored.record, 0);
  assert.equal(staleUpdate, false);
  const nextUpdate = await store.update(stored.record, stored.version);
  assert.equal(nextUpdate, true);
  const afterUpdate = await store.get('job-concurrent');
  assert.ok(afterUpdate !== undefined);
  assert.equal(afterUpdate.version, stored.version + 1);
});

test('RX getJob is read-only, rejects invalid ids, and returns defensive copies', async () => {
  const store = new TestOnlyWorkerJobStore();
  const { worker, runner } = setup({}, store);
  const result = await worker.run(makeRequest(), { jobId: 'job-status-read' });
  const persistedBefore = await store.get('job-status-read');
  assert.ok(persistedBefore !== undefined);
  const runnerCalls = runner.calls.length;

  assert.equal(await worker.getJob('not a job id'), undefined);
  assert.equal(await worker.getJob('job-unknown'), undefined);
  const fetched = await worker.getJob('job-status-read');
  assert.ok(fetched !== undefined);
  assert.deepEqual(fetched, result);
  assert.ok(fetched.output_metadata !== null);
  fetched.state = 'failed';
  fetched.progress = 0;
  fetched.error_code = 'tampered';
  fetched.output_metadata.sha256 = '0'.repeat(64);
  fetched.output_metadata.size_bytes = 1;

  assert.deepEqual(await worker.getJob('job-status-read'), result);
  assert.deepEqual(await store.get('job-status-read'), persistedBefore);
  assert.equal(runner.calls.length, runnerCalls);
});

test('RX getJob fails closed on corrupted durable records without mutating them', async () => {
  const store = new TestOnlyWorkerJobStore();
  const corrupted: RxJobRecord = {
    job_id: 'job-corrupted',
    provider: 'rx-cli',
    operation: 'denoise',
    recording_id: 'rec-1',
    input_object_key: INPUT_KEY,
    output_object_key: OUTPUT_KEY,
    state: 'succeeded',
    progress: 100,
    output_metadata: {
      recording_id: 'rec-1',
      output_object_key: OUTPUT_KEY,
      sha256: 'a'.repeat(63),
      size_bytes: 1,
    },
    error_code: null,
    updated_at_ms: 1_000,
  };
  assert.equal(await store.create(corrupted), true);
  const persistedBefore = await store.get('job-corrupted');
  assert.ok(persistedBefore !== undefined);
  const { worker, runner } = setup({}, store);

  const readError = await assertRejectsCode(
    worker.getJob('job-corrupted'),
    'internal_error',
  );
  assert.equal((readError as RxWorkerError).retryable, true);
  const runError = await assertRejectsCode(
    worker.run(makeRequest(), { jobId: 'job-corrupted' }),
    'internal_error',
  );
  assert.equal((runError as RxWorkerError).retryable, true);
  assert.deepEqual(await store.get('job-corrupted'), persistedBefore);
  assert.equal(runner.calls.length, 0);
});
