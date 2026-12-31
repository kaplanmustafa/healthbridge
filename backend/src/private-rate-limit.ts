// Bounded per-process defense. Fixed buckets do not retain IPs, credentials,
// user identifiers or attacker-controlled paths. Distributed edge limits and
// authenticated per-owner limits remain release gates.
const routeLimits: Readonly<Record<string,number>> = Object.freeze({
  '/v1/private/pairing/enrollment/issue': 8,
  '/v1/private/pairing/enrollment/redeem': 8,
  '/v1/private/pairing/proof-enrollment/issue': 8,
  '/v1/private/pairing/proof-enrollment/challenge': 8,
  '/v1/private/pairing/proof-enrollment/redeem': 8,
  '/v1/private/pairing/proof-action/challenge': 8,
  '/v1/private/pairing/proof-action/begin': 8,
  '/v1/private/pairing/proof-action/cancel-challenge': 8,
  '/v1/private/pairing/proof-action/cancel': 8,
  '/v1/private/pairing/proof-action/revoke-challenge': 8,
  '/v1/private/pairing/proof-action/revoke': 8,
  '/v1/private/pairing/claim': 8,
  '/v1/private/pairing/confirm': 8,
});
type Bucket={start:number;count:number};
export function createPrivateLimiter(){
  const windows=new Map<string,Bucket>();
  function getBucket(key:string,now:number):Bucket{
    let bucket=windows.get(key);
    if(!bucket||now-bucket.start>=60000||now<bucket.start){
      bucket={start:now,count:0};
      windows.set(key,bucket);
    }
    return bucket;
  }
  const retryAfter=(bucket:Bucket,now:number)=>Math.max(1,Math.ceil((60000-(now-bucket.start))/1000));
  return (path:string,now=performance.now()):number|undefined=>{
    const normalized=path.toLowerCase().replace(/\/+$/,'');
    const key=normalized==='/mcp/private'?'mcp':normalized.startsWith('/v1/private/pairing/')?'pairing':undefined;
    if(!key)return undefined;
    const aggregate=getBucket(key,now);
    const limit=key==='mcp'?60:30;
    if(aggregate.count>=limit)return retryAfter(aggregate,now);

    // A route rejected by its tighter budget never consumes another route's
    // aggregate allowance. Only the exact allowlisted paths get extra buckets.
    if(Object.hasOwn(routeLimits,normalized)){
      const route=getBucket(normalized,now);
      if(route.count>=routeLimits[normalized])return retryAfter(route,now);
      route.count++;
    }
    aggregate.count++;
    return undefined;
  };
}
