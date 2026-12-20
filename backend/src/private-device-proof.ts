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
