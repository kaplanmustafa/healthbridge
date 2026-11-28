// Only the repository fixture is sent. Set the owner credential outside shell history.
// Never run a smoke test against the production/self-hosted API.
const assert=require('node:assert/strict');
const fixture=require('../../docs/example-export-v2.json');
let origin, owner;
async function request(method,path,token,body,expected){
  const headers={Accept:'application/json'};
  if(token)headers.Authorization='Bearer '+token;
  if(body!==undefined)headers['Content-Type']='application/json';
  const res=await fetch(new URL(path,origin),{method,headers,body:body===undefined?undefined:JSON.stringify(body),redirect:'error',signal:AbortSignal.timeout(100000)});
  // Do not print response bodies or credentials on failures.
  assert.equal(res.status,expected,method+' '+path.split('?')[0]+' failed');
  return res.json();
}
async function main(){
  origin=new URL(process.env.HEALTHBRIDGE_PREVIEW_URL||'');
  assert.equal(origin.protocol,'https:');
  assert.equal(origin.pathname,'/');
  assert.equal(origin.username+origin.password+origin.search+origin.hash,'');
  owner=process.env.HEALTHBRIDGE_PREVIEW_OWNER_TOKEN;
  assert.match(owner??'',/^hb_[A-Za-z0-9_-]{43}$/);
  const issued=[];
  try{
    const check=await request('GET','/healthz',undefined,undefined,200);
    assert.equal(check.mode,'synthetic-preview');
    await request('GET','/v1/tokens',undefined,undefined,401);
    for(const scope of ['upload','read']){
      const x=await request('POST','/v1/tokens',owner,{scope,label:'Temporary synthetic smoke test',metrics:fixture.selectedMetrics,expiresAt:new Date(Date.now()+3600000).toISOString()},201);
      assert.match(x.id,/^[0-9a-f-]{36}$/);
      issued.push(x);
    }
    assert.equal((await request('POST','/v1/health/sync',issued[0].token,fixture,201)).accepted,fixture.records.length);
    const query=new URLSearchParams({metric:'steps',from:fixture.rangeStart,to:fixture.rangeEndExclusive});
    const read=await request('GET','/v1/health/records?'+query,issued[1].token,undefined,200);
    assert.ok(read.records.some(r=>r.id===fixture.records.find(x=>x.metric==='steps').id));
    console.log('Synthetic preview upload/read checks passed.');
  }finally{
    const revoked=await Promise.allSettled(issued.map(x=>request('DELETE','/v1/tokens/'+x.id,owner,undefined,200)));
    if(revoked.some(x=>x.status==='rejected'))throw new Error('Temporary token cleanup failed');
  }
}
main().catch(()=>{console.error('Synthetic preview smoke test failed. Check deployment and credentials locally.');process.exitCode=1;});
