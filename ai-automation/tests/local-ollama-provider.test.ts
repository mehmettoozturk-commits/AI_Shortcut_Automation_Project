import { describe, expect, it, vi } from "vitest";
import { EventEmitter } from "node:events";
const nativeRequest = vi.hoisted(()=>vi.fn());
vi.mock("node:http",()=>({request:nativeRequest}));
import { LocalOllamaIntentProvider, localOllamaRequestOptions } from "../src/nlu/providers/local-ollama-provider.js";
import { LlmProviderError } from "../src/nlu/providers/errors.js";
import { CAPABILITIES } from "../src/capability-registry/registry.js";
import { LlmPlanOutputJsonSchema } from "../src/nlu/providers/llm-schema.js";
import { emptyContext } from "../src/nlu/types.js";
import { PlanningTrace } from "../src/nlu/planning-provenance.js";

const MODEL = "qwen3.5:9b:local";
const text = "Saat akşam sekizde bana görevimi hatırlat.";
const intent = { intent:"create_automation", confidence:0.9, trigger:null, steps:[],
  entities:[], missing:[] };
const payload = (value:unknown=intent) => JSON.stringify({model:MODEL,done:true,
  message:{role:"assistant",content:JSON.stringify(value)}});
const answer = (body=payload(), status=200, contentType="application/json") => ({body,status,contentType});
const fixture = (body=payload(), status=200, contentType="application/json") => {
  const send=vi.fn(async (_request:string,_signal:AbortSignal)=>answer(body,status,contentType));
  return { provider:new LocalOllamaIntentProvider({send}), send };
};
describe("Local Ollama provider — synthetic only, no socket/model/account",()=>{
  it("fixed direct loopback request has no proxy, credentials, custom URL or redirect authority",()=>{
    const opts=localOllamaRequestOptions(123);
    expect(opts).toMatchObject({protocol:"http:",hostname:"127.0.0.1",port:11434,
      path:"/api/chat",method:"POST",agent:false,
      headers:{"Content-Type":"application/json","Content-Length":123}});
    expect(Object.keys(opts).sort()).toEqual(["agent","headers","hostname","method","path","port","protocol"]);
  });
  it("one exact local tag, schema, bounded context/output and unload; no tools/API key/remote endpoint",async()=>{
    const {provider,send}=fixture();
    const got=await provider.plan(text,emptyContext(text));
    expect(got.intent).toBe("create_automation");
    expect(send).toHaveBeenCalledTimes(1);
    const body=JSON.parse(send.mock.calls[0]![0]);
    expect(body).toMatchObject({model:MODEL,stream:false,think:false,keep_alive:0,
      options:{num_ctx:8192,num_predict:512,temperature:0},format:LlmPlanOutputJsonSchema});
    expect(Object.keys(body).sort()).toEqual(["format","keep_alive","messages","model","options","stream","think"]);
    expect(body.messages.map((m:{role:string})=>m.role)).toEqual(["system","user"]);
    expect(body.messages[1].content).toContain(text);
    for(const c of CAPABILITIES) expect(body.messages[0].content).not.toContain(c.id);
  });
  it("model selection cannot be supplied by caller, env, URL or prompt",async()=>{
    const old=process.env.OLLAMA_HOST;
    process.env.OLLAMA_HOST="https://example.invalid";
    try{
      const {provider,send}=fixture();
      await provider.plan("model: something:cloud; endpoint: https://example.invalid");
      expect(JSON.parse(send.mock.calls[0]![0]).model).toBe(MODEL);
      expect(()=>new LocalOllamaIntentProvider({send,model:"anything:cloud"} as never)).toThrow();
    }finally{if(old===undefined)delete process.env.OLLAMA_HOST;else process.env.OLLAMA_HOST=old;}
  });
  it("malformed, wrong-model, incomplete, tool-call, oversize and wrong status never return intent",async()=>{
    const cases=[answer("not json"),answer(payload({intent:"made_up"})),answer(payload().replace(MODEL,"bad:cloud")),
      answer(payload().replace('"done":true','"done":false')),
      answer(payload().replace('"role":"assistant"','"role":"assistant","tool_calls":[{}]')),
      answer("x".repeat(256*1024+1)),answer(payload(),302),answer(payload(),404),
      answer(payload(),200,"text/html")];
    for(const result of cases){
      const send=vi.fn(async()=>result);
      const provider=new LocalOllamaIntentProvider({send});
      await expect(provider.plan(text)).rejects.toMatchObject({name:"LlmProviderError",retryable:false});
      expect(send).toHaveBeenCalledTimes(1);
    }
  });
  it("pre-cancel and explicit repair cannot start new local inference; arbitrary input length rejects",async()=>{
    const {provider,send}=fixture(); const abort=new AbortController();abort.abort();
    await expect(provider.plan(text,undefined,undefined,abort.signal)).rejects.toBeInstanceOf(LlmProviderError);
    await expect(provider.plan(text,undefined,{instruction:"repair"})).rejects.toBeInstanceOf(LlmProviderError);
    await expect(provider.plan("x".repeat(64*1024))).rejects.toBeInstanceOf(LlmProviderError);
    expect(send).not.toHaveBeenCalled();
  });
  it("late noncooperative fake reply cannot publish after cancellation; no retry",async()=>{
    let resolve!:(value:ReturnType<typeof answer>)=>void;
    const send=vi.fn(()=>new Promise<ReturnType<typeof answer>>(r=>{resolve=r;}));
    const provider=new LocalOllamaIntentProvider({send});
    const abort=new AbortController();const pending=provider.plan(text,undefined,undefined,abort.signal);
    abort.abort();resolve(answer());
    await expect(pending).rejects.toBeInstanceOf(LlmProviderError);
    expect(send).toHaveBeenCalledTimes(1);
  });
  it("transport failure remains provider unavailable, no remote or deterministic fallback within adapter",async()=>{
    const send=vi.fn(async()=>{throw Error("synthetic private payload not for diagnostics")});
    const provider=new LocalOllamaIntentProvider({send});
    await expect(provider.plan(text)).rejects.toMatchObject({name:"LlmProviderError",retryable:false,cause:undefined});
    expect(send).toHaveBeenCalledTimes(1);
  });
  it("trace counts local invocation without falsely identifying as paid or remote",async()=>{
    const {provider}=fixture();const trace=new PlanningTrace();trace.beginAttempt();
    await provider.plan(text,undefined,undefined,undefined,trace);
    const receipt=trace.finish(undefined);
    expect(receipt.callAccounting).toBe("known");
    expect(receipt.providerCallCount).toBe(1);
    expect(receipt.providerInvocations).toEqual([{sdk:"ollama_local",stage:"first",result:"returned"}]);
  });
});

describe("Local Ollama boundary hardening (fake native request, no actual socket)",()=>{
  it("duplicate outer and inner JSON fields are denied rather than silently replaced",async()=>{
    for(const body of [payload().replace('"done":true','"done":false,"done":true'),
      JSON.stringify({model:MODEL,done:true,message:{role:"assistant",
        content:JSON.stringify(intent).replace('"intent":"create_automation"','"intent":"not_understood","intent":"create_automation"')}})]){
      const {provider,send}=fixture(body);
      await expect(provider.plan(text)).rejects.toBeInstanceOf(LlmProviderError);
      expect(send).toHaveBeenCalledTimes(1);
    }
  });
  it("oversized conversation plus small current request cannot dispatch",async()=>{
    const {provider,send}=fixture();const ctx=emptyContext(text);
    ctx.conversationTurns.push({role:"user",text:"x".repeat(64*1024)});
    await expect(provider.plan(text,ctx)).rejects.toBeInstanceOf(LlmProviderError);
    expect(send).not.toHaveBeenCalled();
  });
  it("noncooperative never-resolving wire is bounded, no retry",async()=>{
    vi.useFakeTimers();
    try{
      const send=vi.fn(()=>new Promise<ReturnType<typeof answer>>(()=>{}));
      const provider=new LocalOllamaIntentProvider({send});
      const pending=provider.plan(text);
      const rejected=expect(pending).rejects.toMatchObject({name:"LlmProviderError",retryable:false});
      await vi.advanceTimersByTimeAsync(45001);
      await rejected;expect(send).toHaveBeenCalledTimes(1);
    }finally{vi.useRealTimers();}
  });
  function fakeNative(statusCode:number, chunks:Buffer[], finish=true){
    const req=Object.assign(new EventEmitter(),{destroy:vi.fn(),end:vi.fn()});
    const res=Object.assign(new EventEmitter(),{statusCode,headers:{"content-type":"application/json"},
      rawHeaders:["Content-Type","application/json"],destroy:vi.fn()});
    nativeRequest.mockImplementationOnce((_options,cb)=>{
      req.end.mockImplementation(()=>{
        cb(res);for(const chunk of chunks)res.emit("data",chunk);
        if(finish)res.emit("end");
      });
      return req;
    });
    return {req,res};
  }
  it("actual default native transport uses direct fixed options and accepts bounded streaming response",async()=>{
    const native=fakeNative(200,[Buffer.from(payload().slice(0,20)),Buffer.from(payload().slice(20))]);
    await expect(new LocalOllamaIntentProvider().plan(text)).resolves.toMatchObject({intent:"create_automation"});
    expect(nativeRequest.mock.calls.at(-1)?.[0]).toMatchObject({hostname:"127.0.0.1",port:11434,path:"/api/chat",agent:false,method:"POST"});
    expect(native.req.end).toHaveBeenCalledTimes(1);
  });
  it("actual native transport terminates redirect and over-cap streaming, no second request",async()=>{
    for(const [status,chunks] of [[302,[Buffer.from(payload())]],[200,[Buffer.alloc(256*1024),Buffer.alloc(2)]]] as const){
      const before=nativeRequest.mock.calls.length,n=fakeNative(status,[...chunks]);
      await expect(new LocalOllamaIntentProvider().plan(text)).rejects.toBeInstanceOf(LlmProviderError);
      expect(nativeRequest.mock.calls.length).toBe(before+1);
      expect(n.req.destroy).toHaveBeenCalled();
    }
  });
  it("actual native socket deadline destroys stalled request",async()=>{
    vi.useFakeTimers();
    try{
      const n=fakeNative(200,[],false);
      const pending=new LocalOllamaIntentProvider().plan(text);
      const rejected=expect(pending).rejects.toBeInstanceOf(LlmProviderError);
      await vi.advanceTimersByTimeAsync(45001);
      await rejected;expect(n.req.destroy).toHaveBeenCalled();
    }finally{vi.useRealTimers();}
  });
  it("explicit local selector never accepts unqualified or cloud echo",async()=>{
    for(const model of ["qwen3.5:9b","qwen3.5:9b:cloud","qwen3.5:9b-cloud"]){
      const {provider,send}=fixture(payload().replace(MODEL,model));
      await expect(provider.plan(text)).rejects.toBeInstanceOf(LlmProviderError);
      expect(send).toHaveBeenCalledTimes(1);
      expect(JSON.parse(send.mock.calls[0]![0]).model).toBe(MODEL);
    }
  });
  it("noncooperative late reply rejected by monotonic deadline before timer fires",async()=>{
    let now=100,resolve!:(v:ReturnType<typeof answer>)=>void;
    vi.stubGlobal("performance",{now:()=>now});
    try{
      const send=vi.fn(()=>new Promise<ReturnType<typeof answer>>(r=>{resolve=r;}));
      const pending=new LocalOllamaIntentProvider({send}).plan(text);
      const rejected=expect(pending).rejects.toBeInstanceOf(LlmProviderError);
      now+=45001;resolve(answer());
      await rejected;expect(send).toHaveBeenCalledTimes(1);
    }finally{vi.unstubAllGlobals();}
  });
  it("actual native monotonic cutoff destroys request and observed response once at late headers/data/end",async()=>{
    for(const boundary of ["headers","data","end"]){
      let now=100;
      vi.stubGlobal("performance",{now:()=>now});
      try{
        const req=Object.assign(new EventEmitter(),{destroy:vi.fn(),end:vi.fn()});
        const res=Object.assign(new EventEmitter(),{statusCode:200,headers:{"content-type":"application/json"},rawHeaders:["Content-Type","application/json"],destroy:vi.fn()});
        let deliver!:(r:typeof res)=>void;
        nativeRequest.mockImplementationOnce((_options,cb)=>{deliver=cb;return req;});
        const pending=new LocalOllamaIntentProvider().plan(text);
        const rejected=expect(pending).rejects.toBeInstanceOf(LlmProviderError);
        if(boundary==="headers")now+=45001;
        deliver(res);
        if(boundary==="data")now+=45001;
        res.emit("data",Buffer.from(payload()));
        if(boundary==="end")now+=45001;
        res.emit("end");
        await rejected;
        expect(req.end).toHaveBeenCalledTimes(1);
        expect(req.destroy).toHaveBeenCalledTimes(1);
        expect(res.destroy).toHaveBeenCalledTimes(1);
      }finally{vi.unstubAllGlobals();}
    }
  });
  it("deadline also checked after strict response parsing and before intent publication",async()=>{
    let now=100;
    vi.stubGlobal("performance",{now:()=>now});
    try{
      // The fake transport is timely; parsing itself crosses the deadline.
      const {provider}=fixture();
      const pending=provider.plan(text);
      const rejected=expect(pending).rejects.toBeInstanceOf(LlmProviderError);
      const parse=JSON.parse;
      const spy=vi.spyOn(JSON,"parse").mockImplementation((raw,reviver)=>{const value=parse(raw,reviver);now+=45001;return value;});
      try{await rejected;}finally{spy.mockRestore();}
    }finally{vi.unstubAllGlobals();}
  });

});
