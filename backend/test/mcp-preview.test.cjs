const { test }=require('node:test');
const assert=require('node:assert/strict');
const { createServer }=require('node:http');
const {Client}=require('@modelcontextprotocol/sdk/client/index.js');
const {StreamableHTTPClientTransport}=require('@modelcontextprotocol/sdk/client/streamableHttp.js');
const { createPreviewMcpServer,allowedMcpOrigin }=require('../dist/mcp-preview');
const { StreamableHTTPServerTransport }=require('@modelcontextprotocol/sdk/server/streamableHttp.js');

test('MCP preview denies arbitrary origins',()=>{
  assert.equal(allowedMcpOrigin(undefined),true);
  assert.equal(allowedMcpOrigin('https://chatgpt.com'),true);
  assert.equal(allowedMcpOrigin('https://chatgpt.com.evil.example'),false);
  assert.equal(allowedMcpOrigin('null'),false);
});

test('MCP SDK client initializes and calls only read-only synthetic tools',async()=>{
  // SDK-to-SDK transport without a database, user account or private records.
  const http=createServer(async(req,res)=>{
    if(req.method!=='POST'){res.writeHead(405,{Allow:'POST'}).end();return;}
    const server=createPreviewMcpServer();
    const transport=new StreamableHTTPServerTransport({sessionIdGenerator:undefined,enableJsonResponse:true});
    try {await server.connect(transport);await transport.handleRequest(req,res);}
    finally{await server.close();}
  });
  await new Promise(resolve=>http.listen(0,'127.0.0.1',resolve));
  const client=new Client({name:'healthbridge-test',version:'1.0.0'});
  const transport=new StreamableHTTPClientTransport(new URL('http://127.0.0.1:'+http.address().port+'/mcp'));
  try{
    await client.connect(transport);
    assert.equal(client.getServerVersion().name,'healthbridge-synthetic-preview');
    const {tools}=await client.listTools();
    assert.deepEqual(tools.map(t=>t.name).sort(),['healthbridge_get_sample_records','healthbridge_list_sample_metrics','healthbridge_preview_status']);
    for(const t of tools){assert.equal(t.annotations.readOnlyHint,true);assert.equal(t.annotations.destructiveHint,false);}
    const call=(name,args={})=>client.callTool({name,arguments:args});
    const status=await call('healthbridge_preview_status');
    assert.equal(status.structuredContent.synthetic,true);
    assert.equal(status.structuredContent.mode,'synthetic-preview');
    const list=await call('healthbridge_list_sample_metrics');
    assert.deepEqual(list.structuredContent.metrics,['steps','bodyFat','sleep']);
    for(const metric of list.structuredContent.metrics){
      const response=await call('healthbridge_get_sample_records',{metric});
      assert.equal(response.structuredContent.synthetic,true);
      assert.equal(response.structuredContent.records.length,1);
      assert.equal(response.structuredContent.records[0].metric,metric);
      assert.equal(response.structuredContent.records[0].sourceName,'Synthetic Example');
      assert.ok(!Object.hasOwn(response.structuredContent.records[0],'sourceBundleIdentifier'));
    }
    const invalid=await call('healthbridge_get_sample_records',{metric:'heartRate'});
    assert.equal(invalid.isError,true);
    const additional=await call('healthbridge_get_sample_records',{metric:'steps',owner:'not-allowed'});
    assert.equal(additional.isError,true);
    const mutation=await call('healthbridge_upload_records');
    assert.equal(mutation.isError,true);
  }finally{
    await client.close();
    await new Promise(resolve=>http.close(resolve));
  }
});
