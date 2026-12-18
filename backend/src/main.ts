import 'reflect-metadata';
import { Module, Catch, ExceptionFilter, ArgumentsHost, HttpException } from '@nestjs/common';
import { NestFactory } from '@nestjs/core';
import { NestExpressApplication } from '@nestjs/platform-express';
import type { Request, Response, NextFunction } from 'express';
import { Database } from './db';
import { Api } from './api';
import { previewMode } from './preview';
import { PreviewMcpController } from './mcp-preview';
import { installAuthPreview } from './mcp-auth-preview';
import { PrivatePairingApi } from './private-pairing-api';
import { PrivateSummaryMcpController } from './private-summary-mcp';
import { createPrivateLimiter } from './private-rate-limit';
import { listenConfig } from './listen-config';

@Module({controllers:[Api,PreviewMcpController,PrivatePairingApi,PrivateSummaryMcpController],providers:[Database]})
class AppModule {}
@Catch()
class SafeErrors implements ExceptionFilter {
  catch(exception: unknown, host: ArgumentsHost) {
    const res=host.switchToHttp().getResponse<Response>();
    const status=exception instanceof HttpException?exception.getStatus():500;
    if(status>=500) console.error('API internal error');
    const messages: Record<number,string>={400:'Invalid request',401:'Unauthorized',403:'Forbidden',404:'Not found',409:'Record conflict',413:'Payload too large',415:'Unsupported media type',429:'Too many requests',500:'Internal server error'};
    res.status(status).json({statusCode:status,message:messages[status]??'Request failed'});
  }
}
export async function createApp() {
  const preview=previewMode();
  const app=await NestFactory.create<NestExpressApplication>(AppModule,{logger:false,abortOnError:false});
  app.disable('x-powered-by');
  let windowStart=Date.now(), requests=0;
  // Aggregate per-process defense only; distributed edge limits remain a release gate.
  const privateLimiter=createPrivateLimiter();

  app.use((req:Request,res:Response,next:NextFunction)=>{
    res.setHeader('Cache-Control','no-store');
    res.setHeader('X-Content-Type-Options','nosniff');
    // Single-instance preview traffic cap; production needs a distributed edge limiter.
    if(preview && !(req.method==='GET' && ['/healthz','/livez'].includes(req.path))){
      const now=Date.now();
      if(now-windowStart>=60000){windowStart=now;requests=0;}
      if(++requests>120){res.setHeader('Retry-After','60');res.status(429).json({statusCode:429,message:'Too many requests'});return;}
    }
    const retryAfter=preview?undefined:privateLimiter(req.path);
    if(retryAfter!==undefined){
      res.setHeader('Retry-After',String(retryAfter));
      res.status(429).json({statusCode:429,message:'Too many requests'});
      return;
    }
    next();
  });
  app.useBodyParser('json',{limit:preview?'32kb':'25mb',inflate:false});
  installAuthPreview(app);
  app.useGlobalFilters(new SafeErrors());
  try { await app.init(); } catch(e) { await app.close().catch(async()=>{await app.get(Database).pool.end().catch(()=>undefined);}); throw e; }
  const server=app.getHttpServer();
  server.requestTimeout=60000;
  server.headersTimeout=15000;
  return app;
}
async function main() {
  let stage: 'listen_config' | 'app_init' | 'http_listen' = 'listen_config';
  try {
    const {host,port}=listenConfig();
    stage='app_init';
    const app=await createApp();
    app.enableShutdownHooks();
    stage='http_listen';
    await app.listen(port,host);
    const bound=app.getHttpServer().address();
    const address=bound && typeof bound==='object'?bound:undefined;
    // Log only the actual numeric port and fixed interface category, never env values.
    const binding=address?.address==='0.0.0.0'?'all_ipv4':address?.address==='127.0.0.1'?'loopback':'other';
    console.log(`HealthBridge API listening port=${address?.port??port} binding=${binding}`);
  } catch {
    console.error(`API startup failed stage=${stage}`);
    process.exit(1);
  }
}
if(require.main===module) void main();
