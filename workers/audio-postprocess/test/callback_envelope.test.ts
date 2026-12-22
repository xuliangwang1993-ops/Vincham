import assert from 'node:assert/strict';
import test from 'node:test';
import {
  CallbackEnvelopeVerifier,
  validateCallbackBody,
  type CallbackBody,
} from '../src/callback_envelope.js';
import {
  ManualClock,
  MemorySecretProvider,
  TestOnlyMemoryReplayStore,
  assertRejectsCode,
  callbackJson,
  sha256Text,
  signedEnvelope,
  type CallbackBodyInput,
} from './fakes.js';

const SECRET_NAME = 'true_spectral_callback_hmac';
const SECRET = 'callback-secret-material-never-log-0123456789abcdef';
const NOW = 1_700_000_000_000;
const TOLERANCE = 60_000;

function submittedBody(jobId = 'job-1'): CallbackBodyInput {
  return {
    job_id: jobId,
    state: 'Submitted',
    progress: 0,
    output_object_key: null,
    sha256: null,
    error_code: null,
  };
}

function makeVerifier(options: { secret?: string | null; maxBodyBytes?: number } = {}): {
  verifier: CallbackEnvelopeVerifier;
  clock: ManualClock;
  secrets: MemorySecretProvider;
} {
  const clock = new ManualClock(NOW);
  const secrets = new MemorySecretProvider();
  const secret = options.secret === undefined ? SECRET : options.secret;
  if (secret !== null) {
    secrets.setSecret(SECRET_NAME, secret);
  }
  const verifier = new CallbackEnvelopeVerifier(
    {
      secretName: SECRET_NAME,
      toleranceMs: TOLERANCE,
      maxBodyBytes: options.maxBodyBytes ?? 4_096,
    },
    {
      secrets,
      clock,
      replayStore: new TestOnlyMemoryReplayStore(),
    },
  );
  return { verifier, clock, secrets };
}

test('callback verifier requires an explicit replay store', () => {
  const clock = new ManualClock(NOW);
  const secrets = new MemorySecretProvider();
  assert.throws(
    () =>
      new CallbackEnvelopeVerifier(
        {
          secretName: SECRET_NAME,
          toleranceMs: TOLERANCE,
          maxBodyBytes: 4_096,
        },
        { secrets, clock } as never,
      ),
    (error: unknown) => {
      assert.ok(error instanceof Error);
      assert.equal(
        (error as Error & { code?: unknown }).code,
        'callback_config_invalid',
      );
      return true;
    },
  );
});

test('callback verifier accepts a valid signed envelope and hides the runtime secret', async () => {
  const { verifier, secrets } = makeVerifier();
  const body = submittedBody();
  const rawBody = callbackJson(body);
  const envelope = signedEnvelope(SECRET, 'webhook-0001', NOW, rawBody);
  const verified: CallbackBody = await verifier.verify(envelope, rawBody);
  assert.deepEqual(verified, body);
  assert.deepEqual(secrets.reads, [SECRET_NAME]);
  assert.equal(JSON.stringify(verified).includes(SECRET), false);
  assert.equal(JSON.stringify(envelope).includes(SECRET), false);
});

test('callback verifier rejects tampering, wrong signatures, and malformed envelopes', async () => {
  const { verifier } = makeVerifier();
  const body = submittedBody();
  const rawBody = callbackJson(body);
  const envelope = signedEnvelope(SECRET, 'webhook-0002', NOW, rawBody);

  await assertRejectsCode(
    verifier.verify(envelope, `${rawBody} `),
    'callback_body_invalid',
  );
  await assertRejectsCode(
    verifier.verify({ ...envelope, signature: '0'.repeat(64) }, rawBody),
    'callback_signature_invalid',
  );
  await assertRejectsCode(
    verifier.verify({ ...envelope, webhook_id: 'webhook-9999' }, rawBody),
    'callback_signature_invalid',
  );
  await assertRejectsCode(
    verifier.verify({ ...envelope, timestamp: NOW + 1 }, rawBody),
    'callback_signature_invalid',
  );
  await assertRejectsCode(
    verifier.verify({ ...envelope, body_sha256: sha256Text('other') }, rawBody),
    'callback_signature_invalid',
  );
  await assertRejectsCode(
    verifier.verify({ ...envelope, extra: true }, rawBody),
    'callback_invalid_envelope',
  );
  await assertRejectsCode(
    verifier.verify({ ...envelope, signature: 'not-hex' }, rawBody),
    'callback_invalid_envelope',
  );
  await assertRejectsCode(
    verifier.verify(null, rawBody),
    'callback_invalid_envelope',
  );
});

test('callback verifier enforces timestamp window boundaries and expiry', async () => {
  const { verifier, clock } = makeVerifier();
  const body = submittedBody();
  const rawBody = callbackJson(body);

  const oldEnvelope = signedEnvelope(
    SECRET,
    'webhook-old-0001',
    NOW - TOLERANCE - 1,
    rawBody,
  );
  await assertRejectsCode(
    verifier.verify(oldEnvelope, rawBody),
    'callback_timestamp_invalid',
  );

  const futureEnvelope = signedEnvelope(
    SECRET,
    'webhook-future-0001',
    NOW + TOLERANCE + 1,
    rawBody,
  );
  await assertRejectsCode(
    verifier.verify(futureEnvelope, rawBody),
    'callback_timestamp_invalid',
  );

  const boundaryEnvelope = signedEnvelope(
    SECRET,
    'webhook-boundary-0001',
    NOW - TOLERANCE,
    rawBody,
  );
  await verifier.verify(boundaryEnvelope, rawBody);

  const expiringEnvelope = signedEnvelope(
    SECRET,
    'webhook-expiring-0001',
    NOW - TOLERANCE + 10,
    rawBody,
  );
  clock.advance(11);
  await assertRejectsCode(
    verifier.verify(expiringEnvelope, rawBody),
    'callback_timestamp_invalid',
  );
});

test('callback verifier rejects replayed webhook identifiers while allowing distinct duplicates', async () => {
  const { verifier } = makeVerifier();
  const body = submittedBody();
  const rawBody = callbackJson(body);
  const firstEnvelope = signedEnvelope(SECRET, 'webhook-replay-0001', NOW, rawBody);
  await verifier.verify(firstEnvelope, rawBody);
  await assertRejectsCode(
    verifier.verify(firstEnvelope, rawBody),
    'callback_replayed',
  );

  const secondEnvelope = signedEnvelope(
    SECRET,
    'webhook-replay-0002',
    NOW,
    rawBody,
  );
  const duplicate = await verifier.verify(secondEnvelope, rawBody);
  assert.deepEqual(duplicate, body);
});

test('callback verifier rejects concurrent replay of the same webhook identifier', async () => {
  const { verifier } = makeVerifier();
  const body = submittedBody();
  const rawBody = callbackJson(body);
  const envelope = signedEnvelope(SECRET, 'webhook-concurrent-0001', NOW, rawBody);
  const results = await Promise.allSettled([
    verifier.verify(envelope, rawBody),
    verifier.verify(envelope, rawBody),
  ]);
  const fulfilled = results.filter((result) => result.status === 'fulfilled');
  const rejected = results.filter((result) => result.status === 'rejected');
  assert.equal(fulfilled.length, 1);
  assert.equal(rejected.length, 1);
  const failure = rejected[0];
  assert.ok(failure !== undefined && failure.status === 'rejected');
  const reason: unknown = failure.reason;
  assert.ok(reason instanceof Error);
  assert.equal((reason as Error & { code?: unknown }).code, 'callback_replayed');
});

test('callback verifier validates locked callback body fields and digest binding', async () => {
  const base = submittedBody();
  const invalidBodies: unknown[] = [
    { ...base, extra: 'field' },
    { ...base, job_id: '../escape' },
    { ...base, state: 'Queued' },
    { ...base, progress: 101 },
    { ...base, progress: -1 },
    { ...base, state: 'Running', output_object_key: 'recordings/a.wav' },
    {
      ...base,
      state: 'Failed',
      progress: 10,
      error_code: null,
    },
    {
      ...base,
      state: 'Succeeded',
      progress: 100,
      output_object_key: 'recordings/a.wav',
      sha256: null,
      error_code: null,
    },
    {
      ...base,
      state: 'Succeeded',
      progress: 100,
      output_object_key: '../a.wav',
      sha256: sha256Text('result'),
      error_code: null,
    },
    {
      ...base,
      state: 'Cancelled',
      output_object_key: 'recordings/a.wav',
    },
  ];
  for (const candidate of invalidBodies) {
    assert.throws(() => validateCallbackBody(candidate), (error: unknown) => {
      assert.ok(error instanceof Error);
      assert.equal(
        (error as Error & { code?: unknown }).code,
        'callback_body_invalid',
      );
      return true;
    });
  }

  const validBodies: CallbackBodyInput[] = [
    {
      ...base,
      state: 'Running',
      progress: 25,
    },
    {
      ...base,
      state: 'Failed',
      progress: 25,
      error_code: 'upstream_failed',
    },
    {
      ...base,
      state: 'Cancelled',
      error_code: 'cancelled_by_user',
    },
    {
      ...base,
      state: 'Succeeded',
      progress: 100,
      output_object_key: 'recordings/a/processed.wav',
      sha256: sha256Text('result'),
      error_code: null,
    },
  ];
  for (const valid of validBodies) {
    assert.deepEqual(validateCallbackBody(valid), valid);
  }
});

test('callback verifier enforces body limits and redacts secret failures', async () => {
  const limited = makeVerifier({ maxBodyBytes: 160 });
  const largeBody = JSON.stringify({ ...submittedBody(), padding: 'x'.repeat(200) });
  const envelope = signedEnvelope(
    SECRET,
    'webhook-large-0001',
    NOW,
    largeBody,
  );
  const largeError = await assertRejectsCode(
    limited.verifier.verify(envelope, largeBody),
    'callback_body_invalid',
  );
  assert.equal(largeError.message.includes('x'.repeat(20)), false);

  const { verifier, secrets } = makeVerifier();
  const smallBody = callbackJson(submittedBody());
  secrets.failReads = true;
  const missingError = await assertRejectsCode(
    verifier.verify(
      signedEnvelope(SECRET, 'webhook-fail-0001', NOW, smallBody),
      smallBody,
    ),
    'callback_secret_unavailable',
  );
  secrets.failReads = false;
  secrets.deleteSecret(SECRET_NAME);
  const absentError = await assertRejectsCode(
    verifier.verify(
      signedEnvelope(SECRET, 'webhook-absent-0001', NOW, smallBody),
      smallBody,
    ),
    'callback_secret_unavailable',
  );
  secrets.setSecret(SECRET_NAME, SECRET);
  const wrongError = await assertRejectsCode(
    verifier.verify(
      signedEnvelope('wrong-secret-value', 'webhook-wrong-0001', NOW, smallBody),
      smallBody,
    ),
    'callback_signature_invalid',
  );
  for (const error of [largeError, missingError, absentError, wrongError]) {
    assert.equal(error.message.includes(SECRET), false);
    assert.equal(error.message.includes('wrong-secret-value'), false);
    assert.equal(error.message.includes('callback-secret-material'), false);
  }
});
