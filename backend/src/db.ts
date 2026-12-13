import { Injectable, OnModuleDestroy, OnModuleInit, UnauthorizedException, ForbiddenException } from '@nestjs/common';
import { Pool, PoolClient } from 'pg';
import { randomUUID } from 'node:crypto';
import { encryptionKey, newToken, tokenHash } from './security';
import { previewMode } from './preview';
import { MCP_CONSENT_DDL } from './mcp-read-consent';
import { DEVICE_ENROLLMENT_DDL } from './private-device-enrollment';

// Require certificate and hostname verification when connecting to a third-party DB.
export function databaseUrl(): string {
  const raw = process.env.DATABASE_URL;
  if (!raw) throw new Error('DATABASE_URL required');
  if (process.env.HEALTHBRIDGE_REQUIRE_VERIFIED_DB_TLS === 'true') {
    const url = new URL(raw);
    if (!['postgres:','postgresql:'].includes(url.protocol) ||
        url.searchParams.getAll('sslmode').length !== 1 ||
        url.searchParams.get('sslmode') !== 'verify-full' ||
        ['ssl','sslcert','sslkey','sslrootcert','uselibpqcompat'].some(k=>url.searchParams.has(k))) {
      throw new Error('External database requires sslmode=verify-full');
    }
  }
  return raw;
}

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
CREATE TABLE IF NOT EXISTS hb_preview_bootstrap (
  singleton boolean PRIMARY KEY DEFAULT true CHECK(singleton)
);
`;
@Injectable()
export class Database implements OnModuleInit, OnModuleDestroy {
  readonly key = encryptionKey();
  readonly pool: Pool;
  constructor() {
    this.pool = new Pool({ connectionString: databaseUrl(), max: 10, connectionTimeoutMillis: 10000, idleTimeoutMillis: 10000, statement_timeout: 30000 });
    this.pool.on('error', () => { console.error('Database pool connection error'); });
  }
  async onModuleInit() {
    await this.transaction(async client => {
      await client.query('SELECT pg_advisory_xact_lock(183947201)');
      await client.query(ddl);
      const bootstrap = await client.query('SELECT singleton FROM hb_preview_bootstrap');
      const preview = previewMode();
      if (!preview && bootstrap.rowCount) throw new Error('A preview database cannot be used as a regular database');
      if (!preview) {
        await client.query(MCP_CONSENT_DDL);
        await client.query(DEVICE_ENROLLMENT_DDL);
      }
      if (preview && !bootstrap.rowCount) {
        const hash = process.env.HEALTHBRIDGE_PREVIEW_OWNER_HASH ?? '';
        if (!/^[0-9a-f]{64}$/.test(hash)) throw new Error('A valid locally generated preview owner hash is required for first boot');
        const existing = await client.query('SELECT id FROM hb_users LIMIT 1');
        if (existing.rowCount) throw new Error('Preview must use a fresh database');
        const ownerId = randomUUID();
        await client.query('INSERT INTO hb_users(id) VALUES($1)', [ownerId]);
        await client.query("INSERT INTO hb_tokens(id,owner_id,token_hash,scope,label,metrics) VALUES($1,$2,$3,'manage','Preview management',NULL)", [randomUUID(),ownerId,Buffer.from(hash,'hex')]);
        await client.query('INSERT INTO hb_preview_bootstrap(singleton) VALUES(true)');
      }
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
    if (previewMode()) throw new Error('Preview has one bootstrapped owner');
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
