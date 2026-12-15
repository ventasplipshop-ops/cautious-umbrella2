import {httpError,requireUuid,requireObject} from '../http.js';
import {mappedMaterial,SYNC_KEY} from './material-correspondence.js';
const one=async(c,text,values)=>(await c.query(text,values)).rows[0];
export function catalogAccess(company,user,target=company){
 requireUuid(company,'Empresa');requireUuid(target,'Empresa destino');requireUuid(user?.id,'Usuario');
 if(user?.role!=='admin'||user.company_id!==company||![company,target].every(id=>user.companies?.some(x=>x.id===id)))throw httpError(403,'Se requiere autorización administrativa para ambas empresas.');
}
export async function principalWarehouse(c,company){
 const rows=(await c.query("SELECT * FROM reciclaje2.depositos WHERE company_id=$1 AND upper(btrim(codigo))='PRINCIPAL' ORDER BY id FOR SHARE",[company])).rows;
 if(rows.length!==1||!rows[0].activo)throw httpError(409,'Configurá un único depósito principal activo en Configuración.');
 return rows[0];
}
export function companyCatalogsService(db){
 async function transaction(work){const c=await db.connect();try{await c.query('BEGIN');const data=await work(c);await c.query('COMMIT');return data;}catch(e){await c.query('ROLLBACK');throw e;}finally{c.release();}}
 const materials=async(c,company)=>(await c.query('SELECT * FROM reciclaje2.materiales WHERE company_id=$1 ORDER BY id',[company])).rows;
 async function status(company,user,id){catalogAccess(company,user);requireUuid(id,'Material');const source=await one(db,'SELECT * FROM reciclaje2.materiales WHERE company_id=$1 AND id=$2',[company,id]);if(!source)throw httpError(404,'Material no encontrado.');
  const empresas=[];for(const target of user.companies.filter(x=>x.id!==company)){const rows=await materials(db,target.id),mapped=mappedMaterial(source,rows,company,target.id);empresas.push({...target,material_id:mapped,activo:mapped?rows.find(x=>x.id===mapped).activo:null});}return {empresas};
 }
 async function synchronize(company,user,id,input){requireObject(input);requireUuid(id,'Material');const target=requireUuid(input.empresa_destino_id,'Empresa destino');catalogAccess(company,user,target);if(target===company)throw httpError(400,'Seleccioná otra empresa.');if(Object.keys(input).some(key=>key!=='empresa_destino_id'))throw httpError(400,'La sincronización identifica el destino exclusivamente por el código del material.');
  return transaction(async c=>{
   // Serialize catalog writes in a stable enterprise order.
   for(const key of [company,target].sort())await c.query('SELECT pg_advisory_xact_lock(hashtextextended($1,22))',[key]);
   const all=(await c.query('SELECT * FROM reciclaje2.materiales WHERE company_id=ANY($1::uuid[]) ORDER BY company_id,id FOR UPDATE',[[company,target]])).rows;
   const source=all.find(x=>x.id===id&&x.company_id===company&&x.activo);if(!source)throw httpError(404,'Material de origen inactivo o inexistente.');
   const destinations=all.filter(x=>x.company_id===target),known=mappedMaterial(source,destinations,company,target);
   let destination=destinations.find(x=>x.id===known);
   if(!destination){
    const usd=await one(c,'SELECT precio_minorista,precio_mayorista FROM reciclaje2.materiales_precios_usd WHERE material_id=$1',[id]);
    const metadata={...source.metadata};delete metadata[SYNC_KEY];delete metadata._migracion_catalogos_sucursal_v1;
    const payload={codigo:source.codigo,nombre:source.nombre,unidad:source.unidad,metadata,activo:true,precio_base:source.precio_base,precio_mayorista:source.precio_mayorista,imagen_url:source.imagen_url,compuesto:source.compuesto,referencia_usd:usd?{precio_minorista:Number(usd.precio_minorista),precio_mayorista:Number(usd.precio_mayorista)}:null};
    const result=await one(c,"SELECT reciclaje2.upsert_configuracion($1,'material',NULL,$2::jsonb) data",[target,JSON.stringify(payload)]);
    const rows=await materials(c,target);destination=rows.find(x=>x.codigo===source.codigo);if(!destination||!result)throw httpError(409,'No se pudo verificar el material copiado.');
   }
   return {material_id:destination.id,empresa_destino_id:target,sincronizado:true};
  });
 }
 async function warehouse(company,user){catalogAccess(company,user);const rows=(await db.query('SELECT * FROM reciclaje2.depositos WHERE company_id=$1 ORDER BY codigo,id',[company])).rows;const canonical=rows.filter(x=>x.codigo.trim().toUpperCase()==='PRINCIPAL'),active=rows.filter(x=>x.activo);const principal=canonical.length===1&&canonical[0].activo?canonical[0]:null;
  return {principal,candidato:!canonical.length&&active.length===1?active[0]:null,inicializable:!canonical.length&&active.length<=1,problema:principal?'':canonical.length||active.length>1?'Configuración ambigua o depósito principal inactivo. Revisá los depósitos existentes.':''};
 }
 async function saveWarehouse(company,user,input){catalogAccess(company,user);requireObject(input);if(typeof input.nombre!=='string'||!input.nombre.trim()||input.nombre.length>200)throw httpError(400,'Ingresá un nombre válido.');return transaction(async c=>{await c.query('SELECT pg_advisory_xact_lock(hashtextextended($1,23))',[company]);const rows=(await c.query('SELECT * FROM reciclaje2.depositos WHERE company_id=$1 ORDER BY id FOR UPDATE',[company])).rows,canonical=rows.filter(x=>x.codigo.trim().toUpperCase()==='PRINCIPAL'),active=rows.filter(x=>x.activo);if(canonical.length>1||canonical.length===1&&!canonical[0].activo||!canonical.length&&active.length>1)throw httpError(409,'Configuración de depósitos ambigua; no se seleccionará un depósito arbitrariamente.');const existing=canonical[0]??active[0];return (await one(c,"SELECT reciclaje2.upsert_configuracion($1,'deposito',$2,$3::jsonb) data",[company,existing?.id??null,JSON.stringify({codigo:'PRINCIPAL',nombre:input.nombre.trim(),direccion:existing?.direccion??null,activo:true})])).data;});}
 // Preserve the shared code and historical markers without rebuilding them.
 async function updateMaterial(company,id,input){return transaction(async c=>{await c.query('SELECT pg_advisory_xact_lock(hashtextextended($1,22))',[company]);const existing=await one(c,'SELECT codigo,metadata FROM reciclaje2.materiales WHERE company_id=$1 AND id=$2 FOR UPDATE',[company,id]);if(!existing)throw httpError(404,'Material no encontrado.');if(input.codigo!==undefined&&input.codigo!==existing.codigo)throw httpError(400,'El código compartido del material no puede modificarse en la edición habitual.');const metadata={...existing.metadata,...input.metadata};for(const key of [SYNC_KEY,'_migracion_catalogos_sucursal_v1'])if(existing.metadata?.[key])metadata[key]=existing.metadata[key];else delete metadata[key];return (await one(c,"SELECT reciclaje2.upsert_configuracion($1,'material',$2,$3::jsonb) data",[company,id,JSON.stringify({...input,codigo:existing.codigo,metadata})])).data;});}
 return {estadoSincronizacionMaterial:status,sincronizarMaterial:synchronize,configuracionPrincipal:warehouse,guardarPrincipal:saveWarehouse,actualizarMaterial:updateMaterial};
}
