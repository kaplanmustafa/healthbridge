import { createHash, createPublicKey, randomBytes, timingSafeEqual, verify } from 'node:crypto';

// Internal foundation only. A valid signature proves key possession, not Apple
// attestation, owner identity, or consent. No endpoint uses this module yet.
export const DEVICE_PROOF_TTL_MS = 5 * 60 * 1000;
const domain = 'healthbridge.private-device-enrollment.v1';
export type DeviceProofChallenge = Readonly<{
  audience:string;
  nonce:string;
  invitationHash:string;
  publicKeyHash:string;
  expiresAt:number;
}>;

function decode(value:unknown,length:number):Buffer {
  if(typeof value!=='string'||value.length!==Math.ceil(length*4/3)||!/^[A-Za-z0-9_-]+$/.test(value))
    throw new Error('Invalid device proof');
  const bytes=Buffer.from(value,'base64url');
  if(bytes.length!==length||bytes.toString('base64url')!==value)throw new Error('Invalid device proof');
  return bytes;
}
function digest(bytes:Buffer):Buffer {return createHash('sha256').update(bytes).digest();}
function invitationDigest(code:unknown):Buffer {
  const canonical=decode(code,32).toString('base64url');
  // Match existing enrollment.code_hash (hash of canonical UTF-8 code).
  return digest(Buffer.from(canonical,'utf8'));
}
function audience(value:string):string {
  const url=new URL(value);
  if(url.protocol!=='https:'||url.href!==value||url.username||url.password||url.search||url.hash||
     url.pathname!=='/mcp/private'||url.port||
     url.hostname==='healthbridge-neon-preview.onrender.com'||
     url.hostname==='ep-super-math-bgo408yd.neonauth.c-9.eu-central-1.aws.neon.tech')
    throw new Error('Invalid device proof');
  return value;
}
function deviceKey(value:unknown){
  // X9.63 uncompressed P-256 point (04 || X || Y). Node/OpenSSL validates
  // that the coordinates belong to the specified curve.
  const bytes=decode(value,65);
  if(bytes[0]!==4)throw new Error('Invalid device proof');
  const key=createPublicKey({format:'jwk',key:{
    kty:'EC',crv:'P-256',
    x:bytes.subarray(1,33).toString('base64url'),
    y:bytes.subarray(33,65).toString('base64url'),
  }});
  return {key,hash:digest(bytes)};
}
function time(value:number):boolean{return Number.isSafeInteger(value)&&value>=0;}

// The server must derive the audience from trusted config, validate the invitation
// with an owner-locked lookup, then retain the challenge server-side. Never trust
// request-provided challenge state, log it, or put it in URLs.
export function createDeviceProofChallenge(
  expectedAudience:string, invitationCode:unknown, publicKey:unknown, now=Date.now()
):DeviceProofChallenge {
  if(!time(now)||!time(now+DEVICE_PROOF_TTL_MS))throw new Error('Invalid device proof');
  return {
    audience:audience(expectedAudience),
    nonce:randomBytes(32).toString('base64url'),
    invitationHash:invitationDigest(invitationCode).toString('base64url'),
    publicKeyHash:deviceKey(publicKey).hash.toString('base64url'),
    expiresAt:now+DEVICE_PROOF_TTL_MS,
  };
}

// Canonical UTF-8 transcript: fixed ASCII domain + five LF-delimited fields,
// no trailing LF. Sign with SHA-256 ECDSA on P-256; signature is raw r||s (64 bytes).
export function deviceProofTranscript(challenge:DeviceProofChallenge):Buffer {
  audience(challenge.audience);
  decode(challenge.nonce,32);
  decode(challenge.invitationHash,32);
  decode(challenge.publicKeyHash,32);
  if(!time(challenge.expiresAt))throw new Error('Invalid device proof');
  return Buffer.from([domain,challenge.audience,challenge.nonce,challenge.invitationHash,
    challenge.publicKeyHash,String(challenge.expiresAt)].join('\n'),'utf8');
}

// IMPORTANT: pass a challenge read from the server's trusted storage, never
// directly from a client. The caller must atomically consume it with the
// invitation and bind the verified key to the registered device in a transaction.
// This function alone cannot prevent replay of a still-valid signature.
export function verifyDeviceEnrollmentProof(
  challenge:DeviceProofChallenge, expectedAudience:string, invitationCode:unknown,
  publicKey:unknown, signature:unknown, now=Date.now()
):boolean {
  try {
    if(!time(now)||!time(challenge.expiresAt)||challenge.expiresAt<=now||
       challenge.expiresAt-now>DEVICE_PROOF_TTL_MS||
       challenge.audience!==audience(expectedAudience))return false;
    if(!timingSafeEqual(decode(challenge.invitationHash,32),invitationDigest(invitationCode)))return false;
    const device=deviceKey(publicKey);
    if(!timingSafeEqual(decode(challenge.publicKeyHash,32),device.hash))return false;
    return verify('sha256',deviceProofTranscript(challenge),
      {key:device.key,dsaEncoding:'ieee-p1363'},decode(signature,64));
  } catch {return false;}
}

/**
 * First narrow post-registration proof: authorize a single pairing-begin action
 * with no request payload. Distinct from invitation enrollment; no bearer,
 * read/upload permission, or consent is granted by this primitive.
 */
export const DEVICE_ACTION_PROOF_TTL_MS = 60 * 1000;
const actionDomain='healthbridge.private-device-action.v1';
const pairingBegin='pairing.begin';
export type DeviceActionChallenge=Readonly<{
  audience:string;
  deviceId:string;
  action:typeof pairingBegin;
  nonce:string;
  publicKeyHash:string;
  expiresAt:number;
}>;

function registeredId(value:unknown):string{
  // Enrollment creates a random UUID v4; accept its canonical form only.
  if(typeof value!=='string'||!/^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/.test(value))
    throw new Error('Invalid device action proof');
  return value;
}

// The audience, device ID and key must come from trusted config and a live
// server-side registration lookup, not a key or owner supplied by the client.
export function createDeviceActionChallenge(expectedAudience:string,registeredDeviceId:unknown,
  registeredPublicKey:unknown,now=Date.now()):DeviceActionChallenge{
  if(!time(now)||!time(now+DEVICE_ACTION_PROOF_TTL_MS))throw new Error('Invalid device action proof');
  return {audience:audience(expectedAudience),deviceId:registeredId(registeredDeviceId),
    action:pairingBegin,nonce:randomBytes(32).toString('base64url'),
    publicKeyHash:deviceKey(registeredPublicKey).hash.toString('base64url'),expiresAt:now+DEVICE_ACTION_PROOF_TTL_MS};
}
export function deviceActionTranscript(challenge:DeviceActionChallenge):Buffer{
  audience(challenge.audience);
  registeredId(challenge.deviceId);
  if(challenge.action!==pairingBegin||!time(challenge.expiresAt))throw new Error('Invalid device action proof');
  decode(challenge.nonce,32);
  decode(challenge.publicKeyHash,32);
  return Buffer.from([actionDomain,challenge.audience,challenge.deviceId,challenge.action,challenge.nonce,
    challenge.publicKeyHash,String(challenge.expiresAt)].join('\n'),'utf8');
}

// Before using this verifier, lock the owner, re-read the current registration,
// retrieve the server-retained challenge and atomically consume it in the same
// transaction as the exact empty-body pairing-begin operation. Revocation,
// rotation and replay prevention are database responsibilities. The HTTP
// rehearsal can reach this verifier only through the transactional service.
export function verifyDeviceActionProof(challenge:DeviceActionChallenge,expectedAudience:string,
  registeredDeviceId:unknown,registeredPublicKey:unknown,signature:unknown,now=Date.now()):boolean{
  try{
    if(!time(now)||!time(challenge.expiresAt)||challenge.expiresAt<=now||
      challenge.expiresAt-now>DEVICE_ACTION_PROOF_TTL_MS||challenge.audience!==audience(expectedAudience)||
      challenge.deviceId!==registeredId(registeredDeviceId)||challenge.action!==pairingBegin)return false;
    const device=deviceKey(registeredPublicKey);
    if(!timingSafeEqual(decode(challenge.publicKeyHash,32),device.hash))return false;
    return verify('sha256',deviceActionTranscript(challenge),{key:device.key,dsaEncoding:'ieee-p1363'},decode(signature,64));
  }catch{return false;}
}

/**
 * Separate, empty-body proofs for restriction-only operations. They cannot
 * begin a pairing or grant access. A distinct domain prevents reuse of an
 * existing pairing.begin signature. The expected action is selected by a
 * trusted internal caller, never taken from a client-supplied challenge.
 */
export type DeviceRestrictionAction='pairing.cancel'|'consent.revoke';
const restrictionDomain='healthbridge.private-device-restriction.v1';
export type DeviceRestrictionChallenge=Readonly<{
  audience:string;deviceId:string;action:DeviceRestrictionAction;
  nonce:string;publicKeyHash:string;expiresAt:number;
}>;
function restrictionAction(value:unknown):DeviceRestrictionAction{
  if(value!=='pairing.cancel'&&value!=='consent.revoke')throw new Error('Invalid device restriction proof');
  return value;
}
export function createDeviceRestrictionChallenge(expectedAudience:string,registeredDeviceId:unknown,
  registeredPublicKey:unknown,expectedAction:DeviceRestrictionAction,now=Date.now()):DeviceRestrictionChallenge{
  if(!time(now)||!time(now+DEVICE_ACTION_PROOF_TTL_MS))throw new Error('Invalid device restriction proof');
  return {audience:audience(expectedAudience),deviceId:registeredId(registeredDeviceId),
    action:restrictionAction(expectedAction),nonce:randomBytes(32).toString('base64url'),
    publicKeyHash:deviceKey(registeredPublicKey).hash.toString('base64url'),
    expiresAt:now+DEVICE_ACTION_PROOF_TTL_MS};
}
export function deviceRestrictionTranscript(challenge:DeviceRestrictionChallenge):Buffer{
  audience(challenge.audience);
  registeredId(challenge.deviceId);
  restrictionAction(challenge.action);
  if(!time(challenge.expiresAt))throw new Error('Invalid device restriction proof');
  decode(challenge.nonce,32);
  decode(challenge.publicKeyHash,32);
  return Buffer.from([restrictionDomain,challenge.audience,challenge.deviceId,challenge.action,
    challenge.nonce,challenge.publicKeyHash,String(challenge.expiresAt)].join('\n'),'utf8');
}
// The caller must load the server-retained nonce, lock/recheck the owning
// registration and consume the nonce atomically with the selected restriction.
export function verifyDeviceRestrictionProof(challenge:DeviceRestrictionChallenge,expectedAudience:string,
  registeredDeviceId:unknown,registeredPublicKey:unknown,expectedAction:DeviceRestrictionAction,
  signature:unknown,now=Date.now()):boolean{
  try{
    if(!time(now)||!time(challenge.expiresAt)||challenge.expiresAt<=now||
      challenge.expiresAt-now>DEVICE_ACTION_PROOF_TTL_MS||challenge.audience!==audience(expectedAudience)||
      challenge.deviceId!==registeredId(registeredDeviceId)||challenge.action!==restrictionAction(expectedAction))return false;
    const device=deviceKey(registeredPublicKey);
    if(!timingSafeEqual(decode(challenge.publicKeyHash,32),device.hash))return false;
    return verify('sha256',deviceRestrictionTranscript(challenge),
      {key:device.key,dsaEncoding:'ieee-p1363'},decode(signature,64));
  }catch{return false;}
}
