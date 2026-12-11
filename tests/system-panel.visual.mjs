// Real Chromium rendering, synthetic API only. Does not contact or manage club PCs.
import fs from 'node:fs';import path from 'node:path';import {createRequire} from 'node:module';
const require=createRequire(import.meta.url),{chromium}=require(process.env.PLAYWRIGHT_MODULE||'playwright');
const html=fs.readFileSync(new URL('../SystemPanel.html',import.meta.url),'utf8'),out=path.resolve('outputs/system-management-preview');fs.mkdirSync(out,{recursive:true});
const names=Array.from({length:14},(_,i)=>'SIMRACE-'+(i+1));
const state={ok:true,names,rows:Object.fromEntries(names.map((n,i)=>[n,{ok:i!==7,computer:n,state:'idle',supportsSystemManagement:i!==2,uwfKnown:true,uwfNow:i%2===0,uwfNext:i%2===0,lanIps:['192.168.1.'+(60+i)],systemUpdateLock:{state:['on','off','partial','unknown'][i%4],issues:i%4===2?['Контрольный пример: правило службы отсутствует. Требуется повторная проверка конфигурации.']:[]}}]))};
const inventories=new Map();let sequence=0;
const fixtureEntry={id:'a'.repeat(64),fingerprint:'b'.repeat(64),name:'Mumble · контрольная запись',source:'Run',location:'Users/S-1-5-21-fixture/Registry64/Software/Microsoft/Windows/CurrentVersion/Run',command:'"C:\\Program Files\\Mumble\\mumble.exe" --control-fixture --long-path-for-layout-check',program:'C:\\Program Files\\Mumble\\mumble.exe',state:'enabled',supported:true,canRestore:false};
const browser=await chromium.launch({headless:true});const findings=[];
try{
 const page=await browser.newPage();page.on('pageerror',e=>findings.push('Page error: '+e.message));
 await page.route('**/*',async route=>{
  const url=new URL(route.request().url()),body=route.request().method()==='POST'?route.request().postDataJSON():null;let data={ok:true};
  if(url.pathname==='/system')return route.fulfill({contentType:'text/html',body:html});
  if(url.pathname==='/api/state'){state.cacheAt=new Date().toISOString();for(const d of Object.values(state.rows)){d.observedAt=state.cacheAt;d.telemetryAt=state.cacheAt;if(d.systemUpdateLock)d.systemUpdateLock.observedAt=state.cacheAt;}data=state;}
  if(url.pathname==='/api/system-command'){
   const results={};for(const n of body.names){const operation={id:'fixture-'+(++sequence),requestId:body.requestId,operation:body.operation,state:'succeeded'};state.rows[n].systemOperation=operation;const result={entries:[fixtureEntry,{...fixtureEntry,id:'c'.repeat(64),source:'Service',name:'Служба Windows: пример',supported:false,reason:'Службы не изменяются этой панелью'}],previewId:'fixture-preview',warnings:['Контрольный пример неподдерживаемого источника: профиль другого пользователя не загружен.']};inventories.set(n,{ok:true,operation,result});results[n]={ok:true,operation};}data={ok:true,results};
  }
  if(url.pathname==='/api/system-details')data={ok:true,data:inventories.get(body.name)};
  if(url.pathname==='/api/wake')data={ok:true,sent:body.names,unknown:[]};
  return route.fulfill({contentType:'application/json',body:JSON.stringify(data)});
 });
 for(const viewport of [{width:1920,height:1080},{width:1366,height:768}]){
  await page.setViewportSize(viewport);await page.goto('http://fixture.simrace.test/system');await page.locator('#app').waitFor({state:'visible'});
  await page.screenshot({path:path.join(out,`panel-${viewport.width}.png`),fullPage:true});
  const overflow=await page.evaluate(()=>document.documentElement.scrollWidth>innerWidth);if(overflow)findings.push('Page horizontal overflow at '+viewport.width);
  const checkbox=page.locator('[data-check="SIMRACE-14"]');await checkbox.focus();await page.keyboard.press('Space');if(await checkbox.isChecked()!==true)findings.push('Keyboard selection failed');if(await checkbox.evaluate(e=>document.activeElement===e)!==true)findings.push('Checkbox focus lost after refresh');
  await page.locator('[data-detail="SIMRACE-14"]').click();await page.locator('#detail').waitFor({state:'visible'});
  await page.locator('#inspectStartup').click();await page.locator('#refresh').click({force:true}).catch(()=>{});await page.waitForTimeout(100);
  await page.screenshot({path:path.join(out,`details-${viewport.width}.png`)});
  const close=await page.locator('[data-close="detail"]').boundingBox();if(!close||close.y<0||close.y+close.height>viewport.height)findings.push('Detail close button outside viewport '+viewport.width);
  const use=page.locator('[data-use-program]').first();if(await use.count()){await use.click();if(await page.locator('#detail').isVisible())findings.push('Choose EXE did not close detail');}else await page.keyboard.press('Escape');
  await page.locator('#programPath').fill(fixtureEntry.program);await page.locator('#previewStartup').click();await page.locator('#preview').waitFor({state:'visible'});await page.waitForTimeout(100);
  await page.screenshot({path:path.join(out,`startup-${viewport.width}.png`)});
  const footer=await page.locator('#disableEntries').boundingBox();if(!footer||footer.y<0||footer.y+footer.height>viewport.height)findings.push('Preview actions outside viewport '+viewport.width);
  await page.keyboard.press('Escape');
 }
 fs.writeFileSync(path.join(out,'visual-results.json'),JSON.stringify({viewports:[1920,1366],findings},null,2));
 if(findings.length)throw Error(findings.join('\n'));
 console.log('PASS: real Chromium 1920x1080 / 1366x768, table/detail/preview, no page overflow or clipped close/apply controls, screenshots saved');
}finally{await browser.close()}
