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
