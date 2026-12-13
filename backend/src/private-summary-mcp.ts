import { All, Controller, Get, Req, Res, HttpException } from '@nestjs/common';
import type { Request, Response } from 'express';
import { Database } from './db';
import { previewMode } from './preview';
import { allowedMcpOrigin } from './mcp-preview';
import { privatePairingConfig, privateIdentityVerifier, type PrivatePairingConfig } from './private-pairing-auth';
import type { VerifiedIdentity } from './mcp-read-consent';
import { PrivateHealthSummary } from './private-health-summary';
const { McpServer }=require('@modelcontextprotocol/sdk/server/mcp.js');
const { StreamableHTTPServerTransport }=require('@modelcontextprotocol/sdk/server/streamableHttp.js');
const { z }=require('zod');
const metric=z.enum(['steps','weight','sleep']);
const stamp=z.string().max(24).regex(/^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(\.\d{1,3})?Z$/);
const path='/.well-known/oauth-protected-resource/mcp/private';
export function privateMcpConfig():PrivatePairingConfig|undefined {
  const flag=process.env.HEALTHBRIDGE_PRIVATE_MCP_ENABLED;
  if(flag===undefined||flag==='false')return undefined;
  if(flag!=='true'||previewMode())throw new Error('Private MCP requires non-preview deployment');
  const cfg=privatePairingConfig();
  if(!cfg)throw new Error('Private MCP requires private pairing configuration');
  return cfg;
}
type Reader=Pick<PrivateHealthSummary,'read'>;
type Gate={identity:VerifiedIdentity|undefined;challenge:string};
export function createPrivateSummaryMcpServer(reader:Reader,gate:Gate){
  const server=new McpServer({name:'healthbridge-private-summary',version:'1.0.0'},{
    instructions:'Read only explicitly authorized health summaries for the signed-in user. No raw records. Do not infer missing values or claim Apple Health equivalence.'
  });
  server.registerTool('healthbridge_get_health_summary',{
    title:'Read authorized health summary',
    description:'Read the signed-in owner’s explicitly authorized steps, weight or sleep summaries over a fixed UTC date range. Use only for the user’s requested health/fitness purpose. Missing, invalid or ambiguous values are null. Completeness and sync freshness are not established.',
    inputSchema:z.object({metrics:z.array(metric).min(1).max(3),from:stamp,to:stamp}).strict(),
    outputSchema:z.object({from:stamp,to:stamp,summaries:z.array(z.object({metric,value:z.number().nullable(),unit:z.enum(['count','kg','min']),status:z.enum(['recorded','missing','ambiguous','invalid']),method:z.string()}).strict()),semantics:z.string()}).strict(),
    annotations:{readOnlyHint:true,destructiveHint:false,openWorldHint:false,idempotentHint:true},
    _meta:{securitySchemes:[{type:'oauth2',scopes:['openid']}]}
  },async(args:{metrics:string[];from:string;to:string})=>{
    if(!gate.identity)return {isError:true,content:[{type:'text',text:'Authentication required.'}],_meta:{'mcp/www_authenticate':[gate.challenge]}};
    try {
      // Reader checks current consent and owner inside the database transaction.
      const data=await reader.read(gate.identity,args.metrics,args.from,args.to);
      return {content:[{type:'text',text:JSON.stringify(data)}],structuredContent:data};
    }catch(e){
      const status=e instanceof HttpException?e.getStatus():500;
      return {isError:true,content:[{type:'text',text:status===403?'No active consent for the requested metrics and range.':status===400?'Invalid metric selection or date range.':status===422?'Summary unavailable; try a smaller authorized range.':'Summary unavailable.'}]};
    }
  });
  return server;
}
@Controller()
export class PrivateSummaryMcpController{
  private readonly cfg=privateMcpConfig();
  private readonly verify=this.cfg?privateIdentityVerifier(this.cfg):undefined;
  private readonly reader:PrivateHealthSummary;
  constructor(db:Database){this.reader=new PrivateHealthSummary(db);}
  @Get(path)
  metadata(@Res() res:Response){
    if(!this.cfg){res.status(404).json({message:'Not found'});return;}
    res.json({resource:this.cfg.resource,authorization_servers:[this.cfg.issuer],scopes_supported:['openid'],bearer_methods_supported:['header']});
  }
  @All('/mcp/private')
  async handle(@Req() req:Request,@Res() res:Response){
    if(!this.cfg||!this.verify){res.status(404).json({message:'Not found'});return;}
    if(!allowedMcpOrigin(req.get('origin'))){res.status(403).json({message:'Forbidden origin'});return;}
    const metadata=new URL(path,this.cfg.resource).href;
    const challenge='Bearer resource_metadata="'+metadata+'"';
    const auth=req.get('authorization');
    let identity:VerifiedIdentity|undefined;
    if(auth!==undefined){
      try{identity=await this.verify(auth);}catch(e){
        if(e instanceof HttpException&&e.getStatus()===503){res.status(503).setHeader('Retry-After','5').json({message:'Authentication unavailable'});return;}
        res.status(401).setHeader('WWW-Authenticate',challenge+', error="invalid_token"').json({message:'Authentication required'});return;
      }
    }
    if(req.method!=='POST'){
      if(!identity){res.status(401).setHeader('WWW-Authenticate',challenge).json({message:'Authentication required'});return;}
      res.status(405).setHeader('Allow','POST').json({message:'Method not allowed'});return;
    }
    if(!req.is('application/json')||req.body===undefined){res.status(415).json({message:'Expected JSON'});return;}
    if(Buffer.byteLength(JSON.stringify(req.body))>8192){res.status(413).json({message:'Request too large'});return;}
    const server=createPrivateSummaryMcpServer(this.reader,{identity,challenge});
    const transport=new StreamableHTTPServerTransport({sessionIdGenerator:undefined,enableJsonResponse:true});
    try{await server.connect(transport);await transport.handleRequest(req,res,req.body);}
    catch{if(!res.headersSent)res.status(500).json({message:'MCP request failed'});}
    finally{await server.close().catch(()=>undefined);}
  }
}
