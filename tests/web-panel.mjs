// DOM event tests with synthetic API responses. No browser, real credentials or cockpit connections.
import fs from 'node:fs';
import vm from 'node:vm';
const {parseHTML}=await import(process.env.LINKEDOM_PATH || 'linkedom');
const root=new URL('../',import.meta.url), output=new URL('../outputs/web-tests/',import.meta.url);
fs.mkdirSync(output,{recursive:true});
const html=fs.readFileSync(new URL('WebPanel.html',root),'utf8');
const script=html.match(/<script>([\s\S]*?)<\/script>/)[1];
const cases=[];
check('cockpits-no-system-tab',false,/<a\b[^>]*href=["']\/system["']/i.test(html));
function check(id,expected,actual,detail='') {const pass=expected===actual;cases.push({id,pass,expected,actual,detail}); console.log(`${pass?'PASS':'FAIL'} ${id}: ${detail||String(actual)}`);}
const tick=async()=>{for(let i=0;i<5;i++)await new Promise(r=>setImmediate(r));};
async function fixture(){
 const {window,document}=parseHTML(html);const requests=[];let route={};
 const row={ok:true,computer:'SIMRACE-TEST',version:'fixture',state:'idle',uwfKnown:true,uwfNow:true,uwfNext:true,supportsRemoteRadmin:true,supportsRemoteLaunch:true,supportsLaunchCancel:true,session:{active:false,system:50,gameVolume:60,mumble:70}};
 const state={ok:true,names:['SIMRACE-TEST','SIMRACE-OFF'],groups:[],latest:'fixture',wake:['SIMRACE-OFF'],rows:{'SIMRACE-TEST':row,'SIMRACE-OFF':{ok:false,error:'Synthetic offline'}}};
 const fetch=async(path,opts={})=>{
  const body=opts.body?JSON.parse(opts.body):undefined;requests.push({path,body,method:opts.method||'GET'});
  if(route[path]){const r=await route[path](body);return{status:r.status||200,ok:(r.status||200)>=200 && (r.status||200)<300,json:async()=>r.body};}
  let bodyOut={ok:true};
  if(path==='/api/state')bodyOut=state;
  if(path==='/api/command'||path==='/api/volume')bodyOut={ok:true,results:{'SIMRACE-TEST':{ok:true}}};
  if(path==='/api/wake')bodyOut={ok:true,sent:body.names,unknown:[]};
  if(path==='/api/launch-options')bodyOut={ok:true,games:[{id:'race-test',name:'Synthetic racing',notices:['Fit the wheel']}]};
  return{status:200,ok:true,json:async()=>bodyOut};
 };
 const context=vm.createContext({document,window,console,fetch,confirm:()=>true,setInterval:()=>0,setTimeout,clearTimeout,AbortController,Date,Math,crypto:globalThis.crypto});
 // Constraint validation and select state are supplied by the fixture, not a real browser.
 let selectValue='';Object.defineProperty(document.getElementById('launchSelectGame'),'value',{get:()=>selectValue,set:v=>selectValue=v});
 document.getElementById('launchForm').reportValidity=()=>!document.getElementById('launchReviewed').required||!!document.getElementById('launchReviewed').checked;
 vm.runInContext(script,context);await tick();
 return{context,document,window,requests,state,route,run:s=>vm.runInContext(s,context),press:async selector=>{const el=document.querySelector(selector);if(!el)throw Error('Missing '+selector);el.dispatchEvent(new window.Event('click',{bubbles:true}));await tick();}};
}
{
 const f=await fixture();
 for(const [selector,expected] of [['online','SIMRACE-TEST'],['offline','SIMRACE-OFF'],['none','']]){
  await f.press(`[data-select="${selector}"]`);check('SELECT-'+selector,expected,f.run('[...selected].join(",")'));
 }
 f.state.rows['SIMRACE-TEST'].version='older';await f.run('refresh()');await f.press('[data-select="old"]');check('SELECT-old','SIMRACE-TEST',f.run('[...selected].join(",")'));
 await f.press('[data-select="online"]');
 for(const action of ['update','steam-games','minimize-launcher','end-session','start-session','lock','unlock','reboot','shutdown']){
  await f.press(`[data-action="${action}"]`);
  const last=f.requests.filter(r=>r.path==='/api/command').at(-1);
  check('BUTTON-'+action,action,last?.body.action,JSON.stringify(last));
 }
 await f.press('[data-select="offline"]');await f.press('#wake');check('BUTTON-wake','SIMRACE-OFF',f.requests.findLast(r=>r.path==='/api/wake')?.body.names.join(','));
 check('BUTTON-radmin-removed',null,f.document.querySelector('[data-radmin]'));
 await f.press('[data-volume="SIMRACE-TEST"]');check('BUTTON-volume-open','flex',f.document.getElementById('volume').style.display);
 await f.press('#volApply');check('BUTTON-volume-apply',50,f.requests.findLast(r=>r.path==='/api/volume')?.body.system);
 await f.press('[data-volume="SIMRACE-TEST"]');await f.press('#volCancel');check('BUTTON-volume-cancel','none',f.document.getElementById('volume').style.display);
 await f.press('[data-launch="SIMRACE-TEST"]');check('BUTTON-launch-open','flex',f.document.getElementById('launchGame').style.display);
 f.document.getElementById('launchSelectGame').value='race-test';f.document.getElementById('launchSelectGame').onchange();
 check('LAUNCH-notices-required',true,f.document.getElementById('launchReviewed').required);
 await f.document.getElementById('launchForm').onsubmit({preventDefault(){}});check('LAUNCH-without-confirmation',0,f.requests.filter(r=>r.path==='/api/launch-game').length);
 f.document.getElementById('launchReviewed').checked=true;await f.document.getElementById('launchForm').onsubmit({preventDefault(){}});await tick();
 const launch=f.requests.findLast(r=>r.path==='/api/launch-game');check('BUTTON-launch-submit','race-test',launch?.body.gameId);check('LAUNCH-no-steam-account',false,Object.hasOwn(launch.body,'account'));
 f.state.rows['SIMRACE-TEST'].launchingGame=true;f.state.rows['SIMRACE-TEST'].pendingLaunchId='fixture-launch';await f.run('refresh()');await f.press('[data-cancel-launch]');check('BUTTON-cancel-launch','fixture-launch',f.requests.findLast(r=>r.path==='/api/cancel-launch')?.body.launchId);
 await f.press('#logout');check('BUTTON-logout','flex',f.document.getElementById('login').style.display);
 f.document.getElementById('password').value='synthetic-password';await f.document.getElementById('loginForm').onsubmit({preventDefault(){}});await tick();check('BUTTON-login','block',f.document.getElementById('app').style.display);check('LOGIN-password-cleared','',f.document.getElementById('password').value);
}
{
 const f=await fixture();await f.press('[data-select="online"]');
 f.route['/api/command']=()=>({status:500,body:{ok:false,error:'Synthetic server failure'}});
 await f.press('[data-action="reboot"]');const text=f.document.getElementById('status').textContent;
 check('COMMAND-500-not-success',false,text.startsWith('Команда отправлена. Ход выполнения'),text);
}
{
 const f=await fixture();let fail=false;
 f.route['/api/state']=()=>{if(fail)throw Error('Synthetic lost connection');return{body:f.state}};
 await f.run('refresh()');const before=f.document.getElementById('status').textContent;fail=true;await f.run('refresh()');const after=f.document.getElementById('status').textContent;
 check('STATE-loss-visible',true,/нет связи|ошиб|устар|недоступ|не удалось/i.test(after)&&after!==before,`before=${before}; after=${after}`);
}
{
 const f=await fixture();f.state.rows['SIMRACE-TEST'].session.system='<img id="audit-injected" src="invalid:" onerror="window.__audit=1">';
 await f.run('refresh()');await f.press('[data-volume="SIMRACE-TEST"]');
 check('VOLUME-escapes-agent-data',false,!!f.document.querySelector('#audit-injected'), 'Invalid volume is rendered as unavailable; no injected HTML element exists');
}
{
 const f=await fixture();f.state.rows['SIMRACE-TEST'].session.game='ACC';f.state.rows['SIMRACE-TEST'].supportsGameClose=true;f.state.rows['SIMRACE-TEST'].gameRunning=true;f.state.rows['SIMRACE-TEST'].gameTarget='game:acc:fixture';await f.run('refresh()');
 await f.press('[data-close-game]');check('BUTTON-close-game','game:acc:fixture',f.requests.findLast(r=>r.path==='/api/close-game')?.body.target);
 f.route['/api/login']=()=>({status:401,body:{ok:false,error:'Synthetic incorrect password'}});f.document.getElementById('password').value='synthetic';await f.document.getElementById('loginForm').onsubmit({preventDefault(){}});
 check('LOGIN-rejected-error','Synthetic incorrect password',f.document.getElementById('loginError').textContent);check('LOGIN-rejected-clears-password','',f.document.getElementById('password').value);
}

{
 const f=await fixture();
 const ipNode=()=>f.document.querySelector('[data-name="SIMRACE-TEST"]').closest('tr').querySelector('.lan-ip');
 check('LAN-old-agent-hint',true,ipNode().textContent.includes('обновите агент'));
 f.state.rows['SIMRACE-TEST'].lanIps=['192.168.1.80','26.6.226.99','100.108.1.1','192.168.999.1','192.168.1.1<img>','192.168.1.80'];
 f.state.rows['SIMRACE-TEST'].lanIpsKnown=true;await f.run('refresh()');
 check('LAN-display-physical-IP','192.168.1.80',ipNode().textContent);
 f.state.rows['SIMRACE-TEST'].lanIps=['192.168.1.81'];await f.run('refresh()');
 check('LAN-DHCP-change','192.168.1.81',ipNode().textContent);
 f.state.rows['SIMRACE-TEST']={ok:false,error:'Synthetic offline'};await f.run('refresh()');
 check('LAN-offline-last-known','192.168.1.81',ipNode().textContent);
 check('LAN-offline-labelled',true,ipNode().title.includes('Последний'));
 f.state.rows['SIMRACE-TEST']={ok:true,version:'fixture',state:'idle',lanIps:[],lanIpsKnown:true};await f.run('refresh()');
 check('LAN-removed-address-cleared',true,ipNode().textContent.startsWith('Нет IP'));
}
{
 const f=await fixture();await f.press('[data-select="online"]');
 const button=()=>f.document.getElementById('launcherWindow');
 check('WINDOW-visible-action','minimize-launcher',button().dataset.action);
 f.state.rows['SIMRACE-TEST'].launcherMinimized=true;await f.run('refresh()');
 check('WINDOW-minimized-label','Развернуть лаунчер',button().textContent);
 await f.press('#launcherWindow');check('WINDOW-restore-command','restore-launcher',f.requests.findLast(r=>r.path==='/api/command').body.action);
 f.state.rows['SIMRACE-TEST'].launcherRestoring=true;await f.run('refresh()');
 check('WINDOW-restoring-state',true,f.document.getElementById('rows').textContent.includes('разворачивается'));
 f.state.rows['SIMRACE-OFF']={...f.state.rows['SIMRACE-TEST'],launcherMinimized:false};await f.run('refresh()');await f.press('[data-select="online"]');
 check('WINDOW-mixed-selection','minimize-launcher',button().dataset.action);
 await f.press('[data-select="none"]');check('WINDOW-no-selection','minimize-launcher',button().dataset.action);
}
fs.writeFileSync(new URL('web-results.json',output),JSON.stringify(cases,null,2));
console.log(`CASES=${cases.length} FAILURES=${cases.filter(c=>!c.pass).length}`);
if(cases.some(c=>!c.pass)) process.exitCode=1;
