import { Injectable, OnModuleDestroy, OnModuleInit, UnauthorizedException, ForbiddenException } from '@nestjs/common';
import { Pool, PoolClient } from 'pg';
import { randomUUID } from 'node:crypto';
import { encryptionKey, newToken, tokenHash } from './security';

export type Scope = 'manage' | 'upload' | 'read';
export interface Grant { id: string; owner_id: string; scope: Scope; metrics: string[] | null }
const ddl = `
CREATE TABLE IF NOT EXISTS hb_users (
  id uuid PRIMARY KEY
);
CREATE TABLE IF NOT EXISTS hb_tokens (
  id uuid PRIMARY KEY, owner_id uuid NOT NULL REFERENCES hb_users(id) ON DELETE CASCADE,
  token_hash bytea UNIQUE NOT NULL, scope text NOT NULL CHECK (scope IN ('manage','read','upload')),
  metrics text[], created_at timestamptz NOT NULL DEFAULT now(), expires_at timestamptz,
  revoked_at timestamptz, label text NOT NULL
);
CREATE TABLE IF NOT EXISTS hb_records (
  owner_id uuid NOT NULL REFERENCES hb_users(id) ON DELETE CASCADE,
  record_id uuid NOT NULL, metric text NOT NULL,
  start_at timestamptz NOT NULL, end_at timestamptz NOT NULL,
  payload bytea NOT NULL, preview bytea NOT NULL, PRIMARY KEY(owner_id,record_id), CHECK(end_at >= start_at)
);
CREATE INDEX IF NOT EXISTS hb_records_metric_time ON hb_records(owner_id,metric,start_at,record_id);
`;
@Injectable()
export class Database implements OnModuleInit, OnModuleDestroy {
  readonly key = encryptionKey();
  readonly pool: Pool;
  constructor() {
    if (!process.env.DATABASE_URL) throw new Error('DATABASE_URL required');
    this.pool = new Pool({ connectionString: process.env.DATABASE_URL, max: 10, connectionTimeoutMillis: 5000, statement_timeout: 30000 });
    this.pool.on('error', () => { console.error('Database pool connection error'); });
  }
  async onModuleInit() {
    await this.transaction(async client => {
      await client.query('SELECT pg_advisory_xact_lock(183947201)');
      await client.query(ddl);
    });
  }
  async onModuleDestroy() { await this.pool.end(); }
  async transaction<T>(action: (c: PoolClient) => Promise<T>): Promise<T> {
    const c = await this.pool.connect();
    try { await c.query('BEGIN'); const result = await action(c); await c.query('COMMIT'); return result; }
    catch (e) { await c.query('ROLLBACK').catch(() => undefined); throw e; }
    finally { c.release(); }
  }
  async authorized<T>(authorization: unknown, scope: Scope, action: (c: PoolClient, grant: Grant) => Promise<T>): Promise<T> {
    if (typeof authorization !== 'string' || !/^Bearer hb_[A-Za-z0-9_-]{43}$/.test(authorization)) throw new UnauthorizedException();
    const hash = tokenHash(authorization.slice(7));
    return this.transaction(async c => {
      const initial = await c.query('SELECT owner_id FROM hb_tokens WHERE token_hash=$1 AND revoked_at IS NULL AND (expires_at IS NULL OR expires_at > now())',[hash]);
      if (!initial.rowCount) throw new UnauthorizedException();
      await c.query('SELECT id FROM hb_users WHERE id=$1 FOR UPDATE',[initial.rows[0].owner_id]);
      const {rows} = await c.query<Grant>('SELECT id,owner_id,scope,metrics FROM hb_tokens WHERE token_hash=$1 AND revoked_at IS NULL AND (expires_at IS NULL OR expires_at > clock_timestamp())',[hash]);
      const grant = rows[0];
      if (!grant) throw new UnauthorizedException();
      if (grant.scope !== scope) throw new ForbiddenException('Token scope does not allow this operation');
      return action(c, grant);
    });
  }
  async issue(c: PoolClient, owner: string, scope: Scope, label: string, metrics: string[] | null, expiresAt: Date | null) {
    const id = randomUUID(), token = newToken();
    await c.query('INSERT INTO hb_tokens(id,owner_id,token_hash,scope,label,metrics,expires_at) VALUES($1,$2,$3,$4,$5,$6,$7)',[id,owner,tokenHash(token),scope,label,metrics,expiresAt]);
    return {id, token, scope, label, metrics, expiresAt};
  }
  async createUser() {
    return this.transaction(async c => {
      const ownerId = randomUUID();
      await c.query('INSERT INTO hb_users(id) VALUES($1)',[ownerId]);
      return {ownerId, ...await this.issue(c,ownerId,'manage','Owner management',null,null)};
    });
  }
}
export function allow(grant: Grant, wanted: string[]) {
  if (grant.metrics && wanted.some(m => !grant.metrics!.includes(m))) throw new ForbiddenException('Metric not permitted');
}
