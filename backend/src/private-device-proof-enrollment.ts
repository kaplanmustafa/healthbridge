import { BadRequestException, ForbiddenException, UnauthorizedException } from '@nestjs/common';
import { createHash, randomUUID } from 'node:crypto';
import type { PoolClient } from 'pg';
import type { Database } from './db';
import { previewMode } from './preview';
import { createDeviceProofChallenge, verifyDeviceEnrollmentProof, type DeviceProofChallenge } from './private-device-proof';

function enabled(){
  if(previewMode())throw new ForbiddenException('Private device enrollment unavailable in preview');
}
function invitationHash(code:unknown):Buffer{
  if(typeof code!=='string'||!/^[A-Za-z0-9_-]{43}$/.test(code)||
    Buffer.from(code,'base64url').toString('base64url')!==code)
    throw new BadRequestException('Invalid device proof');
  return createHash('sha256').update(code,'utf8').digest();
}

// All registration, invitation rotation, legacy redemption, erasure, and
// revocation operations serialize on the same owner row. Recheck after locking.
async function lockInvitation(c:PoolClient,hash:Buffer){
  const initial=await c.query<{owner_id:string}>('SELECT owner_id FROM hb_device_enrollment WHERE code_hash=$1',[hash]);
  if(!initial.rowCount)throw new UnauthorizedException();
  const owner=initial.rows[0].owner_id;
  await c.query('SELECT id FROM hb_users WHERE id=$1 FOR UPDATE',[owner]);
  const invite=await c.query<{expires_at:Date;now:Date}>(`SELECT expires_at,clock_timestamp() AS now
    FROM hb_device_enrollment WHERE owner_id=$1 AND code_hash=$2 AND proof_required AND expires_at>clock_timestamp()`,[owner,hash]);
  if(!invite.rowCount)throw new UnauthorizedException();
  return {owner,...invite.rows[0]};
}

// Internal only. The adapter must supply a trusted configured audience, not a
// client field. A registered key is NOT an attestation, bearer or read grant.
export class PrivateDeviceProofEnrollment {
  constructor(private readonly db:Database){}
  async begin(expectedAudience:string,code:unknown,publicKey:unknown):Promise<DeviceProofChallenge>{
    enabled();
    const hash=invitationHash(code);
    return this.db.transaction(async c=>{
      const invite=await lockInvitation(c,hash);
      let generated:DeviceProofChallenge;
      try { generated=createDeviceProofChallenge(expectedAudience,code,publicKey,invite.now.getTime()); }
      catch { throw new BadRequestException('Invalid device proof'); }
      // A retry must reuse the live challenge without extending its lifetime.
      // Locking the owner above serializes concurrent requests for the invitation.
      // A different key (or audience) cannot replace an in-flight proof; the
      // owner can issue a new invitation to recover before the challenge expires.
      const existing=await c.query<{nonce:string;public_key_hash:string;audience:string;expires_at:Date}>(`SELECT
        nonce,public_key_hash,audience,expires_at FROM hb_device_proof_challenges
        WHERE owner_id=$1 AND invitation_hash=$2 AND expires_at>clock_timestamp()`,[invite.owner,hash]);
      if(existing.rowCount){
        const row=existing.rows[0],expiresAt=row.expires_at.getTime();
        if(row.public_key_hash!==generated.publicKeyHash||row.audience!==generated.audience||
          expiresAt>invite.expires_at.getTime()||expiresAt>generated.expiresAt)
          throw new UnauthorizedException();
        return {...generated,nonce:row.nonce,expiresAt};
      }
      const challenge={...generated,expiresAt:Math.min(generated.expiresAt,invite.expires_at.getTime())};
      if(challenge.expiresAt<=invite.now.getTime())throw new UnauthorizedException();
      await c.query(`INSERT INTO hb_device_proof_challenges(owner_id,invitation_hash,nonce,public_key_hash,audience,expires_at)
        VALUES($1,$2,$3,$4,$5,$6) ON CONFLICT(owner_id) DO UPDATE SET
        invitation_hash=EXCLUDED.invitation_hash,nonce=EXCLUDED.nonce,public_key_hash=EXCLUDED.public_key_hash,
        audience=EXCLUDED.audience,expires_at=EXCLUDED.expires_at`,
        [invite.owner,hash,challenge.nonce,challenge.publicKeyHash,challenge.audience,new Date(challenge.expiresAt)]);
      return challenge;
    });
  }
  async redeem(expectedAudience:string,code:unknown,publicKey:unknown,signature:unknown){
    enabled();
    const hash=invitationHash(code);
    try{
      return await this.db.transaction(async c=>{
        const invite=await lockInvitation(c,hash);
        const result=await c.query<{nonce:string;public_key_hash:string;audience:string;expires_at:Date;now:Date}>(`SELECT
          nonce,public_key_hash,audience,expires_at,clock_timestamp() AS now FROM hb_device_proof_challenges
          WHERE owner_id=$1 AND invitation_hash=$2 AND expires_at>clock_timestamp()`,[invite.owner,hash]);
        if(!result.rowCount)throw new UnauthorizedException();
        const row=result.rows[0];
        const challenge:DeviceProofChallenge={nonce:row.nonce,publicKeyHash:row.public_key_hash,
          audience:row.audience,expiresAt:row.expires_at.getTime(),invitationHash:hash.toString('base64url')};
        if(!verifyDeviceEnrollmentProof(challenge,expectedAudience,code,publicKey,signature,row.now.getTime()))
          throw new UnauthorizedException();
        const used=await c.query('DELETE FROM hb_device_proof_challenges WHERE owner_id=$1 AND invitation_hash=$2 AND nonce=$3 AND expires_at>clock_timestamp()',
          [invite.owner,hash,row.nonce]);
        const consumed=await c.query('DELETE FROM hb_device_enrollment WHERE owner_id=$1 AND code_hash=$2 AND proof_required AND expires_at>clock_timestamp()',
          [invite.owner,hash]);
        if(used.rowCount!==1||consumed.rowCount!==1)throw new UnauthorizedException();
        // A verified replacement must invalidate any outstanding action proof.
        await c.query('DELETE FROM hb_device_action_challenges WHERE owner_id=$1',[invite.owner]);
        await c.query('DELETE FROM hb_device_restriction_challenges WHERE owner_id=$1',[invite.owner]);
        const deviceId=randomUUID();
        await c.query(`INSERT INTO hb_registered_device_keys(owner_id,device_id,public_key,public_key_hash)
          VALUES($1,$2,$3,$4) ON CONFLICT(owner_id) DO UPDATE SET device_id=EXCLUDED.device_id,
          public_key=EXCLUDED.public_key,public_key_hash=EXCLUDED.public_key_hash,registered_at=clock_timestamp()`,
          [invite.owner,deviceId,publicKey,row.public_key_hash]);
        // Rotate only after proof verification. Existing read consent is
        // separately managed; registration creates no token or grant.
        await c.query('DELETE FROM hb_pairing_sessions WHERE owner_id=$1',[invite.owner]);
        await c.query('DELETE FROM hb_mcp_pairings WHERE owner_id=$1',[invite.owner]);
        return {deviceId,registered:true};
      });
    }catch(e){
      // A key already registered under a different owner is not transferable.
      if((e as {code?:string})?.code==='23505')throw new UnauthorizedException();
      throw e;
    }
  }
}
