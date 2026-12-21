const {test}=require('node:test');
const assert=require('node:assert/strict');
const {createServer}=require('node:http');
const {generateKeyPairSync,sign}=require('node:crypto');
const express=require('express');
const {Client}=require('@modelcontextprotocol/sdk/client/index.js');
const {StreamableHTTPClientTransport}=require('@modelcontextprotocol/sdk/client/streamableHttp.js');
const {authPreviewConfig,installAuthPreview,previewAuthChecks}=require('../dist/mcp-auth-preview');
const listen=server=>new Promise(resolve=>server.listen(0,'127.0.0.1',resolve));
const close=server=>new Promise(resolve=>server.close(resolve));
const origin=server=>'http://127.0.0.1:'+server.address().port;

// Check the entire denied response, not substrings that can occur in an ephemeral port.
function assertAnonymousToolDenial(result, resource) {
  const url = new URL(resource);
  const metadata = new URL('/.well-known/oauth-protected-resource' + url.pathname, url.origin);
  assert.deepEqual(result, {
    isError: true,
    content: [{ type: 'text', text: 'Authentication required for synthetic preview.' }],
    _meta: { 'mcp/www_authenticate': [`Bearer resource_metadata="${metadata.href}", error="invalid_token", error_description="Sign in to the synthetic preview"`] },
  });
}

test('anonymous tool denial accepts numeric metadata ports but rejects any additional data', () => {
  const resource = 'http://127.0.0.1:43501/mcp/auth-preview';
  const denial = {
    isError: true,
    content: [{ type: 'text', text: 'Authentication required for synthetic preview.' }],
    _meta: { 'mcp/www_authenticate': ['Bearer resource_metadata="http://127.0.0.1:43501/.well-known/oauth-protected-resource/mcp/auth-preview", error="invalid_token", error_description="Sign in to the synthetic preview"'] },
  };
  assertAnonymousToolDenial(denial, resource);
  assert.throws(() => assertAnonymousToolDenial({ ...denial, structuredContent: { records: [{ value: 350 }] } }, resource), assert.AssertionError);
  assert.throws(() => assertAnonymousToolDenial({ ...denial, content: [...denial.content, { type: 'text', text: '{"value":350}' }] }, resource), assert.AssertionError);
  assert.throws(() => assertAnonymousToolDenial({ ...denial, _meta: { ...denial._meta, records: [{ value: 350 }] } }, resource), assert.AssertionError);
});

test('OAuth preview is disabled by default and cannot enable real-data mode',()=>{
  const old={...process.env};
  try{
    delete process.env.HEALTHBRIDGE_AUTH_PREVIEW_ENABLED;
    assert.equal(authPreviewConfig(),undefined);
    process.env.HEALTHBRIDGE_AUTH_PREVIEW_ENABLED='true';
    process.env.HEALTHBRIDGE_PREVIEW_ONLY='false';
    assert.throws(authPreviewConfig,/synthetic mode/);
    process.env.HEALTHBRIDGE_PREVIEW_ONLY='true';
    assert.throws(authPreviewConfig,/configuration missing/);
    process.env.HEALTHBRIDGE_AUTH_PREVIEW_ISSUER='https://issuer.example/auth';
    process.env.HEALTHBRIDGE_AUTH_PREVIEW_RESOURCE='https://mcp.example/mcp/auth-preview';
    assert.equal(authPreviewConfig().resource,'https://mcp.example/mcp/auth-preview');
    process.env.HEALTHBRIDGE_AUTH_PREVIEW_RESOURCE='https://mcp.example/mcp';
    assert.throws(authPreviewConfig,/Invalid OAuth preview/);
  }finally{process.env=old;}
});

test('OAuth SDK allows anonymous tool discovery but rejects anonymous calls, forged, expired, wrong issuer/audience, no scope; valid token sees only synthetic tools',async()=>{
  const keys=generateKeyPairSync('ed25519');
  const wrongKey=generateKeyPairSync('ed25519').privateKey;
  const jwk={...keys.publicKey.export({format:'jwk'}),kid:'test-key',alg:'EdDSA',use:'sig'};
  let issuer,resource;
  const idp=createServer((req,res)=>{
    res.setHeader('Content-Type','application/json');
    if(req.url==='/auth/.well-known/oauth-authorization-server'||req.url==='/auth/.well-known/openid-configuration')return res.end(JSON.stringify({issuer,jwks_uri:issuer+'/jwks',authorization_endpoint:issuer+'/authorize',token_endpoint:issuer+'/token'}));
    if(req.url==='/auth/jwks')return res.end(JSON.stringify({keys:[jwk]}));
    res.writeHead(404).end();
  });
  const app=express();app.use(express.json({limit:'32kb'}));
  const server=createServer(app);
  await listen(idp);await listen(server);
  issuer=origin(idp)+'/auth';resource=origin(server)+'/mcp/auth-preview';
  const diagnostics=[];
  const originalInfo=console.info;
  console.info=(message,...args)=>{if(typeof message==='string' && message.includes('hb_oauth_preview_request'))diagnostics.push(JSON.parse(message));else originalInfo(message,...args);};
  try{
    installAuthPreview(app,{issuer,resource});
    const enc=o=>Buffer.from(JSON.stringify(o)).toString('base64url');
    const make=(extra={},key=keys.privateKey)=>{
      const now=Math.floor(Date.now()/1000);
      const input=enc({alg:'EdDSA',kid:'test-key',typ:'JWT'})+'.'+enc({iss:issuer,aud:resource,sub:'synthetic-account',client_id:'test-client',scope:'openid',iat:now,exp:now+600,...extra});
      return input+'.'+sign(null,Buffer.from(input),key).toString('base64url');
    };
    const {privateIdentityVerifier}=require('../dist/private-pairing-auth');
    const verify=privateIdentityVerifier({issuer,resource,clientId:'test-client'});
    assert.deepEqual(await verify('Bearer '+make()),{issuer,subject:'synthetic-account',clientId:'test-client'});
    assert.deepEqual(await verify('Bearer '+make({aud:[resource,issuer+'/oauth2/userinfo']})),{issuer,subject:'synthetic-account',clientId:'test-client'});
    for(const token of [make({},wrongKey),make({client_id:'other'}),make({client_id:undefined}),make({aud:'https://wrong.example/mcp'}),make({iss:issuer+'/other'}),make({scope:'profile'}),make({exp:1})])await assert.rejects(verify('Bearer '+token));
    await assert.rejects(verify(undefined));
    const call=async(token,extra={})=>fetch(resource,{method:'POST',headers:{'Content-Type':'application/json',Accept:'application/json, text/event-stream',...(token?{Authorization:'Bearer '+token}:{}),...extra},body:JSON.stringify({jsonrpc:'2.0',id:1,method:'tools/list',params:{}})});
    const challenge=await fetch(resource);assert.equal(challenge.status,401);assert.match(challenge.headers.get('www-authenticate'),/resource_metadata/);
    const publicClient=new Client({name:'Anonymous scanner',version:'1.0.0'});
    try{
      await publicClient.connect(new StreamableHTTPClientTransport(new URL(resource)));
      const {tools}=await publicClient.listTools();assert.equal(tools.length,3);
      for(const t of tools){assert.deepEqual(t._meta.securitySchemes,[{type:'oauth2',scopes:['openid']}]);}
      for(const t of tools){const result=await publicClient.callTool({name:t.name,arguments:t.name.endsWith('records')?{metric:'steps'}:{}});assertAnonymousToolDenial(result,resource);}
    }finally{await publicClient.close();}
    const metadata=await fetch(origin(server)+'/.well-known/oauth-protected-resource/mcp/auth-preview');assert.equal(metadata.status,200);const meta=await metadata.json();assert.equal(meta.resource,resource);assert.deepEqual(meta.authorization_servers,[issuer]);
    for(const token of [make({},wrongKey),make({exp:Math.floor(Date.now()/1000)-10}),make({exp:undefined}),make({iss:issuer+'/other'}),make({aud:'https://wrong.example/mcp'}),make({aud:[resource,'https://wrong.example/mcp']}),make({sub:undefined})]){const r=await call(token);assert.equal(r.status,401,await r.text());}
    const userinfo=issuer+'/oauth2/userinfo';
    for(const aud of [[resource,userinfo],[userinfo,resource]]){
      const r=await call(make({aud,scope:'openid email offline_access'}));assert.equal(r.status,200,await r.text());
    }
    for(const aud of [userinfo,[userinfo,'https://wrong.example/mcp'],[resource,userinfo,'https://wrong.example/mcp'],[resource,resource],[resource,issuer+'/other']]){
      const r=await call(make({aud}));assert.equal(r.status,401,await r.text());
    }
    assert.equal((await call(make({scope:'profile'}))).status,403);
    assert.equal((await call(make(),{Origin:'https://evil.example'})).status,403);
    const client=new Client({name:'OAuth test',version:'1.0.0'});
    try{
      await client.connect(new StreamableHTTPClientTransport(new URL(resource),{requestInit:{headers:{Authorization:'Bearer '+make({aud:[resource,userinfo],scope:'openid email offline_access'})}}}));
      const {tools}=await client.listTools();assert.equal(tools.length,3);assert.ok(tools.every(t=>t.annotations.readOnlyHint));
      const response=await client.callTool({name:'healthbridge_auth_get_sample_records',arguments:{metric:'steps'}});assert.equal(response.structuredContent.synthetic,true);assert.equal(response.structuredContent.records[0].value,350);assert.ok(!JSON.stringify(response).includes('synthetic-account'));
      assert.equal((await client.callTool({name:'healthbridge_auth_get_sample_records',arguments:{metric:'steps',owner:'other'}})).isError,true);
    }finally{await client.close();}
    const login=await fetch(origin(server)+'/auth-preview/sign-in');assert.equal(login.status,200);assert.match(login.headers.get('content-security-policy'),/frame-ancestors 'none'/);const html=await login.text();assert.match(html,/sentetik test kayıtları/);assert.match(html,/Test hesabı oluştur/);assert.match(html,/E-posta doğrulama kodu/);
    const script=await fetch(origin(server)+'/auth-preview/client.js');assert.equal(script.status,200);assert.match(script.headers.get('content-type'),/javascript/);
    const consent=await fetch(origin(server)+'/auth-preview/consent');assert.equal(consent.status,200);assert.match(await consent.text(),/İzin ver/);
    assert.ok(diagnostics.some(d=>d.stage==='verified' && d.hasAuthorization && d.rpc==='tools/list' && d.status===200));
    assert.ok(diagnostics.some(d=>d.stage==='before_guard' && d.hasAuthorization && d.status===401));
    assert.ok(diagnostics.some(d=>d.stage==='origin_rejected' && d.status===403));
    assert.ok(diagnostics.some(d=>d.stage==='anonymous' && !d.hasAuthorization && d.rpc==='tools/list'));
    for(const d of diagnostics) assert.deepEqual(Object.keys(d).sort(),['durationMs','event','hasAuthorization','method','rpc','stage','status','checks','jsonRequest','hasBody'].sort());
    assert.ok(!JSON.stringify(diagnostics).includes('synthetic-account'));
    assert.ok(!JSON.stringify(diagnostics).includes('test-key'));
  }finally{console.info=originalInfo;await close(server);await close(idp);}
});

test('verified claims must contain exact issuer, subject, allowlisted audiences, scope and future expiry',()=>{
  const cfg={issuer:'https://issuer.example/auth',resource:'https://mcp.example/mcp/auth-preview'};
  const baseline={sub:'test-user',scopes:['openid','email','offline_access'],claims:{sub:'test-user',iss:cfg.issuer,aud:cfg.resource,exp:Math.floor(Date.now()/1000)+60}};
  const valid=v=>Object.values(previewAuthChecks(v,cfg)).every(Boolean);
  assert.equal(valid(baseline),true);
  assert.equal(valid({...baseline,claims:{...baseline.claims,aud:[cfg.resource]}}),true);
  const userinfo=cfg.issuer+'/oauth2/userinfo';
  for(const aud of [[cfg.resource,userinfo],[userinfo,cfg.resource]])assert.equal(valid({...baseline,claims:{...baseline.claims,aud}}),true);
  for(const v of [undefined,{...baseline,claims:undefined},{...baseline,sub:'other'},{...baseline,scopes:['email']},...[
    {aud:userinfo},{aud:[cfg.resource,cfg.resource]},{aud:[cfg.resource,userinfo,'https://other.example']},{aud:[cfg.resource,'https://other.example']},{aud:'https://other.example'},{exp:undefined},{exp:1},{iss:'https://other.example/auth'},{sub:undefined}
  ].map(claims=>({...baseline,claims:{...baseline.claims,...claims}}))])assert.equal(valid(v),false);
});

test('private pairing config fails closed, pins private resource and client, rejects preview issuer',()=>{
  const {privatePairingConfig}=require('../dist/private-pairing-auth');
  const old={...process.env};
  try{
    delete process.env.HEALTHBRIDGE_PRIVATE_PAIRING_ENABLED;
    assert.equal(privatePairingConfig(),undefined);
    process.env.HEALTHBRIDGE_PRIVATE_PAIRING_ENABLED='true';
    process.env.HEALTHBRIDGE_PREVIEW_ONLY='true';
    assert.throws(privatePairingConfig,/non-preview/);
    process.env.HEALTHBRIDGE_PREVIEW_ONLY='false';
    delete process.env.RENDER;
    process.env.HEALTHBRIDGE_PRIVATE_ISSUER='https://issuer.example/auth';
    process.env.HEALTHBRIDGE_PRIVATE_RESOURCE='https://mcp.example/mcp/private';
    process.env.HEALTHBRIDGE_PRIVATE_CLIENT_ID='test-client';
    assert.deepEqual(privatePairingConfig(),{issuer:'https://issuer.example/auth',resource:'https://mcp.example/mcp/private',clientId:'test-client'});
    for(const resource of ['http://mcp.example/mcp/private','https://mcp.example/mcp/auth-preview','https://healthbridge-neon-preview.onrender.com/mcp/private','https://mcp.example/mcp/private?x=1']){
      process.env.HEALTHBRIDGE_PRIVATE_RESOURCE=resource;assert.throws(privatePairingConfig);
    }
    process.env.HEALTHBRIDGE_PRIVATE_RESOURCE='https://mcp.example/mcp/private';
    process.env.HEALTHBRIDGE_PRIVATE_ISSUER='https://ep-super-math-bgo408yd.neonauth.c-9.eu-central-1.aws.neon.tech/healthbridge_preview/auth';
    assert.throws(privatePairingConfig,/Preview identity/);
  }finally{process.env=old;}
});
