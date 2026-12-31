import { BadRequestException, ForbiddenException, UnauthorizedException } from '@nestjs/common';
import { randomBytes, createHash } from 'node:crypto';
import type { PoolClient } from 'pg';
import type { Database } from './db';
import { previewMode } from './preview';

export const DEVICE_ENROLLMENT_DDL = `
CREATE TABLE IF NOT EXISTS hb_device_enrollment (
  owner_id uuid PRIMARY KEY REFERENCES hb_users(id) ON DELETE CASCADE,
  code_hash bytea UNIQUE NOT NULL,
  expires_at timestamptz NOT NULL
);
-- Existing invitations are legacy-only; a proof invitation must be issued
-- explicitly by owner management. Never infer its mode from a client request.
ALTER TABLE hb_device_enrollment ADD COLUMN IF NOT EXISTS proof_required boolean NOT NULL DEFAULT false;
CREATE TABLE IF NOT EXISTS hb_pairing_sessions (
  owner_id uuid PRIMARY KEY REFERENCES hb_users(id) ON DELETE CASCADE,
  token_hash bytea UNIQUE NOT NULL,
  expires_at timestamptz NOT NULL
);
CREATE TABLE IF NOT EXISTS hb_device_proof_challenges (
  owner_id uuid PRIMARY KEY REFERENCES hb_users(id) ON DELETE CASCADE,
  invitation_hash bytea NOT NULL,
  nonce text UNIQUE NOT NULL,
  public_key_hash text NOT NULL,
  audience text NOT NULL,
  expires_at timestamptz NOT NULL
);
CREATE TABLE IF NOT EXISTS hb_registered_device_keys (
  owner_id uuid PRIMARY KEY REFERENCES hb_users(id) ON DELETE CASCADE,
  device_id uuid UNIQUE NOT NULL,
  public_key text NOT NULL,
  public_key_hash text UNIQUE NOT NULL,
  registered_at timestamptz NOT NULL DEFAULT clock_timestamp()
);
CREATE TABLE IF NOT EXISTS hb_device_restriction_challenges (
  owner_id uuid NOT NULL REFERENCES hb_registered_device_keys(owner_id) ON DELETE CASCADE,
  action text NOT NULL CHECK(action IN ('pairing.cancel','consent.revoke')),
  device_id uuid NOT NULL,
  nonce text UNIQUE NOT NULL,
  public_key_hash text NOT NULL,
  audience text NOT NULL,
  expires_at timestamptz NOT NULL,
  PRIMARY KEY(owner_id,action)
);
CREATE TABLE IF NOT EXISTS hb_device_action_challenges (
  owner_id uuid PRIMARY KEY REFERENCES hb_registered_device_keys(owner_id) ON DELETE CASCADE,
  device_id uuid NOT NULL,
  nonce text UNIQUE NOT NULL,
  public_key_hash text NOT NULL,
  audience text NOT NULL,
  expires_at timestamptz NOT NULL
);
`;
function enabled(){
  if(previewMode())throw new ForbiddenException('Private device enrollment unavailable in preview');
}
function digest(value:string){return createHash('sha256').update(value).digest();}
function secret(){return randomBytes(32).toString('base64url');}
export async function authorizedPairing<T>(db:Database,auth:unknown,action:(c:PoolClient,g:{owner_id:string})=>Promise<T>):Promise<T>{
  enabled();
  if(typeof auth==='string'&&/^Bearer hb_[A-Za-z0-9_-]{43}$/.test(auth))return db.authorized(auth,'manage',action);
  if(typeof auth!=='string'||!/^Bearer hbp_[A-Za-z0-9_-]{43}$/.test(auth))throw new UnauthorizedException();
  const hash=digest(auth.slice(7));
  return db.transaction(async c=>{
    const initial=await c.query('SELECT owner_id FROM hb_pairing_sessions WHERE token_hash=$1 AND expires_at>clock_timestamp()',[hash]);
    if(!initial.rowCount)throw new UnauthorizedException();
    const owner=initial.rows[0].owner_id;
    await c.query('SELECT id FROM hb_users WHERE id=$1 FOR UPDATE',[owner]);
    const valid=await c.query('SELECT owner_id FROM hb_pairing_sessions WHERE owner_id=$1 AND token_hash=$2 AND expires_at>clock_timestamp()',[owner,hash]);
    if(!valid.rowCount)throw new UnauthorizedException();
    return action(c,{owner_id:owner});
  });
}
export class PrivateDeviceEnrollment {
  constructor(private readonly db:Database){}
  // Owner-management only: status is a snapshot, not a proof that a device is
  // trusted or reachable. Do not return the invitation, token, key/ID, hashes,
  // owner or OAuth identity. A registered key's presence is display-only.
  async status(managementAuth:unknown){
    enabled();
    return this.db.authorized(managementAuth,'manage',async(c,g)=>{
      const {rows}=await c.query<{
        invitationExpiresAt:Date|null;
        pairingSessionExpiresAt:Date|null;
        pendingPairingExpiresAt:Date|null;
        hasRegisteredDeviceKey:boolean;
      }>(`SELECT
        (SELECT expires_at FROM hb_device_enrollment
          WHERE owner_id=$1 AND expires_at>statement_timestamp()) AS "invitationExpiresAt",
        (SELECT expires_at FROM hb_pairing_sessions
          WHERE owner_id=$1 AND expires_at>statement_timestamp()) AS "pairingSessionExpiresAt",
        (SELECT max(expires_at) FROM hb_mcp_pairings
          WHERE owner_id=$1 AND expires_at>statement_timestamp()
          AND consumed_at IS NULL AND cancelled_at IS NULL) AS "pendingPairingExpiresAt",
        EXISTS(SELECT 1 FROM hb_registered_device_keys
          WHERE owner_id=$1) AS "hasRegisteredDeviceKey"`,[g.owner_id]);
      return rows[0];
    });
  }
  async issue(managementAuth:unknown){
    return this.issueWithMode(managementAuth,false);
  }
  // Internal only. A future trusted owner UI explicitly chooses proof-only
  // registration; a bearer-only caller cannot switch that invitation's mode.
  async issueProof(managementAuth:unknown){
    return this.issueWithMode(managementAuth,true);
  }
  private async issueWithMode(managementAuth:unknown,proofRequired:boolean){
    enabled();
    return this.db.authorized(managementAuth,'manage',async(c,g)=>{
      if(!proofRequired){
        const proof=await c.query(`SELECT 1 FROM hb_device_enrollment WHERE owner_id=$1 AND proof_required
          UNION ALL SELECT 1 FROM hb_device_proof_challenges WHERE owner_id=$1
          UNION ALL SELECT 1 FROM hb_registered_device_keys WHERE owner_id=$1`,[g.owner_id]);
        if(proof.rowCount)throw new ForbiddenException('Proof enrollment required');
      }
      await c.query('DELETE FROM hb_device_proof_challenges WHERE owner_id=$1',[g.owner_id]);
      const code=secret();
      const r=await c.query(`INSERT INTO hb_device_enrollment(owner_id,code_hash,expires_at,proof_required)
        VALUES($1,$2,clock_timestamp()+interval '10 minutes',$3)
        ON CONFLICT(owner_id) DO UPDATE SET code_hash=EXCLUDED.code_hash,
        expires_at=EXCLUDED.expires_at,proof_required=EXCLUDED.proof_required
        RETURNING expires_at`,[g.owner_id,digest(code),proofRequired]);
      return {code,expiresAt:r.rows[0].expires_at};
    });
  }
  async redeem(code:unknown){
    enabled();
    if(typeof code!=='string'||!/^[A-Za-z0-9_-]{43}$/.test(code))throw new BadRequestException('Invalid enrollment code');
    const hash=digest(code);
    return this.db.transaction(async c=>{
      const initial=await c.query('SELECT owner_id FROM hb_device_enrollment WHERE code_hash=$1',[hash]);
      if(!initial.rowCount)throw new UnauthorizedException();
      const owner=initial.rows[0].owner_id;
      await c.query('SELECT id FROM hb_users WHERE id=$1 FOR UPDATE',[owner]);
      // Never fall back to a bearer-only redemption once a proof challenge
      // or registered device exists. This legacy flow is not trusted enrollment.
      const proof=await c.query(`SELECT 1 FROM hb_device_proof_challenges WHERE owner_id=$1
        UNION ALL SELECT 1 FROM hb_registered_device_keys WHERE owner_id=$1`,[owner]);
      if(proof.rowCount)throw new UnauthorizedException();
      const used=await c.query('DELETE FROM hb_device_enrollment WHERE owner_id=$1 AND code_hash=$2 AND NOT proof_required AND expires_at>clock_timestamp()',[owner,hash]);
      if(used.rowCount!==1)throw new UnauthorizedException();
      const token='hbp_'+secret();
      // New session replaces the old one and invalidates its pending pairing.
      await c.query('DELETE FROM hb_mcp_pairings WHERE owner_id=$1',[owner]);
      const r=await c.query(`INSERT INTO hb_pairing_sessions(owner_id,token_hash,expires_at)
        VALUES($1,$2,clock_timestamp()+interval '15 minutes')
        ON CONFLICT(owner_id) DO UPDATE SET token_hash=EXCLUDED.token_hash,expires_at=EXCLUDED.expires_at
        RETURNING expires_at`,[owner,digest(token)]);
      return {token,scope:'pairing-only',expiresAt:r.rows[0].expires_at};
    });
  }
  async revoke(managementAuth:unknown){
    enabled();
    return this.db.authorized(managementAuth,'manage',async(c,g)=>{
      await c.query('DELETE FROM hb_device_proof_challenges WHERE owner_id=$1',[g.owner_id]);
      await c.query('DELETE FROM hb_registered_device_keys WHERE owner_id=$1',[g.owner_id]);
      await c.query('DELETE FROM hb_device_enrollment WHERE owner_id=$1',[g.owner_id]);
      await c.query('DELETE FROM hb_pairing_sessions WHERE owner_id=$1',[g.owner_id]);
      await c.query('DELETE FROM hb_mcp_pairings WHERE owner_id=$1',[g.owner_id]);
      return {revoked:true};
    });
  }
}
