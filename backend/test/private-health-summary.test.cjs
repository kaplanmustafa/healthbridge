const {test}=require('node:test');
const assert=require('node:assert/strict');
const {summarizeSamples}=require('../dist/private-health-summary');
const steps=(start,end,value)=>({start,end,value,unit:'count'});
const weight=(start,value)=>({start,end:start,value,unit:'kg'});
const sleep=(start,end,category='asleepCore')=>({start,end,category});
test('private summary never double counts overlapping step samples or invents missing totals',()=>{
  const summarize=rows=>summarizeSamples('steps',rows,0,1000);
  assert.equal(summarize([steps(0,400,100),steps(400,1000,200)]).value,300);
  for(const rows of [[steps(0,500,100),steps(400,600,200)],[steps(-1,400,100)],[steps(400,1001,100)]]){
    const r=summarize(rows);assert.equal(r.status,'ambiguous');assert.equal(r.value,null);
  }
  assert.equal(summarize([]).status,'missing');
  assert.equal(summarize([steps(0,100,-1)]).status,'invalid');
  assert.equal(summarize([steps(0,100,0)]).value,0);
  assert.equal(summarize([steps(0,100,1.5)]).status,'invalid');
});
test('latest weight rejects conflicting same-time values and unsupported units',()=>{
  const summarize=rows=>summarizeSamples('weight',rows,0,1000);
  assert.equal(summarize([weight(100,80),weight(900,79)]).value,79);
  assert.equal(summarize([weight(900,79),weight(900,80)]).status,'ambiguous');
  assert.equal(summarize([{...weight(900,79),unit:'lb'}]).status,'invalid');
  assert.equal(summarize([]).value,null);
});
test('sleep unions and clips only recorded asleep intervals',()=>{
  const rows=[sleep(-60000,120000),sleep(60000,180000,'asleepREM'),sleep(180000,240000,'awake'),sleep(240000,420000,'asleepDeep')];
  assert.equal(summarizeSamples('sleep',rows,0,300000).value,4);
  assert.equal(summarizeSamples('sleep',[sleep(0,60000,'inBed')],0,300000).status,'missing');
});
