import assert from 'node:assert/strict';
import test from 'node:test';
import {
  createProductionTrueSpectralClient,
  InMemoryJobStateStore,
  TrueSpectralClient,
  TrueSpectralError,
  type HttpRequest,
  type HttpResponse,
  type HttpTransport,
  type ProductionTrueSpectralDependencies,
  type TrueSpectralClientConfig,
} from '../src/true_spectral_client.js';
import { InMemoryReplayStore } from '../src/callback_envelope.js';
import {
  ManualClock,
  MemorySecretProvider,
  PersistentFakeJobStateStore,
  PersistentFakeReplayStore,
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

  constructor(handler: (request: HttpRequest) => Promise<HttpResponse>) {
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

function baseConfig(): TrueSpectralClientConfig {
  return {
    baseUrl: BASE_URL,
    timeoutMs: 500,
    apiKeySecretName: API_KEY_NAME,
    callbackSecretName: CALLBACK_SECRET_NAME,
    callbackToleranceMs: 60_000,
    callbackMaxBodyBytes: 4_096,
  };
}

function makeSecrets(): MemorySecretProvider {
  const secrets = new MemorySecretProvider();
  secrets.setSecret(API_KEY_NAME, API_KEY);
  secrets.setSecret(CALLBACK_SECRET_NAME, CALLBACK_SECRET);
  return secrets;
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

function jsonResponse(body: unknown, status = 200): HttpResponse {
  return { status, body: JSON.stringify(body) };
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
): { envelope: ReturnType<typeof signedEnvelope>; rawBody: string } {
  const rawBody = callbackJson(body);
  return {
    envelope: signedEnvelope(CALLBACK_SECRET, webhookId, timestamp, rawBody),
    rawBody,
  };
}

function assertConfigInvalid(operation: () => unknown): void {
  assert.throws(operation, (error: unknown) => {
    assert.ok(error instanceof TrueSpectralError);
    assert.equal(error.code, 'config_invalid');
    return true;
  });
}

test('API key secret name is required, validated, and prevents unauthenticated requests', async () => {
  const transport = new FakeTransport(async () => jsonResponse(makeJob(), 201));
  const clock = new ManualClock(NOW);
  const secrets = makeSecrets();
  const dependencies = {
    transport,
    secrets,
    clock,
    replayStore: new InMemoryReplayStore(),
    jobStateStore: new InMemoryJobStateStore(),
  };
  const invalidNames: unknown[] = [
    undefined,
    null,
    '',
    ' leading',
    'trailing ',
    'api key name',
    'api_key\ninjected',
    'api_key\r',
    'x'.repeat(129),
    CALLBACK_SECRET_NAME,
  ];
  for (const apiKeySecretName of invalidNames) {
    const config = {
      ...baseConfig(),
      apiKeySecretName,
    } as unknown as TrueSpectralClientConfig;
    assertConfigInvalid(() => new TrueSpectralClient(config, dependencies));
  }
  const missingKeyConfig = { ...baseConfig() };
  delete (missingKeyConfig as { apiKeySecretName?: string }).apiKeySecretName;
  assertConfigInvalid(
    () =>
      new TrueSpectralClient(
        missingKeyConfig as TrueSpectralClientConfig,
        dependencies,
      ),
  );

  const client = new TrueSpectralClient(baseConfig(), dependencies);
  const submitted = await client.submit(makeRequest());
  assert.equal(submitted.state, 'Submitted');
  assert.equal(transport.requests.length, 1);
  assert.equal(
    transport.requests[0]?.headers.authorization,
    `Bearer ${API_KEY}`,
  );
  secrets.deleteSecret(API_KEY_NAME);
  await assertRejectsCode(client.submit(makeRequest()), 'secret_unavailable');
  await assertRejectsCode(client.poll('job-1'), 'secret_unavailable');
  assert.equal(transport.requests.length, 1);
});

test('production factory accepts explicit durable stores and refuses volatile or unmarked stores', async () => {
  const durableReplay = new PersistentFakeReplayStore();
  const durableJob = new PersistentFakeJobStateStore();
  const volatileReplay = new InMemoryReplayStore();
  const volatileJob = new InMemoryJobStateStore();
  const transport = new FakeTransport(async () => jsonResponse(makeJob(), 201));
  const clock = new ManualClock(NOW);
  const secrets = makeSecrets();
  const config = baseConfig();

  const production = createProductionTrueSpectralClient(config, {
    transport,
    secrets,
    clock,
    replayStore: durableReplay,
    jobStateStore: durableJob,
  });
  const submitted = await production.submit(makeRequest());
  assert.equal(submitted.job_id, 'job-1');
  assert.equal(transport.requests.length, 1);
  assert.equal(
    transport.requests[0]?.headers.authorization,
    `Bearer ${API_KEY}`,
  );

  const unmarkedReplay = { claim: (): boolean => true };
  const unmarkedJob = {
    get: (): undefined => undefined,
    create: (): boolean => true,
    update: (): boolean => true,
  };
  const rejectedDependencies: unknown[] = [
    {
      transport,
      secrets,
      clock,
      replayStore: volatileReplay,
      jobStateStore: durableJob,
    },
    {
      transport,
      secrets,
      clock,
      replayStore: durableReplay,
      jobStateStore: volatileJob,
    },
    {
      transport,
      secrets,
      clock,
      replayStore: volatileReplay,
      jobStateStore: volatileJob,
    },
    {
      transport,
      secrets,
      clock,
      replayStore: unmarkedReplay,
      jobStateStore: durableJob,
    },
    {
      transport,
      secrets,
      clock,
      replayStore: durableReplay,
      jobStateStore: unmarkedJob,
    },
    null,
  ];
  for (const dependencies of rejectedDependencies) {
    assertConfigInvalid(() =>
      createProductionTrueSpectralClient(
        config,
        dependencies as ProductionTrueSpectralDependencies,
      ),
    );
  }
  assert.equal(transport.requests.length, 1);
});

test('restart durability preserves job state, verified output, and replay claims', async () => {
  const replayStore = new PersistentFakeReplayStore();
  const jobStateStore = new PersistentFakeJobStateStore();
  const clock = new ManualClock(NOW);
  const secrets = makeSecrets();
  const config = baseConfig();
  const createClient = (transport: HttpTransport): TrueSpectralClient =>
    createProductionTrueSpectralClient(config, {
      transport,
      secrets,
      clock,
      replayStore,
      jobStateStore,
    });

  const firstTransport = new FakeTransport(async (request) => {
    if (request.method === 'POST' && request.url.endsWith('/v1/jobs')) {
      return jsonResponse(makeJob(), 201);
    }
    throw new Error('unexpected transport request');
  });
  const first = createClient(firstTransport);
  await first.submit(makeRequest());
  const running = signedCallback(
    callbackBody(),
    'webhook-restart-run-0001',
    clock.nowMs(),
  );
  const runningJob = await first.handleCallback(
    running.envelope,
    running.rawBody,
  );
  assert.equal(runningJob.state, 'Running');
  assert.equal(firstTransport.requests.length, 1);

  const secondTransport = new FakeTransport(async () => {
    throw new Error('unexpected transport request');
  });
  const second = createClient(secondTransport);
  await assertRejectsCode(
    second.handleCallback(running.envelope, running.rawBody),
    'callback_replayed',
  );
  assert.equal(await second.getVerifiedOutput('job-1'), undefined);
  const succeededBody = callbackBody({
    state: 'Succeeded',
    progress: 100,
    output_object_key: OUTPUT_KEY,
    sha256: RESULT_SHA,
  });
  const success = signedCallback(
    succeededBody,
    'webhook-restart-ok-0001',
    clock.nowMs(),
  );
  const succeededJob = await second.handleCallback(
    success.envelope,
    success.rawBody,
  );
  assert.equal(succeededJob.state, 'Succeeded');
  assert.equal(secondTransport.requests.length, 0);

  const thirdTransport = new FakeTransport(async () => {
    throw new Error('unexpected transport request');
  });
  const third = createClient(thirdTransport);
  assert.deepEqual(await third.getVerifiedOutput('job-1'), {
    output_object_key: OUTPUT_KEY,
    sha256: RESULT_SHA,
  });
  const cached = await third.poll('job-1');
  assert.deepEqual(cached, succeededJob);
  assert.equal(thirdTransport.requests.length, 0);
  const duplicate = signedCallback(
    succeededBody,
    'webhook-restart-ok-0002',
    clock.nowMs(),
  );
  assert.deepEqual(
    await third.handleCallback(duplicate.envelope, duplicate.rawBody),
    succeededJob,
  );
  const conflict = signedCallback(
    { ...succeededBody, sha256: sha256Text('different result') },
    'webhook-restart-ok-0003',
    clock.nowMs(),
  );
  await assertRejectsCode(
    third.handleCallback(conflict.envelope, conflict.rawBody),
    'callback_conflict',
  );
  assert.equal(thirdTransport.requests.length, 0);

  const fourthTransport = new FakeTransport(async () =>
    jsonResponse(makeJob(), 201),
  );
  const fourth = createClient(fourthTransport);
  await assertRejectsCode(fourth.submit(makeRequest()), 'job_conflict');
  assert.equal(fourthTransport.requests.length, 1);
  assert.deepEqual(await fourth.getVerifiedOutput('job-1'), {
    output_object_key: OUTPUT_KEY,
    sha256: RESULT_SHA,
  });
});

test('restart durability resumes a non-terminal job and stores later transitions', async () => {
  const replayStore = new PersistentFakeReplayStore();
  const jobStateStore = new PersistentFakeJobStateStore();
  const clock = new ManualClock(NOW);
  const secrets = makeSecrets();
  const config = baseConfig();
  const createClient = (transport: HttpTransport): TrueSpectralClient =>
    createProductionTrueSpectralClient(config, {
      transport,
      secrets,
      clock,
      replayStore,
      jobStateStore,
    });

  const submitTransport = new FakeTransport(async (request) => {
    if (request.method === 'POST' && request.url.endsWith('/v1/jobs')) {
      const parsed = JSON.parse(request.body ?? '{}') as {
        recording_id?: string;
      };
      return jsonResponse(
        makeJob({
          job_id: parsed.recording_id === 'rec-2' ? 'job-2' : 'job-1',
        }),
        201,
      );
    }
    throw new Error('unexpected transport request');
  });
  const first = createClient(submitTransport);
  const submitted = await first.submit(
    makeRequest({ recording_id: 'rec-2' }),
  );
  assert.equal(submitted.job_id, 'job-2');
  assert.equal(submitted.state, 'Submitted');

  const runningTransport = new FakeTransport(async (request) => {
    if (request.method === 'GET' && request.url.endsWith('/v1/jobs/job-2')) {
      return jsonResponse(
        makeJob({
          job_id: 'job-2',
          state: 'Running',
          progress: 40,
          updated_at_ms: NOW + 10,
        }),
      );
    }
    throw new Error('unexpected transport request');
  });
  const second = createClient(runningTransport);
  const running = await second.poll('job-2');
  assert.equal(running.state, 'Running');
  assert.equal(running.progress, 40);
  assert.equal(runningTransport.requests.length, 1);

  const succeededTransport = new FakeTransport(async (request) => {
    if (request.method === 'GET' && request.url.endsWith('/v1/jobs/job-2')) {
      return jsonResponse(
        makeJob({
          job_id: 'job-2',
          state: 'Succeeded',
          progress: 100,
          output_object_key: OUTPUT_KEY,
          updated_at_ms: NOW + 20,
        }),
      );
    }
    throw new Error('unexpected transport request');
  });
  const third = createClient(succeededTransport);
  const succeeded = await third.poll('job-2');
  assert.equal(succeeded.state, 'Succeeded');
  assert.equal(succeeded.progress, 100);
  assert.equal(succeeded.output_object_key, OUTPUT_KEY);
  assert.equal(succeededTransport.requests.length, 1);
  assert.equal(await third.getVerifiedOutput('job-2'), undefined);

  const cachedTransport = new FakeTransport(async () => {
    throw new Error('unexpected transport request');
  });
  const fourth = createClient(cachedTransport);
  const cached = await fourth.poll('job-2');
  assert.deepEqual(cached, succeeded);
  assert.equal(cachedTransport.requests.length, 0);
});
