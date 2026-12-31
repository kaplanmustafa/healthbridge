import { Body, Controller, Headers, Post, Req, NotFoundException, ForbiddenException, BadRequestException, UnsupportedMediaTypeException } from '@nestjs/common';
import { Database } from './db';
import { McpReadConsent, type ConsentRequest } from './mcp-read-consent';
import { PrivateDeviceEnrollment } from './private-device-enrollment';
import { privatePairingConfig, privateIdentityVerifier, privateProofRehearsalEnabled } from './private-pairing-auth';
import { PrivateDeviceProofEnrollment } from './private-device-proof-enrollment';
import { PrivateDeviceActionAuthorization } from './private-device-action-authorization';
import type { Request } from 'express';
function exactBody(body:unknown,keys:string[]){
  if(!body||typeof body!=='object'||Array.isArray(body)||Object.keys(body).length!==keys.length||keys.some(k=>!Object.hasOwn(body,k)))throw new BadRequestException('Invalid pairing request');
  return body as Record<string,unknown>;
}
@Controller('v1/private/pairing')
export class PrivatePairingApi{
  private readonly cfg=privatePairingConfig();
  private readonly verify=this.cfg?privateIdentityVerifier(this.cfg):undefined;
  private readonly rehearsal=privateProofRehearsalEnabled(this.cfg);
  private readonly consent:McpReadConsent;
  private readonly enrollment:PrivateDeviceEnrollment;
  private readonly proofEnrollment:PrivateDeviceProofEnrollment;
  private readonly deviceActions:PrivateDeviceActionAuthorization;
  constructor(private readonly db:Database){this.consent=new McpReadConsent(db);this.enrollment=new PrivateDeviceEnrollment(db);this.proofEnrollment=new PrivateDeviceProofEnrollment(db);this.deviceActions=new PrivateDeviceActionAuthorization(db);}
  private check(origin:unknown,contentType:unknown){
    if(!this.cfg||!this.verify)throw new NotFoundException();
    // Native/server clients only until a reviewed browser session/CSRF flow exists.
    if(origin!==undefined)throw new ForbiddenException();
    if(typeof contentType!=='string'||!/^application\/json(?:\s*;\s*charset=utf-8)?$/i.test(contentType))throw new UnsupportedMediaTypeException();
  }
  private checkProofRehearsal(req:Request,origin:unknown,ct:unknown){
    if(!this.rehearsal)throw new NotFoundException();
    this.check(origin,ct);
    // Even a test app started outside the normal entry point cannot expose
    // these handlers on non-loopback sockets. Reject proxy forwarding headers.
    if(req.socket.localAddress!=='127.0.0.1'||req.socket.remoteAddress!=='127.0.0.1'||
       req.headers.forwarded!==undefined||req.headers.via!==undefined||
       Object.keys(req.headers).some(h=>h.startsWith('x-forwarded-')))throw new ForbiddenException();
  }
  @Post('proof-enrollment/issue')
  issueProofEnrollment(@Req() req:Request,@Headers('authorization') auth:unknown,@Headers('origin') origin:unknown,@Headers('content-type') ct:unknown,@Body() body:unknown){
    this.checkProofRehearsal(req,origin,ct);exactBody(body,[]);
    return this.enrollment.issueProof(auth);
  }
  @Post('proof-enrollment/challenge')
  challengeProofEnrollment(@Req() req:Request,@Headers('authorization') auth:unknown,@Headers('origin') origin:unknown,@Headers('content-type') ct:unknown,@Body() body:unknown){
    this.checkProofRehearsal(req,origin,ct);
    if(auth!==undefined)throw new BadRequestException('Unexpected authorization');
    const b=exactBody(body,['code','publicKey']);
    return this.proofEnrollment.begin(this.cfg!.resource,b.code,b.publicKey);
  }
  @Post('proof-enrollment/redeem')
  redeemProofEnrollment(@Req() req:Request,@Headers('authorization') auth:unknown,@Headers('origin') origin:unknown,@Headers('content-type') ct:unknown,@Body() body:unknown){
    this.checkProofRehearsal(req,origin,ct);
    if(auth!==undefined)throw new BadRequestException('Unexpected authorization');
    const b=exactBody(body,['code','publicKey','signature']);
    return this.proofEnrollment.redeem(this.cfg!.resource,b.code,b.publicKey,b.signature);
  }
  @Post('proof-action/challenge')
  challengeProofAction(@Req() req:Request,@Headers('authorization') auth:unknown,@Headers('origin') origin:unknown,@Headers('content-type') ct:unknown,@Body() body:unknown){
    this.checkProofRehearsal(req,origin,ct);
    if(auth!==undefined)throw new BadRequestException('Unexpected authorization');
    const b=exactBody(body,['deviceId']);
    return this.deviceActions.challenge(this.cfg!.resource,b.deviceId);
  }
  @Post('proof-action/begin')
  beginProofAction(@Req() req:Request,@Headers('authorization') auth:unknown,@Headers('origin') origin:unknown,@Headers('content-type') ct:unknown,@Body() body:unknown){
    this.checkProofRehearsal(req,origin,ct);
    if(auth!==undefined)throw new BadRequestException('Unexpected authorization');
    const b=exactBody(body,['deviceId','signature']);
    return this.deviceActions.beginPairing(this.cfg!.resource,b.deviceId,b.signature);
  }
  @Post('proof-action/cancel-challenge')
  challengeProofCancel(@Req() req:Request,@Headers('authorization') auth:unknown,@Headers('origin') origin:unknown,@Headers('content-type') ct:unknown,@Body() body:unknown){
    this.checkProofRehearsal(req,origin,ct);
    if(auth!==undefined)throw new BadRequestException('Unexpected authorization');
    const b=exactBody(body,['deviceId']);
    return this.deviceActions.cancelChallenge(this.cfg!.resource,b.deviceId);
  }
  @Post('proof-action/cancel')
  cancelProofAction(@Req() req:Request,@Headers('authorization') auth:unknown,@Headers('origin') origin:unknown,@Headers('content-type') ct:unknown,@Body() body:unknown){
    this.checkProofRehearsal(req,origin,ct);
    if(auth!==undefined)throw new BadRequestException('Unexpected authorization');
    const b=exactBody(body,['deviceId','signature']);
    return this.deviceActions.cancelPairing(this.cfg!.resource,b.deviceId,b.signature);
  }
  @Post('proof-action/revoke-challenge')
  challengeProofRevoke(@Req() req:Request,@Headers('authorization') auth:unknown,@Headers('origin') origin:unknown,@Headers('content-type') ct:unknown,@Body() body:unknown){
    this.checkProofRehearsal(req,origin,ct);
    if(auth!==undefined)throw new BadRequestException('Unexpected authorization');
    const b=exactBody(body,['deviceId']);
    return this.deviceActions.revokeChallenge(this.cfg!.resource,b.deviceId);
  }
  @Post('proof-action/revoke')
  revokeProofAction(@Req() req:Request,@Headers('authorization') auth:unknown,@Headers('origin') origin:unknown,@Headers('content-type') ct:unknown,@Body() body:unknown){
    this.checkProofRehearsal(req,origin,ct);
    if(auth!==undefined)throw new BadRequestException('Unexpected authorization');
    const b=exactBody(body,['deviceId','signature']);
    return this.deviceActions.revokeConsent(this.cfg!.resource,b.deviceId,b.signature);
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
