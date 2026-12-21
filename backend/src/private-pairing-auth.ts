import { UnauthorizedException, ServiceUnavailableException } from '@nestjs/common';
import { previewMode } from './preview';
import { previewAuthChecks } from './mcp-auth-preview';
import type { VerifiedIdentity } from './mcp-read-consent';
import { listenConfig } from './listen-config';
const {createVerifier,AuthServerUnavailableError}=require('@neon/oauth/verify');
export interface PrivatePairingConfig {issuer:string;resource:string;clientId:string}
export function privatePairingConfig():PrivatePairingConfig|undefined{
  const flag=process.env.HEALTHBRIDGE_PRIVATE_PAIRING_ENABLED;
  if(flag===undefined||flag==='false')return undefined;
  if(flag!=='true'||previewMode())throw new Error('Private pairing requires non-preview deployment');
  const exactUrl=(s:string|undefined)=>{
    if(!s)throw new Error('Private pairing configuration missing');
    const u=new URL(s);
    if(u.protocol!=='https:'||u.username||u.password||u.search||u.hash||u.href!==s)throw new Error('Invalid private OAuth URL');
    if(u.hostname==='healthbridge-neon-preview.onrender.com'||u.hostname==='ep-super-math-bgo408yd.neonauth.c-9.eu-central-1.aws.neon.tech')throw new Error('Preview identity or resource prohibited');
    return u;
  };
  const issuer=exactUrl(process.env.HEALTHBRIDGE_PRIVATE_ISSUER),resource=exactUrl(process.env.HEALTHBRIDGE_PRIVATE_RESOURCE);
  const clientId=process.env.HEALTHBRIDGE_PRIVATE_CLIENT_ID;
  if(issuer.origin===resource.origin||issuer.pathname.endsWith('/')||resource.pathname!=='/mcp/private'||!clientId||clientId.length>2048||clientId.trim()!==clientId)throw new Error('Invalid private OAuth configuration');
  return {issuer:issuer.href,resource:resource.href,clientId};
}
// The only HTTP wiring for proof enrollment is a deliberately local synthetic
// rehearsal. A future private deployment needs a distinct reviewed adapter.
export function privateProofRehearsalEnabled(cfg:PrivatePairingConfig|undefined,env:NodeJS.ProcessEnv=process.env):boolean{
  const flag=env.HEALTHBRIDGE_PRIVATE_PROOF_REHEARSAL_ENABLED;
  if(flag===undefined||flag==='false')return false;
  const fail=():never=>{throw new Error('Device proof rehearsal requires isolated local test configuration');};
  if(flag!=='true'||env.NODE_ENV!=='test'||env.HEALTHBRIDGE_PRIVATE_PAIRING_ENABLED!=='true'||
     env.HEALTHBRIDGE_PREVIEW_ONLY==='true'||
     env.RENDER==='true'||listenConfig(env).host!=='127.0.0.1'||
     !cfg||cfg.issuer!=='https://issuer.example.test/auth'||cfg.resource!=='https://mcp.example.test/mcp/private'||
     cfg.clientId!=='synthetic-client'||!env.TEST_DATABASE_URL||env.DATABASE_URL!==env.TEST_DATABASE_URL)fail();
  let testUrl:URL;
  try{testUrl=new URL(env.TEST_DATABASE_URL!);}catch{return fail();}
  if(!['postgres:','postgresql:'].includes(testUrl.protocol)||testUrl.hostname!=='127.0.0.1'||
     testUrl.pathname!=='/healthbridge_test'||testUrl.search||testUrl.hash)fail();
  return true;
}
export function verifiedIdentity(auth:unknown,cfg:PrivatePairingConfig):VerifiedIdentity{
  const a=auth as Parameters<typeof previewAuthChecks>[0] & {clientId?:unknown};
  if(!a||!Object.values(previewAuthChecks(a,cfg)).every(Boolean)||a.clientId!==cfg.clientId)throw new UnauthorizedException();
  return {issuer:cfg.issuer,subject:a.sub as string,clientId:cfg.clientId};
}
export function privateIdentityVerifier(cfg:PrivatePairingConfig){
  const verifier=createVerifier({baseUrl:cfg.issuer,resource:cfg.resource});
  return async(header:unknown):Promise<VerifiedIdentity>=>{
    const bearer=typeof header==='string'&&/^Bearer ([^\s,]+)$/i.exec(header);
    if(!bearer||bearer[1].length>16384)throw new UnauthorizedException();
    try{
      const result=await verifier.verifyAccessToken(bearer[1],cfg.resource);
      if(!result.ok)throw new UnauthorizedException();
      return verifiedIdentity(result.auth,cfg);
    }catch(e){
      if(e instanceof AuthServerUnavailableError)throw new ServiceUnavailableException('Authentication temporarily unavailable');
      throw new UnauthorizedException();
    }
  };
}
