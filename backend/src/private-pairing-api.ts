import { Body, Controller, Headers, Post, Get, NotFoundException, ForbiddenException, BadRequestException, UnsupportedMediaTypeException } from '@nestjs/common';
import { Database } from './db';
import { McpReadConsent, type ConsentRequest } from './mcp-read-consent';
import { PrivateDeviceEnrollment } from './private-device-enrollment';
import { privatePairingConfig, privateIdentityVerifier } from './private-pairing-auth';
function exactBody(body:unknown,keys:string[]){
  if(!body||typeof body!=='object'||Array.isArray(body)||Object.keys(body).length!==keys.length||keys.some(k=>!Object.hasOwn(body,k)))throw new BadRequestException('Invalid pairing request');
  return body as Record<string,unknown>;
}
@Controller('v1/private/pairing')
export class PrivatePairingApi{
  private readonly cfg=privatePairingConfig();
  private readonly verify=this.cfg?privateIdentityVerifier(this.cfg):undefined;
  private readonly consent:McpReadConsent;
  private readonly enrollment:PrivateDeviceEnrollment;
  constructor(private readonly db:Database){this.consent=new McpReadConsent(db);this.enrollment=new PrivateDeviceEnrollment(db);}
  private check(origin:unknown,contentType:unknown){
    if(!this.cfg||!this.verify)throw new NotFoundException();
    // Native/server clients only until a reviewed browser session/CSRF flow exists.
    if(origin!==undefined)throw new ForbiddenException();
    if(typeof contentType!=='string'||!/^application\/json(?:\s*;\s*charset=utf-8)?$/i.test(contentType))throw new UnsupportedMediaTypeException();
  }
  @Post('enrollment/status')
  enrollmentStatus(@Headers('authorization') auth:unknown,@Headers('origin') origin:unknown,@Headers('content-type') ct:unknown,@Body() body:unknown){
    this.check(origin,ct);exactBody(body,[]);return this.enrollment.status(auth);
  }
  @Post('consent/status')
  consentStatus(@Headers('authorization') auth:unknown,@Headers('origin') origin:unknown,@Headers('content-type') ct:unknown,@Body() body:unknown){
    this.check(origin,ct);exactBody(body,[]);return this.consent.status(auth);
  }
  @Post('enrollment/issue')
  issueEnrollment(@Headers('authorization') auth:unknown,@Headers('origin') origin:unknown,@Headers('content-type') ct:unknown,@Body() body:unknown){
    this.check(origin,ct);exactBody(body,[]);return this.enrollment.issue(auth);
  }
  @Post('enrollment/redeem')
  redeemEnrollment(@Headers('authorization') auth:unknown,@Headers('origin') origin:unknown,@Headers('content-type') ct:unknown,@Body() body:unknown){
    this.check(origin,ct);if(auth!==undefined)throw new BadRequestException('Unexpected authorization');
    const b=exactBody(body,['code']);return this.enrollment.redeem(b.code);
  }
  @Post('enrollment/revoke')
  revokeEnrollment(@Headers('authorization') auth:unknown,@Headers('origin') origin:unknown,@Headers('content-type') ct:unknown,@Body() body:unknown){
    this.check(origin,ct);exactBody(body,[]);return this.enrollment.revoke(auth);
  }
  @Post('begin')
  begin(@Headers('authorization') auth:unknown,@Headers('origin') origin:unknown,@Headers('content-type') ct:unknown,@Body() body:unknown){
    this.check(origin,ct);exactBody(body,[]);return this.consent.beginPairing(auth);
  }
  @Post('claim')
  async claim(@Headers('authorization') auth:unknown,@Headers('origin') origin:unknown,@Headers('content-type') ct:unknown,@Body() body:unknown){
    this.check(origin,ct);const b=exactBody(body,['code']);const id=await this.verify!(auth);return this.consent.claimPairing(id,b.code);
  }
  @Post('confirm')
  confirm(@Headers('authorization') auth:unknown,@Headers('origin') origin:unknown,@Headers('content-type') ct:unknown,@Body() body:unknown){
    this.check(origin,ct);const b=exactBody(body,['id','proof','consent']);
    const consent=exactBody(b.consent,['confirm','version','metrics','from','to','expiresAt']) as unknown as ConsentRequest;
    return this.consent.confirmPairing(auth,b.id,b.proof,consent);
  }
  @Post('cancel')
  cancel(@Headers('authorization') auth:unknown,@Headers('origin') origin:unknown,@Headers('content-type') ct:unknown,@Body() body:unknown){
    this.check(origin,ct);exactBody(body,[]);return this.consent.cancelPairing(auth);
  }
  @Post('revoke')
  revoke(@Headers('authorization') auth:unknown,@Headers('origin') origin:unknown,@Headers('content-type') ct:unknown,@Body() body:unknown){
    this.check(origin,ct);exactBody(body,[]);return this.consent.revokeAll(auth);
  }
}
