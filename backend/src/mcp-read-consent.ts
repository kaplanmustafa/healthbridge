import { BadRequestException, ConflictException, ForbiddenException, UnauthorizedException } from '@nestjs/common';
import type { PoolClient } from 'pg';
import { randomBytes, randomUUID, createHash } from 'node:crypto';
import type { Database } from './db';
import { authorizedPairing } from './private-device-enrollment';
import { previewMode } from './preview';

// Internal foundation only. No controller, public route, MCP tool, or runtime activation.
export const MCP_CONSENT_DDL = `
CREATE TABLE IF NOT EXISTS hb_mcp_read_grants (
  owner_id uuid NOT NULL REFERENCES hb_users(id) ON DELETE CASCADE,
  issuer text NOT NULL, subject text NOT NULL, client_id text NOT NULL,
  metrics text[] NOT NULL CHECK(cardinality(metrics) BETWEEN 1 AND 3),
  range_start timestamptz NOT NULL, range_end timestamptz NOT NULL CHECK(range_end > range_start),
  expires_at timestamptz NOT NULL, consent_version text NOT NULL,
  granted_at timestamptz NOT NULL DEFAULT clock_timestamp(), revoked_at timestamptz,
  PRIMARY KEY(issuer,subject,client_id)
);
CREATE INDEX IF NOT EXISTS hb_mcp_read_owner ON hb_mcp_read_grants(owner_id);
CREATE TABLE IF NOT EXISTS hb_mcp_pairings (
  id uuid PRIMARY KEY, owner_id uuid NOT NULL REFERENCES hb_users(id) ON DELETE CASCADE,
  code_hash bytea UNIQUE NOT NULL, proof_hash bytea,
  issuer text, subject text, client_id text,
  expires_at timestamptz NOT NULL, consumed_at timestamptz, cancelled_at timestamptz,
  CHECK ((proof_hash IS NULL AND issuer IS NULL AND subject IS NULL AND client_id IS NULL)
      OR (proof_hash IS NOT NULL AND issuer IS NOT NULL AND subject IS NOT NULL AND client_id IS NOT NULL))
);
CREATE INDEX IF NOT EXISTS hb_mcp_pairing_owner ON hb_mcp_pairings(owner_id);

`;
const allowed = ['steps','weight','sleep'] as const;
export const CONSENT_VERSION = 'chatgpt-health-read-v1';
const maxWindow = 30 * 86400000;
// This type is not proof of authentication. Future callers MUST construct it only
// after verifying signature, issuer, audience, client, expiry and scope server-side.
export interface VerifiedIdentity { issuer:string; subject:string; clientId:string }
function identity(i: VerifiedIdentity) {
  if (!i || [i.issuer,i.subject,i.clientId].some(v=>typeof v!=='string'||!v.trim()||v.length>2048)) throw new UnauthorizedException();
  let url:URL;
  try{url=new URL(i.issuer);}catch{throw new UnauthorizedException();}
  if(url.protocol!=='https:'||url.username||url.password||url.search||url.hash)throw new UnauthorizedException();
  return [i.issuer,i.subject,i.clientId];
}
function enabled() {
  if(previewMode()) throw new ForbiddenException('Real read consent unavailable in synthetic preview');
}
function instant(v: unknown) {
  if(typeof v!=='string'||!/^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(\.\d{1,3})?Z$/.test(v))throw new BadRequestException('UTC timestamp required');
  const n=new Date(v);
  if(!Number.isFinite(n.getTime())||n.toISOString().slice(0,19)!==v.slice(0,19))throw new BadRequestException('Invalid timestamp');
  return n;
}
function window(from:unknown,to:unknown) {
  const a=instant(from),b=instant(to);
  if(b<=a||b.getTime()-a.getTime()>maxWindow)throw new BadRequestException('Maximum range is 30 days');
  return [a,b] as const;
}
function selection(m:unknown):string[]{
  if(!Array.isArray(m)||!m.length||m.length>allowed.length||m.some(v=>!allowed.includes(v))||new Set(m).size!==m.length)throw new BadRequestException('Select distinct allowed metrics');
  return [...m];
}
export interface ConsentRequest { confirm:unknown; version:unknown; metrics:unknown; from:unknown; to:unknown; expiresAt:unknown }
const uuidPattern=/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
function secretHash(value:unknown){
  if(typeof value!=='string'||! /^[A-Za-z0-9_-]{43}$/.test(value))throw new BadRequestException('Invalid pairing secret');
  return createHash('sha256').update(value,'utf8').digest();
}
function validateConsent(request:ConsentRequest){
  if(request?.confirm!=='ALLOW_CHATGPT_HEALTH_READ'||request.version!==CONSENT_VERSION)throw new BadRequestException('Explicit consent required');
  const m=selection(request.metrics),[a,b]=window(request.from,request.to),e=instant(request.expiresAt);
  if(e.getTime()<=Date.now()||e.getTime()>Date.now()+maxWindow)throw new BadRequestException('Consent expiry must be within 30 days');
  return {m,a,b,e};
}
async function writeGrant(c:PoolClient,owner:string,ids:string[],consent:ReturnType<typeof validateConsent>){
  const {m,a,b,e}=consent;
  const r=await c.query(`INSERT INTO hb_mcp_read_grants(owner_id,issuer,subject,client_id,metrics,range_start,range_end,expires_at,consent_version)
    SELECT $1,$2,$3,$4,$5,$6,$7,$8,$9 WHERE $8::timestamptz>clock_timestamp()
    ON CONFLICT(issuer,subject,client_id) DO UPDATE SET metrics=EXCLUDED.metrics,range_start=EXCLUDED.range_start,
      range_end=EXCLUDED.range_end,expires_at=EXCLUDED.expires_at,consent_version=EXCLUDED.consent_version,granted_at=clock_timestamp(),revoked_at=NULL
    WHERE hb_mcp_read_grants.owner_id=EXCLUDED.owner_id`,[owner,...ids,m,a,b,e,CONSENT_VERSION]);
  if(r.rowCount!==1)throw new ConflictException('Identity already linked or consent expired');
}
// Internal transaction helper. Call only after authenticating the exact
// pairing-begin operation and locking/rechecking the owning account.
export async function beginPairingForLockedOwner(c:PoolClient,owner:string){
  enabled();
  await c.query('DELETE FROM hb_mcp_pairings WHERE owner_id=$1',[owner]);
  const id=randomUUID(),code=randomBytes(32).toString('base64url');
  const {rows}=await c.query<{expires_at:Date}>("INSERT INTO hb_mcp_pairings(id,owner_id,code_hash,expires_at) VALUES($1,$2,$3,clock_timestamp()+interval '10 minutes') RETURNING expires_at",[id,owner,secretHash(code)]);
  return {id,code,expiresAt:rows[0].expires_at};
}
// Restriction helpers require the same owner lock used by confirmation/read.
// Neither helper creates a grant or accepts a caller-provided owner on a route.
export async function cancelPairingForLockedOwner(c:PoolClient,owner:string){
  enabled();
  await c.query('DELETE FROM hb_mcp_pairings WHERE owner_id=$1',[owner]);
  return {cancelled:true};
}
export async function revokeAllForLockedOwner(c:PoolClient,owner:string){
  enabled();
  await c.query('DELETE FROM hb_mcp_pairings WHERE owner_id=$1',[owner]);
  await c.query('UPDATE hb_mcp_read_grants SET revoked_at=COALESCE(revoked_at,clock_timestamp()) WHERE owner_id=$1',[owner]);
  return {revoked:true};
}
export class McpReadConsent {
  constructor(private readonly db:Database){}
  // Internal only: proof of both identities must be established by trusted adapters.
  // A management header and a claimant's verified identity are never read from JSON.
  async beginPairing(managementAuth:unknown) {
    enabled();
    return authorizedPairing(this.db,managementAuth,async(c,g)=>{
      return beginPairingForLockedOwner(c,g.owner_id);
    });
  }
  // OAuth claimant receives a separate one-time proof. Claiming alone never grants data access.
  async claimPairing(verified:VerifiedIdentity,code:unknown) {
    enabled();
    const ids=identity(verified),hash=secretHash(code),proof=randomBytes(32).toString('base64url');
    return this.db.transaction(async c=>{
      const initial=await c.query('SELECT owner_id FROM hb_mcp_pairings WHERE code_hash=$1',[hash]);
      if(!initial.rowCount)throw new ForbiddenException('Pairing unavailable');
      const owner=initial.rows[0].owner_id;
      await c.query('SELECT id FROM hb_users WHERE id=$1 FOR UPDATE',[owner]);
      const r=await c.query(`UPDATE hb_mcp_pairings SET issuer=$3,subject=$4,client_id=$5,proof_hash=$6
        WHERE code_hash=$1 AND owner_id=$2 AND proof_hash IS NULL AND expires_at>clock_timestamp()
        AND consumed_at IS NULL AND cancelled_at IS NULL RETURNING id,expires_at`,[hash,owner,...ids,secretHash(proof)]);
      if(r.rowCount!==1)throw new ForbiddenException('Pairing unavailable');
      return {id:r.rows[0].id,proof,expiresAt:r.rows[0].expires_at};
    });
  }
  // Owner must present the claimant's separate proof and explicitly choose the grant.
  // The proof must travel via trusted UI, not chat, logs, or URLs.
  async confirmPairing(managementAuth:unknown,id:unknown,proof:unknown,request:ConsentRequest) {
    enabled();
    if(typeof id!=='string'||!uuidPattern.test(id))throw new BadRequestException('Invalid pairing ID');
    const hash=secretHash(proof),consent=validateConsent(request);
    return authorizedPairing(this.db,managementAuth,async(c,g)=>{
      const r=await c.query(`SELECT issuer,subject,client_id FROM hb_mcp_pairings
        WHERE id=$1 AND owner_id=$2 AND proof_hash=$3 AND expires_at>clock_timestamp()
        AND consumed_at IS NULL AND cancelled_at IS NULL FOR UPDATE`,[id,g.owner_id,hash]);
      if(r.rowCount!==1)throw new ForbiddenException('Pairing unavailable');
      const match=r.rows[0];
      await writeGrant(c,g.owner_id,identity({issuer:match.issuer,subject:match.subject,clientId:match.client_id}),consent);
      const used=await c.query('UPDATE hb_mcp_pairings SET consumed_at=clock_timestamp() WHERE id=$1 AND expires_at>clock_timestamp()',[id]);
      if(used.rowCount!==1)throw new ForbiddenException('Pairing expired');
      return {granted:true};
    });
  }
  async cancelPairing(managementAuth:unknown) {
    enabled();
    return authorizedPairing(this.db,managementAuth,async(c,g)=>{
      return cancelPairingForLockedOwner(c,g.owner_id);
    });
  }
  // Independent of device enrollment: a revoked device session does not remove a
  // previously granted read permission. Only summarize currently unexpired grants.
  async status(managementAuth:unknown) {
    enabled();
    return this.db.authorized(managementAuth,'manage',async(c,g)=>{
      const {rows}=await c.query<{activeGrantCount:number;nextExpiryAt:Date|null}>(`SELECT
        count(*)::int AS "activeGrantCount", min(expires_at) AS "nextExpiryAt"
        FROM hb_mcp_read_grants WHERE owner_id=$1 AND revoked_at IS NULL
        AND expires_at>statement_timestamp() AND consent_version=$2`,[g.owner_id,CONSENT_VERSION]);
      return rows[0];
    });
  }
  async revokeAll(managementAuth:unknown) {
    enabled();
    return authorizedPairing(this.db,managementAuth,async(c,g)=>{
      return revokeAllForLockedOwner(c,g.owner_id);
    });
  }
  // Use callback inside the transaction to serialize reads with revocation/erasure.
  // Future data queries MUST filter by this owner, requested metrics and date range.
  async authorized<T>(verified:VerifiedIdentity,requested:unknown,from:unknown,to:unknown,action:(c:PoolClient,ownerId:string,metrics:string[],from:Date,to:Date)=>Promise<T>):Promise<T>{
    enabled();
    const ids=identity(verified),m=selection(requested),[a,b]=window(from,to);
    return this.db.transaction(async c=>{
      const initial=await c.query('SELECT owner_id FROM hb_mcp_read_grants WHERE issuer=$1 AND subject=$2 AND client_id=$3',ids);
      if(!initial.rowCount)throw new ForbiddenException();
      const owner=initial.rows[0].owner_id;
      await c.query('SELECT id FROM hb_users WHERE id=$1 FOR UPDATE',[owner]);
      const r=await c.query('SELECT owner_id FROM hb_mcp_read_grants WHERE issuer=$1 AND subject=$2 AND client_id=$3 AND owner_id=$4 AND revoked_at IS NULL AND expires_at>clock_timestamp() AND consent_version=$5 AND metrics @> $6::text[] AND range_start<=$7 AND range_end>=$8',[...ids,owner,CONSENT_VERSION,m,a,b]);
      if(!r.rowCount)throw new ForbiddenException();
      return action(c,owner,m,a,b);
    });
  }
}
