// Bounded, aggregate per-process defense; not a distributed or per-user limiter.
export function createPrivateLimiter(){
  const windows=new Map<string,{start:number;count:number}>();
  return (path:string,now=Date.now()):number|undefined=>{
    const normalized=path.toLowerCase().replace(/\/+$/,'');
    const key=normalized==='/mcp/private'?'mcp':normalized.startsWith('/v1/private/pairing/')?'pairing':undefined;
    if(!key)return undefined;
    const limit=key==='mcp'?60:30;
    let bucket=windows.get(key);
    if(!bucket||now-bucket.start>=60000||now<bucket.start){
      bucket={start:now,count:0};
      windows.set(key,bucket);
    }
    if(bucket.count<limit){bucket.count++;return undefined;}
    return Math.max(1,Math.ceil((60000-(now-bucket.start))/1000));
  };
}
