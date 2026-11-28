import 'reflect-metadata';
import { Module, Catch, ExceptionFilter, ArgumentsHost, HttpException } from '@nestjs/common';
import { NestFactory } from '@nestjs/core';
import { NestExpressApplication } from '@nestjs/platform-express';
import type { Request, Response, NextFunction } from 'express';
import { Database } from './db';
import { Api } from './api';

@Module({controllers:[Api],providers:[Database]})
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
  const app=await NestFactory.create<NestExpressApplication>(AppModule,{logger:false,abortOnError:false});
  app.disable('x-powered-by');
  app.use((_req:Request,res:Response,next:NextFunction)=>{
    res.setHeader('Cache-Control','no-store');
    res.setHeader('X-Content-Type-Options','nosniff');
    next();
  });
  app.useBodyParser('json',{limit:'25mb',inflate:false});
  app.useGlobalFilters(new SafeErrors());
  await app.init();
  const server=app.getHttpServer();
  server.requestTimeout=60000;
  server.headersTimeout=15000;
  return app;
}
async function main() {
  const app=await createApp();
  app.enableShutdownHooks();
  await app.listen(Number(process.env.PORT??3000),process.env.HOST??'127.0.0.1');
  console.log('HealthBridge API listening');
}
if(require.main===module) main().catch(()=>{console.error('API startup failed');process.exit(1);});
