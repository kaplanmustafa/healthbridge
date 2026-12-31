const {test}=require('node:test');
const assert=require('node:assert/strict');
const {createPrivateLimiter}=require('../dist/private-rate-limit');
test('private limiter caps independent buckets and resets at window boundary',()=>{
  const limit=createPrivateLimiter();
  for(let i=0;i<30;i++)assert.equal(limit('/v1/private/pairing/begin',0),undefined);
  assert.equal(limit('/v1/private/pairing/claim',0),60);
  assert.equal(limit('/V1/PRIVATE/PAIRING/BEGIN/',59999),1);
  for(let i=0;i<60;i++)assert.equal(limit('/mcp/private',0),undefined);
  assert.equal(limit('/MCP/PRIVATE/',0),60);
  assert.equal(limit('/healthz',0),undefined);
  assert.equal(limit('/v1/private/pairing/begin',60000),undefined);
  assert.equal(limit('/mcp/private',60000),undefined);
});
test('private limiter recovers from backward clock and isolates instances',()=>{
  const limit=createPrivateLimiter();
  for(let i=0;i<30;i++)limit('/v1/private/pairing/begin',1000);
  assert.equal(limit('/v1/private/pairing/begin',1000),60);
  assert.equal(createPrivateLimiter()('/v1/private/pairing/begin',1000),undefined);
  assert.equal(limit('/v1/private/pairing/begin',999),undefined);
});

test('sensitive pairing routes have independent tighter budgets and preserve aggregate capacity',()=>{
  const limit=createPrivateLimiter();
  const root='/v1/private/pairing/';
  const routes=['enrollment/issue','enrollment/redeem','claim','confirm'];
  for(const route of routes.slice(0,3)){
    for(let i=0;i<8;i++)assert.equal(limit(root+route,0),undefined);
    for(let i=0;i<50;i++)assert.equal(limit((root+route).toUpperCase()+'/',0),60);
    assert.equal(limit(root+route,59999),1);
  }
  // Rejected attempts do not use the remaining shared budget.
  assert.equal(limit(root+'enrollment/revoke',0),undefined);
  assert.equal(limit(root+'revoke',0),undefined);
  for(let i=0;i<4;i++)assert.equal(limit(root+'confirm',0),undefined);
  assert.equal(limit(root+'confirm',0),60);
  assert.equal(limit('/mcp/private',0),undefined);
  // No stale route state across window reset.
  for(let i=0;i<8;i++)assert.equal(limit(root+'confirm',60000),undefined);
  assert.equal(limit(root+'confirm',60000),60);
  assert.equal(limit(root+'enrollment/redeem',60000),undefined);
});

test('route aliases cannot bypass the tighter limit and unknown paths share the aggregate bucket',()=>{
  const limit=createPrivateLimiter();
  const path='/v1/private/pairing/enrollment/redeem';
  for(let i=0;i<8;i++)assert.equal(limit(i%2?path:path.toUpperCase()+'/',100),undefined);
  assert.equal(limit(path+'/',100),60);
  for(let i=0;i<22;i++)assert.equal(limit('/v1/private/pairing/unknown-'+i,100),undefined);
  assert.equal(limit('/v1/private/pairing/cancel',100),60);
  assert.equal(limit('/healthz',100),undefined);
});

test('proof rehearsal routes each have an eight-request budget',()=>{
  const root='/v1/private/pairing/';
  for(const route of ['proof-enrollment/issue','proof-enrollment/challenge','proof-enrollment/redeem','proof-action/challenge','proof-action/begin','proof-action/cancel-challenge','proof-action/cancel','proof-action/revoke-challenge','proof-action/revoke']){
    const limit=createPrivateLimiter();
    for(let i=0;i<8;i++)assert.equal(limit(root+route,0),undefined);
    assert.equal(limit((root+route).toUpperCase()+'/',0),60);
    assert.equal(limit(root+route,60000),undefined);
    assert.equal(limit('/v1/private/pairing/enrollment/revoke',60000),undefined);
  }
});
