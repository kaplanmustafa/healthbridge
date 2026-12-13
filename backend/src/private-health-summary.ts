import { UnprocessableEntityException } from '@nestjs/common';
import type { Database } from './db';
import { McpReadConsent, type VerifiedIdentity } from './mcp-read-consent';
import { unseal } from './security';

type Sample={start:number;end:number;value?:number;unit?:string;category?:string};
type Summary={metric:string;value:number|null;unit:string;status:'recorded'|'missing'|'ambiguous'|'invalid';method:string};
const asleep=new Set(['asleepUnspecified','asleepCore','asleepDeep','asleepREM']);
const cap=10000;
function sample(value:unknown,metric:string,start:Date,end:Date):Sample {
  const r=value as Record<string,unknown>;
  if(!r||r.metric!==metric||typeof r.startDate!=='string'||typeof r.endDate!=='string'||
    Date.parse(r.startDate)!==start.getTime()||Date.parse(r.endDate)!==end.getTime())throw new UnprocessableEntityException('Invalid stored sample');
  return {start:start.getTime(),end:end.getTime(),
    value:typeof r.value==='number'?r.value:undefined,
    unit:typeof r.unit==='string'?r.unit:undefined,category:typeof r.category==='string'?r.category:undefined};
}
export function summarizeSamples(metric:string,rows:Sample[],from:number,to:number):Summary {
  const method=metric==='steps'?'non-overlapping fully contained raw samples':metric==='weight'?'latest recorded point':'union of recorded asleep intervals';
  const unit=metric==='steps'?'count':metric==='weight'?'kg':'min';
  const result=(status:Summary['status'],value:number|null=null):Summary=>({metric,value,unit,status,method});
  if(rows.length===0)return result('missing');
  if(rows.some(r=>!Number.isFinite(r.start)||!Number.isFinite(r.end)||r.end<r.start))return result('invalid');
  if(metric==='sleep'){
    const intervals=rows.filter(r=>asleep.has(r.category??'')).map(r=>({start:Math.max(from,r.start),end:Math.min(to,r.end)}))
      .filter(r=>r.end>r.start).sort((a,b)=>a.start-b.start);
    if(!intervals.length)return result('missing');
    let start=intervals[0].start,end=intervals[0].end,total=0;
    for(const r of intervals.slice(1)){if(r.start<=end)end=Math.max(end,r.end);else{total+=end-start;start=r.start;end=r.end;}}
    return result('recorded',(total+end-start)/60000);
  }
  if(rows.some(r=>r.unit!==unit||!Number.isFinite(r.value)||r.value!<0))return result('invalid');
  if(rows.some(r=>r.start<from||r.end>to||r.start>=to))return result('ambiguous');
  if(metric==='weight'){
    if(rows.some(r=>r.start!==r.end||r.value!<=0))return result('invalid');
    const latest=Math.max(...rows.map(r=>r.start));
    const values=new Set(rows.filter(r=>r.start===latest).map(r=>r.value!));
    return values.size===1?result('recorded',values.values().next().value!):result('ambiguous');
  }
  if(metric!=='steps'||rows.some(r=>r.end===r.start||!Number.isSafeInteger(r.value)))return result('invalid');
  const sorted=[...rows].sort((a,b)=>a.start-b.start||a.end-b.end);
  let total=0,end=from;
  for(const r of sorted){if(r.start<end)return result('ambiguous');end=r.end;total+=r.value!;}
  return Number.isSafeInteger(total)?result('recorded',total):result('invalid');
}
/** Internal only: no public route, no MCP tool, no preview access. */
export class PrivateHealthSummary{
  private readonly consent:McpReadConsent;
  constructor(private readonly db:Database){this.consent=new McpReadConsent(db);}
  async read(identity:VerifiedIdentity,metrics:unknown,from:unknown,to:unknown){
    return this.consent.authorized(identity,metrics,from,to,async(c,owner,allowed,a,b)=>{
      const summaries:Summary[]=[];
      for(const metric of allowed){
        const {rows}=await c.query(`SELECT record_id,start_at,end_at,preview FROM hb_records
          WHERE owner_id=$1 AND metric=$2 AND start_at<$4
          AND (end_at>$3 OR (start_at=end_at AND start_at>=$3))
          ORDER BY start_at,record_id LIMIT $5`,[owner,metric,a,b,cap+1]);
        if(rows.length>cap)throw new UnprocessableEntityException('Too many samples; request a smaller range');
        const samples=rows.map(r=>sample(unseal(this.db.key,owner,r.record_id,metric+':preview',r.preview),metric,r.start_at,r.end_at));
        summaries.push(summarizeSamples(metric,samples,a.getTime(),b.getTime()));
      }
      return {from:a.toISOString(),to:b.toISOString(),summaries,
        semantics:'Recorded raw samples only; not Apple Health deduplicated totals. Missing or ambiguous values are null. Completeness and synchronization freshness are not established.'};
    });
  }
}
