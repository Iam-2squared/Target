// Build existing app assets and retain Vercel's static security headers where present.
const {execFileSync}=require('node:child_process');
const fs=require('node:fs');
execFileSync('npm',['run','build'],{stdio:'inherit',shell:process.platform==='win32'});
if(fs.existsSync('vercel.json')){
 const cfg=JSON.parse(fs.readFileSync('vercel.json','utf8'));
 const root=cfg.headers?.find(x=>x.source==='/(.*)');
 if(root)fs.writeFileSync('dist/_headers','/*\n'+root.headers.map(x=>'  '+x.key+': '+x.value).join('\n')+'\n');
}
