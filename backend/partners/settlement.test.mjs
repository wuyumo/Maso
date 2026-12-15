import test from 'node:test';
import assert from 'node:assert/strict';
import { DatabaseSync } from 'node:sqlite';
import { readFileSync } from 'node:fs';
import worker,{storeTransaction} from './worker.mjs';

test('first-payment reconciliation, retries and refund reversal', async () => {
 const db=new DatabaseSync(':memory:');
 db.exec(readFileSync(new URL('./migrations/0001_partners.sql',import.meta.url),'utf8'));
 db.exec("INSERT INTO partner_partners VALUES('p','fixture','p',0); INSERT INTO partner_codes VALUES('CODE','p','active',0,NULL);");
 const insertChain=(original,environment,age)=>{
  db.prepare("INSERT INTO partner_attributions VALUES(?,?, 'CODE',0,2000)").run(original,original);
  db.prepare("INSERT INTO partner_transactions (id,original,environment,product,purchased,trial,amount,currency,received) VALUES(?,?,?,'com.yumowu.maso.pro.yearly',?,0,23990,'USD',0)").run(original,original,environment,Date.now()-age*86400000);
 };
 for(const [id,env,age] of [['one','Production',32],['two','Production',31],['sandbox','Sandbox',40],['new','Production',2]])insertChain(id,env,age);
 const env={ADMIN_SECRET:crypto.randomUUID(), DB:{prepare(sql){return {bind(...args){const st=db.prepare(sql);return {first:()=>st.get(...args),all:()=>({results:st.all(...args)}),run:()=>st.run(...args)};}};}}};
 const input={original:'one',transaction:'one',reference:'fixture-line',netMinor:2021,grossMinor:2399,product:'com.yumowu.maso.pro.yearly',currency:'USD'};
 const post=(changes={},key=env.ADMIN_SECRET)=>worker.fetch(new Request('https://example.test/api/admin/settle',{method:'POST',headers:{Authorization:'Bearer '+key},body:JSON.stringify({...input,...changes})}),env);
 assert.equal((await post({},'')).status,401);
 assert.deepEqual(await (await post({preview:true})).json(),{ok:true,status:'preview',commissionMinor:404});
 assert.equal(db.prepare('SELECT count(*) AS n FROM partner_settlements').get().n,0);
 for(const bad of [{transaction:'renewal'},{original:'sandbox',transaction:'sandbox'},{original:'new',transaction:'new'},{grossMinor:500},{currency:'EUR'},{netMinor:-1}])assert.equal((await post(bad)).status,400);
 for(let i=0;i<2;i++)assert.equal((await (await post()).json()).status,'eligible');
 for(const conflict of [{netMinor:1920},{original:'two',transaction:'two'}])assert.equal((await post(conflict)).status,409);
 assert.equal(db.prepare('SELECT count(*) AS n FROM partner_settlements').get().n,1);
 await storeTransaction({transactionId:'one',originalTransactionId:'one',environment:'Production',productId:input.product,purchaseDate:Date.now()-32*86400000,revocationDate:Date.now(),price:23990,currency:'USD'},env);
 assert.equal(db.prepare('SELECT status FROM partner_settlements').get().status,'reversed');
 assert.equal((await post()).status,400);
 db.close();
});
