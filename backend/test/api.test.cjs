const {test,before,after}=require('node:test');
const assert=require('node:assert/strict');
const {randomBytes,createHash}=require('node:crypto');
const {readFileSync}=require('node:fs');
const {resolve}=require('node:path');
const {seal,unseal,tokenHash,newToken}=require('../dist/security');
const {parseExport,metrics}=require('../dist/schema');
const example=JSON.parse(readFileSync(resolve(__dirname,'../../docs/example-export-v2.json'),'utf8'));
const clone=()=>structuredClone(example);
test('schema accepts iOS v2 example and validates dates, IDs, metrics',()=>{
  assert.equal(parseExport(clone()).records.length,3);
  for(const mutate of [
    b=>b.schemaVersion=1,
    b=>b.records[0].startDate='bad',
    b=>b.records[0].endDate='2025-01-01T00:00:00Z',
    b=>b.records.push(b.records[0]),
    b=>b.selectedMetrics=['sleep'],
    b=>b.rangeEndExclusive=b.rangeStart
  ]){const b=clone();mutate(b);assert.throws(()=>parseExport(b));}
  assert.ok(metrics.length>=190);
});
test('AES-GCM authenticates ownership, metric and ciphertext',()=>{
  const key=randomBytes(32),r=example.records[0],enc=seal(key,'a',r.id,r.metric,r);
  assert.deepEqual(unseal(key,'a',r.id,r.metric,enc),r);
  assert.notDeepEqual(seal(key,'a',r.id,r.metric,r),enc);
  assert.throws(()=>unseal(key,'b',r.id,r.metric,enc));
  assert.throws(()=>unseal(key,'a',r.id,'sleep',enc));
  enc[30]^=1;
  assert.throws(()=>unseal(key,'a',r.id,r.metric,enc));
  assert.equal(tokenHash(newToken()).length,32);
});
test('PostgreSQL integration: owner and metric isolation, pagination, idempotency, revocation and erasure', async t=>{
  // Never use a production database for tests. CI provisions an isolated database.
  assert.ok(process.env.TEST_DATABASE_URL, 'TEST_DATABASE_URL required for integration test');
  const url=new URL(process.env.TEST_DATABASE_URL);
  assert.equal(url.pathname,'/healthbridge_test','Use dedicated test database only');
  process.env.DATABASE_URL=process.env.TEST_DATABASE_URL;
  process.env.HEALTHBRIDGE_ENCRYPTION_KEY=randomBytes(32).toString('base64');
  const {createApp}=require('../dist/main');
  const {Database}=require('../dist/db');
  const app=await createApp();
  try{
    await app.listen(0,'127.0.0.1');
    const base=await app.getUrl(),db=app.get(Database);
    const A=await db.createUser(),B=await db.createUser();
    async function req(method,path,token,body,status){
      const headers={};
      if(token)headers.Authorization='Bearer '+token;
      if(body!==undefined) headers['Content-Type']='application/json';
      const r=await fetch(base+path,{method,headers,body:body===undefined?undefined:JSON.stringify(body)});
      const data=await r.json();
      assert.equal(r.status,status,method+' '+path+' '+JSON.stringify(data));
      assert.equal(r.headers.get('cache-control'),'no-store');
      return data;
    }
    const nonPreviewMcp=await fetch(base+'/mcp',{method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify({jsonrpc:'2.0',id:1,method:'tools/list'})});
    assert.equal(nonPreviewMcp.status,404);
    assert.equal((await fetch(base+'/mcp/private')).status,404);
    assert.equal((await fetch(base+'/.well-known/oauth-protected-resource/mcp/private')).status,404);
    await req('POST','/v1/private/pairing/begin',A.token,{},404);
    await req('POST','/v1/private/pairing/enrollment/status',A.token,{},404);
    await req('POST','/v1/private/pairing/consent/status',A.token,{},404);
    const expiry=new Date(Date.now()+86400000).toISOString();
    const issue=(owner,scope,metrics)=>req('POST','/v1/tokens',owner.token,{scope,label:'Synthetic test',metrics,expiresAt:expiry},201);
    const uploadA=await issue(A,'upload',example.selectedMetrics);
    const readA=await issue(A,'read',['steps']);
    const readAllA=await issue(A,'read',example.selectedMetrics);
    const uploadB=await issue(B,'upload',example.selectedMetrics);
    const readB=await issue(B,'read',['steps']);
    const range='?from=2025-12-31T21:00:00Z&to=2026-01-01T21:00:00Z';
    const steps='/v1/health/steps'+range;
    await t.test('requires auth and respects token scopes',async()=>{
      await req('GET',steps,null,undefined,401);
      await req('GET',steps,uploadA.token,undefined,403);
      await req('POST','/v1/health/sync',readA.token,clone(),403);
      const scoped=await issue(A,'upload',['sleep']);
      await req('POST','/v1/health/sync',scoped.token,clone(),403);
      await req('GET','/v1/health/sleep'+range,readA.token,undefined,403);
      const list=await req('GET','/v1/health/metrics',readA.token,undefined,200);
      assert.deepEqual(list.metrics,['steps']);
    });
    await t.test('repeat delivery updates rather than duplicates; transactional invalid batch',async()=>{
      await req('POST','/api/health',uploadA.token,clone(),201);
      await req('POST','/v1/health/sync',uploadA.token,clone(),201);
      const a=await req('GET',steps,readA.token,undefined,200);
      assert.equal(a.records.length,1);
      assert.equal(a.records[0].value,350);
      const bad=clone();bad.records[0].metric='sleep';
      await req('POST','/v1/health/sync',uploadA.token,bad,409);
      const invalid=clone();invalid.records[0].id='bad';
      await req('POST','/v1/health/sync',uploadA.token,invalid,400);
      assert.equal((await req('GET',steps,readA.token,undefined,200)).records[0].value,350);
    });
    await t.test('same UUID in another user is independent and ciphertext has no plaintext',async()=>{
      assert.equal((await req('GET',steps,readB.token,undefined,200)).records.length,0);
      const b=clone();b.records[0].value=42;
      await req('POST','/v1/health/sync',uploadB.token,b,201);
      assert.equal((await req('GET',steps,readB.token,undefined,200)).records[0].value,42);
      assert.equal((await req('GET',steps,readA.token,undefined,200)).records[0].value,350);
      const {rows}=await db.pool.query('SELECT payload,preview FROM hb_records WHERE owner_id=$1',[A.ownerId]);
      assert.equal(rows.length,3);
      for(const row of rows){assert.ok(!row.payload.includes(Buffer.from('Synthetic Example')));assert.ok(!row.preview.includes(Buffer.from('Synthetic Example')));}
    });
    await t.test('paginated reads, detail restrictions, raw summary',async()=>{
      const b=clone();b.records=[{...b.records[0],id:'44444444-4444-4444-8444-444444444444'}];
      await req('POST','/v1/health/sync',uploadA.token,b,201);
      const page=await req('GET',steps+'&limit=1',readA.token,undefined,200);
      assert.equal(page.records.length,1);assert.ok(page.nextCursor);
      const second=await req('GET',steps+'&limit=1&cursor='+page.nextCursor,readA.token,undefined,200);
      assert.equal(second.records.length,1);assert.equal(second.nextCursor,null);
      assert.notEqual(second.records[0].id,page.records[0].id);
      const sleep=example.records[2];
      await req('GET','/v1/health/records/'+sleep.id,readA.token,undefined,404);
      assert.deepEqual(await req('GET','/v1/health/records/'+sleep.id,readAllA.token,undefined,200),sleep);
      const summary=await req('GET','/v1/health/summary'+range,readA.token,undefined,200);
      assert.equal(summary.metrics.length,1);assert.equal(summary.metrics[0].recordCount,2);
    });
    const {McpReadConsent,CONSENT_VERSION}=require('../dist/mcp-read-consent');
    const consent=new McpReadConsent(db);
    const identity={issuer:'https://auth.example.test/auth',subject:'synthetic-subject-A',clientId:'synthetic-client-A'};
    const from='2025-12-31T21:00:00Z',to='2026-01-01T21:00:00Z';
    const approval={confirm:'ALLOW_CHATGPT_HEALTH_READ',version:CONSENT_VERSION,metrics:['steps'],from,to,expiresAt:expiry};
    const authorized=(id=identity,m=['steps'],a=from,b=to)=>consent.authorized(id,m,a,b,async(_c,owner)=>owner);
    const ma='Bearer '+A.token,mb='Bearer '+B.token;
    async function pair(auth=ma,id=identity) {
      const p=await consent.beginPairing(auth);
      const claimed=await consent.claimPairing(id,p.code);
      assert.equal(claimed.id,p.id);
      return {...p,proof:claimed.proof};
    }
    async function grant(auth=ma,id=identity) {
      const p=await pair(auth,id);
      return consent.confirmPairing(auth,p.id,p.proof,approval);
    }
    await t.test('internal MCP pairing requires two proofs and owner confirmation; consent binds identity and scope',async()=>{
      await assert.rejects(authorized());
      await assert.rejects(consent.beginPairing('Bearer '+uploadA.token));
      const p=await pair();
      await assert.rejects(authorized());
      await assert.rejects(consent.claimPairing(identity,p.code));
      await assert.rejects(consent.confirmPairing(mb,p.id,p.proof,approval));
      await assert.rejects(consent.confirmPairing(ma,p.id,newToken().slice(3),approval));
      const stored=await db.pool.query('SELECT code_hash,proof_hash FROM hb_mcp_pairings WHERE id=$1',[p.id]);
      assert.equal(stored.rows[0].code_hash.length,32);
      assert.equal(stored.rows[0].proof_hash.length,32);
      assert.ok(!stored.rows[0].code_hash.equals(Buffer.from(p.code)));
      assert.ok(!stored.rows[0].proof_hash.equals(Buffer.from(p.proof)));
      for(const override of [{confirm:'no'},{metrics:['heartRate']},{metrics:['steps','steps']},{expiresAt:'2000-01-01T00:00:00Z'},{expiresAt:new Date(Date.now()+31*86400000).toISOString()}]) {
        await assert.rejects(consent.confirmPairing(ma,p.id,p.proof,{...approval,...override}));
      }
      assert.deepEqual(await consent.confirmPairing(ma,p.id,p.proof,approval),{granted:true});
      await assert.rejects(consent.confirmPairing(ma,p.id,p.proof,approval));
      assert.equal(await authorized(),A.ownerId);
      await assert.rejects(grant(mb));
      for(const id of [{...identity,subject:'other'},{...identity,clientId:'other'},{...identity,issuer:'https://other.example.test/auth'}])await assert.rejects(authorized(id));
      await assert.rejects(authorized(identity,['weight']));
      await assert.rejects(authorized(identity,['steps'],'2025-12-30T21:00:00Z',to));
      await assert.rejects(authorized(identity,['steps'],from,'2026-01-02T21:00:00Z'));
      await consent.revokeAll(mb);
      assert.equal(await authorized(),A.ownerId);
      const pending=await pair();
      await consent.revokeAll(ma);
      await assert.rejects(consent.confirmPairing(ma,pending.id,pending.proof,approval));
      await assert.rejects(authorized());
      const expired=await pair();
      await db.pool.query("UPDATE hb_mcp_pairings SET expires_at=clock_timestamp()-interval '1 second' WHERE id=$1",[expired.id]);
      await assert.rejects(consent.confirmPairing(ma,expired.id,expired.proof,approval));
      const cancelled=await pair();
      await consent.cancelPairing(ma);
      await assert.rejects(consent.confirmPairing(ma,cancelled.id,cancelled.proof,approval));
      await grant();
      await db.pool.query("UPDATE hb_mcp_read_grants SET expires_at=clock_timestamp()-interval '1 second' WHERE owner_id=$1",[A.ownerId]);
      await assert.rejects(authorized());
      const race=await consent.beginPairing(ma);
      const claims=await Promise.allSettled([consent.claimPairing(identity,race.code),consent.claimPairing({...identity,subject:'other'},race.code)]);
      assert.equal(claims.filter(x=>x.status==='fulfilled').length,1);
      await grant();
      const hidden=await fetch(base+'/mcp/private',{method:'POST',headers:{'Content-Type':'application/json'},body:'{}'});
      assert.equal(hidden.status,404);
    });
    await t.test('concurrent owner confirmation is single-use and revocation wins the final state',async()=>{
      // Fresh fictional owners avoid affecting the earlier A/B grants.
      const C=await db.createUser(),D=await db.createUser();
      const mc='Bearer '+C.token,md='Bearer '+D.token;
      const cIdentity={...identity,subject:'synthetic-concurrent-confirmation'};
      const dIdentity={...identity,subject:'synthetic-concurrent-other-owner'};
      await grant(md,dIdentity);

      const p=await pair(mc,cIdentity);
      const duplicate=await Promise.allSettled([
        consent.confirmPairing(mc,p.id,p.proof,approval),
        consent.confirmPairing(mc,p.id,p.proof,approval)
      ]);
      const completed=duplicate.filter(r=>r.status==='fulfilled');
      const rejected=duplicate.filter(r=>r.status==='rejected');
      assert.equal(completed.length,1);
      assert.deepEqual(completed[0].value,{granted:true});
      assert.equal(rejected.length,1);
      assert.equal(rejected[0].reason.getStatus(),403);
      assert.equal((await consent.status(mc)).activeGrantCount,1);
      assert.equal(await authorized(cIdentity),C.ownerId);

      // Race a fresh approval against revocation. If confirmation acquires the
      // owner lock first, revoke must remove its grant; if revoke acquires it
      // first, confirmation must fail. Neither ordering may leave read access.
      const pending=await pair(mc,cIdentity);
      const [confirmed,revoked]=await Promise.allSettled([
        consent.confirmPairing(mc,pending.id,pending.proof,approval),
        consent.revokeAll(mc)
      ]);
      assert.equal(revoked.status,'fulfilled');
      assert.deepEqual(revoked.value,{revoked:true});
      if(confirmed.status==='fulfilled'){
        assert.deepEqual(confirmed.value,{granted:true});
      }else{
        assert.equal(confirmed.reason.getStatus(),403);
      }
      assert.equal((await consent.status(mc)).activeGrantCount,0);
      await assert.rejects(authorized(cIdentity),err=>err.getStatus()===403);
      await assert.rejects(consent.confirmPairing(mc,pending.id,pending.proof,approval),err=>err.getStatus()===403);
      assert.equal(await authorized(dIdentity),D.ownerId);
      assert.equal((await consent.status(md)).activeGrantCount,1);
    });
    const {PrivateHealthSummary}=require('../dist/private-health-summary');
    const privateSummary=new PrivateHealthSummary(db);
    const {createPrivateSummaryMcpServer}=require('../dist/private-summary-mcp');
    const {InMemoryTransport}=require('@modelcontextprotocol/sdk/inMemory.js');
    const {Client:McpClient}=require('@modelcontextprotocol/sdk/client/index.js');
    async function withClient(id,run){
      const server=createPrivateSummaryMcpServer(privateSummary,{identity:id,challenge:'Bearer resource_metadata="https://example.test/metadata"'});
      const [clientTransport,serverTransport]=InMemoryTransport.createLinkedPair();
      const client=new McpClient({name:'synthetic-test',version:'1.0.0'});
      try{
        await server.connect(serverTransport);
        await client.connect(clientTransport);
        await run(client);
      }finally{await client.close();await server.close();}
    }
    await t.test('private summaries honor consent and isolate owners without disclosing raw records',async()=>{
      const bIdentity={...identity,subject:'synthetic-subject-B'};
      await grant(mb,bIdentity);
      const b=await privateSummary.read(bIdentity,['steps'],from,to);
      const args={metrics:['steps'],from,to};
      await withClient(undefined,async client=>{
        assert.equal((await client.listTools()).tools.length,1);
        const r=await client.callTool({name:'healthbridge_get_health_summary',arguments:args});
        assert.equal(r.isError,true);
        assert.equal(r.structuredContent,undefined);
        assert.ok(r._meta['mcp/www_authenticate']);
      });
      await withClient(bIdentity,async client=>{
        const r=await client.callTool({name:'healthbridge_get_health_summary',arguments:args});
        assert.equal(r.structuredContent.summaries[0].value,42);
        assert.ok(!JSON.stringify(r).includes(example.records[0].id));
        for(const input of [{...args,owner:A.ownerId},{...args,metrics:['sleep']},{...args,metrics:['steps','steps']}]) {
          const denied=await client.callTool({name:'healthbridge_get_health_summary',arguments:input});
          assert.equal(denied.isError,true);
          assert.equal(denied.structuredContent,undefined);
        }
      });
      await withClient({...identity,subject:'unlinked'},async client=>{
        const denied=await client.callTool({name:'healthbridge_get_health_summary',arguments:args});
        assert.equal(denied.isError,true);
        assert.equal(denied.structuredContent,undefined);
      });
      assert.equal(b.summaries[0].value,42);
      assert.equal(b.summaries[0].status,'recorded');
      assert.ok(!JSON.stringify(b).includes('Synthetic Example'));
      assert.ok(!JSON.stringify(b).includes(example.records[0].id));
      const a=await privateSummary.read(identity,['steps'],from,to);
      assert.equal(a.summaries[0].status,'ambiguous'); // overlapping repeated raw interval
      assert.equal(a.summaries[0].value,null);
      await assert.rejects(privateSummary.read(identity,['sleep'],from,to));
      await assert.rejects(privateSummary.read({...identity,subject:'unknown'},['steps'],from,to));
      await assert.rejects(privateSummary.read(identity,['steps'],'2025-12-30T21:00:00Z',to));
      const pending=await pair();
      await consent.confirmPairing(ma,pending.id,pending.proof,{...approval,metrics:['steps','sleep','weight']});
      const result=await privateSummary.read(identity,['sleep','weight'],from,to);
      assert.equal(result.summaries[0].value,60);
      assert.equal(result.summaries[1].status,'missing');
      assert.equal(result.summaries[1].value,null);
      // Keep the same authenticated MCP connection open across consent changes.
      // Authentication alone must never cache a read grant or retain the old scope.
      await withClient(identity,async client=>{
        const call=metrics=>client.callTool({name:'healthbridge_get_health_summary',arguments:{metrics,from,to}});
        const denied=async metrics=>{
          const response=await call(metrics);
          assert.equal(response.isError,true);
          assert.equal(response.structuredContent,undefined);
          assert.deepEqual(response.content,[{type:'text',text:'No active consent for the requested metrics and range.'}]);
        };
        const initial=await call(['sleep']);
        assert.notEqual(initial.isError,true);
        assert.equal(initial.structuredContent.summaries[0].value,60);

        // Expire only A's grant; the existing client must recheck it on each call.
        await db.pool.query("UPDATE hb_mcp_read_grants SET expires_at=clock_timestamp()-interval '1 second' WHERE owner_id=$1",[A.ownerId]);
        await denied(['sleep']);
        await denied(['steps']);

        // A new explicit grant authorizes steps only, not the previously approved sleep scope.
        await grant();
        const restored=await call(['steps']);
        assert.equal(restored.structuredContent.summaries[0].status,'ambiguous');
        assert.equal(restored.structuredContent.summaries[0].value,null);
        await denied(['sleep']);

        await consent.revokeAll(ma);
        await denied(['steps']);
      });
      await assert.rejects(privateSummary.read(identity,['steps'],from,to));
      // A's expiry/revocation must not affect B's independently granted summary.
      await withClient(bIdentity,async client=>{
        const response=await client.callTool({name:'healthbridge_get_health_summary',arguments:args});
        assert.equal(response.structuredContent.summaries[0].value,42);
      });
      await grant();
    });
    const {PrivateDeviceEnrollment}=require('../dist/private-device-enrollment');
    const enrollment=new PrivateDeviceEnrollment(db);
    await t.test('device enrollment is single-use and grants only expiring pairing authority',async()=>{
      await assert.rejects(enrollment.issue('Bearer '+uploadA.token));
      const old=await enrollment.issue(ma);
      const invitation=await enrollment.issue(ma);
      await assert.rejects(enrollment.redeem(old.code));
      const results=await Promise.allSettled([enrollment.redeem(invitation.code),enrollment.redeem(invitation.code)]);
      assert.equal(results.filter(r=>r.status==='fulfilled').length,1);
      const session=results.find(r=>r.status==='fulfilled').value;
      assert.equal(session.scope,'pairing-only');
      assert.match(session.token,/^hbp_[A-Za-z0-9_-]{43}$/);
      const auth='Bearer '+session.token;
      await req('GET','/v1/tokens',session.token,undefined,401);
      await req('POST','/v1/health/sync',session.token,clone(),401);
      await req('GET',steps,session.token,undefined,401);
      await assert.rejects(enrollment.issue(auth));
      const pending=await pair(auth);
      await assert.rejects(consent.confirmPairing(mb,pending.id,pending.proof,approval));
      await consent.confirmPairing(auth,pending.id,pending.proof,approval);
      assert.equal(await authorized(),A.ownerId);
      const replacement=await enrollment.issue(ma);
      const next=await enrollment.redeem(replacement.code);
      await assert.rejects(consent.beginPairing(auth));
      await consent.beginPairing('Bearer '+next.token);
      await db.pool.query("UPDATE hb_pairing_sessions SET expires_at=clock_timestamp()-interval '1 second' WHERE owner_id=$1",[A.ownerId]);
      await assert.rejects(consent.beginPairing('Bearer '+next.token));
      const expired=await enrollment.issue(ma);
      await db.pool.query("UPDATE hb_device_enrollment SET expires_at=clock_timestamp()-interval '1 second' WHERE owner_id=$1",[A.ownerId]);
      await assert.rejects(enrollment.redeem(expired.code));
      const active=await enrollment.redeem((await enrollment.issue(ma)).code);
      const future=await enrollment.issue(ma);
      await enrollment.revoke(ma);
      await assert.rejects(enrollment.redeem(future.code));
      await assert.rejects(consent.beginPairing('Bearer '+active.token));
      await grant();
    });
    await t.test('proof registration atomically consumes invitation, isolates keys and supports revocation',async()=>{
      const {generateKeyPairSync,sign}=require('node:crypto');
      const {PrivateDeviceProofEnrollment}=require('../dist/private-device-proof-enrollment');
      const {deviceProofTranscript}=require('../dist/private-device-proof');
      const proof=new PrivateDeviceProofEnrollment(db);
      const audience='https://mcp.example.test/mcp/private';
      function key(){
        const {privateKey,publicKey}=generateKeyPairSync('ec',{namedCurve:'prime256v1'});
        const jwk=publicKey.export({format:'jwk'});
        const wire=Buffer.concat([Buffer.from([4]),Buffer.from(jwk.x,'base64url'),Buffer.from(jwk.y,'base64url')]).toString('base64url');
        return {wire,signature:c=>sign('sha256',deviceProofTranscript(c),{key:privateKey,dsaEncoding:'ieee-p1363'}).toString('base64url')};
      }
      const X=await db.createUser(),Y=await db.createUser();
      const mx='Bearer '+X.token,my='Bearer '+Y.token,k=key(),other=key();
      const keys=owner=>db.pool.query('SELECT device_id,public_key FROM hb_registered_device_keys WHERE owner_id=$1',[owner.ownerId]);
      const challenges=owner=>db.pool.query('SELECT nonce FROM hb_device_proof_challenges WHERE owner_id=$1',[owner.ownerId]);
      assert.equal((await enrollment.status(mx)).hasRegisteredDeviceKey,false);
      const legacy=await enrollment.issue(mx);
      await assert.rejects(proof.begin(audience,legacy.code,k.wire),err=>err.getStatus()===401);
      const session=await enrollment.redeem(legacy.code);
      await consent.beginPairing('Bearer '+session.token);
      await assert.rejects(enrollment.issueProof('Bearer '+session.token),err=>err.getStatus()===401);
      const stale=await enrollment.issueProof(mx);
      // Proof-only mode is committed before the client sends any challenge.
      await assert.rejects(enrollment.redeem(stale.code),err=>err.getStatus()===401);
      await assert.rejects(enrollment.issue(mx),err=>err.getStatus()===403);
      const staleChallenge=await proof.begin(audience,stale.code,k.wire);
      const invite=await enrollment.issueProof(mx);
      assert.equal((await challenges(X)).rowCount,0);
      await assert.rejects(proof.redeem(audience,stale.code,k.wire,k.signature(staleChallenge)));
      await assert.rejects(enrollment.redeem(invite.code),err=>err.getStatus()===401);
      const [challenge,retry]=await Promise.all([
        proof.begin(audience,invite.code,k.wire),proof.begin(audience,invite.code,k.wire)
      ]);
      assert.deepEqual(retry,challenge);
      assert.deepEqual(await proof.begin(audience,invite.code,k.wire),challenge);
      await assert.rejects(proof.begin(audience,invite.code,other.wire),err=>err.getStatus()===401);
      await assert.rejects(proof.begin('https://wrong.example.test/mcp/private',invite.code,k.wire),err=>err.getStatus()===401);
      assert.deepEqual(await proof.begin(audience,invite.code,k.wire),challenge);
      assert.ok(challenge.expiresAt<=new Date(invite.expiresAt).getTime());
      assert.equal((await keys(X)).rowCount,0);
      await assert.rejects(enrollment.redeem(invite.code));
      await assert.rejects(proof.redeem(audience,invite.code,other.wire,other.signature(challenge)));
      await assert.rejects(proof.redeem(audience,invite.code,k.wire,other.signature(challenge)));
      await assert.rejects(proof.redeem('https://wrong.example.test/mcp/private',invite.code,k.wire,k.signature(challenge)));
      assert.equal((await challenges(X)).rowCount,1);
      const signature=k.signature(challenge);
      const concurrent=await Promise.allSettled([proof.redeem(audience,invite.code,k.wire,signature),proof.redeem(audience,invite.code,k.wire,signature)]);
      const success=concurrent.filter(r=>r.status==='fulfilled');
      assert.equal(success.length,1);
      assert.deepEqual(Object.keys(success[0].value).sort(),['deviceId','registered']);
      assert.deepEqual((await keys(X)).rows,[{device_id:success[0].value.deviceId,public_key:k.wire}]);
      // Management can distinguish a completed key registration from an empty
      // device state, without receiving the registered device ID or public key.
      const verifiedStatus=await enrollment.status(mx);
      assert.deepEqual(verifiedStatus,{invitationExpiresAt:null,pairingSessionExpiresAt:null,
        pendingPairingExpiresAt:null,hasRegisteredDeviceKey:true});
      assert.equal((await enrollment.status(my)).hasRegisteredDeviceKey,false);
      assert.ok(!JSON.stringify(verifiedStatus).includes(success[0].value.deviceId));
      assert.ok(!JSON.stringify(verifiedStatus).includes(k.wire));
      assert.equal((await challenges(X)).rowCount,0);
      await assert.rejects(proof.redeem(audience,invite.code,k.wire,signature));
      await assert.rejects(consent.beginPairing('Bearer '+session.token));
      assert.equal((await enrollment.status(mx)).pendingPairingExpiresAt,null);
      assert.equal((await consent.status(mx)).activeGrantCount,0);
      const duplicate=await enrollment.issueProof(my);
      const duplicateChallenge=await proof.begin(audience,duplicate.code,k.wire);
      await assert.rejects(proof.redeem(audience,duplicate.code,k.wire,k.signature(duplicateChallenge)));
      assert.equal((await keys(Y)).rowCount,0);
      assert.equal((await enrollment.status(my)).hasRegisteredDeviceKey,false);
      assert.equal((await challenges(Y)).rowCount,1); // rollback preserves challenge
      await assert.rejects(enrollment.issue(mx),err=>err.getStatus()===403);
      const next=await enrollment.issueProof(mx);
      await assert.rejects(enrollment.redeem(next.code));
      const nextChallenge=await proof.begin(audience,next.code,other.wire);
      await db.pool.query("UPDATE hb_device_proof_challenges SET expires_at=clock_timestamp()-interval '1 second' WHERE owner_id=$1",[X.ownerId]);
      await assert.rejects(proof.redeem(audience,next.code,other.wire,other.signature(nextChallenge)));
      const rotation=await proof.begin(audience,next.code,other.wire);
      assert.notEqual(rotation.nonce,nextChallenge.nonce);
      await assert.rejects(proof.redeem(audience,next.code,other.wire,other.signature(nextChallenge)));
      const rotated=await proof.redeem(audience,next.code,other.wire,other.signature(rotation));
      assert.notEqual(rotated.deviceId,success[0].value.deviceId);
      assert.equal((await keys(X)).rows[0].public_key,other.wire);
      assert.equal((await enrollment.status(mx)).hasRegisteredDeviceKey,true);
      const pending=await enrollment.issueProof(mx);
      await proof.begin(audience,pending.code,k.wire);
      await enrollment.revoke(mx);
      assert.equal((await keys(X)).rowCount,0);
      assert.equal((await challenges(X)).rowCount,0);
      assert.equal((await enrollment.status(mx)).hasRegisteredDeviceKey,false);
      await assert.rejects(proof.begin(audience,pending.code,k.wire));
      // Revoking proof enrollment is an explicit owner reset; legacy is not
      // a fallback for a previously issued proof-only invitation.
      const reset=await enrollment.issue(mx);
      await assert.rejects(proof.begin(audience,reset.code,k.wire));
      await enrollment.revoke(mx);
      const yChallenge=await proof.begin(audience,duplicate.code,k.wire);
      await proof.redeem(audience,duplicate.code,k.wire,k.signature(yChallenge));
      assert.equal((await enrollment.status(my)).hasRegisteredDeviceKey,true);
      await proof.begin(audience,(await enrollment.issueProof(my)).code,other.wire);
      await req('DELETE','/v1/health/records',Y.token,{confirm:'DELETE_ALL_HEALTH_DATA'},200);
      assert.equal((await keys(Y)).rowCount,0);
      assert.equal((await challenges(Y)).rowCount,0);
      assert.equal((await enrollment.status(my)).hasRegisteredDeviceKey,false);
    });
    await t.test('registered-device action proof consumes one nonce atomically with pending pairing',async()=>{
      const {generateKeyPairSync,sign,randomUUID}=require('node:crypto');
      const {PrivateDeviceProofEnrollment}=require('../dist/private-device-proof-enrollment');
      const {PrivateDeviceActionAuthorization}=require('../dist/private-device-action-authorization');
      const {deviceProofTranscript,deviceActionTranscript,deviceRestrictionTranscript}=require('../dist/private-device-proof');
      const registration=new PrivateDeviceProofEnrollment(db),actions=new PrivateDeviceActionAuthorization(db);
      const audience='https://mcp.example.test/mcp/private';
      function key(){
        const {privateKey,publicKey}=generateKeyPairSync('ec',{namedCurve:'prime256v1'});
        const jwk=publicKey.export({format:'jwk'});
        const wire=Buffer.concat([Buffer.from([4]),Buffer.from(jwk.x,'base64url'),Buffer.from(jwk.y,'base64url')]).toString('base64url');
        return {wire,sign:bytes=>sign('sha256',bytes,{key:privateKey,dsaEncoding:'ieee-p1363'}).toString('base64url')};
      }
      async function register(owner,k){
        const invite=await enrollment.issueProof('Bearer '+owner.token);
        const c=await registration.begin(audience,invite.code,k.wire);
        return (await registration.redeem(audience,invite.code,k.wire,k.sign(deviceProofTranscript(c)))).deviceId;
      }
      const X=await db.createUser(),Y=await db.createUser(),k=key(),other=key(),replacement=key();
      const mx='Bearer '+X.token,my='Bearer '+Y.token;
      const xid=await register(X,k),yid=await register(Y,other);
      const rows=owner=>db.pool.query('SELECT nonce FROM hb_device_action_challenges WHERE owner_id=$1',[owner.ownerId]);
      await assert.rejects(actions.challenge(audience,randomUUID()),err=>err.getStatus()===401);
      await assert.rejects(actions.challenge(audience,'invalid'),err=>err.getStatus()===400);
      const xc=await actions.challenge(audience,xid),yc=await actions.challenge(audience,yid);
      assert.deepEqual(await actions.challenge(audience,xid),xc); // no unauthenticated nonce rotation
      assert.notEqual(xc.nonce,yc.nonce);
      const xs=k.sign(deviceActionTranscript(xc)),ys=other.sign(deviceActionTranscript(yc));
      await assert.rejects(actions.beginPairing(audience,xid,ys),err=>err.getStatus()===401);
      await assert.rejects(actions.beginPairing(audience,yid,xs),err=>err.getStatus()===401);
      await assert.rejects(actions.beginPairing('https://wrong.example.test/mcp/private',xid,xs),err=>err.getStatus()===401);
      assert.equal((await rows(X)).rowCount,1);
      assert.equal((await enrollment.status(mx)).pendingPairingExpiresAt,null);
      const concurrent=await Promise.allSettled([actions.beginPairing(audience,xid,xs),actions.beginPairing(audience,xid,xs)]);
      const success=concurrent.filter(r=>r.status==='fulfilled');
      assert.equal(success.length,1);
      assert.deepEqual(Object.keys(success[0].value).sort(),['code','expiresAt','id']);
      assert.equal((await rows(X)).rowCount,0);
      assert.equal((await rows(Y)).rowCount,1);
      assert.ok((await enrollment.status(mx)).pendingPairingExpiresAt);
      assert.equal((await enrollment.status(my)).pendingPairingExpiresAt,null);
      assert.equal((await consent.status(mx)).activeGrantCount,0);
      await assert.rejects(actions.beginPairing(audience,xid,xs));

      // Connect the signed-device pairing with the actual summary tool, using
      // only fresh synthetic owners and an in-memory authenticated MCP transport.
      // The VerifiedIdentity is a fixture, not a live OAuth authentication.
      const linkedIdentity={...identity,subject:'synthetic-signed-device-X'};
      const pending=success[0].value;
      const xUpload=await issue(X,'upload',example.selectedMetrics);
      const yUpload=await issue(Y,'upload',example.selectedMetrics);
      const xFixture=clone(),yFixture=clone();
      xFixture.records[0].value=17;
      yFixture.records[0].value=89;
      await req('POST','/v1/health/sync',xUpload.token,xFixture,201);
      await req('POST','/v1/health/sync',yUpload.token,yFixture,201);
      const {createPrivateSummaryMcpServer}=require('../dist/private-summary-mcp');
      const {InMemoryTransport}=require('@modelcontextprotocol/sdk/inMemory.js');
      const {Client:McpClient}=require('@modelcontextprotocol/sdk/client/index.js');
      const server=createPrivateSummaryMcpServer(privateSummary,{
        identity:linkedIdentity,challenge:'Bearer resource_metadata="https://example.test/metadata"'
      });
      const [clientTransport,serverTransport]=InMemoryTransport.createLinkedPair();
      const client=new McpClient({name:'synthetic-signed-device-test',version:'1.0.0'});
      try{
        await server.connect(serverTransport);
        await client.connect(clientTransport);
        const call=metrics=>client.callTool({name:'healthbridge_get_health_summary',arguments:{metrics,from,to}});
        const denied=async metrics=>{
          const result=await call(metrics);
          assert.equal(result.isError,true);
          assert.equal(result.structuredContent,undefined);
          assert.deepEqual(result.content,[{type:'text',text:'No active consent for the requested metrics and range.'}]);
        };
        await denied(['steps']); // A signed device action alone never grants reads.
        const claimed=await consent.claimPairing(linkedIdentity,pending.code);
        assert.equal(claimed.id,pending.id);
        await denied(['steps']); // A verified claimant still needs explicit owner approval.
        await assert.rejects(consent.claimPairing({...linkedIdentity,subject:'second-claimant'},pending.code),
          err=>err.getStatus()===403);
        await assert.rejects(consent.confirmPairing(my,pending.id,claimed.proof,approval),err=>err.getStatus()===403);
        await denied(['steps']);
        assert.deepEqual(await consent.confirmPairing(mx,pending.id,claimed.proof,approval),{granted:true});
        const result=await call(['steps']);
        assert.notEqual(result.isError,true);
        assert.equal(result.structuredContent.summaries[0].value,17); // Not Y's 89.
        assert.equal(result.structuredContent.summaries[0].status,'recorded');
        assert.ok(!JSON.stringify(result).includes(example.records[0].id));
        await denied(['sleep']); // The same connection cannot broaden the approved scope.

        // A registered device can restrict access without a management bearer.
        // The separate action-bound nonces never create a grant.
        const yIdentity={...identity,subject:'synthetic-signed-device-Y'};
        await grant(my,yIdentity);
        const nextBegin=await actions.challenge(audience,xid);
        await actions.beginPairing(audience,xid,k.sign(deviceActionTranscript(nextBegin)));
        const outstandingBegin=await actions.challenge(audience,xid);
        const cancel=await actions.cancelChallenge(audience,xid);
        const revoke=await actions.revokeChallenge(audience,xid);
        assert.notEqual(cancel.nonce,revoke.nonce);
        assert.deepEqual(await actions.cancelChallenge(audience,xid),cancel);
        const cancelSig=k.sign(deviceRestrictionTranscript(cancel));
        const revokeSig=k.sign(deviceRestrictionTranscript(revoke));
        await assert.rejects(actions.revokeConsent(audience,xid,cancelSig),err=>err.getStatus()===401);
        await assert.rejects(actions.cancelPairing(audience,xid,other.sign(deviceRestrictionTranscript(cancel))),err=>err.getStatus()===401);
        const attempts=await Promise.allSettled([
          actions.cancelPairing(audience,xid,cancelSig),actions.cancelPairing(audience,xid,cancelSig)]);
        assert.equal(attempts.filter(x=>x.status==='fulfilled').length,1);
        assert.deepEqual(attempts.find(x=>x.status==='fulfilled').value,{cancelled:true});
        const rejected=attempts.find(x=>x.status==='rejected');
        assert.equal(rejected.reason.getStatus(),401);
        assert.equal((await enrollment.status(mx)).pendingPairingExpiresAt,null);
        await assert.rejects(actions.beginPairing(audience,xid,k.sign(deviceActionTranscript(outstandingBegin))));
        assert.equal((await consent.status(mx)).activeGrantCount,1);
        assert.equal((await call(['steps'])).structuredContent.summaries[0].value,17);
        const yRevoke=await actions.revokeChallenge(audience,yid);
        await assert.rejects(actions.revokeConsent(audience,yid,revokeSig),err=>err.getStatus()===401);
        assert.deepEqual(await actions.revokeConsent(audience,xid,revokeSig),{revoked:true});
        await assert.rejects(actions.revokeConsent(audience,xid,revokeSig),err=>err.getStatus()===401);
        await denied(['steps']);
        assert.equal(await authorized(yIdentity),Y.ownerId);
        assert.equal((await privateSummary.read(yIdentity,['steps'],from,to)).summaries[0].value,89);
        assert.deepEqual(await actions.revokeChallenge(audience,yid),yRevoke);
        // Preserve the existing management revocation/idempotence assertion.
        await consent.revokeAll(mx);
        await denied(['steps']);
      }finally{
        await client.close();
        await server.close();
      }
      assert.equal((await consent.status(mx)).activeGrantCount,0);
      const expired=await actions.challenge(audience,xid);
      await db.pool.query("UPDATE hb_device_action_challenges SET expires_at=clock_timestamp()-interval '1 second' WHERE owner_id=$1",[X.ownerId]);
      await assert.rejects(actions.beginPairing(audience,xid,k.sign(deviceActionTranscript(expired))));
      const outstanding=await actions.challenge(audience,xid);
      assert.notEqual(outstanding.nonce,expired.nonce);
      const expiredRestriction=await actions.revokeChallenge(audience,xid);
      await db.pool.query("UPDATE hb_device_restriction_challenges SET expires_at=clock_timestamp()-interval '1 second' WHERE owner_id=$1 AND action='consent.revoke'",[X.ownerId]);
      await assert.rejects(actions.revokeConsent(audience,xid,k.sign(deviceRestrictionTranscript(expiredRestriction))),err=>err.getStatus()===401);
      const oldRestriction=await actions.revokeChallenge(audience,xid);
      assert.notEqual(oldRestriction.nonce,expiredRestriction.nonce);
      const rotated=await register(X,replacement);
      assert.notEqual(rotated,xid);
      assert.equal((await rows(X)).rowCount,0);
      assert.equal((await db.pool.query('SELECT nonce FROM hb_device_restriction_challenges WHERE owner_id=$1',[X.ownerId])).rowCount,0);
      await assert.rejects(actions.revokeConsent(audience,xid,k.sign(deviceRestrictionTranscript(oldRestriction))));
      await assert.rejects(actions.challenge(audience,xid));
      await assert.rejects(actions.beginPairing(audience,xid,k.sign(deviceActionTranscript(outstanding))));
      assert.equal((await enrollment.status(mx)).pendingPairingExpiresAt,null);
      const current=await actions.challenge(audience,rotated);
      await assert.rejects(actions.beginPairing(audience,rotated,k.sign(deviceActionTranscript(current))));
      await enrollment.revoke(mx);
      assert.equal((await rows(X)).rowCount,0);
      await assert.rejects(actions.beginPairing(audience,rotated,replacement.sign(deviceActionTranscript(current))));
      // Erasure cascades the action challenge with the registered key.
      await req('DELETE','/v1/health/records',Y.token,{confirm:'DELETE_ALL_HEALTH_DATA'},200);
      assert.equal((await rows(Y)).rowCount,0);
      assert.equal((await db.pool.query('SELECT nonce FROM hb_device_restriction_challenges WHERE owner_id=$1',[Y.ownerId])).rowCount,0);
      await assert.rejects(actions.beginPairing(audience,yid,ys));
      assert.equal((await consent.status(my)).activeGrantCount,0);
    });
    await t.test('device rotation and revocation isolate owners and preserve independent read consent',async()=>{
      const invitation=await enrollment.issue(ma);
      const issued=await db.pool.query('SELECT code_hash FROM hb_device_enrollment WHERE owner_id=$1',[A.ownerId]);
      assert.equal(issued.rows[0].code_hash.length,32);
      assert.deepEqual(issued.rows[0].code_hash,createHash('sha256').update(invitation.code).digest());

      const first=await enrollment.redeem(invitation.code);
      const firstAuth='Bearer '+first.token;
      const stored=await db.pool.query('SELECT token_hash FROM hb_pairing_sessions WHERE owner_id=$1',[A.ownerId]);
      assert.equal(stored.rows[0].token_hash.length,32);
      assert.deepEqual(stored.rows[0].token_hash,createHash('sha256').update(first.token).digest());
      const stale=await pair(firstAuth);

      const second=await enrollment.redeem((await enrollment.issue(ma)).code);
      const secondAuth='Bearer '+second.token;
      await assert.rejects(consent.beginPairing(firstAuth),err=>err.getStatus()===401);
      await assert.rejects(consent.confirmPairing(secondAuth,stale.id,stale.proof,approval),err=>err.getStatus()===403);
      assert.equal(await authorized(),A.ownerId);

      const other=await enrollment.redeem((await enrollment.issue(mb)).code);
      const otherAuth='Bearer '+other.token;
      const aPending=await pair(secondAuth);
      const bPending=await pair(otherAuth,{...identity,subject:'synthetic-device-B'});
      await assert.rejects(consent.confirmPairing(otherAuth,aPending.id,aPending.proof,approval),err=>err.getStatus()===403);
      await assert.rejects(consent.confirmPairing(secondAuth,bPending.id,bPending.proof,approval),err=>err.getStatus()===403);

      await enrollment.revoke(mb);
      await assert.rejects(consent.beginPairing(otherAuth),err=>err.getStatus()===401);
      await assert.rejects(consent.confirmPairing(mb,bPending.id,bPending.proof,approval),err=>err.getStatus()===403);
      assert.deepEqual(await consent.confirmPairing(secondAuth,aPending.id,aPending.proof,approval),{granted:true});

      const pending=await pair(secondAuth);
      await enrollment.revoke(ma);
      await assert.rejects(consent.beginPairing(secondAuth),err=>err.getStatus()===401);
      await assert.rejects(consent.confirmPairing(ma,pending.id,pending.proof,approval),err=>err.getStatus()===403);
      // Revoking the device session is not revocation of an existing read grant.
      assert.equal(await authorized(),A.ownerId);
      await consent.revokeAll(ma);
      await assert.rejects(authorized(),err=>err.getStatus()===403);
      await grant(); // Restore the setup expected by the owner-erasure test below.
    });
    await t.test('management status isolates owners, omits credentials and distinguishes device from read consent',async()=>{
      const C=await db.createUser(),D=await db.createUser();
      const mc='Bearer '+C.token,md='Bearer '+D.token;
      const emptyDevice={invitationExpiresAt:null,pairingSessionExpiresAt:null,pendingPairingExpiresAt:null,hasRegisteredDeviceKey:false};
      const emptyConsent={activeGrantCount:0,nextExpiryAt:null};
      assert.deepEqual(await enrollment.status(mc),emptyDevice);
      assert.deepEqual(await consent.status(mc),emptyConsent);
      await assert.rejects(enrollment.status('Bearer '+uploadA.token),e=>e.getStatus()===403);
      await assert.rejects(consent.status('Bearer '+readA.token),e=>e.getStatus()===403);

      const invitation=await enrollment.issue(mc);
      assert.deepEqual(await enrollment.status(mc),{...emptyDevice,invitationExpiresAt:invitation.expiresAt});
      assert.deepEqual(await enrollment.status(md),emptyDevice);
      const session=await enrollment.redeem(invitation.code);
      const sc='Bearer '+session.token;
      await assert.rejects(enrollment.status(sc),e=>e.getStatus()===401);
      await assert.rejects(consent.status(sc),e=>e.getStatus()===401);
      assert.deepEqual(await enrollment.status(mc),{...emptyDevice,pairingSessionExpiresAt:session.expiresAt});

      const pending=await pair(sc,{...identity,subject:'synthetic-status-C'});
      assert.deepEqual(await enrollment.status(mc),{...emptyDevice,
        pairingSessionExpiresAt:session.expiresAt,pendingPairingExpiresAt:pending.expiresAt});
      assert.deepEqual(await consent.status(mc),emptyConsent);
      await consent.confirmPairing(sc,pending.id,pending.proof,approval);
      assert.deepEqual(await enrollment.status(mc),{...emptyDevice,pairingSessionExpiresAt:session.expiresAt});
      assert.deepEqual(await consent.status(mc),{activeGrantCount:1,nextExpiryAt:new Date(expiry)});
      assert.deepEqual(await consent.status(md),emptyConsent);

      await enrollment.revoke(mc);
      assert.deepEqual(await enrollment.status(mc),emptyDevice);
      assert.deepEqual(await consent.status(mc),{activeGrantCount:1,nextExpiryAt:new Date(expiry)});
      await consent.revokeAll(mc);
      assert.deepEqual(await consent.status(mc),emptyConsent);

      await enrollment.issue(mc);
      await db.pool.query("UPDATE hb_device_enrollment SET expires_at=clock_timestamp()-interval '1 second' WHERE owner_id=$1",[C.ownerId]);
      assert.deepEqual(await enrollment.status(mc),emptyDevice);
      await enrollment.redeem((await enrollment.issue(mc)).code);
      await pair(mc,{...identity,subject:'synthetic-status-C'});
      await db.pool.query("UPDATE hb_pairing_sessions SET expires_at=clock_timestamp()-interval '1 second' WHERE owner_id=$1",[C.ownerId]);
      await db.pool.query("UPDATE hb_mcp_pairings SET expires_at=clock_timestamp()-interval '1 second' WHERE owner_id=$1",[C.ownerId]);
      assert.deepEqual(await enrollment.status(mc),emptyDevice);
      await grant(mc,{...identity,subject:'synthetic-status-C'});
      await db.pool.query("UPDATE hb_mcp_read_grants SET expires_at=clock_timestamp()-interval '1 second' WHERE owner_id=$1",[C.ownerId]);
      assert.deepEqual(await consent.status(mc),emptyConsent);
    });
    await t.test('token listings never reveal keys; revoke and delete owner data',async()=>{
      const list=await req('GET','/v1/tokens',A.token,undefined,200);
      assert.ok(!JSON.stringify(list).includes(uploadA.token));
      await req('DELETE','/v1/tokens/'+readA.id,B.token,undefined,404);
      await req('DELETE','/v1/tokens/'+readA.id,A.token,undefined,200);
      await req('GET',steps,readA.token,undefined,401);
      await req('DELETE','/v1/health/records',A.token,{confirm:'no'},400);
      const activeDevice=await enrollment.redeem((await enrollment.issue(ma)).code);
      const unusedInvite=await enrollment.issue(ma);
      const outstanding=await pair();
      // Keep an authenticated synthetic MCP client open across erasure.
      // An existing connection must not retain a grant or a prior summary.
      await withClient(identity,async client=>{
        const args={metrics:['steps'],from,to};
        const before=await client.callTool({name:'healthbridge_get_health_summary',arguments:args});
        assert.notEqual(before.isError,true);
        assert.equal(before.structuredContent.summaries[0].metric,'steps');
        assert.equal(before.structuredContent.summaries[0].status,'ambiguous');
        const erased=await req('DELETE','/v1/health/records',A.token,{confirm:'DELETE_ALL_HEALTH_DATA'},200);
        assert.equal(erased.deleted,4);
        const after=await client.callTool({name:'healthbridge_get_health_summary',arguments:args});
        assert.equal(after.isError,true);
        assert.equal(after.structuredContent,undefined);
        assert.deepEqual(after.content,[{type:'text',text:'No active consent for the requested metrics and range.'}]);
      });
      await assert.rejects(enrollment.redeem(unusedInvite.code));
      await assert.rejects(consent.beginPairing('Bearer '+activeDevice.token));
      await assert.rejects(privateSummary.read(identity,['steps'],from,to));
      await assert.rejects(consent.confirmPairing(ma,outstanding.id,outstanding.proof,approval));
      await assert.rejects(authorized());
      await req('POST','/v1/health/sync',uploadA.token,clone(),401);
      assert.equal((await req('GET',steps,readB.token,undefined,200)).records[0].value,42);
      await withClient({...identity,subject:'synthetic-subject-B'},async client=>{
        const response=await client.callTool({name:'healthbridge_get_health_summary',arguments:{metrics:['steps'],from,to}});
        assert.notEqual(response.isError,true);
        assert.equal(response.structuredContent.summaries[0].value,42);
      });
      const r=await db.pool.query('SELECT count(*)::int AS count FROM hb_records WHERE owner_id=$1',[A.ownerId]);
      assert.equal(r.rows[0].count,0);
    });
  }finally{await app.close();}
});

test('public preview bootstrap, exact synthetic-fixture enforcement and restart safety',async()=>{
  const {Client}=require('pg');
  const {randomUUID}=require('node:crypto');
  const testUrl=new URL(process.env.TEST_DATABASE_URL);
  assert.equal(testUrl.pathname,'/healthbridge_test');
  const database='hb_preview_test_'+randomUUID().replaceAll('-','');
  const admin=new Client({connectionString:testUrl.toString()});
  await admin.connect();
  const keys=['DATABASE_URL','HEALTHBRIDGE_PREVIEW_ONLY','HEALTHBRIDGE_PREVIEW_OWNER_HASH','HEALTHBRIDGE_ENCRYPTION_KEY','RENDER'];
  const env=Object.fromEntries(keys.map(k=>[k,process.env[k]]));
  let app;
  let created=false;
  try {
    await admin.query('CREATE DATABASE "'+database+'"');
    created=true;
    testUrl.pathname='/'+database;
    process.env.DATABASE_URL=testUrl.toString();
    process.env.HEALTHBRIDGE_ENCRYPTION_KEY=randomBytes(32).toString('base64');
    process.env.HEALTHBRIDGE_PREVIEW_ONLY='true';
    process.env.RENDER='true';
    const manage=newToken();
    process.env.HEALTHBRIDGE_PREVIEW_OWNER_HASH=tokenHash(manage).toString('hex');
    const {createApp}=require('../dist/main');
    const {Database}=require('../dist/db');
    async function start(){
      app=await createApp();
      await app.listen(0,'127.0.0.1');
      return app.getUrl();
    }
    let base=await start();
    async function req(method,path,token,body,status){
      const headers={};
      if(token) headers.Authorization='Bearer '+token;
      if(body!==undefined) headers['Content-Type']='application/json';
      const r=await fetch(base+path,{method,headers,body:body===undefined?undefined:JSON.stringify(body)});
      assert.equal(r.status,status);
      return r.json();
    }
    assert.deepEqual(await req('GET','/healthz',null,undefined,200),{status:'ok',mode:'synthetic-preview'});
    assert.deepEqual(await req('GET','/livez',null,undefined,200),{status:'ok',mode:'synthetic-preview'});
    await req('GET','/v1/tokens',null,undefined,401);
    await req('POST','/v1/private/pairing/begin',manage,{},404);
    await req('POST','/v1/private/pairing/enrollment/status',manage,{},404);
    await req('POST','/v1/private/pairing/proof-enrollment/issue',manage,{},404);
    await req('POST','/v1/private/pairing/proof-enrollment/challenge',null,{},404);
    await req('POST','/v1/private/pairing/proof-enrollment/redeem',null,{},404);
    await req('POST','/v1/private/pairing/proof-action/challenge',null,{},404);
    await req('POST','/v1/private/pairing/proof-action/begin',null,{},404);
    await req('POST','/v1/private/pairing/proof-action/cancel-challenge',null,{},404);
    await req('POST','/v1/private/pairing/proof-action/cancel',null,{},404);
    await req('POST','/v1/private/pairing/proof-action/revoke-challenge',null,{},404);
    await req('POST','/v1/private/pairing/proof-action/revoke',null,{},404);
    await req('POST','/v1/private/pairing/consent/status',manage,{},404);
    assert.equal((await fetch(base+'/mcp/private')).status,404);
    const {Client: MCPClient}=require('@modelcontextprotocol/sdk/client/index.js');
    const {StreamableHTTPClientTransport}=require('@modelcontextprotocol/sdk/client/streamableHttp.js');
    const mcpClient=new MCPClient({name:'preview-integration-test',version:'1.0.0'});
    try{
      await mcpClient.connect(new StreamableHTTPClientTransport(new URL(base+'/mcp')));
      const {tools}=await mcpClient.listTools();
      assert.equal(tools.length,3);
      assert.ok(tools.every(t=>t.annotations.readOnlyHint===true));
      const fixtureReply=await mcpClient.callTool({name:'healthbridge_get_sample_records',arguments:{metric:'steps'}});
      assert.equal(fixtureReply.structuredContent.synthetic,true);
      assert.equal(fixtureReply.structuredContent.records[0].value,350);
    }finally{await mcpClient.close();}
    const foreign=await fetch(base+'/mcp',{method:'POST',headers:{'Origin':'https://example.org','Content-Type':'application/json'},body:'{}'});
    assert.equal(foreign.status,403);
    const stream=await fetch(base+'/mcp');
    assert.equal(stream.status,405);

    const {McpReadConsent}=require('../dist/mcp-read-consent');
    const consent=new McpReadConsent(app.get(Database));
    await assert.rejects(consent.beginPairing('Bearer '+manage),/unavailable in synthetic preview/);
    const table=await app.get(Database).pool.query("SELECT to_regclass('hb_mcp_read_grants') AS name, to_regclass('hb_mcp_pairings') AS pairing, to_regclass('hb_device_proof_challenges') AS challenge, to_regclass('hb_registered_device_keys') AS device, to_regclass('hb_device_action_challenges') AS action_challenge, to_regclass('hb_device_restriction_challenges') AS restriction_challenge");
    assert.equal(table.rows[0].name,null);
    assert.equal(table.rows[0].pairing,null);
    assert.equal(table.rows[0].challenge,null);
    assert.equal(table.rows[0].device,null);
    assert.equal(table.rows[0].action_challenge,null);
    assert.equal(table.rows[0].restriction_challenge,null);
    const {PrivateDeviceActionAuthorization}=require('../dist/private-device-action-authorization');
    const previewActions=new PrivateDeviceActionAuthorization(app.get(Database));
    await assert.rejects(previewActions.challenge('https://mcp.example.test/mcp/private','invalid'),err=>err.getStatus()===403);
    await assert.rejects(previewActions.cancelChallenge('https://mcp.example.test/mcp/private','invalid'),err=>err.getStatus()===403);
    await assert.rejects(previewActions.revokeChallenge('https://mcp.example.test/mcp/private','invalid'),err=>err.getStatus()===403);
    await assert.rejects(previewActions.cancelPairing('https://mcp.example.test/mcp/private','invalid','invalid'),err=>err.getStatus()===403);
    await assert.rejects(previewActions.revokeConsent('https://mcp.example.test/mcp/private','invalid','invalid'),err=>err.getStatus()===403);
    const {PrivateDeviceProofEnrollment}=require('../dist/private-device-proof-enrollment');
    await assert.rejects(new PrivateDeviceProofEnrollment(app.get(Database)).begin('https://mcp.example.test/mcp/private','invalid','invalid'),err=>err.getStatus()===403);
    const {PrivateDeviceEnrollment:PreviewEnrollment}=require('../dist/private-device-enrollment');
    await assert.rejects(new PreviewEnrollment(app.get(Database)).issueProof('Bearer '+manage),err=>err.getStatus()===403);
    const token=await req('POST','/v1/tokens',manage,{scope:'upload',label:'Synthetic preview',metrics:example.selectedMetrics,expiresAt:new Date(Date.now()+3600000).toISOString()},201);
    const nonFixture=clone();nonFixture.records[0].value=351;
    await req('POST','/v1/health/sync',token.token,nonFixture,403);
    await req('POST','/api/health',token.token,nonFixture,403);
    assert.equal((await app.get(Database).pool.query('SELECT count(*)::int AS n FROM hb_records')).rows[0].n,0);
    assert.equal((await req('POST','/v1/health/sync',token.token,clone(),201)).accepted,3);
    await app.close();app=undefined;
    // A changed bootstrap hash cannot create or replace an owner after first boot.
    const another=newToken();
    process.env.HEALTHBRIDGE_PREVIEW_OWNER_HASH=tokenHash(another).toString('hex');
    base=await start();
    await req('GET','/v1/tokens',another,undefined,401);
    const list=await req('GET','/v1/tokens',manage,undefined,200);
    assert.equal(list.tokens.length,2);
    assert.equal((await app.get(Database).pool.query('SELECT count(*)::int AS n FROM hb_users')).rows[0].n,1);
    delete process.env.HEALTHBRIDGE_PREVIEW_OWNER_HASH;
    await app.close();app=undefined;
    base=await start();
    await req('GET','/v1/tokens',manage,undefined,200);
    await app.close();app=undefined;
    // Fail closed on Render if preview mode is unset; reject a preview DB in self-hosted mode.
    delete process.env.HEALTHBRIDGE_PREVIEW_ONLY;
    await assert.rejects(createApp,/requires synthetic preview/);
    delete process.env.RENDER;
    await assert.rejects(createApp,/preview database cannot be used/);
  } finally {
    if(app) await app.close();
    for(const k of keys){if(env[k]===undefined)delete process.env[k];else process.env[k]=env[k];}
    if(created) await admin.query('DROP DATABASE "'+database+'" WITH (FORCE)');
    await admin.end();
  }
});

test('external database requires verified TLS without URL overrides',()=>{
  const {databaseUrl}=require('../dist/db');
  const original=process.env.DATABASE_URL, flag=process.env.HEALTHBRIDGE_REQUIRE_VERIFIED_DB_TLS;
  try {
    process.env.HEALTHBRIDGE_REQUIRE_VERIFIED_DB_TLS='true';
    for(const q of ['','?sslmode=require','?sslmode=disable','?sslmode=verify-full&sslmode=disable','?sslmode=verify-full&uselibpqcompat=true']){
      process.env.DATABASE_URL='postgresql://example:synthetic@db.example.test/db'+q;
      assert.throws(databaseUrl,/requires sslmode=verify-full/);
    }
    process.env.DATABASE_URL='postgresql://example:synthetic@db.example.test/db?sslmode=verify-full';
    assert.equal(databaseUrl(),process.env.DATABASE_URL);
  } finally {
    if(original===undefined)delete process.env.DATABASE_URL;else process.env.DATABASE_URL=original;
    if(flag===undefined)delete process.env.HEALTHBRIDGE_REQUIRE_VERIFIED_DB_TLS;else process.env.HEALTHBRIDGE_REQUIRE_VERIFIED_DB_TLS=flag;
  }
});

test('opt-in private pairing HTTP API requires management auth, rejects injected identities and cannot grant without verified claim',async()=>{
  const {createApp}=require('../dist/main');
  const {Database}=require('../dist/db');
  const keys=['DATABASE_URL','HEALTHBRIDGE_ENCRYPTION_KEY','HEALTHBRIDGE_PRIVATE_PAIRING_ENABLED','HEALTHBRIDGE_PRIVATE_ISSUER','HEALTHBRIDGE_PRIVATE_RESOURCE','HEALTHBRIDGE_PRIVATE_CLIENT_ID'];
  const original=Object.fromEntries(keys.map(k=>[k,process.env[k]]));
  let app;
  try{
    const url=new URL(process.env.TEST_DATABASE_URL);
    assert.equal(url.pathname,'/healthbridge_test');
    Object.assign(process.env,{DATABASE_URL:url.href,HEALTHBRIDGE_ENCRYPTION_KEY:randomBytes(32).toString('base64'),HEALTHBRIDGE_PRIVATE_PAIRING_ENABLED:'true',HEALTHBRIDGE_PRIVATE_ISSUER:'https://issuer.example.test/auth',HEALTHBRIDGE_PRIVATE_RESOURCE:'https://mcp.example.test/mcp/private',HEALTHBRIDGE_PRIVATE_CLIENT_ID:'synthetic-client'});
    app=await createApp();await app.listen(0,'127.0.0.1');
    const base=await app.getUrl(),owner=await app.get(Database).createUser();
    const req=async(action,token,body,status,headers={})=>{
      const r=await fetch(base+'/v1/private/pairing/'+action,{method:'POST',headers:{'Content-Type':'application/json',...(token?{Authorization:'Bearer '+token}:{}),...headers},body:JSON.stringify(body)});
      assert.equal(r.status,status);
      assert.equal(r.headers.get('cache-control'),'no-store');
      return r.json();
    };
    await req('proof-enrollment/issue',owner.token,{},404);
    await req('proof-enrollment/challenge',undefined,{},404);
    await req('proof-enrollment/redeem',undefined,{},404);
    await req('proof-action/begin',undefined,{},404);
    await req('enrollment/status',undefined,{},401);
    await req('enrollment/status',owner.token,{owner_id:owner.ownerId},400);
    await req('consent/status',owner.token,{},403,{Origin:'https://evil.example'});
    assert.deepEqual(await req('enrollment/status',owner.token,{},201),
      {invitationExpiresAt:null,pairingSessionExpiresAt:null,pendingPairingExpiresAt:null,hasRegisteredDeviceKey:false});
    assert.deepEqual(await req('consent/status',owner.token,{},201),{activeGrantCount:0,nextExpiryAt:null});
    await req('begin',undefined,{},401);
    await req('begin',owner.token,{owner_id:owner.ownerId},400);
    await req('begin',owner.token,{},403,{Origin:'https://evil.example'});
    const p=await req('begin',owner.token,{},201);
    assert.equal(p.code.length,43);
    await req('claim',owner.token,{code:p.code,subject:'injected'},400);
    await req('claim',undefined,{code:p.code},401);
    await req('confirm',owner.token,{id:p.id,proof:p.code,consent:{confirm:'ALLOW_CHATGPT_HEALTH_READ',version:'chatgpt-health-read-v1',metrics:['steps'],from:'2025-12-31T21:00:00Z',to:'2026-01-01T21:00:00Z',expiresAt:new Date(Date.now()+86400000).toISOString()}},403);
    const invite=await req('enrollment/issue',owner.token,{},201);
    const invitationStatus=await req('enrollment/status',owner.token,{},201);
    assert.equal(invitationStatus.invitationExpiresAt,invite.expiresAt);
    const session=await req('enrollment/redeem',undefined,{code:invite.code},201);
    assert.equal(session.scope,'pairing-only');
    await req('enrollment/redeem',undefined,{code:invite.code},401);
    await req('enrollment/issue',session.token,{},401);
    await req('enrollment/status',session.token,{},401);
    await req('consent/status',session.token,{},401);
    const activeStatus=await req('enrollment/status',owner.token,{},201);
    assert.equal(activeStatus.pairingSessionExpiresAt,session.expiresAt);
    assert.equal(activeStatus.invitationExpiresAt,null);
    await req('begin',session.token,{},201);
    await req('enrollment/revoke',owner.token,{},201);
    assert.deepEqual(await req('enrollment/status',owner.token,{},201),
      {invitationExpiresAt:null,pairingSessionExpiresAt:null,pendingPairingExpiresAt:null,hasRegisteredDeviceKey:false});
    await req('begin',session.token,{},401);
    await req('cancel',owner.token,{},201);
    await req('revoke',owner.token,{},201);
  }finally{
    if(app)await app.close();
    for(const k of keys){if(original[k]===undefined)delete process.env[k];else process.env[k]=original[k];}
  }
});

test('proof enrollment rehearsal configuration fails closed outside the dedicated synthetic local environment',()=>{
  const {privateProofRehearsalEnabled}=require('../dist/private-pairing-auth');
  const cfg={issuer:'https://issuer.example.test/auth',resource:'https://mcp.example.test/mcp/private',clientId:'synthetic-client'};
  const url='postgresql://test:synthetic@127.0.0.1:5432/healthbridge_test';
  const env={NODE_ENV:'test',HEALTHBRIDGE_PRIVATE_PAIRING_ENABLED:'true',HEALTHBRIDGE_PRIVATE_PROOF_REHEARSAL_ENABLED:'true',
    HOST:'127.0.0.1',DATABASE_URL:url,TEST_DATABASE_URL:url};
  assert.equal(privateProofRehearsalEnabled(undefined,{}),false);
  assert.equal(privateProofRehearsalEnabled(cfg,{...env,HEALTHBRIDGE_PRIVATE_PROOF_REHEARSAL_ENABLED:'false'}),false);
  assert.equal(privateProofRehearsalEnabled(cfg,env),true);
  for(const overrides of [
    {NODE_ENV:'production'},{HOST:'0.0.0.0'},{RENDER:'true'},{HEALTHBRIDGE_PREVIEW_ONLY:'true'},
    {HEALTHBRIDGE_PRIVATE_PAIRING_ENABLED:'false'},
    {HEALTHBRIDGE_PRIVATE_PROOF_REHEARSAL_ENABLED:'1'},{TEST_DATABASE_URL:undefined},
    {DATABASE_URL:'postgresql://test:synthetic@127.0.0.1:5432/production'},
    ...['postgresql://test:synthetic@db.example.test/healthbridge_test',
      'postgresql://test:synthetic@127.0.0.1/production',
      'postgresql://test:synthetic@127.0.0.1/healthbridge_test?host=db.example.test',
      'invalid'].map(u=>({DATABASE_URL:u,TEST_DATABASE_URL:u}))
  ])assert.throws(()=>privateProofRehearsalEnabled(cfg,{...env,...overrides}),/local test configuration/);
  assert.throws(()=>privateProofRehearsalEnabled(undefined,env),/local test configuration/);
  assert.throws(()=>privateProofRehearsalEnabled({...cfg,resource:'https://private.example.test/mcp/private'},env),/local test configuration/);
});

test('local HTTP proof rehearsal requires owner invitation and signed one-time device actions without granting read access',async()=>{
  const {createApp}=require('../dist/main');
  const {Database}=require('../dist/db');
  const {deviceProofTranscript,deviceActionTranscript,deviceRestrictionTranscript}=require('../dist/private-device-proof');
  const {generateKeyPairSync,sign}=require('node:crypto');
  const resource='https://mcp.example.test/mcp/private';
  const updates={NODE_ENV:'test',HOST:'127.0.0.1',PORT:'3000',HEALTHBRIDGE_PRIVATE_PROOF_REHEARSAL_ENABLED:'true',
    HEALTHBRIDGE_PRIVATE_PAIRING_ENABLED:'true',HEALTHBRIDGE_PRIVATE_ISSUER:'https://issuer.example.test/auth',
    HEALTHBRIDGE_PRIVATE_RESOURCE:resource,HEALTHBRIDGE_PRIVATE_CLIENT_ID:'synthetic-client'};
  const keys=[...Object.keys(updates),'DATABASE_URL','HEALTHBRIDGE_ENCRYPTION_KEY'];
  const original=Object.fromEntries(keys.map(k=>[k,process.env[k]]));
  let app;
  function key(){
    const {privateKey,publicKey}=generateKeyPairSync('ec',{namedCurve:'prime256v1'});
    const jwk=publicKey.export({format:'jwk'});
    return {wire:Buffer.concat([Buffer.from([4]),Buffer.from(jwk.x,'base64url'),Buffer.from(jwk.y,'base64url')]).toString('base64url'),
      sign:c=>sign('sha256',deviceProofTranscript(c),{key:privateKey,dsaEncoding:'ieee-p1363'}).toString('base64url'),
      signAction:c=>sign('sha256',deviceActionTranscript(c),{key:privateKey,dsaEncoding:'ieee-p1363'}).toString('base64url'),
      signRestriction:c=>sign('sha256',deviceRestrictionTranscript(c),{key:privateKey,dsaEncoding:'ieee-p1363'}).toString('base64url')};
  }
  try{
    const url=new URL(process.env.TEST_DATABASE_URL);
    assert.equal(url.hostname,'127.0.0.1');
    assert.equal(url.pathname,'/healthbridge_test');
    Object.assign(process.env,updates,{DATABASE_URL:process.env.TEST_DATABASE_URL,
      HEALTHBRIDGE_ENCRYPTION_KEY:randomBytes(32).toString('base64')});
    app=await createApp();await app.listen(0,'127.0.0.1');
    let db=app.get(Database),base=await app.getUrl();
    const owner=await db.createUser(),other=await db.createUser(),device=key(),wrong=key();
    const req=async(action,token,body,status,headers={})=>{
      const r=await fetch(base+'/v1/private/pairing/'+action,{method:'POST',headers:{
        'Content-Type':'application/json',...(token?{Authorization:'Bearer '+token}:{}),...headers
      },body:JSON.stringify(body)});
      assert.equal(r.status,status);
      assert.equal(r.headers.get('cache-control'),'no-store');
      return r.json();
    };
    const root='proof-enrollment/';
    await req(root+'issue',undefined,{},401);
    await req(root+'issue',owner.token,{ownerId:other.ownerId},400);
    await req(root+'issue',owner.token,{},403,{Origin:'https://evil.example'});
    const invite=await req(root+'issue',owner.token,{},201);
    assert.equal(invite.code.length,43);
    await req('enrollment/redeem',undefined,{code:invite.code},401);
    const body={code:invite.code,publicKey:device.wire};
    await req(root+'challenge',undefined,{...body,audience:'https://fake.example.test/mcp/private'},400);
    await req(root+'challenge',owner.token,body,400);
    await req(root+'challenge',undefined,body,403,{'X-Forwarded-For':'127.0.0.1'});
    const challenge=await req(root+'challenge',undefined,body,201);
    assert.equal(challenge.audience,resource);
    assert.equal(challenge.invitationHash,createHash('sha256').update(invite.code).digest('base64url'));
    assert.deepEqual(await req(root+'challenge',undefined,body,201),challenge);
    await req(root+'challenge',undefined,{...body,publicKey:wrong.wire},401);
    await req(root+'redeem',undefined,{...body,signature:wrong.sign(challenge)},401);
    const signed={...body,signature:device.sign(challenge)};
    const registration=await req(root+'redeem',undefined,signed,201);
    assert.deepEqual(Object.keys(registration).sort(),['deviceId','registered']);
    assert.ok(registration.registered);
    await req(root+'redeem',undefined,signed,401);
    const actionRoot='proof-action/',actionBody={deviceId:registration.deviceId};
    await req(actionRoot+'challenge',undefined,{...actionBody,audience:'https://fake.example.test/mcp/private'},400);
    await req(actionRoot+'challenge',owner.token,actionBody,400);
    await req(actionRoot+'challenge',undefined,actionBody,403,{'X-Forwarded-For':'127.0.0.1'});
    const action=await req(actionRoot+'challenge',undefined,actionBody,201);
    assert.equal(action.audience,resource);
    assert.equal(action.deviceId,registration.deviceId);
    assert.equal(action.action,'pairing.begin');
    assert.deepEqual(await req(actionRoot+'challenge',undefined,actionBody,201),action);
    await req(actionRoot+'begin',undefined,{...actionBody,signature:wrong.signAction(action)},401);
    const actionSigned={...actionBody,signature:device.signAction(action)};
    await req(actionRoot+'begin',owner.token,actionSigned,400);
    await req(actionRoot+'begin',undefined,{...actionSigned,action:'pairing.confirm'},400);
    const pending=await req(actionRoot+'begin',undefined,actionSigned,201);
    assert.deepEqual(Object.keys(pending).sort(),['code','expiresAt','id']);
    assert.equal(pending.code.length,43);
    await req(actionRoot+'begin',undefined,actionSigned,401);
    assert.deepEqual(await req('enrollment/status',owner.token,{},201),
      {invitationExpiresAt:null,pairingSessionExpiresAt:null,pendingPairingExpiresAt:pending.expiresAt,
        hasRegisteredDeviceKey:true});
    const outstanding=await req(actionRoot+'challenge',undefined,actionBody,201);
    assert.notEqual(outstanding.nonce,action.nonce);
    assert.deepEqual(await req('consent/status',owner.token,{},201),{activeGrantCount:0,nextExpiryAt:null});
    assert.deepEqual(await req('enrollment/status',other.token,{},201),
      {invitationExpiresAt:null,pairingSessionExpiresAt:null,pendingPairingExpiresAt:null,hasRegisteredDeviceKey:false});
    const stored=await db.pool.query('SELECT device_id FROM hb_registered_device_keys WHERE owner_id=$1',[owner.ownerId]);
    assert.deepEqual(stored.rows,[{device_id:registration.deviceId}]);
    await req('enrollment/revoke',owner.token,{},201);
    await req(actionRoot+'begin',undefined,{...actionBody,signature:device.signAction(outstanding)},401);
    assert.equal((await db.pool.query('SELECT device_id FROM hb_registered_device_keys WHERE owner_id=$1',[owner.ownerId])).rowCount,0);
    // A fresh isolated app provides a new per-process rate-limit window.
    // Keep the original assertions and guards above; exercise a new registration
    // and the restriction HTTP contract without changing limiter thresholds.
    await app.close();app=undefined;
    app=await createApp();await app.listen(0,'127.0.0.1');
    db=app.get(Database);base=await app.getUrl();
    const nextInvite=await req(root+'issue',owner.token,{},201);
    const nextBody={code:nextInvite.code,publicKey:device.wire};
    const nextChallenge=await req(root+'challenge',undefined,nextBody,201);
    const nextRegistration=await req(root+'redeem',undefined,{...nextBody,signature:device.sign(nextChallenge)},201);
    const restrictionBody={deviceId:nextRegistration.deviceId};
    const nextAction=await req(actionRoot+'challenge',undefined,restrictionBody,201);
    const nextPending=await req(actionRoot+'begin',undefined,{...restrictionBody,signature:device.signAction(nextAction)},201);
    assert.ok(nextPending.id);
    const priorBegin=await req(actionRoot+'challenge',undefined,restrictionBody,201);
    await req(actionRoot+'cancel-challenge',owner.token,restrictionBody,400);
    await req(actionRoot+'cancel-challenge',undefined,{...restrictionBody,action:'consent.revoke'},400);
    await req(actionRoot+'revoke-challenge',undefined,restrictionBody,403,{Origin:'https://evil.example'});
    await req(actionRoot+'revoke-challenge',undefined,restrictionBody,403,{'X-Forwarded-For':'127.0.0.1'});
    const cancellation=await req(actionRoot+'cancel-challenge',undefined,restrictionBody,201);
    const revocation=await req(actionRoot+'revoke-challenge',undefined,restrictionBody,201);
    assert.equal(cancellation.action,'pairing.cancel');
    assert.equal(revocation.action,'consent.revoke');
    assert.equal(cancellation.audience,resource);
    assert.equal(revocation.deviceId,nextRegistration.deviceId);
    assert.notEqual(cancellation.nonce,revocation.nonce);
    assert.deepEqual(await req(actionRoot+'cancel-challenge',undefined,restrictionBody,201),cancellation);
    const signedCancellation={...restrictionBody,signature:device.signRestriction(cancellation)};
    const signedRevocation={...restrictionBody,signature:device.signRestriction(revocation)};
    await req(actionRoot+'revoke',undefined,signedCancellation,401);
    await req(actionRoot+'cancel',undefined,{...restrictionBody,signature:wrong.signRestriction(cancellation)},401);
    await req(actionRoot+'cancel',owner.token,signedCancellation,400);
    await req(actionRoot+'cancel',undefined,{...signedCancellation,ownerId:other.ownerId},400);
    assert.deepEqual(await req(actionRoot+'cancel',undefined,signedCancellation,201),{cancelled:true});
    await req(actionRoot+'cancel',undefined,signedCancellation,401);
    await req(actionRoot+'begin',undefined,{...restrictionBody,signature:device.signAction(priorBegin)},401);
    assert.equal((await req('enrollment/status',owner.token,{},201)).pendingPairingExpiresAt,null);
    assert.deepEqual(await req(actionRoot+'revoke',undefined,signedRevocation,201),{revoked:true});
    await req(actionRoot+'revoke',undefined,signedRevocation,401);
    assert.deepEqual(await req('consent/status',owner.token,{},201),{activeGrantCount:0,nextExpiryAt:null});
    // Disable rehearsal in a fresh process even with valid registration/proofs.
    await app.close();app=undefined;
    process.env.HEALTHBRIDGE_PRIVATE_PROOF_REHEARSAL_ENABLED='false';
    app=await createApp();await app.listen(0,'127.0.0.1');base=await app.getUrl();
    for(const [route,body] of [['cancel-challenge',restrictionBody],['revoke-challenge',restrictionBody],['cancel',signedCancellation],['revoke',signedRevocation]])
      await req(actionRoot+route,undefined,body,404);
  }finally{
    if(app)await app.close();
    for(const k of keys){if(original[k]===undefined)delete process.env[k];else process.env[k]=original[k];}
  }
});
