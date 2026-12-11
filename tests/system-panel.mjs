// DOM event checks with synthetic API responses. No connection to club PCs.
import fs from 'node:fs';import vm from 'node:vm';
const {parseHTML}=await import(process.env.LINKEDOM_PATH||'linkedom');
const html=fs.readFileSync(new URL('../SystemPanel.html',import.meta.url),'utf8'),script=html.match(/<script>([\s\S]*?)<\/script>/)[1];
const checks=[];function check(name,condition){checks.push({name,pass:!!condition});console.log(`${condition?'PASS':'FAIL'} ${name}`)}
const tick=async()=>{for(let i=0;i<8;i++)await new Promise(r=>setImmediate(r));};
async function fixture(){
 const {window,document}=parseHTML(html),calls=[],route={};let confirmValue=true;
 const make=()=>({ok:true,state:'idle',observedAt:new Date().toISOString(),supportsSystemManagement:true,telemetryAt:new Date().toISOString(),uwfKnown:true,uwfNow:false,uwfNext:false,systemUpdateLock:{state:'on',observedAt:new Date().toISOString(),issues:[]}});
 const state={ok:true,cacheAt:new Date().toISOString(),names:['TEST-1','TEST-2','TEST-OFF','TEST-OLD'],rows:{'TEST-1':make(),'TEST-2':make(),'TEST-OFF':{ok:false,error:'Synthetic offline'},'TEST-OLD':{...make(),supportsSystemManagement:false}}};
 const fetch=async(path,opts={})=>{const body=opts.body?JSON.parse(opts.body):null;calls.push({path,body});if(route[path])return route[path](body);let result={ok:true};if(path==='/api/state')result=state;if(path==='/api/system-command'){const results={};for(const n of body.names){const operation={id:'op-'+n,requestId:body.requestId,operation:body.operation,state:'accepted'};results[n]={ok:true,operation};state.rows[n].systemOperation=operation;}result={ok:true,results};}if(path==='/api/system-details')result={ok:true,data:{ok:true,operation:state.rows[body.name].systemOperation,result:{entries:[],previewId:'fixture-preview'}}};if(path==='/api/wake')result={ok:true,sent:body.names,unknown:[]};if(path==='/api/command')result={ok:true,results:Object.fromEntries(body.names.map(n=>[n,{ok:true}]))};return {ok:true,status:200,json:async()=>result};};
 for(const d of document.querySelectorAll('dialog')){d.showModal=()=>d.open=true;d.close=()=>{d.open=false;d.dispatchEvent(new window.Event('close'));};}
 const context=vm.createContext({document,window,fetch,console,Date,Math,crypto:globalThis.crypto,confirm:()=>confirmValue,setInterval:()=>0,setTimeout,clearTimeout,AbortController});
 const run=s=>vm.runInContext(s,context);vm.runInContext(script,context);await tick();
 return{document,state,calls,route,run,confirm:v=>confirmValue=v,press:async selector=>{const e=document.querySelector(selector);if(!e)throw Error('Missing '+selector);if(!e.disabled)e.dispatchEvent(new window.Event('click',{bubbles:true}));await tick();},choose:async n=>{const e=document.querySelector(`[data-check="${n}"]`);e.checked=true;e.dispatchEvent(new window.Event('change',{bubbles:true}));await tick();}};
}
{
 const f=await fixture();check('initial rows',f.document.querySelectorAll('[data-pc]').length===4);
 await f.choose('TEST-1');const before=f.calls.filter(c=>c.path==='/api/system-command').length;await f.press('[data-detail="TEST-2"]');check('row opens exact detail',f.document.getElementById('detailTitle').textContent.startsWith('TEST-2'));check('row preserves mass selection',f.run('[...selected].join()')==='TEST-1');check('row does not start operation',before===f.calls.filter(c=>c.path==='/api/system-command').length);
 await f.press('[data-close="detail"]');await f.press('[data-system="wu-disable"]');let call=f.calls.findLast(c=>c.path==='/api/system-command');check('mass targets explicit',call.body.names.join()==='TEST-1'&&call.body.operation==='wu-disable');
 f.state.rows['TEST-1'].systemOperation.state='succeeded';await f.run('refresh()');check('completion after server confirmation',f.document.getElementById('rows').textContent.includes('готово · результат проверен'));
 f.state.rows['TEST-1'].systemUpdateLock.observedAt='invalid';await f.run('refresh()');check('bad telemetry timestamp unknown',f.document.querySelector('[data-pc="TEST-1"]').textContent.includes('неизвестно / устарело'));
 f.state.rows['TEST-1'].uwfNow=true;const count=f.calls.length;await f.press('[data-system="wu-disable"]');check('protected machine not modified',f.calls.slice(count).every(c=>c.path!=='/api/system-command'));
 await f.press('[data-select="all"]');await f.press('[data-legacy="wake"]');check('wake signal not called actual success',f.document.getElementById('notice').textContent.includes('ещё не подтверждено'));
}
{
 const f=await fixture();await f.choose('TEST-1');f.confirm(false);await f.press('[data-system="wu-disable"]');check('cancelled confirmation no request',!f.calls.some(c=>c.path==='/api/system-command'));
 f.confirm(true);f.route['/api/state']=()=>{throw Error('Synthetic loss')};await f.run('refresh()');await f.press('[data-system="wu-disable"]');check('lost web connection blocks mutation',!f.calls.some(c=>c.path==='/api/system-command'));
}
{
 const f=await fixture();await f.press('[data-select="all"]');f.document.getElementById('programPath').value='C:\\Games\\tool.exe';await f.press('#previewStartup');const request=f.calls.findLast(c=>c.path==='/api/system-command');check('preview uses exact path',request.body.operation==='startup-preview'&&request.body.parameters.programPath==='C:\\Games\\tool.exe');check('offline and old agents not queued',request.body.names.join()==='TEST-1,TEST-2');
 const entry={id:'a'.repeat(64),fingerprint:'b'.repeat(64),name:'Synthetic <img id="injected">',command:'"C:\\Games\\tool.exe" --long-argument',source:'Run',location:'Fixture Run path',program:'C:\\Games\\tool.exe',state:'enabled',supported:true,canRestore:false};
 for(const n of ['TEST-1','TEST-2'])f.state.rows[n].systemOperation.state='succeeded';
 f.route['/api/system-details']=async b=>({ok:true,status:200,json:async()=>({ok:true,data:{ok:true,operation:f.state.rows[b.name].systemOperation,result:{entries:b.name==='TEST-1'?[entry]:[],previewId:'preview-'+b.name,notFound:b.name==='TEST-2',warnings:['Synthetic unloaded profile']}}})});
 await f.run('refresh()');check('agent text escaped',!f.document.querySelector('#injected'));check('missing program distinct result',f.document.getElementById('previewRows').textContent.includes('не найдена'));
 const box=f.document.querySelector('[data-entry-id]');box.checked=true;box.dispatchEvent(new f.document.defaultView.Event('change',{bubbles:true}));await tick();await f.press('#disableEntries');const apply=f.calls.findLast(c=>c.path==='/api/system-command');check('apply uses per-PC preview and entry ID',apply.body.operation==='startup-disable'&&apply.body.targets['TEST-1'].previewId==='preview-TEST-1'&&apply.body.targets['TEST-1'].entryIds[0]===entry.id&&apply.body.names.length===1);
}
{
 const f=await fixture();await f.choose('TEST-1');f.document.getElementById('programPath').value='powershell -Command bad';await f.press('#previewStartup');check('arbitrary command rejected before request',!f.calls.some(c=>c.path==='/api/system-command'));
 f.state.cacheAt=new Date(Date.now()-60000).toISOString();await f.run('refresh()');await f.press('[data-system="wu-disable"]');check('stale server cache not fresh',!f.calls.some(c=>c.path==='/api/system-command'));
}
{
 const f=await fixture();await f.choose('TEST-1');f.route['/api/system-command']=async b=>{const op={id:'lost-ack',requestId:b.requestId,operation:b.operation,state:'succeeded'};f.state.rows['TEST-1'].systemOperation=op;throw Error('Synthetic acknowledgement loss')};await f.press('[data-system="wu-disable"]');check('lost ack reconciled without resending',f.calls.filter(c=>c.path==='/api/system-command').length===1&&f.run('jobs.get("TEST-1").state')==='succeeded');
}
console.log(`CASES=${checks.length} FAILURES=${checks.filter(c=>!c.pass).length}`);if(checks.some(c=>!c.pass))process.exitCode=1;
