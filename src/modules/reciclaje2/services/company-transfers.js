import { createHash } from 'node:crypto';
import { httpError, requireObject, requireUuid } from '../http.js';
import { materialReturnsService } from './material-returns.js';
const ACTION='traslado_interempresa', REVERSE='reversion_traslado_empresa';
const one=async(c,text,values)=>(await c.query(text,values)).rows[0];
const fail=message=>{throw httpError(409,message);};
export function transferEventId(id,label){const h=createHash('sha256').update(`reciclaje2:traslado:${id}:${label}`).digest('hex');return `${h.slice(0,8)}-${h.slice(8,12)}-5${h.slice(13,16)}-a${h.slice(17,20)}-${h.slice(20,32)}`;}
const unit=value=>String(value??'').trim().toLowerCase();
function quantity(value){
 if(!['string','number'].includes(typeof value)||!/^\d+(?:\.\d{1,3})?$/.test(String(value)))throw httpError(400,'La cantidad debe ser positiva y admitir hasta tres decimales.');
 const n=Math.round(Number(value)*1000);if(!Number.isSafeInteger(n)||n<=0||n>99999999999999)throw httpError(400,'Cantidad fuera de rango.');return n/1000;
}
function access(company,user,other){
 requireUuid(company,'Empresa');requireUuid(user?.id,'Usuario');
 const companies=user?.companies??[];
 if(user?.role!=='admin'||user.company_id!==company||!companies.some(c=>c.id===company)||other&&!companies.some(c=>c.id===other))throw httpError(403,'Se requiere autorización administrativa para ambas empresas.');
 return companies;
}
function note(value){if(value!==undefined&&(typeof value!=='string'||value.length>4000))throw httpError(400,'Observaciones inválidas.');return (value??'').trim();}
export function normalizeTransfer(company,input){
 requireObject(input);
 if(Object.keys(input).some(k=>!['empresa_destino_id','deposito_origen_id','deposito_destino_id','lineas','observaciones'].includes(k)))throw httpError(400,'Datos de traslado no admitidos.');
 for(const key of ['empresa_destino_id','deposito_origen_id','deposito_destino_id'])requireUuid(input[key],key);
 if(company===input.empresa_destino_id)throw httpError(400,'Para depósitos de la misma empresa utilizá el traslado interno existente.');
 if(!Array.isArray(input.lineas)||!input.lineas.length||input.lineas.length>100)throw httpError(400,'Seleccioná entre uno y cien materiales.');
 const lineas=input.lineas.map(l=>{requireObject(l,'Línea');if(Object.keys(l).some(k=>!['material_origen_id','material_destino_id','cantidad'].includes(k)))throw httpError(400,'Línea de traslado no admitida.');return {material_origen_id:requireUuid(l.material_origen_id,'Material origen'),material_destino_id:requireUuid(l.material_destino_id,'Material destino'),cantidad:quantity(l.cantidad)};}).sort((a,b)=>a.material_origen_id.localeCompare(b.material_origen_id));
 if(new Set(lineas.map(l=>l.material_origen_id)).size!==lineas.length)throw httpError(400,'No se puede repetir un material de origen.');
 return {empresa_origen_id:company,empresa_destino_id:input.empresa_destino_id,deposito_origen_id:input.deposito_origen_id,deposito_destino_id:input.deposito_destino_id,lineas,observaciones:note(input.observaciones)};
}
// Only persistent migration metadata establishes a correspondence. Never use names/codes.
export function mappedMaterial(source,destinations,sourceCompany,destinationCompany){
 const key='_migracion_catalogos_sucursal_v1';
 const candidates=destinations.filter(d=>{
  const a=d.metadata?.[key],b=source.metadata?.[key];
  return (a?.version===1&&a.entidad==='material'&&a.empresa_origen===sourceCompany&&a.empresa_destino===destinationCompany&&a.destino_id===d.id&&a.original?.id===source.id&&a.original.company_id===sourceCompany)
   ||(b?.version===1&&b.entidad==='material'&&b.empresa_origen===destinationCompany&&b.empresa_destino===sourceCompany&&b.destino_id===source.id&&b.original?.id===d.id&&b.original.company_id===destinationCompany);
 });
 if(candidates.length>1)fail('Hay correspondencias de material ambiguas; deben revisarse.');
 return candidates[0]?.id??null;
}
const canon=value=>value&&typeof value==='object'?Array.isArray(value)?value.map(canon):Object.fromEntries(Object.keys(value).sort().map(k=>[k,canon(value[k])])):value;
const equal=(a,b)=>JSON.stringify(canon(a))===JSON.stringify(canon(b));
export function companyTransfersService(db){
 const returns=materialReturnsService(db);
 async function transaction(work){const c=await db.connect();try{await c.query('BEGIN');await c.query("SET LOCAL lock_timeout='10s'");const result=await work(c);await c.query('COMMIT');return result;}catch(e){await c.query('ROLLBACK');throw e;}finally{c.release();}}
 async function lockPair(c,id,companies){for(const company of [...companies].sort())await c.query('SELECT pg_advisory_xact_lock(hashtextextended($1,20))',[company+':'+id]);}
 async function prior(c,company,id,action){const e=await one(c,'SELECT * FROM reciclaje2.eventos_operacion WHERE company_id=$1 AND evento_id=$2',[company,id]);if(e&&(e.accion!==action||!e.completed_at||!e.resultado))fail('El identificador está ocupado o requiere recuperación.');return e;}
 async function pair(c,companies,id,action){const a=await prior(c,companies[0],id,action),b=await prior(c,companies[1],id,action);if(!!a!==!!b||a&&(!equal(a.resultado,b.resultado)||!equal(a.datos,b.datos)))fail('Las dos partes del traslado no coinciden; se requiere revisión.');return a;}
 async function savePair(c,companies,id,action,data,result){for(const company of companies)await c.query('INSERT INTO reciclaje2.eventos_operacion(company_id,evento_id,accion,operacion_id,datos,resultado,completed_at) VALUES($1,$2,$3,NULL,$4::jsonb,$5::jsonb,now())',[company,id,action,JSON.stringify(data),JSON.stringify(result)]);}
 async function depots(c,data,active){const ids=[data.deposito_origen_id,data.deposito_destino_id];const rows=(await c.query('SELECT id,company_id,nombre,activo FROM reciclaje2.depositos WHERE id=ANY($1::uuid[]) ORDER BY company_id,id FOR SHARE',[ids])).rows;
  const a=rows.find(d=>d.id===ids[0]&&d.company_id===data.empresa_origen_id),b=rows.find(d=>d.id===ids[1]&&d.company_id===data.empresa_destino_id);if(!a||!b||active&&(!a.activo||!b.activo))fail('Seleccioná depósitos válidos de cada empresa.');return [a,b];}
 async function stockLocks(c,rows){const keys=[...new Set(rows.map(l=>`${l.company}:${l.depot}:${l.material}`))].sort();for(const key of keys)await c.query('SELECT pg_advisory_xact_lock(hashtextextended($1,21))',[key]);}
 async function enough(c,rows){const totals=new Map();for(const l of rows){const key=`${l.company}:${l.depot}:${l.material}`,n=Math.round(l.cantidad*1000);const entry=totals.get(key)??{...l,n:0};entry.n+=n;totals.set(key,entry);}
  const holds=new Map();for(const l of totals.values()){
   if(!holds.has(l.company))holds.set(l.company,await returns.retencionesDevolucion(l.company,c));
   const saldo=await one(c,'SELECT COALESCE(sum(cantidad),0) saldo FROM reciclaje2.movimientos_stock WHERE company_id=$1 AND deposito_id=$2 AND material_id=$3',[l.company,l.depot,l.material]);
   const held=holds.get(l.company).filter(h=>h.deposito_id===l.depot&&h.material_id===l.material).reduce((sum,h)=>sum+Math.round(h.cantidad*1000),0);
   const available=Math.round(Number(saldo.saldo)*1000)-held;if(available<l.n)throw httpError(422,`Stock insuficiente. Disponible para el material: ${Math.max(0,available)/1000}.`);
  }
 }
 async function move(c,id,label,company,depot,material,amount,reference,userId){const eventId=transferEventId(id,label),group=transferEventId(eventId,'grupo');const datos={deposito_id:depot,material_id:material,cantidad:amount,movimiento_grupo_id:group,motivo:reference,traslado_interempresa_id:id,usuario_id:userId};
  return (await one(c,'SELECT reciclaje2.orquestar_inventario($1,$2,$3,$4::jsonb) data',[company,eventId,'ajuste',JSON.stringify(datos)])).data;
 }
 async function create(company,user,id,input){requireUuid(id,'Traslado');const data=normalizeTransfer(company,input),companies=[company,data.empresa_destino_id];access(company,user,companies[1]);const request={...data,usuario_id:user.id};
  return transaction(async c=>{
   await lockPair(c,id,companies);const previous=await pair(c,companies,id,ACTION);if(previous){if(!equal(previous.datos,request))fail('El traslado ya existe con otros datos o responsable.');return previous.resultado;}
   const [a,b]=await depots(c,data,true),ids=[...new Set(data.lineas.flatMap(l=>[l.material_origen_id,l.material_destino_id]))];
   const materials=(await c.query('SELECT id,company_id,nombre,unidad,activo,metadata FROM reciclaje2.materiales WHERE id=ANY($1::uuid[]) ORDER BY company_id,id FOR SHARE',[ids])).rows;
   const destinations=(await c.query('SELECT id,company_id,nombre,unidad,activo,metadata FROM reciclaje2.materiales WHERE company_id=$1 AND activo ORDER BY id FOR SHARE',[companies[1]])).rows;
   const lines=data.lineas.map(l=>{const s=materials.find(m=>m.id===l.material_origen_id&&m.company_id===company&&m.activo),d=destinations.find(m=>m.id===l.material_destino_id);if(!s||!d)fail('Material inactivo o ajeno a la empresa correspondiente.');if(!unit(s.unidad)||unit(s.unidad)!==unit(d.unidad))fail('Las unidades de origen y destino deben coincidir; no se convierten cantidades.');const mapped=mappedMaterial(s,destinations,company,companies[1]);if(mapped&&mapped!==d.id)fail('El destino no coincide con la correspondencia persistida del material.');return {...l,material_origen:s.nombre,material_destino:d.nombre,unidad:s.unidad,correspondencia:mapped?'migracion':'seleccion_administrativa'};});
   const outgoing=lines.map(l=>({company,depot:a.id,material:l.material_origen_id,cantidad:l.cantidad})),incoming=lines.map(l=>({company:companies[1],depot:b.id,material:l.material_destino_id,cantidad:l.cantidad}));
   await stockLocks(c,[...outgoing,...incoming]);await enough(c,outgoing);
   const result={id,referencia:`TR-${id}`,fecha:(await one(c,'SELECT now() fecha')).fecha,empresa_origen_id:company,empresa_destino_id:companies[1],empresa_origen:user.companies.find(x=>x.id===company).nombre,empresa_destino:user.companies.find(x=>x.id===companies[1]).nombre,deposito_origen_id:a.id,deposito_destino_id:b.id,deposito_origen:a.nombre,deposito_destino:b.nombre,usuario_id:user.id,usuario_nombre:user.nombre??'',observaciones:data.observaciones,lineas:lines,movimientos:[]};
   for(const l of lines){for(const side of ['salida','entrada']){const out=side==='salida',label=`${side}:${l.material_origen_id}`;result.movimientos.push({empresa_id:out?company:companies[1],evento_id:transferEventId(id,label),resultado:await move(c,id,label,out?company:companies[1],out?a.id:b.id,out?l.material_origen_id:l.material_destino_id,(out?-1:1)*l.cantidad,`Traslado entre empresas ${result.referencia}. ${side}. ${data.observaciones}`,user.id)});}}
   await savePair(c,companies,id,ACTION,request,result);return result;
  });
 }
 async function get(company,user,id){access(company,user);requireUuid(id,'Traslado');const e=await prior(db,company,id,ACTION);if(!e)throw httpError(404,'Traslado no encontrado en esta empresa.');const result=e.resultado;for(const target of [result.empresa_origen_id,result.empresa_destino_id])access(company,user,target);const reverse=await prior(db,company,transferEventId(id,'reversion'),REVERSE);return {...result,reversion:reverse?.resultado??null};}
 async function reverse(company,user,id,input){requireObject(input);if(Object.keys(input).some(k=>k!=='observaciones'))throw httpError(400,'Datos de reversión no admitidos.');const observation=note(input.observaciones);if(!observation)throw httpError(400,'Indicá el motivo de reversión.');const original=await get(company,user,id),companies=[original.empresa_origen_id,original.empresa_destino_id],reverseId=transferEventId(id,'reversion');
  return transaction(async c=>{
   await lockPair(c,id,companies);const confirmed=await pair(c,companies,id,ACTION);
   const {reversion,...base}=original;if(!confirmed||!equal(confirmed.resultado,base))fail('El traslado original cambió.');
   await lockPair(c,reverseId,companies);const previous=await pair(c,companies,reverseId,REVERSE),request={traslado_original_id:id,observaciones:observation,usuario_id:user.id};if(previous){if(!equal(previous.datos,request))fail('El traslado ya fue revertido; no se registra otra reversión.');return previous.resultado;}
   const reversed={empresa_origen_id:original.empresa_destino_id,empresa_destino_id:original.empresa_origen_id,deposito_origen_id:original.deposito_destino_id,deposito_destino_id:original.deposito_origen_id};await depots(c,reversed,false);
   const ids=[...new Set(original.lineas.flatMap(l=>[l.material_origen_id,l.material_destino_id]))];
   const materials=(await c.query('SELECT id,company_id,unidad FROM reciclaje2.materiales WHERE id=ANY($1::uuid[]) ORDER BY company_id,id FOR SHARE',[ids])).rows;
   for(const l of original.lineas){const a=materials.find(m=>m.id===l.material_origen_id&&m.company_id===companies[0]),b=materials.find(m=>m.id===l.material_destino_id&&m.company_id===companies[1]);if(!a||!b||unit(a.unidad)!==unit(l.unidad)||unit(b.unidad)!==unit(l.unidad))fail('Las unidades actuales no permiten revertir las cantidades históricas sin revisión.');}
   // Historical units and quantities are conserved; no catalog prices are consulted.
   const rows=original.lineas.flatMap(l=>[{company:companies[1],depot:original.deposito_destino_id,material:l.material_destino_id,cantidad:l.cantidad},{company:companies[0],depot:original.deposito_origen_id,material:l.material_origen_id,cantidad:l.cantidad}]);await stockLocks(c,rows);await enough(c,rows.filter(l=>l.company===companies[1]));
   const result={id:reverseId,traslado_original_id:id,fecha:(await one(c,'SELECT now() fecha')).fecha,usuario_id:user.id,observaciones:observation,movimientos:[]};
   for(const l of original.lineas)for(const side of ['salida','entrada']){const out=side==='salida',label=`${side}:${l.material_origen_id}`;result.movimientos.push({empresa_id:out?companies[1]:companies[0],evento_id:transferEventId(reverseId,label),resultado:await move(c,reverseId,label,out?companies[1]:companies[0],out?original.deposito_destino_id:original.deposito_origen_id,out?l.material_destino_id:l.material_origen_id,(out?-1:1)*l.cantidad,`Reversión ${original.referencia}. ${observation}`,user.id)});}
   await savePair(c,companies,reverseId,REVERSE,request,result);return result;
  });
 }
 async function catalog(company,user,target,depot){const companies=access(company,user,target);requireUuid(target,'Empresa destino');if(target===company)throw httpError(400,'Utilizá el traslado interno.');if(depot)requireUuid(depot,'Depósito origen');return transaction(async c=>{
  const from=(await c.query('SELECT id,nombre,unidad,metadata FROM reciclaje2.materiales WHERE company_id=$1 AND activo ORDER BY nombre,id',[company])).rows,to=(await c.query('SELECT id,nombre,unidad,metadata FROM reciclaje2.materiales WHERE company_id=$1 AND activo ORDER BY nombre,id',[target])).rows;
  const deposits=(await c.query('SELECT id,nombre FROM reciclaje2.depositos WHERE company_id=$1 AND activo ORDER BY nombre,id',[target])).rows;
  const inventory=(await one(c,'SELECT reciclaje2.listar_inventario($1,$2,$3,$4,$5) data',[company,depot??null,null,null,true])).data,holds=await returns.retencionesDevolucion(company,c);
  return {empresas:companies,depositos:deposits,materiales_destino:to.map(({metadata,...m})=>m),materiales_origen:from.map(({metadata,...m})=>({...m,material_destino_id:mappedMaterial({...m,metadata},to,company,target)})),existencias:inventory.map(i=>({...i,existencia:Math.max(0,Number(i.existencia)-holds.filter(h=>h.deposito_id===i.deposito_id&&h.material_id===i.material_id).reduce((sum,h)=>sum+h.cantidad,0))}))};
 });}
 async function list(company,user,{offset=0,limit=25}={}){const companies=access(company,user).map(c=>c.id);if(!Number.isInteger(offset)||offset<0||!Number.isInteger(limit)||limit<1||limit>100)throw httpError(400,'Paginación inválida.');
  const where="e.company_id=$1 AND e.accion=$2 AND e.completed_at IS NOT NULL AND e.datos->>'empresa_origen_id'=ANY($3::text[]) AND e.datos->>'empresa_destino_id'=ANY($3::text[])";
  const total=Number((await one(db,`SELECT count(*) total FROM reciclaje2.eventos_operacion e WHERE ${where}`,[company,ACTION,companies])).total);
  const rows=(await db.query(`SELECT e.resultado FROM reciclaje2.eventos_operacion e WHERE ${where} ORDER BY e.created_at DESC,e.id DESC LIMIT $4 OFFSET $5`,[company,ACTION,companies,limit,offset])).rows;
  const items=[];for(const r of rows)items.push(await get(company,user,r.resultado.id));return {total,items,offset,limit};
 }
 return {crearTrasladoEmpresa:create,revertirTrasladoEmpresa:reverse,obtenerTrasladoEmpresa:get,listarTrasladosEmpresa:list,catalogosTrasladoEmpresa:catalog};
}
