import crypto from "crypto";
import { AUTH_SECRET, COMPANY_ID, SUCURSAL_COMPANY_ID, COMPANIES, MULTICOMPANY_ENABLED, LOCAL_USERS } from "../config.js";
// PostgreSQL acepta el formato UUID sin exigir versión/variante RFC.
const UUID_RE=/^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$/i;
const encode=(value)=>Buffer.from(JSON.stringify(value)).toString("base64url");
const signature=(data,secret)=>crypto.createHmac("sha256",secret).update(data).digest("base64url");
// Principal retains its signing key; other contexts cannot authenticate against the legacy verifier.
const companyKey=(secret,company)=>company===COMPANY_ID?secret:crypto.createHmac('sha256',secret).update(`reciclaje2:company:${company}`).digest();
export function authorizedCompanies(user){return COMPANIES.filter(c=>user.company_ids?.includes(c.id));}
export function userContext(user,company){return {id:user.id,user_id:user.id,email:user.email,nombre:user.nombre,role:user.role,company_id:company,companies:authorizedCompanies(user),legacy_allowed:company===COMPANY_ID&&user.role!=='sucursal'};}
export function issueToken(user,secret=AUTH_SECRET,now=Math.floor(Date.now()/1000),ttl=28800,company=user.default_company_id??COMPANY_ID){
 if(!secret)throw authConfigError();
 if(!authorizedCompanies(user).some(c=>c.id===company))throw forbidden();
 const data=`${encode({alg:'HS256',typ:'JWT'})}.${encode({sub:user.id,role:user.role,company_id:company,iat:now,exp:now+ttl})}`;
 return `${data}.${signature(data,companyKey(secret,company))}`;
}
export function verifyToken(token,secret=AUTH_SECRET,now=Math.floor(Date.now()/1000)){
 if(!secret)throw authConfigError();
 const parts=String(token??'').split('.');if(parts.length!==3)throw unauthorized();
 let payload,header;try{header=JSON.parse(Buffer.from(parts[0],'base64url').toString('utf8'));payload=JSON.parse(Buffer.from(parts[1],'base64url').toString('utf8'));}catch{throw unauthorized();}
 if(header.alg!=='HS256'||!COMPANIES.some(c=>c.id===payload.company_id)||!Number.isFinite(payload.exp)||payload.exp<=now||!UUID_RE.test(String(payload.sub??'')))throw unauthorized();
 const expected=Buffer.from(signature(`${parts[0]}.${parts[1]}`,companyKey(secret,payload.company_id))),actual=Buffer.from(parts[2]);
 if(expected.length!==actual.length||!crypto.timingSafeEqual(expected,actual))throw unauthorized();
 const user=LOCAL_USERS.find(u=>u.id===payload.sub&&u.role===payload.role);
 if(!user||!authorizedCompanies(user).some(c=>c.id===payload.company_id))throw unauthorized();
 return userContext(user,payload.company_id);
}
export function authenticateLocal(req,res,next){try{assertLocalConfig();const header=req.get?.('authorization')??req.headers?.authorization??'';if(!header.startsWith('Bearer '))throw unauthorized();req.auth=verifyToken(header.slice(7));req.companyId=req.auth.company_id;req.userId=req.auth.user_id;next();}catch(error){next(error);}}
export function safePasswordEqual(received,expected){if(!expected)return false;const a=Buffer.from(String(received??""));const b=Buffer.from(String(expected));return a.length===b.length&&crypto.timingSafeEqual(a,b);}
export function assertLocalConfig(){
 const enabled=process.env.RECICLAJE2_MULTICOMPANY_ENABLED;
 if((enabled!==undefined&&!['true','false'].includes(enabled))||!AUTH_SECRET||!Number.isFinite(Number(process.env.RECICLAJE2_AUTH_TTL_SECONDS??28800))||COMPANIES.some(c=>!UUID_RE.test(String(c.id??'')))||new Set(COMPANIES.map(c=>c.id)).size!==COMPANIES.length||LOCAL_USERS.some(u=>!UUID_RE.test(String(u.id??''))||!u.password||!u.company_ids.length||u.company_ids.some(id=>!COMPANIES.some(c=>c.id===id))||!u.company_ids.includes(u.default_company_id)||(u.role!=='admin'&&u.company_ids.length!==1)||(MULTICOMPANY_ENABLED&&u.role==='sucursal'&&u.company_ids[0]!==SUCURSAL_COMPANY_ID)))throw authConfigError();
}
export function forbidden(){const error=new Error('No tenés autorización para acceder a esta empresa.');error.status=403;return error;}
function unauthorized(){const e=new Error("Credenciales inválidas o sesión expirada.");e.status=401;return e;}
function authConfigError(){const e=new Error("Autenticación local de Reciclaje2 no configurada.");e.status=503;return e;}
