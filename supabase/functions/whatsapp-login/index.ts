import "jsr:@supabase/functions-js/edge-runtime.d.ts";
import { createClient } from "https://esm.sh/@supabase/supabase-js@2";
const supabaseUrl=Deno.env.get("SUPABASE_URL")!;
const serviceKey=Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!;
const anonKey=Deno.env.get("SUPABASE_ANON_KEY")!;
const allowedOrigins=new Set(["https://africa-connect.zimconnect.workers.dev","http://localhost:8787","http://127.0.0.1:8787"]);
async function hashKey(value:string){const digest=await crypto.subtle.digest("SHA-256",new TextEncoder().encode(value));return Array.from(new Uint8Array(digest)).map(x=>x.toString(16).padStart(2,"0")).join("")}
Deno.serve(async(req:Request)=>{
 const origin=req.headers.get("origin")??"";
 const headers={"Access-Control-Allow-Origin":allowedOrigins.has(origin)?origin:"https://africa-connect.zimconnect.workers.dev","Access-Control-Allow-Headers":"authorization, x-client-info, apikey, content-type","Access-Control-Allow-Methods":"POST, OPTIONS","Vary":"Origin","Content-Type":"application/json"};
 if(req.method==="OPTIONS")return new Response("ok",{headers});
 if(req.method!=="POST")return new Response(JSON.stringify({error:"Method not allowed"}),{status:405,headers});
 try{
  const body=await req.json(),whatsapp=String(body?.whatsapp??"").trim(),password=String(body?.password??""),digits=whatsapp.replace(/[^0-9]/g,"");
  if(digits.length<8||digits.length>15||password.length<8)return new Response(JSON.stringify({error:"Invalid WhatsApp number or password."}),{status:400,headers});
  const forwarded=req.headers.get("cf-connecting-ip")||req.headers.get("x-forwarded-for")?.split(",")[0]?.trim()||"unknown";
  const attemptKey=await hashKey(forwarded+":"+digits);
  const admin=createClient(supabaseUrl,serviceKey,{auth:{persistSession:false,autoRefreshToken:false}});
  const {data:allowed,error:rateError}=await admin.rpc("zim_connect_allow_whatsapp_login",{p_attempt_key:attemptKey});
  if(rateError||allowed!==true)return new Response(JSON.stringify({error:"Too many sign-in attempts. Please wait 15 minutes and try again."}),{status:429,headers});
  const authClient=createClient(supabaseUrl,anonKey,{auth:{persistSession:false,autoRefreshToken:false}});
  const {data:userId,error:lookupError}=await admin.rpc("zim_connect_user_id_for_whatsapp",{p_whatsapp:whatsapp});
  if(lookupError||!userId)return new Response(JSON.stringify({error:"WhatsApp number or password is incorrect."}),{status:401,headers});
  const {data:userResult,error:userError}=await admin.auth.admin.getUserById(userId),email=userResult?.user?.email;
  if(userError||!email)return new Response(JSON.stringify({error:"WhatsApp number or password is incorrect."}),{status:401,headers});
  const {data,error}=await authClient.auth.signInWithPassword({email,password});
  if(error||!data.session)return new Response(JSON.stringify({error:"WhatsApp number or password is incorrect."}),{status:401,headers});
  return new Response(JSON.stringify({access_token:data.session.access_token,refresh_token:data.session.refresh_token,token_type:data.session.token_type,expires_in:data.session.expires_in}),{status:200,headers});
 }catch{return new Response(JSON.stringify({error:"Unable to sign in right now. Please try again."}),{status:400,headers})}
});