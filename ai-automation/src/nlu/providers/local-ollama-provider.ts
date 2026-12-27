/** Dormant private-host semantic adapter. No listener, owner grant, model pull,
 * credential, cloud fallback or production composition. A future isolated
 * launcher must independently verify exact local model/daemon and no egress. */
import { request } from "node:http";
import type { IncomingMessage, ClientRequest, RequestOptions } from "node:http";
import type { NluProvider, RepairHint } from "../ports.js";
import type { IntentResult, ConversationContext } from "../types.js";
import { invokeProvider, type PlanningTrace } from "../planning-provenance.js";
import { LlmProviderError } from "./errors.js";
import { LlmPlanOutputJsonSchema, LlmPlanOutputSchema, systemPrompt, toIntentResult, userPrompt } from "./llm-schema.js";

// Official v0.40.26 ChatHandler rejects remote-backed explicit local references
// and echoes the request model. Actual daemon/model/egress qualification is separate.
const MODEL = "qwen3.5:9b:local";
const MAX_BODY = 256 * 1024;
const MAX_REQUEST = 64 * 1024;
const DEADLINE_MS = 45_000;
type Reply = { status:number; contentType:string; body:string };
type Send = (body:string,signal:AbortSignal,deadline:number)=>Promise<Reply>;
const failure = () => new LlmProviderError("Yerel Ollama planlayıcısı şu anda kullanılamıyor.",undefined,false);

/** No DNS, proxy, auth, endpoint override, redirect-following or shared agent. */
export function localOllamaRequestOptions(bytes:number): RequestOptions {
  if (!Number.isSafeInteger(bytes)||bytes<1||bytes>MAX_REQUEST) throw failure();
  return {protocol:"http:",hostname:"127.0.0.1",port:11434,path:"/api/chat",
    method:"POST",agent:false,headers:{"Content-Type":"application/json","Content-Length":bytes}};
}

/** Bounded strict JSON before normal JSON.parse; compares decoded object keys.
 * Outer API response and inner model output use same duplicate fence. */
function strictJson(text:string):unknown {
  if(typeof text!=="string"||Buffer.byteLength(text,"utf8")>MAX_BODY)throw failure();
  let pos=0,nodes=0;
  const number=/-?(?:0|[1-9][0-9]*)(?:\.[0-9]+)?(?:[eE][+-]?[0-9]+)?/y;
  function ws(){while(pos<text.length&&(" \t\r\n".includes(text[pos]!)))pos++;}
  function str():string{
    if(text[pos++]!=='"')throw failure();
    const begin=pos-1;
    while(pos<text.length){
      const c=text[pos++]!;
      if(c==='"')return JSON.parse(text.slice(begin,pos));
      if(c==="\\"){if(pos>=text.length)throw failure();pos++;}
      else if(c.charCodeAt(0)<32)throw failure();
    }
    throw failure();
  }
  function value(depth:number):void{
    if(depth>32||++nodes>20000)throw failure();ws();
    const c=text[pos];
    if(c==='"'){str();return;}
    if(c==="{"){
      pos++;ws();const keys=new Set<string>();
      if(text[pos]==="}"){pos++;return;}
      for(;;){
        ws();const k=str();if(keys.has(k))throw failure();keys.add(k);
        ws();if(text[pos++]!==":")throw failure();value(depth+1);ws();
        const sep=text[pos++];if(sep==="}")return;if(sep!==",")throw failure();
      }
    }
    if(c==="["){
      pos++;ws();if(text[pos]==="]"){pos++;return;}
      for(;;){value(depth+1);ws();const sep=text[pos++];if(sep==="]")return;if(sep!==",")throw failure();}
    }
    for(const literal of ["true","false","null"]){if(text.startsWith(literal,pos)){pos+=literal.length;return;}}
    number.lastIndex=pos;const match=number.exec(text);if(!match||!Number.isFinite(Number(match[0])))throw failure();
    pos=number.lastIndex;
  }
  value(0);ws();if(pos!==text.length)throw failure();
  return JSON.parse(text);
}
function record(v:unknown):v is Record<string,unknown>{
  return typeof v==="object"&&v!==null&&!Array.isArray(v);
}
function isJson(v:string):boolean{return /^application\/json(?:\s*;\s*charset=utf-8)?$/i.test(v);}

/** Actual native transport boundary. Timeout/cancellation signal supplied by
 * the whole-operation deadline, covering socket connect and response body. */
function sendLocal(body:string,signal:AbortSignal,deadline:number):Promise<Reply>{
  return new Promise((resolve,reject)=>{
    let req:ClientRequest|undefined,res:IncomingMessage|undefined,settled=false;
    function finish(value?:Reply){
      if(settled)return;settled=true;signal.removeEventListener("abort",abort);
      if(value){resolve(value);return;}
      res?.destroy();req?.destroy();reject(failure());
    }
    function abort(){finish();}
    function live(){
      if(settled)return false;
      if(signal.aborted||performance.now()>=deadline){finish();return false;}
      return true;
    }
    if(!live())return;
    signal.addEventListener("abort",abort,{once:true});
    try{
      req=request(localOllamaRequestOptions(Buffer.byteLength(body,"utf8")),incoming=>{
        if(settled){incoming.destroy();return;}
        res=incoming;
        if(!live())return;
        // Never consume redirect/error bodies. Reject duplicate or encoded
        // content types; bounded raw UTF-8 is the only supported body.
        const types=incoming.rawHeaders.filter((_,i)=>i%2===0&&incoming.rawHeaders[i]!.toLowerCase()==="content-type");
        const type=incoming.headers["content-type"];
        if(incoming.statusCode!==200||types.length!==1||typeof type!=="string"||!isJson(type)
          ||incoming.headers["content-encoding"]!==undefined){finish();return;}
        const chunks:Buffer[]=[];let size=0;
        incoming.on("error",()=>finish());incoming.on("aborted",()=>finish());incoming.on("close",()=>finish());
        incoming.on("data",(chunk:Buffer)=>{
          if(!live())return;
          if(!Buffer.isBuffer(chunk)||chunk.length>MAX_BODY-size){finish();return;}
          size+=chunk.length;chunks.push(chunk);
        });
        incoming.on("end",()=>{
          if(!live())return;
          try{
            const text=new TextDecoder("utf-8",{fatal:true}).decode(Buffer.concat(chunks,size));
            if(live())finish({status:200,contentType:type,body:text});
          }catch{finish();}
        });
      });
      req.on("error",()=>finish());
      if(!live())return;
      req.end(body);
    }catch{finish();}
  });
}

export class LocalOllamaIntentProvider implements NluProvider{
  private readonly send:Send;
  constructor(options:{send?:Send}={}){
    // Only synthetic transport injection is supported; no model/host/runtime
    // configuration is caller-selectable. This is not deployment authority.
    if(Object.keys(options).some(k=>k!=="send")||(options.send!==undefined&&typeof options.send!=="function"))throw failure();
    this.send=options.send??sendLocal;
  }
  async plan(input:string,context?:ConversationContext,repair?:RepairHint,signal?:AbortSignal,trace?:PlanningTrace):Promise<IntentResult>{
    if(signal?.aborted||repair!==undefined||typeof input!=="string"||Buffer.byteLength(input,"utf8")>4096)throw failure();
    const controller=new AbortController();
    const deadline=performance.now()+DEADLINE_MS;
    const abort=()=>controller.abort();
    const ensureLive=()=>{
      if(controller.signal.aborted||signal?.aborted||performance.now()>=deadline){abort();throw failure();}
    };
    let timer:ReturnType<typeof setTimeout>|undefined;
    try{
      if((context?.conversationTurns.length??0)>32)throw failure();
      const user=userPrompt(input,context);
      if(Buffer.byteLength(user,"utf8")>8192)throw failure();
      const body=JSON.stringify({model:MODEL,messages:[
        {role:"system",content:systemPrompt()+"\n\nYalnız geçerli JSON: "+JSON.stringify(LlmPlanOutputJsonSchema)},
        {role:"user",content:user}],format:LlmPlanOutputJsonSchema,stream:false,think:false,
        options:{num_ctx:8192,num_predict:512,temperature:0},keep_alive:0});
      if(Buffer.byteLength(body,"utf8")>MAX_REQUEST)throw failure();
      signal?.addEventListener("abort",abort,{once:true});
      ensureLive();
      timer=setTimeout(abort,Math.max(0,deadline-performance.now()));
      const aborted=new Promise<never>((_resolve,reject)=>controller.signal.addEventListener("abort",()=>reject(failure()),{once:true}));
      const reply=await invokeProvider(trace,"ollama_local",false,
        ()=>{ensureLive();return Promise.race([this.send(body,controller.signal,deadline),aborted]);});
      ensureLive();
      if(reply.status!==200||!isJson(reply.contentType))throw failure();
      const value=strictJson(reply.body);
      ensureLive();
      if(!record(value)||value.model!==MODEL||value.done!==true||
        (value.done_reason!==undefined&&value.done_reason!=="stop")||!record(value.message)
        ||value.message.role!=="assistant"||typeof value.message.content!=="string"
        ||(value.message.tool_calls!==undefined&&(!Array.isArray(value.message.tool_calls)||value.message.tool_calls.length!==0)))throw failure();
      const inner=strictJson(value.message.content);
      ensureLive();
      const parsed=LlmPlanOutputSchema.safeParse(inner);
      ensureLive();
      if(!parsed.success)throw failure();
      const result=toIntentResult(parsed.data,input);
      ensureLive();
      return result;
    }catch{throw failure();}
    finally{
      if(timer!==undefined)clearTimeout(timer);
      signal?.removeEventListener("abort",abort);
      controller.abort();
    }
  }
}
