/* Lyn-Tcl: operators and commands of Tcl that conditions and values of a component use (see lib/lyn/flow.tcl). What
   they do on the server is in lib/lyn/ssr.tcl (tcl_op). */
window.__lynT=window.__lynT||(()=>{

// The runtime's maps keep the order of their keys, as a dict does: a plain object lists whole numbers first
let maps=null;
if(window.__lyn)window.__lyn.extend('tclops',({php})=>{maps=php;return{};});
const pairs=(o)=>(maps?maps.ownKeys(o):Object.keys(o)).flatMap((k)=>[k,o[k]]);
// An element of a list as Tcl writes it: in braces when it has spaces and the like, with backslashes where braces can't do it
const el=(v,i)=>{const t=s(v);if(t==='')return'{}';let d=0,must=false,brace=/^["{]|[\s$;[\\]/.test(t)||(i===0&&t[0]==='#');for(let j=0;j<t.length;j++){const c=t[j];if(c==='{')d++;else if(c==='}'){if(--d<0)must=true;}else if(c==='\\'){const x=t[++j];if(x===undefined||x==='\n')must=true;}}if(d!==0)must=true;if(!must&&!brace&&!/[\]"]/.test(t))return t;return brace&&!must?'{'+t+'}':t.replace(/[\s{}[\]$;\\"]|^#/g,(c)=>({'\n':'\\n','\t':'\\t','\r':'\\r','\v':'\\v','\f':'\\f'}[c]||'\\'+c));};
// A value as Tcl text
const s=(v)=>v===null||v===undefined?'':v===true?'1':v===false?'0':Array.isArray(v)?v.map(el).join(' '):typeof v==='object'?pairs(v).map(el).join(' '):String(v);
const NUM=/^\s*[+-]?(?:0[xX][0-9a-fA-F]+|(?:\d+\.?\d*|\.\d+)(?:[eE][+-]?\d+)?)\s*$/;
const isNum=(v)=>typeof v==='number'||typeof v==='boolean'||(typeof v==='string'&&NUM.test(v));
const n=(v)=>{if(!isNum(v))throw new Error('expected a number but got "'+s(v)+'"');return Number(v);};
const b=(v)=>{if(typeof v==='boolean')return v;if(isNum(v))return Number(v)!==0;const t=s(v).trim().toLowerCase();if(/^(t(rue?)?|y(es?)?|on)$/.test(t))return true;if(/^(f(a(l(se?)?)?)?|n(o)?|of(f)?)$/.test(t))return false;throw new Error('expected a boolean value but got "'+s(v)+'"');};
const cmp=(x,y)=>{if(isNum(x)&&isNum(y)){const p=Number(x),q=Number(y);return p<q?-1:p>q?1:0;}const p=s(x),q=s(y);return p<q?-1:p>q?1:0;};
const int=(v)=>{const x=n(v);if(!Number.isInteger(x))throw new Error("can't use floating-point value as operand");return x;};
const whole=(x,y)=>Number.isInteger(x)&&Number.isInteger(y);
// The elements of a list: an array, or text that Tcl would read as one
const list=(v)=>{if(Array.isArray(v))return v;if(v!==null&&typeof v==='object')return pairs(v);const t=s(v);const out=[];let i=0;const ws=/\s/;while(i<t.length){while(i<t.length&&ws.test(t[i]))i++;if(i>=t.length)break;if(t[i]==='{'){let d=1,j=i+1;while(j<t.length&&d>0){if(t[j]==='\\')j++;else if(t[j]==='{')d++;else if(t[j]==='}')d--;j++;}out.push(t.slice(i+1,j-1));i=j;}else if(t[i]==='"'){let j=i+1;while(j<t.length&&t[j]!=='"'){if(t[j]==='\\')j++;j++;}out.push(t.slice(i+1,j));i=j+1;}else{let j=i;while(j<t.length&&!ws.test(t[j])){if(t[j]==='\\')j++;j++;}out.push(t.slice(i,j).replace(/\\(.)/g,'$1'));i=j;}}return out;};
const at=(i,len)=>{const t=s(i).trim();const m=/^end(?:([+-])(\d+))?$/.exec(t);if(m)return len-1+(m[1]?Number(m[1]+m[2]):0);return int(i);};
const chars=(c)=>c===undefined?null:new Set(Array.from(s(c)));
const trimL=(t,set)=>{let i=0;while(i<t.length&&(set?set.has(t[i]):/\s/.test(t[i])))i++;return t.slice(i);};
const trimR=(t,set)=>{let i=t.length;while(i>0&&(set?set.has(t[i-1]):/\s/.test(t[i-1])))i--;return t.slice(0,i);};
const glob=(p,t)=>{let r='';for(let i=0;i<p.length;i++){const c=p[i];if(c==='*')r+='[\\s\\S]*';else if(c==='?')r+='[\\s\\S]';else if(c==='['){const e=p.indexOf(']',i+1);if(e<0){r+='\\[';}else{r+='['+p.slice(i+1,e).replace(/[\\^\]]/g,'\\$&')+']';i=e;}}else if(c==='\\'&&i+1<p.length){r+=p[++i].replace(/[.*+?^${}()|[\]\\]/g,'\\$&');}else r+=c.replace(/[.*+?^${}()|[\]\\]/g,'\\$&');}return new RegExp('^'+r+'$').test(t);};
// Text that is a number as Tcl writes one is a number, as on the server (_to_jval)
const jval=(v)=>{if(typeof v!=='string')return v;if(v==='true')return true;if(v==='false')return false;if(v==='null')return null;if(/^(?:0|-?[1-9][0-9]{0,14})$/.test(v))return Number(v);if(/^-?[0-9]+\.[0-9]+$/.test(v)&&String(Number(v))===v)return Number(v);return v;};
const half=(x)=>x<0?-Math.floor(-x+0.5):Math.floor(x+0.5);
const dig=(d,ks)=>{let c=d;for(const k of ks){const key=s(k);if(c===null||typeof c!=='object'||!Object.prototype.hasOwnProperty.call(c,key))return{ok:false,key};c=c[key];}return{ok:true,v:c};};
return{b,s,
eqn:(x,y)=>cmp(x,y)===0?1:0,nen:(x,y)=>cmp(x,y)!==0?1:0,lt:(x,y)=>cmp(x,y)<0?1:0,gt:(x,y)=>cmp(x,y)>0?1:0,le:(x,y)=>cmp(x,y)<=0?1:0,ge:(x,y)=>cmp(x,y)>=0?1:0,
eqs:(x,y)=>s(x)===s(y)?1:0,nes:(x,y)=>s(x)!==s(y)?1:0,isin:(x,y)=>list(y).some((e)=>s(e)===s(x))?1:0,notin:(x,y)=>list(y).some((e)=>s(e)===s(x))?0:1,
add:(x,y)=>n(x)+n(y),sub:(x,y)=>n(x)-n(y),mul:(x,y)=>n(x)*n(y),
div:(x,y)=>{const p=n(x),q=n(y);if(q===0&&whole(p,q))throw new Error('divide by zero');return whole(p,q)?Math.floor(p/q):p/q;},fdiv:(x,y)=>n(x)/n(y),
mod:(x,y)=>{const p=int(x),q=int(y);if(q===0)throw new Error('divide by zero');return p-q*Math.floor(p/q);},pow:(x,y)=>Math.pow(n(x),n(y)),
band:(x,y)=>int(x)&int(y),bor:(x,y)=>int(x)|int(y),bxor:(x,y)=>int(x)^int(y),shl:(x,y)=>int(x)*Math.pow(2,int(y)),shr:(x,y)=>Math.floor(int(x)/Math.pow(2,int(y))),
not:(x)=>b(x)?0:1,neg:(x)=>-n(x),pos:(x)=>n(x),inv:(x)=>-int(x)-1,
abs:(x)=>Math.abs(n(x)),int:(x)=>Math.trunc(n(x)),wide:(x)=>Math.trunc(n(x)),round:(x)=>half(n(x)),double:(x)=>n(x),floor:(x)=>Math.floor(n(x)),ceil:(x)=>Math.ceil(n(x)),sqrt:(x)=>Math.sqrt(n(x)),bool:(x)=>b(x)?1:0,fmod:(x,y)=>n(x)%n(y),
max:(...v)=>Math.max(...v.map(n)),min:(...v)=>Math.min(...v.map(n)),
length:(x)=>s(x).length,trim:(x,c)=>trimL(trimR(s(x),chars(c)),chars(c)),trimleft:(x,c)=>trimL(s(x),chars(c)),trimright:(x,c)=>trimR(s(x),chars(c)),
tolower:(x)=>s(x).toLowerCase(),toupper:(x)=>s(x).toUpperCase(),totitle:(x)=>{const t=s(x);return t.charAt(0).toUpperCase()+t.slice(1).toLowerCase();},reverse:(x)=>Array.from(s(x)).reverse().join(''),
first:(x,y)=>s(x)===''?-1:s(y).indexOf(s(x)),last:(x,y)=>s(x)===''?-1:s(y).lastIndexOf(s(x)),
index:(x,i)=>{const t=s(x);return t.charAt(at(i,t.length));},range:(x,i,j)=>{const t=s(x);const p=Math.max(0,at(i,t.length)),q=at(j,t.length);return q<p?'':t.slice(p,q+1);},
match:(p,t)=>glob(s(p),s(t))?1:0,equal:(x,y)=>s(x)===s(y)?1:0,compare:(x,y)=>{const p=s(x),q=s(y);return p<q?-1:p>q?1:0;},repeat:(x,c)=>s(x).repeat(Math.max(0,int(c))),cat:(...v)=>v.map(s).join(''),
llength:(x)=>list(x).length,lindex:(x,i)=>{const l=list(x);const v=l[at(i,l.length)];return v===undefined?'':jval(v);},join:(x,j)=>list(x).map(s).join(j===undefined?' ':s(j)),
dictget:(d,...k)=>{const r=dig(d,k);if(!r.ok)throw new Error('key "'+r.key+'" not known in dictionary');return r.v;},dictexists:(d,...k)=>dig(d,k).ok?1:0,
jstr:(x)=>s(x),jint:(x)=>Math.trunc(n(x)),jdouble:(x)=>n(x),jbool:(x)=>b(x),jval,list:(...v)=>v,jarr:(x)=>list(x),obj:(...v)=>{const o={};for(let i=0;i+1<v.length;i+=2)maps?maps.setKey(o,s(v[i]),v[i+1]):(o[s(v[i])]=v[i+1]);return o;}};
})();
