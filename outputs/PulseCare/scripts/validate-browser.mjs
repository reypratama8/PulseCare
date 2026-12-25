import {spawn} from 'node:child_process';
import {createServer} from 'node:http';
import fs from 'node:fs/promises';
import path from 'node:path';
import os from 'node:os';
import {fileURLToPath} from 'node:url';
import assert from 'node:assert/strict';

const project=path.resolve(path.dirname(fileURLToPath(import.meta.url)),'..');
const executable=process.env.PULSE_TEST_CHROME;
if(!executable) throw new Error('Set PULSE_TEST_CHROME to an installed Chrome for Testing executable. Only a fresh temporary browser profile is used.');
const profile=await fs.mkdtemp(path.join(os.tmpdir(),'pulsecare-browser-validation-'));
const checks=[],errors=[],network=[];
const server=createServer((request,response)=>{
 response.setHeader('Content-Type','text/html; charset=utf-8');
 response.end('<!doctype html><title>'+ (request.url.startsWith('/b')?'Pinned Beta':'Alpha &lt;script&gt;unsafe&lt;/script&gt;') +'</title><h1>Disposable PulseCare fixture</h1>');
});
await new Promise(resolve=>server.listen(0,'127.0.0.1',resolve));
const base='http://127.0.0.1:'+server.address().port;
const child=spawn(executable,['--headless=new','--remote-debugging-pipe','--user-data-dir='+profile,'--no-first-run','--no-default-browser-check','--disable-background-networking','--host-resolver-rules=MAP * ~NOTFOUND, EXCLUDE localhost, EXCLUDE 127.0.0.1','--disable-sync','--disable-component-update','--enable-unsafe-extension-debugging'],{stdio:['ignore','pipe','pipe','pipe','pipe']});
let id=0,buffer='',diagnostics='',dialogAccepted=false,session;
const pending=new Map();child.stdout.resume();child.stderr.on('data',b=>{diagnostics=(diagnostics+b).slice(-10000)});
function cdp(method,params={},sessionId){return new Promise((resolve,reject)=>{const seq=++id;const timer=setTimeout(()=>{pending.delete(seq);reject(new Error('Timeout: '+method));},12000);pending.set(seq,{resolve,reject,timer});child.stdio[3].write(JSON.stringify({id:seq,method,params,...sessionId?{sessionId}:{}})+'\0');});}
child.stdio[4].on('data',b=>{buffer+=b;let n;while((n=buffer.indexOf('\0'))>=0){const raw=buffer.slice(0,n);buffer=buffer.slice(n+1);if(!raw)continue;const m=JSON.parse(raw),p=pending.get(m.id);if(p){clearTimeout(p.timer);pending.delete(m.id);m.error?p.reject(new Error(JSON.stringify(m.error))):p.resolve(m.result);}else if(m.method==='Page.javascriptDialogOpening'){cdp('Page.handleJavaScriptDialog',{accept:dialogAccepted},m.sessionId).catch(e=>errors.push(e.message));}else if(m.method==='Runtime.exceptionThrown'){errors.push(m.params.exceptionDetails.text);}else if(m.method==='Network.requestWillBeSent'){network.push(m.params.request.url);}}});
async function evaluate(expression){const r=await cdp('Runtime.evaluate',{expression,returnByValue:true,awaitPromise:true},session);if(r.exceptionDetails)throw new Error(JSON.stringify(r.exceptionDetails));return r.result.value;}
async function until(expression){const deadline=Date.now()+7000;while(Date.now()<deadline){if(await evaluate(expression))return;await new Promise(r=>setTimeout(r,50));}throw new Error('Condition not reached: '+expression);}
async function click(expression){const r=await evaluate(`(()=>{const e=${expression};if(!e)throw Error('Control missing');e.scrollIntoView({block:'center'});const r=e.getBoundingClientRect();return {x:r.x+r.width/2,y:r.y+r.height/2}})()`);await cdp('Input.dispatchMouseEvent',{type:'mousePressed',button:'left',clickCount:1,...r},session);await cdp('Input.dispatchMouseEvent',{type:'mouseReleased',button:'left',clickCount:1,...r},session);}
async function search(text){await click('document.getElementById("search")');await evaluate('document.getElementById("search").select()');if(text)await cdp('Input.insertText',{text},session);else {await cdp('Input.dispatchKeyEvent',{type:'rawKeyDown',key:'Backspace',code:'Backspace',windowsVirtualKeyCode:8},session);await cdp('Input.dispatchKeyEvent',{type:'keyUp',key:'Backspace',code:'Backspace',windowsVirtualKeyCode:8},session);}}
function row(url,index=0){return `[...document.querySelectorAll('#tabs li')].filter(e=>e.querySelector('.url').textContent===${JSON.stringify(url)})[${index}].querySelector('input')`;}
let version;
try {
 version=await cdp('Browser.getVersion');
 const loaded=await cdp('Extensions.loadUnpacked',{path:path.join(project,'BrowserCare')});
 const popupURL=`chrome-extension://${loaded.id}/popup.html`;
 const target=await cdp('Target.createTarget',{url:popupURL,newWindow:true,width:700,height:800});
 session=(await cdp('Target.attachToTarget',{targetId:target.targetId,flatten:true})).sessionId;
 await cdp('Page.enable',{},session);await cdp('Runtime.enable',{},session);await cdp('Network.enable',{},session);
 await until('document.readyState==="complete" && document.querySelectorAll("#tabs li").length>0');
 checks.push('Unpacked extension loads in real Chrome for Testing; popup queries live tabs');
 const fixtures=await evaluate(`(async()=>{window.fixtureTabs=await Promise.all([chrome.tabs.create({url:${JSON.stringify(base+'/a')},active:false}),chrome.tabs.create({url:${JSON.stringify(base+'/a')},active:false}),chrome.tabs.create({url:${JSON.stringify(base+'/a?q=2')},active:false}),chrome.tabs.create({url:${JSON.stringify(base+'/b')},active:false,pinned:true})]);return fixtureTabs.map(t=>t.id)})()`);
 await until('Promise.all(fixtureTabs.map(t=>chrome.tabs.get(t.id))).then(tabs=>tabs.every(t=>t.status==="complete"))');
 assert.equal(await evaluate('chrome.tabs.get(fixtureTabs[0].id).then(t=>t.title)'), 'Alpha <script>unsafe</script>');checks.push('Disposable HTTP fixtures load with the expected literal hostile-looking title');
 await click('document.getElementById("refresh")');await until(`document.querySelectorAll('#tabs li').length>=6`);
 assert.equal(await evaluate('document.querySelectorAll("#tabs input:checked").length'),0);checks.push('Refresh lists tabs without preselecting them');
 await search('/b');await until('document.querySelectorAll("#tabs li").length===1');checks.push('Search filters the rendered live-tab list');
 await search('');await until('document.querySelectorAll("#tabs li").length>=6');
 await click('document.getElementById("duplicates")');await until('document.querySelectorAll("#tabs li").length===2');checks.push('Exact duplicate URL filtering preserves different query strings');
 assert.equal(await evaluate('document.querySelectorAll("#tabs script").length'),0);checks.push('Tab titles render as text, without injecting markup');
 await evaluate('window.realDiscard=chrome.tabs.discard;window.discardCalls=0;chrome.tabs.discard=async(id)=>{window.discardCalls++;await new Promise(r=>setTimeout(r,250));return window.realDiscard(id)}');
 await click(row(base+'/a',1));await click('document.getElementById("discard")');
 assert.equal(await evaluate('document.getElementById("discard").disabled && document.getElementById("close").disabled'),true);
 await click('document.getElementById("discard")');
 await until('document.getElementById("status").textContent.includes("1 tabs discarded")');
 assert.equal(await evaluate(`chrome.tabs.get(${fixtures[1]}).then(t=>t.discarded)`),true);checks.push('Discard calls the real tabs API and releases an inactive fixture tab');
 assert.equal(await evaluate('window.discardCalls'),1);await evaluate('chrome.tabs.discard=window.realDiscard');checks.push('Busy controls prevent duplicate discard requests');
 await click('document.getElementById("duplicates")');await click(row(base+'/b'));await click('document.getElementById("discard")');
 await until('document.getElementById("status").textContent.includes("0 tabs discarded")');assert.equal(await evaluate(`chrome.tabs.get(${fixtures[3]}).then(t=>t.discarded)`),false);checks.push('Pinned fixture tabs are protected from discard');
 await click(row(popupURL));await click('document.getElementById("discard")');await until('document.getElementById("status").textContent.includes("0 tabs discarded")');assert.equal(await evaluate('document.getElementById("status").textContent.includes("failed")'),false);checks.push('The active popup tab is protected from discard');
 await click(row(base+'/a',1));dialogAccepted=false;await click('document.getElementById("close")');
 assert.equal(await evaluate(`chrome.tabs.get(${fixtures[1]}).then(t=>t.id)`),fixtures[1]);checks.push('Cancelling the native confirmation preserves the selected fixture tab');
 dialogAccepted=true;await click('document.getElementById("close")');
 await until(`chrome.tabs.query({}).then(tabs=>!tabs.some(t=>t.id===${fixtures[1]}))`);
 assert.equal(await evaluate(`chrome.tabs.get(${fixtures[0]}).then(t=>t.id)`),fixtures[0]);checks.push('Confirmed close removes only the selected disposable tab');
 await click(row(base+'/a?q=2'));await evaluate(`chrome.tabs.remove(${fixtures[2]})`);await click('document.getElementById("discard")');await until('document.getElementById("status").textContent.includes("1 failed:")');checks.push('A tab closed externally produces an explicit discard failure');
 await evaluate('window.realQuery=chrome.tabs.query;chrome.tabs.query=async()=>{throw new Error("fixture query failure")}');
 await click('document.getElementById("refresh")');await until('document.getElementById("status").textContent.includes("fixture query failure")');
 assert.equal(await evaluate('document.querySelectorAll("#tabs li").length'),0,'Failed query must not leave stale actionable tabs');checks.push('Query failures clear stale rows and expose an error');assert.equal(await evaluate('document.getElementById("discard").disabled && document.getElementById("close").disabled'),true);checks.push('Failed tab queries disable destructive actions');
 await evaluate('chrome.tabs.query=window.realQuery');await click('document.getElementById("refresh")');await until('document.querySelectorAll("#tabs li").length>0');checks.push('Refresh recovers after an API failure');
 assert.deepEqual(errors,[]);checks.push('No uncaught popup exceptions');
 const screenshot=await cdp('Page.captureScreenshot',{format:'png'},session);await fs.writeFile(path.join(project,'dist/browser-validation.png'),Buffer.from(screenshot.data,'base64'));
} catch(e){errors.push(e.message);if(session){try{errors.push('Popup state: '+JSON.stringify(await evaluate('({search:document.getElementById("search")?.value,status:document.getElementById("status")?.textContent,rows:document.querySelectorAll("#tabs li").length})')))}catch{}}process.exitCode=1;}
finally {
 const report={browser:version?.product,isolatedProfile:true,fixtureOrigin:base,checks,errors,externalPopupRequests:network.filter(url=>!url.startsWith(base)&&!url.startsWith('chrome-extension://')&&!url.startsWith('data:')),diagnostics:errors.length?diagnostics:undefined};
 console.log(JSON.stringify(report,null,2));
 try{await cdp('Browser.close')}catch{}child.kill();server.close();
 await new Promise(resolve=>{if(child.exitCode!==null)resolve();else {child.once('exit',resolve);setTimeout(resolve,3000)}});
 for(const p of pending.values())clearTimeout(p.timer);
 await fs.rm(profile,{recursive:true,force:true});
}
