import { BadRequestException, ConflictException, ForbiddenException, UnauthorizedException } from '@nestjs/common';
import type { PoolClient } from 'pg';
import type { Database } from './db';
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
export class McpReadConsent {
  constructor(private readonly db:Database){}
  // Future UI must obtain explicit recipient-specific consent and both authenticated
  // sessions. Neither identity nor owner_id may be taken from a request body.
  async grant(managementAuth:unknown, verified:VerifiedIdentity, request:ConsentRequest) {
    enabled();
    const ids=identity(verified);
    if(request?.confirm!=='ALLOW_CHATGPT_HEALTH_READ'||request.version!==CONSENT_VERSION)throw new BadRequestException('Explicit consent required');
    const m=selection(request.metrics),[a,b]=window(request.from,request.to),e=instant(request.expiresAt);
    if(e.getTime()<=Date.now()||e.getTime()>Date.now()+maxWindow)throw new BadRequestException('Consent expiry must be within 30 days');
    return this.db.authorized(managementAuth,'manage',async(c,g)=>{
      const r=await c.query(`INSERT INTO hb_mcp_read_grants(owner_id,issuer,subject,client_id,metrics,range_start,range_end,expires_at,consent_version)
        VALUES($1,$2,$3,$4,$5,$6,$7,$8,$9)
        ON CONFLICT(issuer,subject,client_id) DO UPDATE SET metrics=EXCLUDED.metrics,range_start=EXCLUDED.range_start,
          range_end=EXCLUDED.range_end,expires_at=EXCLUDED.expires_at,consent_version=EXCLUDED.consent_version,granted_at=clock_timestamp(),revoked_at=NULL
        WHERE hb_mcp_read_grants.owner_id=EXCLUDED.owner_id`,[g.owner_id,...ids,m,a,b,e,CONSENT_VERSION]);
      if(r.rowCount!==1)throw new ConflictException('Identity already linked');
      return {granted:true};
    });
  }
  async revokeAll(managementAuth:unknown) {
    enabled();
    return this.db.authorized(managementAuth,'manage',async(c,g)=>{
      await c.query('UPDATE hb_mcp_read_grants SET revoked_at=COALESCE(revoked_at,clock_timestamp()) WHERE owner_id=$1',[g.owner_id]);
      return {revoked:true};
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
