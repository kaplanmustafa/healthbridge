import { BadRequestException, Body, ConflictException, Controller, Delete, Get, Headers, NotFoundException, Param, Post, Query } from '@nestjs/common';
import { Database, allow } from './db';
import { date, metrics, parseExport, uuidValid } from './schema';
import { seal, unseal } from './security';
import { previewMode, requireSyntheticFixture } from './preview';

function metric(value: unknown): string {
  if (typeof value !== 'string' || !metrics.includes(value)) throw new BadRequestException('Unknown metric');
  return value;
}
function uuid(value: unknown): string {
  if (!uuidValid(value)) throw new BadRequestException('Invalid UUID');
  return (value as string).toLowerCase();
}
function period(q: Record<string, unknown>) {
  const from = date(q.from), to = date(q.to);
  if (to <= from || to.getTime()-from.getTime() > 366 * 86400000) throw new BadRequestException('Range must be positive and at most 366 days');
  return {from,to};
}
function pageLimit(value: unknown) {
  if (value === undefined) return 100;
  if (typeof value !== 'string' || !/^\d{1,3}$/.test(value) || +value < 1 || +value > 200) throw new BadRequestException('Limit must be 1–200');
  return +value;
}
function object(body: unknown): Record<string, unknown> {
  if (typeof body !== 'object' || !body || Array.isArray(body)) throw new BadRequestException('Expected JSON object');
  return body as Record<string, unknown>;
}
@Controller()
export class Api {
  constructor(private readonly db: Database) {}
  @Get('livez')
  live() { return {status:'ok',mode:previewMode()?'synthetic-preview':'self-hosted'}; }
  @Get('healthz')
  async health() { await this.db.pool.query('SELECT 1'); return {status:'ok',mode:previewMode()?'synthetic-preview':'self-hosted'}; }
  @Post(['v1/health/sync','api/health'])
  upload(@Headers('authorization') auth: unknown, @Body() body: unknown) {
    return this.db.authorized(auth, 'upload', async (c,g) => {
      requireSyntheticFixture(body);
      const batch = parseExport(body);
      allow(g,batch.selectedMetrics);
      for (let i=0;i<batch.records.length;i+=250) {
        const rows = batch.records.slice(i,i+250);
        const values: unknown[] = [];
        const placeholders = rows.map(record => {
          const id = record.id.toLowerCase();
          const n = values.length;
          const {details,...preview}=record;
          values.push(g.owner_id,id,record.metric,date(record.startDate),date(record.endDate),seal(this.db.key,g.owner_id,id,record.metric,record),seal(this.db.key,g.owner_id,id,record.metric+':preview',{...preview,hasDetails:details!==undefined}));
          return '('+Array.from({length:7},(_,j)=>'$'+(n+j+1)).join(',')+')';
        });
        const result = await c.query(`INSERT INTO hb_records(owner_id,record_id,metric,start_at,end_at,payload,preview) VALUES ${placeholders.join(',')}
        ON CONFLICT(owner_id,record_id) DO UPDATE SET start_at=EXCLUDED.start_at,end_at=EXCLUDED.end_at,payload=EXCLUDED.payload,preview=EXCLUDED.preview
        WHERE hb_records.metric=EXCLUDED.metric`,values);
        if (result.rowCount !== rows.length) throw new ConflictException('Record UUID has another metric');
      }
      return {schemaVersion:2,accepted:batch.records.length,readIssueCount:Object.keys(batch.readIssues ?? {}).length};
    });
  }
  @Get('v1/health/metrics')
  listMetrics(@Headers('authorization') auth: unknown) {
    return this.db.authorized(auth,'read',async (_c,g)=>({metrics:g.metrics ?? metrics}));
  }
  @Get('v1/health/records')
  list(@Headers('authorization') auth: unknown,@Query() q: Record<string,unknown>) { return this.records(auth,metric(q.metric),q); }
  @Get('v1/health/records/:id')
  detail(@Headers('authorization') auth: unknown,@Param('id') id: string) {
    return this.db.authorized(auth,'read',async (c,g)=>{
      const {rows} = await c.query('SELECT record_id,metric,payload FROM hb_records WHERE owner_id=$1 AND record_id=$2 AND ($3::text[] IS NULL OR metric=ANY($3::text[]))',[g.owner_id,uuid(id),g.metrics]);
      const r = rows[0];
      if (!r) throw new NotFoundException();
      return unseal(this.db.key,g.owner_id,r.record_id,r.metric,r.payload);
    });
  }
  @Get('v1/health/summary')
  summary(@Headers('authorization') auth: unknown,@Query() q: Record<string,unknown>) {
    return this.db.authorized(auth,'read',async(c,g)=>{
      const {from,to}=period(q);
      const requested=q.metric===undefined?g.metrics ?? metrics:[metric(q.metric)];
      allow(g,requested);
      const {rows}=await c.query(`SELECT metric,count(*)::text AS count,min(start_at) AS first_start,max(end_at) AS last_end
        FROM hb_records WHERE owner_id=$1 AND metric=ANY($2::text[]) AND start_at<$4
        AND (end_at>$3 OR (start_at=end_at AND start_at>=$3)) GROUP BY metric ORDER BY metric`,[g.owner_id,requested,from,to]);
      return {from,to,metrics:rows.map(r=>({metric:r.metric,recordCount:Number(r.count),firstStart:r.first_start,lastEnd:r.last_end})),
        semantics:'Raw record counts, not Apple Health deduplicated totals'};
    });
  }
  @Get('v1/health/:alias')
  alias(@Headers('authorization') auth: unknown,@Param('alias') alias: string,@Query() q: Record<string,unknown>) {
    const aliases: Record<string,string> = {steps:'steps',sleep:'sleep','heart-rate':'heartRate',workouts:'workouts'};
    if (!Object.hasOwn(aliases,alias)) throw new NotFoundException();
    return this.records(auth,aliases[alias],q);
  }
  private records(auth: unknown,m: string,q: Record<string,unknown>) {
    return this.db.authorized(auth,'read',async(c,g)=>{
      allow(g,[m]);
      const {from,to}=period(q), limit=pageLimit(q.limit);
      const cursor=q.cursor===undefined?null:uuid(q.cursor);
      const {rows}=await c.query(`SELECT record_id,metric,preview FROM hb_records WHERE owner_id=$1 AND metric=$2 AND start_at<$4
        AND (end_at>$3 OR (start_at=end_at AND start_at>=$3)) AND ($5::uuid IS NULL OR record_id>$5)
        ORDER BY record_id LIMIT $6`,[g.owner_id,m,from,to,cursor,limit+1]);
      const result=rows.slice(0,limit);
      return {metric:m,from,to,records:result.map(r=>unseal(this.db.key,g.owner_id,r.record_id,r.metric+':preview',r.preview)),nextCursor:rows.length>limit?result.at(-1)!.record_id:null};
    });
  }
  @Post('v1/tokens')
  issue(@Headers('authorization') auth: unknown,@Body() body: unknown) {
    return this.db.authorized(auth,'manage',async(c,g)=>{
      const b=object(body);
      if (b.scope!=='read' && b.scope!=='upload') throw new BadRequestException('Scope must be read or upload');
      if (typeof b.label!=='string' || !b.label.trim() || b.label.length>80) throw new BadRequestException('Label must be 1–80 characters');
      if (!Array.isArray(b.metrics) || !b.metrics.length || b.metrics.length>metrics.length) throw new BadRequestException('Select allowed metrics');
      const allowed=b.metrics.map(metric);
      if (new Set(allowed).size!==allowed.length) throw new BadRequestException('Duplicate metrics');
      const expiresAt=date(b.expiresAt);
      const now=Date.now();
      if (expiresAt.getTime()<=now || expiresAt.getTime()>now+366*86400000) throw new BadRequestException('Expiry must be within 366 days');
      return this.db.issue(c,g.owner_id,b.scope,b.label,allowed,expiresAt);
    });
  }
  @Get('v1/tokens')
  tokens(@Headers('authorization') auth: unknown) {
    return this.db.authorized(auth,'manage',async(c,g)=>{
      const {rows}=await c.query('SELECT id,scope,label,metrics,created_at,expires_at,revoked_at FROM hb_tokens WHERE owner_id=$1 ORDER BY created_at DESC',[g.owner_id]);
      return {tokens:rows};
    });
  }
  @Delete('v1/tokens/:id')
  revoke(@Headers('authorization') auth: unknown,@Param('id') id: string) {
    return this.db.authorized(auth,'manage',async(c,g)=>{
      const r=await c.query("UPDATE hb_tokens SET revoked_at=COALESCE(revoked_at,now()) WHERE owner_id=$1 AND id=$2 AND scope<>'manage'",[g.owner_id,uuid(id)]);
      if (!r.rowCount) throw new NotFoundException();
      return {revoked:true};
    });
  }
  @Delete('v1/health/records')
  deleteRecords(@Headers('authorization') auth: unknown,@Body() body: unknown) {
    return this.db.authorized(auth,'manage',async(c,g)=>{
      if (object(body).confirm!=='DELETE_ALL_HEALTH_DATA') throw new BadRequestException('Explicit confirmation required');
      await c.query("UPDATE hb_tokens SET revoked_at=COALESCE(revoked_at,now()) WHERE owner_id=$1 AND scope<>'manage'",[g.owner_id]);
      if(!previewMode()) {
        await c.query('DELETE FROM hb_device_proof_challenges WHERE owner_id=$1',[g.owner_id]);
        await c.query('DELETE FROM hb_registered_device_keys WHERE owner_id=$1',[g.owner_id]);
        await c.query('DELETE FROM hb_device_enrollment WHERE owner_id=$1',[g.owner_id]);
        await c.query('DELETE FROM hb_pairing_sessions WHERE owner_id=$1',[g.owner_id]);
        await c.query('DELETE FROM hb_mcp_pairings WHERE owner_id=$1',[g.owner_id]);
        await c.query('UPDATE hb_mcp_read_grants SET revoked_at=COALESCE(revoked_at,clock_timestamp()) WHERE owner_id=$1',[g.owner_id]);
      }
      const r=await c.query('DELETE FROM hb_records WHERE owner_id=$1',[g.owner_id]);
      return {deleted:r.rowCount,accessTokensRevoked:true};
    });
  }
}
