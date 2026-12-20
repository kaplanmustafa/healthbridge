const {test}=require('node:test');
const assert=require('node:assert/strict');
const {generateKeyPairSync,randomBytes,sign,createHash}=require('node:crypto');
const {DEVICE_PROOF_TTL_MS,createDeviceProofChallenge,deviceProofTranscript,verifyDeviceEnrollmentProof}=require('../dist/private-device-proof');

const now=1_700_000_000_000;
const audience='https://private.example.test/mcp/private';
const invitation=()=>randomBytes(32).toString('base64url');
function keyPair(){
  const pair=generateKeyPairSync('ec',{namedCurve:'prime256v1'});
  const jwk=pair.publicKey.export({format:'jwk'});
  const key=Buffer.concat([Buffer.from([4]),Buffer.from(jwk.x,'base64url'),Buffer.from(jwk.y,'base64url')]).toString('base64url');
  return {...pair,key};
}
function signature(pair,challenge){
  return sign('sha256',deviceProofTranscript(challenge),{key:pair.privateKey,dsaEncoding:'ieee-p1363'}).toString('base64url');
}

test('valid synthetic P-256 proof binds invitation, key, audience and independent server challenge',()=>{
  const device=keyPair(),code=invitation();
  const challenge=createDeviceProofChallenge(audience,code,device.key,now);
  assert.equal(challenge.expiresAt,now+DEVICE_PROOF_TTL_MS);
  assert.notEqual(challenge.nonce,createDeviceProofChallenge(audience,code,device.key,now).nonce);
  assert.notEqual(challenge.invitationHash,code);
  assert.equal(challenge.invitationHash,createHash('sha256').update(code,'utf8').digest('base64url'));
  assert.equal(Object.keys(challenge).length,5);
  const proof=signature(device,challenge);
  assert.equal(verifyDeviceEnrollmentProof(challenge,audience,code,device.key,proof,now),true);
  assert.equal(verifyDeviceEnrollmentProof(challenge,audience,code,device.key,proof,challenge.expiresAt-1),true);
  assert.equal(verifyDeviceEnrollmentProof(challenge,audience,code,device.key,proof,challenge.expiresAt),false);
  assert.equal(verifyDeviceEnrollmentProof(challenge,audience,code,device.key,proof,now-1),false);
  assert.equal(verifyDeviceEnrollmentProof(createDeviceProofChallenge(audience,code,device.key,now),audience,code,device.key,proof,now),false);
});

test('signature cannot be reused with another invitation, device, audience or modified transcript',()=>{
  const device=keyPair(),other=keyPair(),code=invitation();
  const challenge=createDeviceProofChallenge(audience,code,device.key,now);
  const proof=signature(device,challenge);
  const verify=(c=challenge,a=audience,k=code,p=device.key,s=proof)=>verifyDeviceEnrollmentProof(c,a,k,p,s,now);
  assert.equal(verify(challenge,audience,invitation()),false);
  assert.equal(verify(challenge,audience,code,other.key),false);
  assert.equal(verify(challenge,audience,code,device.key,signature(other,challenge)),false);
  assert.equal(verify(challenge,'https://other.example.test/mcp/private'),false);
  assert.equal(verify({...challenge,expiresAt:challenge.expiresAt-1}),false);
  assert.equal(verify({...challenge,nonce:invitation()}),false);
  assert.equal(verify({...challenge,publicKeyHash:invitation()}),false);
  assert.equal(verify({...challenge,invitationHash:invitation()}),false);
  assert.equal(verify({...challenge,audience:'https://other.example.test/mcp/private'},'https://other.example.test/mcp/private'),false);
});

test('strict wire encoding, invalid points and malformed proof fail closed',()=>{
  const device=keyPair(),code=invitation();
  const challenge=createDeviceProofChallenge(audience,code,device.key,now);
  const proof=signature(device,challenge);
  const offCurve=Buffer.concat([Buffer.from([4]),Buffer.alloc(64)]).toString('base64url');
  for(const invalid of ['',device.key+'=',offCurve,device.key.slice(1),null]){
    assert.throws(()=>createDeviceProofChallenge(audience,code,invalid,now));
    assert.equal(verifyDeviceEnrollmentProof(challenge,audience,code,invalid,proof,now),false);
  }
  for(const a of ['http://private.example.test/mcp/private','https://healthbridge-neon-preview.onrender.com/mcp/private','https://private.example.test/mcp/private?x=1','https://private.example.test/path']){
    assert.throws(()=>createDeviceProofChallenge(a,code,device.key,now));
  }
  for(const invalid of [proof+'=',proof.slice(1),'!',Buffer.alloc(64).toString('base64url'),null]){
    assert.equal(verifyDeviceEnrollmentProof(challenge,audience,code,device.key,invalid,now),false);
  }
  assert.equal(verifyDeviceEnrollmentProof(null,audience,code,device.key,proof,now),false);
  assert.equal(verifyDeviceEnrollmentProof(challenge,audience,code+'=',device.key,proof,now),false);
  assert.throws(()=>createDeviceProofChallenge(audience,code,device.key,NaN));
});

test('wire transcript is byte-for-byte deterministic and cannot accept delimiter injection',()=>{
  // Fixed fictional challenge; this is not a usable enrollment code or private key.
  const zeros=Buffer.alloc(32).toString('base64url');
  const challenge={audience,nonce:zeros,invitationHash:zeros,publicKeyHash:zeros,expiresAt:now};
  assert.equal(deviceProofTranscript(challenge).toString('utf8'),[
    'healthbridge.private-device-enrollment.v1',audience,zeros,zeros,zeros,String(now)
  ].join('\n'));
  assert.throws(()=>deviceProofTranscript({...challenge,nonce:zeros+'\n'}));
  assert.throws(()=>deviceProofTranscript({...challenge,expiresAt:Infinity}));
});

const {DEVICE_ACTION_PROOF_TTL_MS,createDeviceActionChallenge,deviceActionTranscript,verifyDeviceActionProof}=require('../dist/private-device-proof');
const deviceId='43fd21fa-4e08-4f0f-b814-c352e3f84b53';
const otherId='e92d382f-601a-43b5-9c5d-f6ee22a614ac';
function signAction(pair,challenge){
  return sign('sha256',deviceActionTranscript(challenge),{key:pair.privateKey,dsaEncoding:'ieee-p1363'}).toString('base64url');
}
test('registered-device action proof is bound to current key, device, audience and one narrow action',()=>{
  const device=keyPair(),other=keyPair(),c=createDeviceActionChallenge(audience,deviceId,device.key,now);
  const proof=signAction(device,c);
  assert.equal(c.action,'pairing.begin');
  assert.equal(c.expiresAt,now+DEVICE_ACTION_PROOF_TTL_MS);
  assert.notEqual(c.nonce,createDeviceActionChallenge(audience,deviceId,device.key,now).nonce);
  assert.equal(verifyDeviceActionProof(c,audience,deviceId,device.key,proof,now),true);
  assert.equal(verifyDeviceActionProof(c,audience,deviceId,device.key,proof,c.expiresAt-1),true);
  assert.equal(verifyDeviceActionProof(c,audience,deviceId,device.key,proof,c.expiresAt),false);
  assert.equal(verifyDeviceActionProof(c,audience,deviceId,device.key,proof,now-1),false);
  assert.equal(verifyDeviceActionProof(c,audience,otherId,device.key,proof,now),false);
  assert.equal(verifyDeviceActionProof(c,audience,deviceId,other.key,proof,now),false);
  assert.equal(verifyDeviceActionProof(c,'https://other.example.test/mcp/private',deviceId,device.key,proof,now),false);
  assert.equal(verifyDeviceActionProof(createDeviceActionChallenge(audience,deviceId,device.key,now),audience,deviceId,device.key,proof,now),false);
  for(const altered of [{...c,action:'pairing.confirm'},{...c,deviceId:otherId},{...c,nonce:invitation()},
    {...c,expiresAt:c.expiresAt-1},{...c,publicKeyHash:invitation()},{...c,audience:'https://other.example.test/mcp/private'}]){
    assert.equal(verifyDeviceActionProof(altered,audience,deviceId,device.key,proof,now),false);
  }
});
test('action proof is domain separated from enrollment and rejects malformed input',()=>{
  const device=keyPair(),code=invitation(),enrollment=createDeviceProofChallenge(audience,code,device.key,now);
  const action=createDeviceActionChallenge(audience,deviceId,device.key,now);
  const enrollmentSig=signature(device,enrollment),actionSig=signAction(device,action);
  assert.equal(verifyDeviceActionProof(action,audience,deviceId,device.key,enrollmentSig,now),false);
  assert.equal(verifyDeviceEnrollmentProof(enrollment,audience,code,device.key,actionSig,now),false);
  assert.equal(deviceActionTranscript(action).toString('utf8'),['healthbridge.private-device-action.v1',
    audience,deviceId,'pairing.begin',action.nonce,action.publicKeyHash,String(action.expiresAt)].join('\n'));
  for(const invalid of ['',deviceId.toUpperCase(),deviceId+'\n','43fd21fa-4e08-1f0f-b814-c352e3f84b53',null]){
    assert.throws(()=>createDeviceActionChallenge(audience,invalid,device.key,now));
    assert.equal(verifyDeviceActionProof(action,audience,invalid,device.key,actionSig,now),false);
  }
  for(const invalid of [null,actionSig+'=',Buffer.alloc(64).toString('base64url')]){
    assert.equal(verifyDeviceActionProof(action,audience,deviceId,device.key,invalid,now),false);
  }
  assert.throws(()=>createDeviceActionChallenge(audience,deviceId,device.key,Infinity));
  assert.throws(()=>createDeviceActionChallenge('https://healthbridge-neon-preview.onrender.com/mcp/private',deviceId,device.key,now));
  assert.throws(()=>deviceActionTranscript({...action,action:'health.read'}));
  assert.equal(verifyDeviceActionProof(null,audience,deviceId,device.key,actionSig,now),false);
});
