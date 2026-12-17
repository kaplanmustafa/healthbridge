const {test}=require('node:test');
const assert=require('node:assert/strict');
const {privateMcpConfig}=require('../dist/private-summary-mcp');
test('private MCP is disabled by default and cannot start in preview or without pinned identity',()=>{
  const old={...process.env};
  try{
    delete process.env.HEALTHBRIDGE_PRIVATE_MCP_ENABLED;
    assert.equal(privateMcpConfig(),undefined);
    process.env.HEALTHBRIDGE_PRIVATE_MCP_ENABLED='true';
    process.env.HEALTHBRIDGE_PREVIEW_ONLY='true';
    assert.throws(privateMcpConfig,/non-preview/);
    delete process.env.RENDER;
    process.env.HEALTHBRIDGE_PREVIEW_ONLY='false';
    delete process.env.HEALTHBRIDGE_PRIVATE_PAIRING_ENABLED;
    assert.throws(privateMcpConfig,/requires private pairing/);
    Object.assign(process.env,{HEALTHBRIDGE_PRIVATE_PAIRING_ENABLED:'true',HEALTHBRIDGE_PRIVATE_ISSUER:'https://issuer.example/auth',HEALTHBRIDGE_PRIVATE_RESOURCE:'https://mcp.example/mcp/private',HEALTHBRIDGE_PRIVATE_CLIENT_ID:'test-client'});
    assert.deepEqual(privateMcpConfig(),{issuer:'https://issuer.example/auth',resource:'https://mcp.example/mcp/private',clientId:'test-client'});
    process.env.HEALTHBRIDGE_PRIVATE_MCP_ENABLED='false';
    assert.equal(privateMcpConfig(),undefined);
    process.env.HEALTHBRIDGE_PRIVATE_MCP_ENABLED='true';
    process.env.HEALTHBRIDGE_PREVIEW_ONLY='true';
    assert.throws(privateMcpConfig,/non-preview/);
    process.env.HEALTHBRIDGE_PREVIEW_ONLY='false';
    process.env.HEALTHBRIDGE_PRIVATE_PAIRING_ENABLED='false';
    assert.throws(privateMcpConfig,/requires private pairing/);
    process.env.HEALTHBRIDGE_PRIVATE_PAIRING_ENABLED='true';
    process.env.HEALTHBRIDGE_PRIVATE_MCP_ENABLED='invalid';
    assert.throws(privateMcpConfig);
  }finally{process.env=old;}
});
