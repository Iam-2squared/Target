import { createServer } from 'node:http';
import { handleAsNodeRequest } from 'cloudflare:node';
import handler from './api/index.js';
const server=createServer((req,res)=>{
 Promise.resolve(handler(req,res)).catch(()=>{
   if(!res.headersSent){res.writeHead(503,{'Content-Type':'application/json','Cache-Control':'no-store'});res.end(JSON.stringify({error:'SERVICE_UNAVAILABLE'}));}
   else res.destroy();
 });
});
server.listen(8080);
export default {async fetch(request,env){
 const path=new URL(request.url).pathname;
 if(path==='/api'||path.startsWith('/api/'))return handleAsNodeRequest(8080,request);
 return env.ASSETS.fetch(request);
}};
