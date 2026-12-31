import { BadRequestException, ForbiddenException, UnauthorizedException } from '@nestjs/common';
import type { PoolClient } from 'pg';
import type { Database } from './db';
import { previewMode } from './preview';
import { createDeviceActionChallenge,verifyDeviceActionProof,type DeviceActionChallenge,
  createDeviceRestrictionChallenge,verifyDeviceRestrictionProof,
  type DeviceRestrictionAction,type DeviceRestrictionChallenge } from './private-device-proof';
import { beginPairingForLockedOwner,cancelPairingForLockedOwner,revokeAllForLockedOwner } from './mcp-read-consent';

function enabled(){
  if(previewMode())throw new ForbiddenException('Private device action unavailable in preview');
}
function deviceIdentifier(value:unknown):string{
  if(typeof value!=='string'||!/^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/.test(value))
    throw new BadRequestException('Invalid device identifier');
  return value;
}
type Registration={owner_id:string;device_id:string;public_key:string;public_key_hash:string;now:Date};
type StoredAction={device_id:string;nonce:string;public_key_hash:string;audience:string;expires_at:Date;now:Date};

async function lockRegistration(c:PoolClient,deviceId:string):Promise<Registration>{
  const initial=await c.query<{owner_id:string}>('SELECT owner_id FROM hb_registered_device_keys WHERE device_id=$1',[deviceId]);
  if(!initial.rowCount)throw new UnauthorizedException();
  const owner=initial.rows[0].owner_id;
  await c.query('SELECT id FROM hb_users WHERE id=$1 FOR UPDATE',[owner]);
  const current=await c.query<Registration>(`SELECT owner_id,device_id,public_key,public_key_hash,clock_timestamp() AS now
    FROM hb_registered_device_keys WHERE owner_id=$1 AND device_id=$2`,[owner,deviceId]);
  if(!current.rowCount)throw new UnauthorizedException();
  return current.rows[0];
}
async function activeChallenge(c:PoolClient,owner:string){
  const r=await c.query<StoredAction>(`SELECT device_id,nonce,public_key_hash,audience,expires_at,clock_timestamp() AS now
    FROM hb_device_action_challenges WHERE owner_id=$1 AND expires_at>clock_timestamp()`,[owner]);
  return r.rows[0];
}
function wire(row:StoredAction):DeviceActionChallenge{
  return {audience:row.audience,deviceId:row.device_id,action:'pairing.begin',
    nonce:row.nonce,publicKeyHash:row.public_key_hash,expiresAt:row.expires_at.getTime()};
}

// Internal audience must be taken from trusted server configuration. The device
// identifier is only a lookup hint; knowledge of it gives no authorization.
// The only HTTP adapter is a gated loopback synthetic rehearsal. No bearer
// tokens, health reads/uploads or consent grants are exposed by this service.
export class PrivateDeviceActionAuthorization {
  constructor(private readonly db:Database){}
  async challenge(expectedAudience:string,deviceId:unknown):Promise<DeviceActionChallenge>{
    enabled();
    const id=deviceIdentifier(deviceId);
    return this.db.transaction(async c=>{
      const registered=await lockRegistration(c,id);
      // Validate configured audience and the stored key before returning even
      // an existing challenge. Repeated requests cannot invalidate a live nonce.
      let generated:DeviceActionChallenge;
      try{generated=createDeviceActionChallenge(expectedAudience,id,registered.public_key,registered.now.getTime());}
      catch{throw new UnauthorizedException();}
      if(generated.publicKeyHash!==registered.public_key_hash)throw new UnauthorizedException();
      const existing=await activeChallenge(c,registered.owner_id);
      if(existing&&existing.device_id===id&&existing.audience===expectedAudience&&
         existing.public_key_hash===registered.public_key_hash)return wire(existing);
      await c.query(`INSERT INTO hb_device_action_challenges(owner_id,device_id,nonce,public_key_hash,audience,expires_at)
        VALUES($1,$2,$3,$4,$5,$6) ON CONFLICT(owner_id) DO UPDATE SET device_id=EXCLUDED.device_id,
        nonce=EXCLUDED.nonce,public_key_hash=EXCLUDED.public_key_hash,audience=EXCLUDED.audience,
        expires_at=EXCLUDED.expires_at`,[registered.owner_id,id,generated.nonce,generated.publicKeyHash,
        generated.audience,new Date(generated.expiresAt)]);
      return generated;
    });
  }
  // Exact empty-body pairing.begin only. Never accept a client-supplied action,
  // owner, key or challenge object; only the device ID and signature.
  async beginPairing(expectedAudience:string,deviceId:unknown,signature:unknown){
    enabled();
    const id=deviceIdentifier(deviceId);
    return this.db.transaction(async c=>{
      const registered=await lockRegistration(c,id);
      const row=await activeChallenge(c,registered.owner_id);
      if(!row||row.device_id!==id||row.public_key_hash!==registered.public_key_hash||
        !verifyDeviceActionProof(wire(row),expectedAudience,id,registered.public_key,signature,row.now.getTime()))
        throw new UnauthorizedException();
      const used=await c.query(`DELETE FROM hb_device_action_challenges WHERE owner_id=$1 AND device_id=$2
        AND nonce=$3 AND expires_at>clock_timestamp()`,[registered.owner_id,id,row.nonce]);
      if(used.rowCount!==1)throw new UnauthorizedException();
      // Consume the proof and create a pending pairing in the same transaction.
      // Only independent OAuth claim and explicit owner confirmation can grant read.
      return beginPairingForLockedOwner(c,registered.owner_id);
    });
  }

  // Restriction-only challenges have independent slots per action. A begin or
  // different restriction request cannot replace a live nonce. No HTTP
  // adapter is registered for these methods.
  private async restrictionChallenge(expectedAudience:string,deviceId:unknown,action:DeviceRestrictionAction){
    enabled();
    const id=deviceIdentifier(deviceId);
    return this.db.transaction(async c=>{
      const registered=await lockRegistration(c,id);
      let generated:DeviceRestrictionChallenge;
      try{generated=createDeviceRestrictionChallenge(expectedAudience,id,registered.public_key,action,registered.now.getTime());}
      catch{throw new UnauthorizedException();}
      if(generated.publicKeyHash!==registered.public_key_hash)throw new UnauthorizedException();
      const result=await c.query<StoredAction>(`SELECT device_id,nonce,public_key_hash,audience,expires_at,clock_timestamp() AS now
        FROM hb_device_restriction_challenges WHERE owner_id=$1 AND action=$2 AND expires_at>clock_timestamp()`,
        [registered.owner_id,action]);
      const existing=result.rows[0];
      if(existing){
        if(existing.device_id!==id||existing.audience!==expectedAudience||
          existing.public_key_hash!==registered.public_key_hash||existing.expires_at.getTime()>generated.expiresAt)
          throw new UnauthorizedException();
        return {...generated,nonce:existing.nonce,expiresAt:existing.expires_at.getTime()};
      }
      await c.query(`INSERT INTO hb_device_restriction_challenges(owner_id,action,device_id,nonce,public_key_hash,audience,expires_at)
        VALUES($1,$2,$3,$4,$5,$6,$7) ON CONFLICT(owner_id,action) DO UPDATE SET device_id=EXCLUDED.device_id,
        nonce=EXCLUDED.nonce,public_key_hash=EXCLUDED.public_key_hash,audience=EXCLUDED.audience,
        expires_at=EXCLUDED.expires_at`,[registered.owner_id,action,id,generated.nonce,generated.publicKeyHash,
        generated.audience,new Date(generated.expiresAt)]);
      return generated;
    });
  }
  private async applyRestriction<T>(expectedAudience:string,deviceId:unknown,signature:unknown,
    action:DeviceRestrictionAction,restrict:(c:PoolClient,owner:string)=>Promise<T>):Promise<T>{
    enabled();
    const id=deviceIdentifier(deviceId);
    return this.db.transaction(async c=>{
      const registered=await lockRegistration(c,id);
      const result=await c.query<StoredAction>(`SELECT device_id,nonce,public_key_hash,audience,expires_at,clock_timestamp() AS now
        FROM hb_device_restriction_challenges WHERE owner_id=$1 AND action=$2 AND expires_at>clock_timestamp()`,
        [registered.owner_id,action]);
      const row=result.rows[0];
      if(!row||row.device_id!==id||row.public_key_hash!==registered.public_key_hash)
        throw new UnauthorizedException();
      const challenge:DeviceRestrictionChallenge={audience:row.audience,deviceId:row.device_id,action,
        nonce:row.nonce,publicKeyHash:row.public_key_hash,expiresAt:row.expires_at.getTime()};
      if(!verifyDeviceRestrictionProof(challenge,expectedAudience,id,registered.public_key,action,signature,row.now.getTime()))
        throw new UnauthorizedException();
      const used=await c.query(`DELETE FROM hb_device_restriction_challenges WHERE owner_id=$1 AND action=$2
        AND device_id=$3 AND nonce=$4 AND expires_at>clock_timestamp()`,[registered.owner_id,action,id,row.nonce]);
      if(used.rowCount!==1)throw new UnauthorizedException();
      // A previously signed begin cannot recreate a pairing after this restriction.
      await c.query('DELETE FROM hb_device_action_challenges WHERE owner_id=$1',[registered.owner_id]);
      return restrict(c,registered.owner_id);
    });
  }
  async cancelChallenge(expectedAudience:string,deviceId:unknown){
    return this.restrictionChallenge(expectedAudience,deviceId,'pairing.cancel');
  }
  async revokeChallenge(expectedAudience:string,deviceId:unknown){
    return this.restrictionChallenge(expectedAudience,deviceId,'consent.revoke');
  }
  async cancelPairing(expectedAudience:string,deviceId:unknown,signature:unknown){
    return this.applyRestriction(expectedAudience,deviceId,signature,'pairing.cancel',cancelPairingForLockedOwner);
  }
  async revokeConsent(expectedAudience:string,deviceId:unknown,signature:unknown){
    return this.applyRestriction(expectedAudience,deviceId,signature,'consent.revoke',revokeAllForLockedOwner);
  }
}
