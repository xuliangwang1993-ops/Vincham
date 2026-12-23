import assert from 'node:assert/strict';
import test from 'node:test';
import {
  TrueSpectralClient,
  TrueSpectralError,
  type HttpRequest,
  type HttpResponse,
  type HttpTransport,
  type WorkerJobStore,
  type PersistedJobRecord,
  type TrueSpectralClientConfig,
} from '../src/true_spectral_client.js';
import type { ReplayStore } from '../src/callback_envelope.js';
import {
  ManualClock,
  MemorySecretProvider,
  TestOnlyMemoryJobStore,
  TestOnlyMemoryReplayStore,
  assertRejectsCode,
  callbackJson,
  sha256Text,
  signedEnvelope,
  type CallbackBodyInput,
} from './fakes.js';

const NOW = 1_700_000_000_000;
const BASE_URL = 'https://spectral.example.test/api';
const API_KEY = 'api-key-secret-material-never-leak-0123456789';
const CALLBACK_SECRET = 'callback-secret-material-never-leak-9876543210';
const API_KEY_NAME = 'true_spectral_api_key';
const CALLBACK_SECRET_NAME = 'true_spectral_callback_hmac';
const INPUT_KEY = 'recordings/rec-1/input.wav';
const OUTPUT_KEY = 'recordings/rec-1/processed.wav';
const RESULT_SHA = sha256Text('processed spectral result');

class FakeTransport implements HttpTransport {
  readonly requests: HttpRequest[] = [];
  handler: (request: HttpRequest) => Promise<HttpResponse>;

  constructor(
    handler: (request: HttpRequest) => Promise<HttpResponse>,
  ) {
    this.handler = handler;
  }

  async send(request: HttpRequest): Promise<HttpResponse> {
    this.requests.push({
      ...request,
      headers: { ...request.headers },
    });
    return this.handler(request);
  }
}

function makeRequest(
  overrides: Record<string, unknown> = {},
): Record<string, unknown> {
  return {
    protocol_version: '1.0',
    recording_id: 'rec-1',
    input_object_key: INPUT_KEY,
    output_object_key: OUTPUT_KEY,
    provider: 'true-spectral',
    operation: 'spectral_rescue',
    parameters: { rescue_level: 2, preserve_voice: true },
    callback_url: 'https://callback.example.test/hooks/true-spectral',
    ...overrides,
  };
}

function makeJob(
  overrides: Record<string, unknown> = {},
): Record<string, unknown> {
  return {
    job_id: 'job-1',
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

function jsonResponse(
  body: unknown,
  status = 200,
): HttpResponse {
  return { status, body: JSON.stringify(body) };
}

function makeClient(
  handler: (request: HttpRequest) => Promise<HttpResponse>,
  options: {
    timeoutMs?: number;
    callbackToleranceMs?: number;
    clock?: ManualClock;
    secrets?: MemorySecretProvider;
    replayStore?: ReplayStore;
    jobStore?: WorkerJobStore<PersistedJobRecord>;
    baseUrl?: string;
  } = {},
): {
  client: TrueSpectralClient;
  transport: FakeTransport;
  secrets: MemorySecretProvider;
  clock: ManualClock;
} {
  const clock = options.clock ?? new ManualClock(NOW);
  const secrets = options.secrets ?? new MemorySecretProvider();
  if (!secrets.reads.includes(API_KEY_NAME)) {
    secrets.setSecret(API_KEY_NAME, API_KEY);
    secrets.setSecret(CALLBACK_SECRET_NAME, CALLBACK_SECRET);
  }
  const transport = new FakeTransport(handler);
  const config: TrueSpectralClientConfig = {
    baseUrl: options.baseUrl ?? BASE_URL,
    timeoutMs: options.timeoutMs ?? 500,
    apiKeySecretName: API_KEY_NAME,
    callbackSecretName: CALLBACK_SECRET_NAME,
    callbackToleranceMs: options.callbackToleranceMs ?? 60_000,
    callbackMaxBodyBytes: 4_096,
  };
  const client = new TrueSpectralClient(config, {
    transport,
    secrets,
    clock,
    replayStore: options.replayStore ?? new TestOnlyMemoryReplayStore(),
    jobStore: options.jobStore ?? new TestOnlyMemoryJobStore(),
  });
  return { client, transport, secrets, clock };
}

function callbackBody(
  overrides: Partial<CallbackBodyInput> = {},
): CallbackBodyInput {
  return {
    job_id: 'job-1',
    state: 'Running',
    progress: 20,
    output_object_key: null,
    sha256: null,
    error_code: null,
    ...overrides,
  };
}

function signedCallback(
  body: CallbackBodyInput,
  webhookId: string,
  timestamp: number,
  secret = CALLBACK_SECRET,
): { envelope: ReturnType<typeof signedEnvelope>; rawBody: string } {
  const rawBody = callbackJson(body);
  return {
    envelope: signedEnvelope(secret, webhookId, timestamp, rawBody),
    rawBody,
  };
}

test('True Spectral validates locked schema, parameters, and configuration', async () => {
  const { client, transport } = makeClient(async () => jsonResponse(makeJob()));
  const missingRecording = makeRequest();
  delete missingRecording.recording_id;

  const invalidRequests: Array<[unknown, string]> = [
    [makeRequest({ protocol_version: '2.0' }), 'schema_invalid'],
    [makeRequest({ provider: 'rx-cli' }), 'schema_invalid'],
    [makeRequest({ operation: 'denoise' }), 'schema_invalid'],
    [makeRequest({ operation: 'voice_isolation' }), 'schema_invalid'],
    [makeRequest({ parameters: [] }), 'schema_invalid'],
    [makeRequest({ parameters: { bad: Number.NaN } }), 'parameters_invalid'],
    [makeRequest({ parameters: { bad: Number.POSITIVE_INFINITY } }), 'parameters_invalid'],
    [makeRequest({ parameters: { ['__proto__']: 'x' } }), 'parameters_invalid'],
    [makeRequest({ callback_url: 'not-a-url' }), 'schema_invalid'],
    [makeRequest({ input_object_key: '../escape.wav' }), 'schema_invalid'],
    [makeRequest({ output_object_key: '/absolute.wav' }), 'schema_invalid'],
    [makeRequest({ output_object_key: INPUT_KEY }), 'schema_invalid'],
    [missingRecording, 'schema_invalid'],
  ];
  for (const [request, code] of invalidRequests) {
    await assertRejectsCode(client.submit(request), code);
  }
  assert.equal(transport.requests.length, 0);

  const invalidConfigs: unknown[] = [
    {
      baseUrl: 'ftp://example.test',
      timeoutMs: 100,
      apiKeySecretName: API_KEY_NAME,
      callbackSecretName: CALLBACK_SECRET_NAME,
      callbackToleranceMs: 1_000,
      callbackMaxBodyBytes: 1_024,
    },
    {
      baseUrl: 'https://user:pass@example.test',
      timeoutMs: 100,
      apiKeySecretName: API_KEY_NAME,
      callbackSecretName: CALLBACK_SECRET_NAME,
      callbackToleranceMs: 1_000,
      callbackMaxBodyBytes: 1_024,
    },
    {
      baseUrl: 'https://example.test/?query=1',
      timeoutMs: 100,
      apiKeySecretName: API_KEY_NAME,
      callbackSecretName: CALLBACK_SECRET_NAME,
      callbackToleranceMs: 1_000,
      callbackMaxBodyBytes: 1_024,
    },
    {
      baseUrl: BASE_URL,
      timeoutMs: 0,
      apiKeySecretName: API_KEY_NAME,
      callbackSecretName: CALLBACK_SECRET_NAME,
      callbackToleranceMs: 1_000,
      callbackMaxBodyBytes: 1_024,
    },
    {
      baseUrl: BASE_URL,
      timeoutMs: 100,
      apiKeySecretName: API_KEY_NAME,
      callbackSecretName: CALLBACK_SECRET_NAME,
      callbackToleranceMs: 0,
      callbackMaxBodyBytes: 1_024,
    },
    {
      baseUrl: BASE_URL,
      timeoutMs: 100,
      apiKeySecretName: API_KEY_NAME,
      callbackSecretName: CALLBACK_SECRET_NAME,
      callbackToleranceMs: 1_000,
      callbackMaxBodyBytes: 0,
    },
    {
      baseUrl: BASE_URL,
      timeoutMs: 100,
      callbackSecretName: CALLBACK_SECRET_NAME,
      callbackToleranceMs: 1_000,
      callbackMaxBodyBytes: 1_024,
    },
    {
      baseUrl: BASE_URL,
      timeoutMs: 100,
      apiKeySecretName: '',
      callbackSecretName: CALLBACK_SECRET_NAME,
      callbackToleranceMs: 1_000,
      callbackMaxBodyBytes: 1_024,
    },
    {
      baseUrl: BASE_URL,
      timeoutMs: 100,
      apiKeySecretName: ' invalid secret name',
      callbackSecretName: CALLBACK_SECRET_NAME,
      callbackToleranceMs: 1_000,
      callbackMaxBodyBytes: 1_024,
    },
    {
      baseUrl: BASE_URL,
      timeoutMs: 100,
      apiKeySecretName: 'api_key\ninjected',
      callbackSecretName: CALLBACK_SECRET_NAME,
      callbackToleranceMs: 1_000,
      callbackMaxBodyBytes: 1_024,
    },
    {
      baseUrl: BASE_URL,
      timeoutMs: 100,
      apiKeySecretName: CALLBACK_SECRET_NAME,
      callbackSecretName: CALLBACK_SECRET_NAME,
      callbackToleranceMs: 1_000,
      callbackMaxBodyBytes: 1_024,
    },
  ];
  for (const config of invalidConfigs) {
    assert.throws(
      () =>
        new TrueSpectralClient(config as TrueSpectralClientConfig, {
          transport,
          secrets: new MemorySecretProvider(),
          clock: new ManualClock(NOW),
          replayStore: new TestOnlyMemoryReplayStore(),
          jobStore: new TestOnlyMemoryJobStore(),
        }),
      (error: unknown) => {
        assert.ok(error instanceof TrueSpectralError);
        assert.equal(error.code, 'config_invalid');
        return true;
      },
    );
  }
  assert.throws(
    () =>
      new TrueSpectralClient(
        {
          baseUrl: BASE_URL,
          timeoutMs: 100,
          apiKeySecretName: API_KEY_NAME,
          callbackSecretName: CALLBACK_SECRET_NAME,
          callbackToleranceMs: 1_000,
          callbackMaxBodyBytes: 1_024,
        },
        {
          transport,
          secrets: new MemorySecretProvider(),
          clock: new ManualClock(NOW),
          jobStore: new TestOnlyMemoryJobStore(),
        } as never,
      ),
    (error: unknown) => {
      assert.ok(error instanceof TrueSpectralError);
      assert.equal(error.code, 'config_invalid');
      return true;
    },
  );
  assert.throws(
    () =>
      new TrueSpectralClient(
        {
          baseUrl: BASE_URL,
          timeoutMs: 100,
          apiKeySecretName: API_KEY_NAME,
          callbackSecretName: CALLBACK_SECRET_NAME,
          callbackToleranceMs: 1_000,
          callbackMaxBodyBytes: 1_024,
        },
        {
          transport,
          secrets: new MemorySecretProvider(),
          clock: new ManualClock(NOW),
          replayStore: new TestOnlyMemoryReplayStore(),
        } as never,
      ),
    (error: unknown) => {
      assert.ok(error instanceof TrueSpectralError);
      assert.equal(error.code, 'config_invalid');
      return true;
    },
  );
});

test('True Spectral submit, poll, and cancel follow v1 endpoints and locked job fields', async () => {
  const { client, transport, secrets } = makeClient(async (request) => {
    if (request.method === 'POST' && request.url.endsWith('/v1/jobs')) {
      return jsonResponse(makeJob(), 201);
    }
    if (request.method === 'GET' && request.url.endsWith('/v1/jobs/job-1')) {
      return jsonResponse(
        makeJob({
          state: 'Running',
          progress: 35,
          updated_at_ms: NOW + 10,
        }),
      );
    }
    if (request.method === 'GET' && request.url.endsWith('/v1/jobs/job-2')) {
      return jsonResponse(makeJob({ job_id: 'job-2' }));
    }
    if (request.method === 'POST' && request.url.endsWith('/v1/jobs/job-2/cancel')) {
      return { status: 204, body: '' };
    }
    return { status: 404, body: '{"detail":"not found"}' };
  });

  const submitted = await client.submit(makeRequest({ extra_json_field: 'ignored' }));
  assert.deepEqual(submitted, makeJob());
  assert.deepEqual(Object.keys(submitted).sort(), [
    'error_code',
    'job_id',
    'operation',
    'output_object_key',
    'progress',
    'provider',
    'state',
    'updated_at_ms',
  ]);
  assert.equal(JSON.stringify(submitted).includes(API_KEY), false);
  assert.equal(transport.requests.length, 1);
  const submitRequest = transport.requests[0];
  assert.ok(submitRequest !== undefined);
  assert.equal(submitRequest.url, `${BASE_URL}/v1/jobs`);
  assert.equal(submitRequest.headers.authorization, `Bearer ${API_KEY}`);
  assert.equal(submitRequest.headers['content-type'], 'application/json');
  assert.equal(submitRequest.body === undefined, false);
  const sentBody = JSON.parse(submitRequest.body ?? '{}') as Record<string, unknown>;
  assert.equal(sentBody.extra_json_field, undefined);
  assert.equal(sentBody.protocol_version, '1.0');
  assert.equal(sentBody.provider, 'true-spectral');
  assert.equal(sentBody.operation, 'spectral_rescue');
  assert.deepEqual(secrets.reads, [API_KEY_NAME]);

  transport.handler = async (request) => {
    if (request.method === 'POST' && request.url.endsWith('/v1/jobs/job-1/request')) {
      return { status: 200, body: '{}' };
    }
    if (request.method === 'GET' && request.url.endsWith('/v1/jobs/job-1')) {
      return jsonResponse(
        makeJob({
          state: 'Running',
          progress: 35,
          updated_at_ms: NOW + 10,
        }),
      );
    }
    return { status: 404, body: '{"detail":"not found"}' };
  };
  const running = await client.poll('job-1');
  assert.equal(running.state, 'Running');
  assert.equal(running.progress, 35);

  transport.handler = async (request) => {
    if (request.method === 'GET' && request.url.endsWith('/v1/jobs/job-1')) {
      return jsonResponse(
        makeJob({
          state: 'Succeeded',
          progress: 100,
          output_object_key: OUTPUT_KEY,
          updated_at_ms: NOW + 20,
        }),
      );
    }
    if (request.method === 'POST' && request.url.endsWith('/v1/jobs/job-2')) {
      return jsonResponse(makeJob({ job_id: 'job-2' }));
    }
    if (request.method === 'POST' && request.url.endsWith('/v1/jobs/job-2/cancel')) {
      return { status: 204, body: '' };
    }
    return { status: 404, body: '{"detail":"not found"}' };
  };
  const succeeded = await client.poll('job-1');
  assert.equal(succeeded.state, 'Succeeded');
  assert.equal(succeeded.output_object_key, OUTPUT_KEY);
  const requestsAfterTerminal = transport.requests.length;
  const cached = await client.poll('job-1');
  assert.deepEqual(cached, succeeded);
  assert.equal(transport.requests.length, requestsAfterTerminal);

  transport.handler = async (request) => {
    if (request.method === 'POST' && request.url.endsWith('/v1/jobs')) {
      return jsonResponse(makeJob({ job_id: 'job-2' }));
    }
    if (request.method === 'POST' && request.url.endsWith('/v1/jobs/job-2/cancel')) {
      return { status: 204, body: '' };
    }
    return { status: 404, body: '{"detail":"not found"}' };
  };
  await client.submit(makeRequest());
  await client.cancel('job-2');
  const cancelled = await client.poll('job-2');
  assert.equal(cancelled.state, 'Cancelled');
  assert.equal(cancelled.error_code, null);
  await client.cancel('job-2');
});

test('True Spectral rejects invalid state transitions, malformed responses, and unknown jobs', async () => {
  let pollState = 'Succeeded';
  let pollProgress = 100;
  let pollJobId = 'job-1';
  let pollProvider = 'true-spectral';
  let pollOperation = 'spectral_rescue';
  const { client, transport } = makeClient(async (request) => {
    if (request.method === 'POST') {
      return jsonResponse(makeJob());
    }
    return jsonResponse(
      makeJob({
        job_id: pollJobId,
        provider: pollProvider,
        operation: pollOperation,
        state: pollState,
        progress: pollProgress,
        output_object_key: pollState === 'Succeeded' ? OUTPUT_KEY : null,
        error_code: pollState === 'Failed' ? 'upstream_failed' : null,
      }),
    );
  });
  await client.submit(makeRequest());
  await assertRejectsCode(client.poll('job-1'), 'invalid_transition');

  pollState = 'Running';
  pollProgress = 50;
  const running = await client.poll('job-1');
  assert.equal(running.state, 'Running');
  pollProgress = 40;
  await assertRejectsCode(client.poll('job-1'), 'invalid_transition');
  pollProgress = 50;
  pollJobId = 'job-other';
  await assertRejectsCode(client.poll('job-1'), 'response_invalid');
  pollJobId = 'job-1';
  pollProvider = 'rx-cli';
  await assertRejectsCode(client.poll('job-1'), 'response_invalid');
  pollProvider = 'true-spectral';
  pollOperation = 'custom';
  await assertRejectsCode(client.poll('job-1'), 'response_invalid');
  pollOperation = 'spectral_rescue';
  pollProgress = 101;
  await assertRejectsCode(client.poll('job-1'), 'response_invalid');
  pollProgress = 50;
  pollState = 'Running';
  transport.handler = async () => ({ status: 200, body: 'not-json' });
  await assertRejectsCode(client.poll('job-1'), 'response_invalid');
  transport.handler = async () => ({
    status: 500,
    body: `{"error":"${API_KEY} ${CALLBACK_SECRET}"}`,
  });
  const serverError = await assertRejectsCode(client.poll('job-1'), 'http_error');
  assert.equal(serverError.message.includes(API_KEY), false);
  assert.equal(serverError.message.includes(CALLBACK_SECRET), false);
  assert.equal((serverError as TrueSpectralError).retryable, true);
  transport.handler = async () => ({ status: 400, body: 'bad request' });
  const clientError = await assertRejectsCode(client.poll('job-1'), 'http_error');
  assert.equal((clientError as TrueSpectralError).retryable, false);
  assert.equal(clientError.message.includes(CALLBACK_SECRET), false);

  await assertRejectsCode(client.poll('job-unknown'), 'job_not_found');

  transport.handler = async (request) => {
    if (request.method === 'POST') {
      return jsonResponse(makeJob({ job_id: 'job-bad-submit', state: 'Running' }));
    }
    return { status: 404, body: '{}' };
  };
  await assertRejectsCode(client.submit(makeRequest()), 'response_invalid');
  transport.handler = async () =>
    jsonResponse(makeJob({ job_id: 'job-bad-op', operation: 'custom' }));
  await assertRejectsCode(client.submit(makeRequest()), 'response_invalid');
  transport.handler = async () =>
    jsonResponse(makeJob({ job_id: 'job-bad-key', output_object_key: 'other/key.wav' }));
  await assertRejectsCode(client.submit(makeRequest()), 'response_invalid');

  let terminalPolls = 0;
  transport.handler = async (request) => {
    if (request.method === 'POST' && request.url.endsWith('/v1/jobs')) {
      return jsonResponse(makeJob({ job_id: 'job-terminal' }));
    }
    if (request.method === 'GET' && terminalPolls === 0) {
      terminalPolls += 1;
      return jsonResponse(
        makeJob({
          job_id: 'job-terminal',
          state: 'Running',
          progress: 50,
        }),
      );
    }
    if (request.method === 'GET') {
      return jsonResponse(
        makeJob({
          job_id: 'job-terminal',
          state: 'Succeeded',
          progress: 100,
          output_object_key: OUTPUT_KEY,
        }),
      );
    }
    return { status: 404, body: '{}' };
  };
  await client.submit(makeRequest());
  await client.poll('job-terminal');
  await client.poll('job-terminal');
  await assertRejectsCode(client.cancel('job-terminal'), 'invalid_transition');
});

test('True Spectral enforces timeouts, external cancellation, and secret redaction', async () => {
  const hanging = makeClient(
    async () => new Promise<HttpResponse>(() => undefined),
    { timeoutMs: 25 },
  );
  const timeoutError = await assertRejectsCode(
    hanging.client.submit(makeRequest()),
    'timeout',
  );
  assert.equal(timeoutError.message.includes(API_KEY), false);
  assert.equal(timeoutError.message.includes(CALLBACK_SECRET), false);
  assert.equal((timeoutError as TrueSpectralError).retryable, true);
  assert.equal(hanging.transport.requests.length, 1);
  assert.equal(hanging.transport.requests[0]?.signal.aborted, true);

  let requestStarted: (() => void) | undefined;
  const started = new Promise<void>((resolve) => {
    requestStarted = resolve;
  });
  const cancellable = makeClient(
    async (request) =>
      new Promise<HttpResponse>((_resolve, reject) => {
        if (requestStarted !== undefined) {
          requestStarted();
        }
        request.signal.addEventListener(
          'abort',
          () => reject(new Error(`${API_KEY} ${CALLBACK_SECRET}`)),
          { once: true },
        );
      }),
  );
  const abortController = new AbortController();
  const pending = cancellable.client.submit(makeRequest(), {
    signal: abortController.signal,
  });
  await started;
  abortController.abort();
  const cancelError = await assertRejectsCode(pending, 'cancelled');
  assert.equal(cancelError.message.includes(API_KEY), false);
  assert.equal((cancelError as TrueSpectralError).retryable, false);

  const preaborted = new AbortController();
  preaborted.abort();
  await assertRejectsCode(
    cancellable.client.submit(makeRequest(), { signal: preaborted.signal }),
    'cancelled',
  );
  assert.equal(cancellable.transport.requests.length, 1);

  const secretFailure = makeClient(async () => {
    throw new Error(`${API_KEY} ${CALLBACK_SECRET}`);
  });
  const transportError = await assertRejectsCode(
    secretFailure.client.submit(makeRequest()),
    'transport_error',
  );
  assert.equal(transportError.message.includes(API_KEY), false);
  assert.equal(transportError.message.includes(CALLBACK_SECRET), false);
  secretFailure.secrets.failReads = true;
  const missingError = await assertRejectsCode(
    secretFailure.client.submit(makeRequest()),
    'secret_unavailable',
  );
  assert.equal(missingError.message.includes(API_KEY), false);
  assert.equal(missingError.message.includes(CALLBACK_SECRET), false);
  secretFailure.secrets.failReads = false;
  secretFailure.secrets.deleteSecret(API_KEY_NAME);
  await assertRejectsCode(
    secretFailure.client.submit(makeRequest()),
    'secret_unavailable',
  );
});

test('True Spectral callbacks enforce signatures, replay, transitions, and idempotence', async () => {
  const { client, clock, secrets } = makeClient(async (request) => {
    if (request.method === 'POST' && request.url.endsWith('/v1/jobs')) {
      const parsed = JSON.parse(request.body ?? '{}') as { recording_id?: string };
      return jsonResponse(
        makeJob({
          job_id: parsed.recording_id === 'rec-2' ? 'job-2' : 'job-1',
        }),
      );
    }
    return { status: 404, body: '{}' };
  });
  await client.submit(makeRequest());
  await client.submit(makeRequest({ recording_id: 'rec-2' }));

  const succeededBody = callbackBody({
    state: 'Succeeded',
    progress: 100,
    output_object_key: OUTPUT_KEY,
    sha256: RESULT_SHA,
  });
  const directSuccess = signedCallback(
    succeededBody,
    'webhook-direct-0001',
    clock.nowMs(),
  );
  await assertRejectsCode(
    client.handleCallback(directSuccess.envelope, directSuccess.rawBody),
    'invalid_transition',
  );

  const running = signedCallback(
    callbackBody(),
    'webhook-running-0001',
    clock.nowMs(),
  );
  const runningJob = await client.handleCallback(running.envelope, running.rawBody);
  assert.equal(runningJob.state, 'Running');
  assert.equal(runningJob.progress, 20);

  const duplicateRunning = signedCallback(
    callbackBody(),
    'webhook-running-0002',
    clock.nowMs(),
  );
  const duplicateJob = await client.handleCallback(
    duplicateRunning.envelope,
    duplicateRunning.rawBody,
  );
  assert.deepEqual(duplicateJob, runningJob);

  clock.advance(5_000);
  const success = signedCallback(
    succeededBody,
    'webhook-success-0001',
    clock.nowMs(),
  );
  const succeededJob = await client.handleCallback(success.envelope, success.rawBody);
  assert.equal(succeededJob.state, 'Succeeded');
  assert.equal(succeededJob.progress, 100);
  assert.equal(succeededJob.output_object_key, OUTPUT_KEY);
  assert.equal('sha256' in succeededJob, false);
  assert.deepEqual(Object.keys(succeededJob).sort(), [
    'error_code',
    'job_id',
    'operation',
    'output_object_key',
    'progress',
    'provider',
    'state',
    'updated_at_ms',
  ]);
  assert.deepEqual(await client.getVerifiedOutput('job-1'), {
    output_object_key: OUTPUT_KEY,
    sha256: RESULT_SHA,
  });

  const duplicateSuccess = signedCallback(
    succeededBody,
    'webhook-success-0002',
    clock.nowMs(),
  );
  const duplicateSucceeded = await client.handleCallback(
    duplicateSuccess.envelope,
    duplicateSuccess.rawBody,
  );
  assert.deepEqual(duplicateSucceeded, succeededJob);

  const conflictingSuccess = signedCallback(
    { ...succeededBody, sha256: sha256Text('different result') },
    'webhook-success-0003',
    clock.nowMs(),
  );
  await assertRejectsCode(
    client.handleCallback(conflictingSuccess.envelope, conflictingSuccess.rawBody),
    'callback_conflict',
  );

  const backwards = signedCallback(
    callbackBody({ progress: 50 }),
    'webhook-backwards-0001',
    clock.nowMs(),
  );
  await assertRejectsCode(
    client.handleCallback(backwards.envelope, backwards.rawBody),
    'invalid_transition',
  );
  const lateFailure = signedCallback(
    callbackBody({
      state: 'Failed',
      progress: 50,
      error_code: 'upstream_failed',
    }),
    'webhook-late-fail-0001',
    clock.nowMs(),
  );
  await assertRejectsCode(
    client.handleCallback(lateFailure.envelope, lateFailure.rawBody),
    'invalid_transition',
  );

  const failedJob = signedCallback(
    callbackBody({ job_id: 'job-2', progress: 20 }),
    'webhook-failed-run-0001',
    clock.nowMs(),
  );
  await client.handleCallback(failedJob.envelope, failedJob.rawBody);
  const failure = signedCallback(
    callbackBody({
      job_id: 'job-2',
      state: 'Failed',
      progress: 60,
      error_code: 'upstream_failed',
    }),
    'webhook-failed-0001',
    clock.nowMs(),
  );
  const failed = await client.handleCallback(failure.envelope, failure.rawBody);
  assert.equal(failed.job_id, 'job-2');
  assert.equal(failed.state, 'Failed');
  assert.equal(failed.error_code, 'upstream_failed');
  const duplicateFailure = signedCallback(
    callbackBody({
      job_id: 'job-2',
      state: 'Failed',
      progress: 60,
      error_code: 'upstream_failed',
    }),
    'webhook-failed-0002',
    clock.nowMs(),
  );
  const idempotentFailure = await client.handleCallback(
    duplicateFailure.envelope,
    duplicateFailure.rawBody,
  );
  assert.deepEqual(idempotentFailure, failed);
  assert.equal(await client.getVerifiedOutput('job-2'), undefined);
  assert.equal(secrets.reads.includes(CALLBACK_SECRET_NAME), true);
});

test('True Spectral callback rejects tampering, expiry, replay, bad output metadata, and redacts secrets', async () => {
  const { client, clock } = makeClient(async () => jsonResponse(makeJob()));
  await client.submit(makeRequest());
  const runningBody = callbackBody();
  const valid = signedCallback(runningBody, 'webhook-valid-0001', clock.nowMs());
  await client.handleCallback(valid.envelope, valid.rawBody);
  await assertRejectsCode(
    client.handleCallback(valid.envelope, valid.rawBody),
    'callback_replayed',
  );

  const tamperedBody = callbackJson(callbackBody({ progress: 30 }));
  const tamperError = await assertRejectsCode(
    client.handleCallback(valid.envelope, tamperedBody),
    'callback_body_invalid',
  );
  assert.equal(tamperError.message.includes(CALLBACK_SECRET), false);
  assert.equal(tamperError.message.includes('Running'), false);

  const wrongSignatureEnvelope = {
    ...valid.envelope,
    signature: '0'.repeat(64),
  };
  await assertRejectsCode(
    client.handleCallback(wrongSignatureEnvelope, valid.rawBody),
    'callback_signature_invalid',
  );

  const expired = signedCallback(
    callbackBody({ progress: 30 }),
    'webhook-expired-0001',
    clock.nowMs() - 60_001,
  );
  await assertRejectsCode(
    client.handleCallback(expired.envelope, expired.rawBody),
    'callback_timestamp_invalid',
  );

  const future = signedCallback(
    callbackBody({ progress: 30 }),
    'webhook-future-0001',
    clock.nowMs() + 60_001,
  );
  await assertRejectsCode(
    client.handleCallback(future.envelope, future.rawBody),
    'callback_timestamp_invalid',
  );

  const badDigestBody = callbackBody({
    state: 'Succeeded',
    progress: 100,
    output_object_key: OUTPUT_KEY,
    sha256: 'A'.repeat(64),
  });
  const badDigest = signedCallback(
    badDigestBody,
    'webhook-bad-digest-0001',
    clock.nowMs(),
  );
  await assertRejectsCode(
    client.handleCallback(badDigest.envelope, badDigest.rawBody),
    'callback_body_invalid',
  );

  const wrongOutput = signedCallback(
    callbackBody({
      state: 'Succeeded',
      progress: 100,
      output_object_key: 'recordings/rec-1/other.wav',
      sha256: RESULT_SHA,
    }),
    'webhook-wrong-output-0001',
    clock.nowMs(),
  );
  await assertRejectsCode(
    client.handleCallback(wrongOutput.envelope, wrongOutput.rawBody),
    'callback_conflict',
  );

  const unknownJob = signedCallback(
    callbackBody({ job_id: 'job-missing' }),
    'webhook-unknown-job-0001',
    clock.nowMs(),
  );
  await assertRejectsCode(
    client.handleCallback(unknownJob.envelope, unknownJob.rawBody),
    'job_not_found',
  );

  const badSecret = signedCallback(
    callbackBody({ progress: 30 }),
    'webhook-bad-secret-0001',
    clock.nowMs(),
    'wrong-callback-secret-marker',
  );
  const wrongSecretError = await assertRejectsCode(
    client.handleCallback(badSecret.envelope, badSecret.rawBody),
    'callback_signature_invalid',
  );
  assert.equal(wrongSecretError.message.includes('wrong-callback-secret-marker'), false);
  assert.equal(wrongSecretError.message.includes(CALLBACK_SECRET), false);
  assert.equal(await client.getVerifiedOutput('job-1'), undefined);
});

test('True Spectral read-only status queries do not contact the provider and return defensive copies', async () => {
  const { client, transport, clock } = makeClient(async (request) => {
    if (request.method === 'POST' && request.url.endsWith('/v1/jobs')) {
      return jsonResponse(makeJob(), 201);
    }
    throw new Error('unexpected transport request');
  });
  await client.submit(makeRequest());
  assert.equal(await client.getVerifiedOutput('not a job id'), undefined);
  assert.equal(await client.getVerifiedOutput('job-unknown'), undefined);
  assert.equal(await client.getVerifiedOutput('job-1'), undefined);
  assert.equal(transport.requests.length, 1);

  const running = signedCallback(
    callbackBody(),
    'webhook-status-run-0001',
    clock.nowMs(),
  );
  await client.handleCallback(running.envelope, running.rawBody);
  const success = signedCallback(
    callbackBody({
      state: 'Succeeded',
      progress: 100,
      output_object_key: OUTPUT_KEY,
      sha256: RESULT_SHA,
    }),
    'webhook-status-ok-0001',
    clock.nowMs(),
  );
  await client.handleCallback(success.envelope, success.rawBody);

  const requestsBeforeStatus = transport.requests.length;
  await assertRejectsCode(client.poll('not a job id'), 'schema_invalid');
  const verified = await client.getVerifiedOutput('job-1');
  assert.deepEqual(verified, {
    output_object_key: OUTPUT_KEY,
    sha256: RESULT_SHA,
  });
  assert.ok(verified !== undefined);
  const mutableVerified = verified as unknown as {
    output_object_key: string;
    sha256: string;
  };
  mutableVerified.sha256 = '0'.repeat(64);
  assert.deepEqual(await client.getVerifiedOutput('job-1'), {
    output_object_key: OUTPUT_KEY,
    sha256: RESULT_SHA,
  });

  const cachedJob = await client.poll('job-1');
  assert.equal(cachedJob.state, 'Succeeded');
  const expectedCachedJob = { ...cachedJob };
  const mutableJob = cachedJob as unknown as {
    output_object_key: string | null;
    state: string;
  };
  mutableJob.output_object_key = 'recordings/tampered.wav';
  mutableJob.state = 'Running';
  assert.deepEqual(await client.poll('job-1'), expectedCachedJob);
  assert.equal(transport.requests.length, requestsBeforeStatus);
});
