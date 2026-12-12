import type { NestExpressApplication } from '@nestjs/platform-express';
import type { Request, Response, NextFunction } from 'express';
import { readFileSync } from 'node:fs';
import { resolve } from 'node:path';
import { previewMode } from './preview';
import { allowedMcpOrigin, createPreviewMcpServer } from './mcp-preview';
// Runtime imports avoid recursively expanding the SDK's conditional types in tsc.
const { createMcpAuth } = require('@neon/oauth/mcp');
const { expressMcp } = require('@neon/oauth/mcp/express');
const { createVerifier, AuthServerUnavailableError } = require('@neon/oauth/verify');
const { StreamableHTTPServerTransport } = require('@modelcontextprotocol/sdk/server/streamableHttp.js');
const PATH = '/mcp/auth-preview';
const SIGN_IN = '/auth-preview/sign-in';
const CONSENT = '/auth-preview/consent';
const UI_SCRIPT = '/auth-preview/client.js';

export interface AuthPreviewConfig { issuer: string; resource: string }
function url(value: string | undefined): URL {
  if (!value) throw new Error('OAuth preview configuration missing');
  const u = new URL(value);
  const loopback = u.hostname === '127.0.0.1' && u.protocol === 'http:' && process.env.NODE_ENV === 'test';
  if ((!loopback && u.protocol !== 'https:') || u.username || u.password || u.hash || u.search) throw new Error('Invalid OAuth preview URL');
  return u;
}
export function authPreviewConfig(): AuthPreviewConfig | undefined {
  const flag = process.env.HEALTHBRIDGE_AUTH_PREVIEW_ENABLED;
  if (flag === undefined || flag === 'false') return undefined;
  if (flag !== 'true' || !previewMode()) throw new Error('OAuth preview requires synthetic mode');
  const issuer = url(process.env.HEALTHBRIDGE_AUTH_PREVIEW_ISSUER);
  const resource = url(process.env.HEALTHBRIDGE_AUTH_PREVIEW_RESOURCE);
  if (resource.pathname !== PATH || issuer.origin === resource.origin || issuer.pathname.endsWith('/')) throw new Error('Invalid OAuth preview issuer or resource');
  if (process.env.RENDER === 'true' && process.env.RENDER_EXTERNAL_URL !== resource.origin) throw new Error('OAuth preview resource does not match the Render service');
  return {issuer:issuer.href,resource:resource.href};
}

function page(res: Response, cfg: AuthPreviewConfig, consent: boolean) {
  const issuerOrigin = new URL(cfg.issuer).origin;
  res.setHeader('Content-Security-Policy', `default-src 'none'; script-src 'self'; style-src 'unsafe-inline'; connect-src ${issuerOrigin}; frame-src ${issuerOrigin}; frame-ancestors 'none'; base-uri 'none'; form-action 'self'`);
  res.setHeader('Referrer-Policy','no-referrer');
  res.setHeader('X-Frame-Options','DENY');
  // Issuer/resource validated URLs. Encode configuration rather than interpolating user input.
  const config = Buffer.from(JSON.stringify(cfg)).toString('base64');
  res.type('html').send(`<!doctype html><html lang="tr"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><title>HealthBridge • OAuth testi</title><style>:root{color-scheme:light dark;font:16px system-ui;background:#f1f6f7;color:#16333a}body{max-width:440px;margin:8vh auto;padding:20px}main{background:white;border:1px solid #d0e1e4;border-radius:20px;padding:25px}h1{font-size:26px;margin-top:0}label{display:block;margin-top:14px}input,button{box-sizing:border-box;width:100%;font:inherit;padding:12px;border-radius:10px;border:1px solid #8aafb6;margin-top:7px}button{background:#155c69;color:white;font-weight:600;cursor:pointer}button:disabled{opacity:.55;cursor:not-allowed}.secondary{background:#fff;color:#155c69}p{line-height:1.5}.note{background:#eaf5f3;padding:12px;border-radius:12px}dl{overflow-wrap:anywhere}dd{margin:0 0 12px;color:#31535a}[hidden]{display:none!important}@media(prefers-color-scheme:dark){:root{background:#102327;color:#e0f3f4}main{background:#1a3035;color:#e0f3f4}.note{background:#28484e}dd{color:#d4eee9}}</style></head><body><main data-config="${config}" data-page="${consent?'consent':'sign-in'}"><p>HEALTHBRIDGE / ÖZEL ÖNİZLEME</p><h1>${consent?'Bağlantıyı onayla':'Güvenli oturum aç'}</h1><p class="note">Sadece sentetik test kayıtları. Gerçek Apple Sağlık verilerine erişilmez. İzin vermek zorunda değilsin.</p>${consent?'<dl id="request" hidden><dt>İstemci</dt><dd id="client"></dd><dt>Dönüş adresi</dt><dd id="redirect"></dd><dt>İstenen kapsam</dt><dd id="scope"></dd><dt>Kaynak</dt><dd id="resource"></dd></dl><button id="allow" disabled>İzin ver</button><button id="deny" class="secondary" disabled>Reddet</button>':'<form id="login"><label for="email">E-posta</label><input id="email" type="email" autocomplete="username" maxlength="254" required><label for="password">Parola</label><input id="password" type="password" autocomplete="current-password" minlength="8" maxlength="128" required><button id="submit" type="submit" disabled>Oturum aç</button><button id="signup" type="button" class="secondary" disabled>Test hesabı oluştur</button><button id="have-code" type="button" class="secondary" disabled>Doğrulama kodum var</button></form><form id="verify" hidden><label for="otp">E-posta doğrulama kodu</label><input id="otp" autocomplete="one-time-code" inputmode="numeric" pattern="[0-9]{6}" maxlength="6" required><button id="verify-submit" type="submit">Kodu doğrula</button><button id="resend" type="button" class="secondary">Yeni kod gönder</button><button id="back" type="button" class="secondary">Girişe dön</button></form><button id="signout" type="button" class="secondary" hidden>Oturumu kapat</button><p>Test hesabı, yalnızca sentetik HealthBridge bağlantısını doğrulamak içindir.</p>'}<p id="status" role="status" aria-live="polite">Bağlantı kontrol ediliyor…</p></main><script src="${UI_SCRIPT}" defer></script></body></html>`);
}


// Only pass AuthResult from the cryptographic verifier or its official middleware.
interface VerifiedPreviewAuth {
  sub?: unknown;
  scopes?: unknown;
  claims?: {sub?:unknown;iss?:unknown;aud?:unknown;exp?:unknown};
}
export function previewAuthChecks(verified:VerifiedPreviewAuth|undefined,cfg:AuthPreviewConfig){
  const claims=verified?.claims;
  const audience=typeof claims?.aud==='string'?[claims.aud]:claims?.aud;
  // Better Auth adds the issuer's UserInfo endpoint when openid is requested.
  // Accept only the MCP resource plus that exact optional endpoint, never other audiences.
  const userinfo=cfg.issuer+'/oauth2/userinfo';
  return {
    subject:typeof claims?.sub==='string' && claims.sub.length>0 && verified?.sub===claims.sub,
    issuer:claims?.iss===cfg.issuer,
    scope:Array.isArray(verified?.scopes) && verified.scopes.includes('openid'),
    expiry:typeof claims?.exp==='number' && Number.isFinite(claims.exp) && claims.exp>Date.now()/1000,
    audience:Array.isArray(audience) && audience.includes(cfg.resource) && (audience.length===1 || (audience.length===2 && audience.includes(userinfo))),
  };
}

/** Opt-in, synthetic-only OAuth harness. No HealthKit, database, token-management, or real-data access. */
export function installAuthPreview(app: NestExpressApplication, cfg = authPreviewConfig()) {
  if (!cfg) return;
  const auth = createMcpAuth({baseUrl:cfg.issuer, resource:cfg.resource, scopesSupported:['openid']});
  const guard = expressMcp(auth,{path:PATH,requiredScopes:['openid']});
  const verifier = createVerifier({baseUrl:cfg.issuer, resource:cfg.resource});
  const challenge=`Bearer resource_metadata="${auth.resourceMetadataUrl}", error="invalid_token", error_description="Sign in to the synthetic preview"`;
  // Synthetic-only diagnostics: fixed labels and booleans, never tokens, claims, headers, query strings, IPs or payloads.
  app.use((req: Request,res: Response,next: NextFunction) => {
    if(req.path !== PATH){next();return;}
    const started=Date.now();
    const method=['GET','POST','DELETE','OPTIONS','HEAD'].includes(req.method)?req.method:'other';
    const rpcCandidate=req.body?.method;
    const rpc=typeof rpcCandidate==='string' && ['initialize','notifications/initialized','tools/list','tools/call','ping','resources/list','prompts/list'].includes(rpcCandidate)?rpcCandidate:'other';
    res.locals.hbAuthStage='before_guard';
    const hasAuthorization=req.get('authorization')!==undefined;
    res.once('finish',()=>{
      const allowedStages=['before_guard','guard_passed','verified','post_guard_rejected','anonymous','origin_rejected'];
      const stage=allowedStages.includes(res.locals.hbAuthStage)?res.locals.hbAuthStage:'other';
      console.info(JSON.stringify({event:'hb_oauth_preview_request',method,rpc,hasAuthorization,stage,status:res.statusCode,durationMs:Date.now()-started,checks:res.locals.hbAuthChecks??null,jsonRequest:!!req.is('application/json'),hasBody:req.body!==undefined}));
    });
    next();
  });
  // Anonymous POSTs may discover tool descriptors or get an OAuth challenge; no tool data is returned.
  app.use((req: Request,res: Response,next: NextFunction) => {
    if (req.path === PATH && !allowedMcpOrigin(req.get('origin'))) {res.locals.hbAuthStage='origin_rejected';res.status(403).json({message:'Forbidden origin'});return;}
    if(req.path===PATH && req.method==='POST' && req.get('authorization')===undefined){next();return;}
    guard(req,res,(err?:unknown)=>{if(!err && req.path===PATH)res.locals.hbAuthStage='guard_passed';next(err);});
  });
  app.use(async (req: Request,res: Response,next: NextFunction) => {
    if (![PATH,SIGN_IN,CONSENT,UI_SCRIPT].includes(req.path)) {next();return;}
    if (req.path !== PATH) {
      if(req.method!=='GET'){res.status(405).setHeader('Allow','GET').end();return;}
      if (req.path===UI_SCRIPT){res.type('application/javascript').send(readFileSync(resolve(__dirname,'auth-ui.js')));return;}
      page(res,cfg,req.path===CONSENT);return;
    }
    const authorization=req.get('authorization');
    let verified=(req as Request & {authResult?:VerifiedPreviewAuth}).authResult;
    // Some adapter paths may proceed without attaching AuthResult. Never trust an
    // unverified JWT: recover only by independently verifying it against the same issuer/resource.
    if(authorization!==undefined && !verified?.claims){
      const bearer=/^Bearer ([^\s,]+)$/i.exec(authorization);
      if(bearer){
        try{
          const outcome=await verifier.verifyAccessToken(bearer[1],cfg.resource);
          if(outcome.ok)verified=outcome.auth;
        }catch(error){
          if(error instanceof AuthServerUnavailableError){res.status(503).setHeader('Retry-After','5').json({message:'Authentication temporarily unavailable'});return;}
          res.status(500).json({message:'Authentication failed'});return;
        }
      }
    }
    const checks=previewAuthChecks(verified,cfg);
    res.locals.hbAuthChecks=checks;
    const valid=authorization!==undefined && Object.values(checks).every(Boolean);
    res.locals.hbAuthStage=valid?'verified':req.get('authorization')!==undefined?'post_guard_rejected':'anonymous';
    if(req.get('authorization')!==undefined && !valid){res.setHeader('WWW-Authenticate',challenge);res.status(401).json({message:'Authentication required'});return;}
    if(req.method!=='POST'){res.status(405).setHeader('Allow','POST').json({message:'Method not allowed'});return;}
    if(!req.is('application/json') || req.body===undefined){res.status(415).json({message:'Expected JSON'});return;}
    const server=createPreviewMcpServer({verified:valid,challenge});
    const transport=new StreamableHTTPServerTransport({sessionIdGenerator:undefined,enableJsonResponse:true});
    try{await server.connect(transport);await transport.handleRequest(req,res,req.body);}
    catch{if(!res.headersSent)res.status(500).json({message:'MCP request failed'});}
    finally{await server.close().catch(()=>undefined);}
  });
}
