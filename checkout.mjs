import {neon} from '@neondatabase/serverless'
const base='https://ahmiiraj123.github.io/Food-delivery/'
const headers={'Access-Control-Allow-Origin':new URL(base).origin,'Access-Control-Allow-Headers':'authorization,content-type','Access-Control-Allow-Methods':'GET,POST,OPTIONS','Cache-Control':'no-store'}
const reply=(body,status=200)=>Response.json(body,{status,headers})
export default {async fetch(req){
 if(req.method==='OPTIONS')return new Response(null,{headers})
 const key=process.env.STRIPE_TEST_SECRET_KEY
 const enabled=!!key?.startsWith('sk_test_')
 try{
 const sql=neon(process.env.DATABASE_URL)
 if(req.method==='GET'){
 const [row]=await sql`select public.pilot('{"action":"read"}'::jsonb) as catalog`
 return reply({enabled,catalog:row.catalog})
 }
 if(!enabled)return reply({message:'Stripe test payments disabled'},503)
 const stripe=async(path,params,id)=>{
 const res=await fetch('https://api.stripe.com/v1/checkout/sessions'+path,{headers:{Authorization:'Bearer '+key,...(id?{'Idempotency-Key':'bitepilot-'+id}:{})},...(params?{method:'POST',body:new URLSearchParams(params)}:{})})
 if(!res.ok)throw Error()
 return res.json()
 }
 const body=await req.json()
 // A webhook or browser return only supplies an identifier. Retrieve the payment directly.
 const sid=body.session||body.data?.object?.id
 if(sid){
 if(!/^cs_test_[a-zA-Z0-9]+$/.test(sid))return reply({message:'Invalid session'},400)
 const s=await stripe('/'+sid)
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