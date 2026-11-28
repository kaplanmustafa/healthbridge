import { All, Controller, Req, Res } from '@nestjs/common';
// The runtime SDK validates Zod schemas. Keep its deeply recursive conditional types
// out of this small CommonJS NestJS compilation unit (otherwise tsc exhausts heap).
const { McpServer } = require('@modelcontextprotocol/sdk/server/mcp.js');
const { StreamableHTTPServerTransport } = require('@modelcontextprotocol/sdk/server/streamableHttp.js');
import type { Request, Response } from 'express';
import { readFileSync } from 'node:fs';
import { resolve } from 'node:path';
const { z } = require('zod');
import { previewMode } from './preview';
import { parseExport } from './schema';

const fixture = parseExport(JSON.parse(readFileSync(resolve(__dirname, '../../docs/example-export-v2.json'), 'utf8')));
const sampleMetrics = ['steps', 'bodyFat', 'sleep'] as const;
if (fixture.records.length !== 3 || sampleMetrics.some(metric =>
  fixture.records.filter(r => r.metric === metric && r.sourceBundleIdentifier === 'example.synthetic' &&
    r.sourceName === 'Synthetic Example').length !== 1)) {
  throw new Error('Unexpected synthetic MCP fixture');
}
const readOnly = { readOnlyHint: true, destructiveHint: false, openWorldHint: false, idempotentHint: true } as const;
const disclaimer = 'Synthetic demonstration data only. Not the user’s Apple Health readings. Do not present as personal health data or medical advice.';
const sampleRecordSchema = z.object({
  id: z.string(), metric: z.enum(sampleMetrics), startDate: z.string(), endDate: z.string(),
  value: z.number().optional(), unit: z.string().optional(), category: z.string().optional(),
  sourceName: z.literal('Synthetic Example'),
});
const envelope = { synthetic: z.literal(true), disclaimer: z.string() };
function result<T extends Record<string, unknown>>(data: T) {
  return { content: [{ type: 'text' as const, text: JSON.stringify(data) }], structuredContent: data };
}

/** No database, user credentials, HealthKit input, free-text query or mutation is reachable. */
export interface PreviewOAuthGate { verified: boolean; challenge: string }
export function createPreviewMcpServer(gate?: PreviewOAuthGate) {
  const server = new McpServer({name:gate?'healthbridge-authenticated-synthetic-preview':'healthbridge-synthetic-preview',version:'1.0.0'}, {
    instructions: disclaimer + ' Use only for testing the HealthBridge plugin connection.'
  });
  // Anonymous discovery exposes descriptors only. All OAuth tool handlers check the verified gate.
  const register=(name:string,config:Record<string,unknown>,callback:(args:any)=>Promise<unknown>)=>server.registerTool(
    gate?name.replace('healthbridge_','healthbridge_auth_'):name,
    {...config,...(gate?{_meta:{securitySchemes:[{type:'oauth2',scopes:['openid']}]}}:{})},
    async(args:unknown)=>{
      if(gate&&!gate.verified)return {isError:true,content:[{type:'text',text:'Authentication required for synthetic preview.'}],_meta:{'mcp/www_authenticate':[gate.challenge]}};
      return callback(args);
    }
  );
  register('healthbridge_preview_status', {
    title:'HealthBridge test connection',
    description:gate?'Check the OAuth-authenticated synthetic preview connection. Does not read personal data or verify personal sync.':'Check whether the synthetic-only HealthBridge MCP endpoint is responding. Does not authenticate an account or verify personal data sync.',
    inputSchema: z.object({}).strict(),
    outputSchema: z.object({...envelope, mode:z.literal('synthetic-preview'), status:z.literal('ok')}),
    annotations:readOnly,
  }, async()=>result({synthetic:true as const,disclaimer,mode:'synthetic-preview' as const,status:'ok' as const}));
  register('healthbridge_list_sample_metrics', {
    title:'List synthetic sample metrics',
    description:'List available measurement types in the fictional demonstration dataset; does not list the user’s available measurements.',
    inputSchema:z.object({}).strict(),
    outputSchema:z.object({...envelope,metrics:z.array(z.enum(sampleMetrics)),rangeStart:z.string(),rangeEndExclusive:z.string()}),
    annotations:readOnly,
  },async()=>result({synthetic:true as const,disclaimer,metrics:[...sampleMetrics],rangeStart:fixture.rangeStart,rangeEndExclusive:fixture.rangeEndExclusive}));
  register('healthbridge_get_sample_records', {
    title:'Read synthetic sample records',
    description:'Retrieve fictional demo records for steps, bodyFat or sleep. Use only when demonstrating the plugin, never to answer questions about the user’s health.',
    inputSchema:z.object({metric:z.enum(sampleMetrics)}).strict(),
    outputSchema:z.object({...envelope,metric:z.enum(sampleMetrics),records:z.array(sampleRecordSchema)}),
    annotations:readOnly,
  },async({metric}:{metric:typeof sampleMetrics[number]})=>{
    // Explicit field allowlist. Never let a future fixture change expose extra fields.
    const records=fixture.records.filter(r=>r.metric===metric).map(r=>({
      id:r.id,metric,startDate:r.startDate,endDate:r.endDate,value:r.value,unit:r.unit,
      category:r.category,sourceName:'Synthetic Example' as const
    }));
    return result({synthetic:true as const,disclaimer,metric,records});
  });
  return server;
}

export function allowedMcpOrigin(origin: string | undefined): boolean {
  // Non-browser clients send no Origin. Deny arbitrary webpage origins and null.
  return origin === undefined || origin === 'https://chatgpt.com' || origin === 'https://chat.openai.com';
}

@Controller('mcp')
export class PreviewMcpController {
  @All()
  async handle(@Req() req: Request, @Res() res: Response) {
    if (!previewMode()) { res.status(404).json({message:'Not found'}); return; }
    if (!allowedMcpOrigin(req.get('origin'))) { res.status(403).json({message:'Forbidden origin'}); return; }
    // Stateless request/response: no persistent MCP sessions or SSE event history.
    if(req.method !== 'POST') { res.setHeader('Allow','POST'); res.status(405).json({message:'Method not allowed'}); return; }
    if(!req.is('application/json') || req.body === undefined) { res.status(415).json({message:'Expected JSON'}); return; }
    const server=createPreviewMcpServer();
    const transport=new StreamableHTTPServerTransport({sessionIdGenerator:undefined,enableJsonResponse:true});
    try {
      await server.connect(transport);
      await transport.handleRequest(req,res,req.body);
    } catch {
      if(!res.headersSent) res.status(500).json({message:'MCP request failed'});
    } finally {
      await server.close().catch(()=>undefined);
    }
  }
}
