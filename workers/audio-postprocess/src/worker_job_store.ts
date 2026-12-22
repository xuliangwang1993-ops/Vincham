/**
 * Durable optimistic-concurrency job store contract.
 *
 * Implementations must persist records across restarts and use compare-and-swap
 * on update so concurrent writers cannot overwrite each other. Production
 * stores must only persist identifiers, state, object keys, metadata, and
 * bounded error codes, never raw audio or runtime secrets.
 */
export interface StoredWorkerJob<TRecord> {
  readonly record: TRecord;
  readonly version: number;
}

export interface WorkerJobStore<TRecord = unknown> {
  /** Durable job state is mandatory; there is no process-local default. */
  readonly durability: 'durable';
  create(record: TRecord): Promise<boolean>;
  get(jobId: string): Promise<StoredWorkerJob<TRecord> | undefined>;
  /** Compare-and-swap update; returns false when expectedVersion is stale. */
  update(record: TRecord, expectedVersion: number): Promise<boolean>;
}
