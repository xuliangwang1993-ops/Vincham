# Audio postprocess workers

## True Spectral production composition

`TrueSpectralClient` ships no persistence backend and no default replay or job
store. It is process-local unless constructed with durable adapters:

- `apiKeySecretName` is required and validated; every request loads the bearer
  secret from the injected `RuntimeSecretProvider` and rejects before network
  I/O when the secret is missing.
- `ReplayStore` and `JobStateStore` must be injected explicitly.
- `InMemoryReplayStore` and `InMemoryJobStateStore` are process-local test
  doubles; their state is lost on restart.
- Production composition must use `createProductionTrueSpectralClient()`,
  which rejects stores that do not explicitly declare `durability: 'durable'`.
  Hosts must provide durable database-backed adapters for both webhook replay
  claims and job/verified-output records.
