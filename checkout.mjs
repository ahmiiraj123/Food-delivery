import {createHmac,timingSafeEqual} from 'node:crypto'
export function verified(raw,sig,secret){
 const fields=sig.split(',').map(x=>x.trim().split('='))
 const stamp=fields.find(([k])=>k==='t')?.[1]
 if(!/^\d+$/.test(stamp)||Math.abs(Date.now()/1000-Number(stamp))>300)return false
 const digest=createHmac('sha256',secret).update(stamp+'.'+raw).digest()
 return fields.some(([k,v])=>k==='v1'&&/^[0-9a-f]{64}$/.test(v)&&timingSafeEqual(digest,Buffer.from(v,'hex')))
}
import {neon} from '@neondatabase/serverless'
const base='https://ahmiiraj123.github.io/Food-delivery/'
const headers={'Access-Control-Allow-Origin':new URL(base).origin,'Access-Control-Allow-Headers':'authorization,content-type','Access-Control-Allow-Methods':'GET,POST,OPTIONS','Cache-Control':'no-store'}
const reply=(body,status=200)=>Response.json(body,{status,headers})
const vapid=()=>process.env.VAPID_PUBLIC_KEY&&process.env.VAPID_PRIVATE_KEY&&process.env.VAPID_SUBJECT?process.env.VAPID_PUBLIC_KEY:null
async function dispatch(sql){
 const push=await import('web-push')
 push.setVapidDetails(process.env.VAPID_SUBJECT,vapid(),process.env.VAPID_PRIVATE_KEY)
 const batch=await sql`delete from push_queue where id in(select id from push_queue order by id limit 12 for update skip locked) returning actor,created`
 for(const job of batch){
 let devices=await sql`select endpoint,keys from web_devices where actor=${job.actor}`
 for(const d of devices){
 try{await push.sendNotification(d,JSON.stringify({type:'order'}),{TTL:120,timeout:5000})}
 catch(e){if([404,410].includes(e.statusCode))await sql`delete from web_devices where endpoint=${d.endpoint}`
 else if(Date.now()-Date.parse(job.created)<120000)await sql`insert into push_queue(actor,created) values(${job.actor},${job.created})`}
 }
 }
}
export default {async fetch(req){
 if(req.method==='OPTIONS')return new Response(null,{headers})
 const key=process.env.STRIPE_TEST_SECRET_KEY
 const secret=process.env.STRIPE_WEBHOOK_SECRET
 const enabled=!!key?.startsWith('sk_test_')&&!!secret?.startsWith('whsec_')
 try{
 const sql=neon(process.env.DATABASE_URL)
 if(req.method==='GET'){
 const [row]=await sql`select public.pilot('{"action":"read"}'::jsonb) as catalog`
 return reply({enabled,vapid:vapid(),catalog:row.catalog})
 }
 if(new URL(req.url).pathname==='/dispatch'){
 if(!vapid())return reply({enabled:false},503)
 const check=await fetch('https://ep-snowy-mouse-bg1lw6zo.apirest.c-9.eu-central-1.aws.neon.tech/neondb/rest/v1/rpc/pilot',{method:'POST',headers:{Authorization:req.headers.get('Authorization')||'','Content-Type':'application/json'},body:JSON.stringify({p:{action:'read'}})})
 if(!check.ok||!(await check.json()).uid)return reply({},401)
 await dispatch(sql);return reply({ok:true})
 }
 if(!enabled)return reply({message:'Stripe test payments disabled'},503)
 const stripe=async(path,params,id)=>{
 const res=await fetch('https://api.stripe.com/v1/checkout/sessions'+path,{headers:{Authorization:'Bearer '+key,...(id?{'Idempotency-Key':'bitepilot-'+id}:{})},...(params?{method:'POST',body:new URLSearchParams(params)}:{})})
 if(!res.ok)throw Error()
 return res.json()
 }
 const raw=await req.text(),sig=req.headers.get('stripe-signature')
 if(raw.length>300000)return reply({},413)
 const body=JSON.parse(raw)
 if(body.type||body.data||sig){
 if(!sig||!verified(raw,sig,secret)||body.livemode!==false)return reply({},400)
 if(!['checkout.session.completed','checkout.session.expired','checkout.session.async_payment_failed','checkout.session.async_payment_succeeded'].includes(body.type))return reply({received:true})
 delete body.session
 }
 // A webhook or browser return only supplies an identifier. Retrieve the payment directly.
 const sid=body.session||body.data?.object?.id
 if(sid){
 if(!/^cs_test_[a-zA-Z0-9]+$/.test(sid))return reply({message:'Invalid session'},400)
 const s=await stripe('/'+sid)
 if(s.livemode===false&&s.currency==='gbp'&&s.metadata?.bitepilot&&s.payment_status!=='paid'&&(s.status==='expired'||body.type==='checkout.session.async_payment_failed')){
 await sql`with closed as (update orders set status='Cancelled' where request_key=${s.metadata.bitepilot}::uuid and status='Awaiting payment' and total=${s.amount_total} returning id) update payments set status='Failed',provider_ref=${sid} where order_id in(select id from closed) and method='Stripe'`
 return reply({received:true})
 }
 if(s.livemode||s.currency!=='gbp'||s.payment_status!=='paid'||!s.metadata?.bitepilot)return reply({message:'Payment pending'},409)
 const rows=await sql`with confirmed as (update orders set status='Placed' where request_key=${s.metadata.bitepilot}::uuid and status='Awaiting payment' and total=${s.amount_total} returning id) update payments set status='Paid',provider_ref=${sid} where order_id in (select id from confirmed) and method='Stripe' returning order_id`
 return reply({received:true})
 }
 const check=await fetch('https://ep-snowy-mouse-bg1lw6zo.apirest.c-9.eu-central-1.aws.neon.tech/neondb/rest/v1/rpc/pilot',{method:'POST',headers:{Authorization:req.headers.get('Authorization')||'','Content-Type':'application/json'},body:JSON.stringify({p:{action:'read'}})})
 if(!check.ok)return reply({message:'Sign in again'},401)
 const data=await check.json()
 const order=data.orders?.find(o=>o.id===body.id&&o.status==='Awaiting payment')
 if(data.role!=='customer'||!order)return reply({message:'Order unavailable'},403)
 const [row]=await sql`select request_key from orders where id=${body.id} and status='Awaiting payment'`
 const session=await stripe('',{mode:'payment','payment_method_types[0]':'card',success_url:base+'?session={CHECKOUT_SESSION_ID}',cancel_url:base+'?cancel=1','metadata[bitepilot]':row.request_key,'line_items[0][quantity]':1,'line_items[0][price_data][currency]':'gbp','line_items[0][price_data][unit_amount]':order.total,'line_items[0][price_data][product_data][name]':'Bitepilot order #'+order.id},row.request_key)
 return reply({url:session.url})
 }catch{return reply({message:'Checkout service unavailable'},502)}
}}
