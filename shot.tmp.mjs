import {chromium} from 'playwright';
const b=await chromium.launch(); const p=await (await b.newContext({viewport:{width:1280,height:900},deviceScaleFactor:1.5})).newPage();
await p.goto('http://127.0.0.1:18200/mojo-status'); await p.waitForTimeout(302000);
await p.getByText('blocked',{exact:true}).waitFor({timeout:12000}); await p.waitForTimeout(1500);
await p.screenshot({path:'examples/status.png',fullPage:true}); await b.close();
