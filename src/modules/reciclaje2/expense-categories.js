import {COMPANY_ID,SUCURSAL_COMPANY_ID} from './config.js';
import {httpError,requireObject,requireUuid} from './http.js';

// Only these terminal suffixes denote enterprise availability. Other underscores
// are ordinary category names. Names and UUIDs in the database remain untouched.
export function expenseCategoryRule(companyId,name){
 const text=typeof name==='string'?name.trimEnd():name;
 const suffix=typeof text==='string'?text.match(/_(talcahuano|camila)$/i):null;
 if(!suffix)return {available:true,name};
 const owner=suffix[1].toLowerCase()==='talcahuano'?COMPANY_ID:SUCURSAL_COMPANY_ID;
 return {available:!!owner&&String(companyId).toLowerCase()===owner,name:text.slice(0,-suffix[0].length)};
}

export function expenseCatalog(companyId,catalog){
 return {...catalog,tipos_gasto:(catalog?.tipos_gasto??[]).filter(category=>category.activo!==false&&expenseCategoryRule(companyId,category.nombre).available).map(category=>({...category,nombre:expenseCategoryRule(companyId,category.nombre).name}))};
}

export function expensePresentation(result){
 const row=value=>{
  if(!value||typeof value!=='object')return value;
  const copy={...value};
  for(const key of ['categoria_nombre','tipo_gasto_nombre'])if(typeof copy[key]==='string')copy[key]=expenseCategoryRule(null,copy[key]).name;
  return copy;
 };
 if(Array.isArray(result))return result.map(row);
 return result&&Array.isArray(result.items)?{...result,items:result.items.map(row)}:result;
}

// Called on the SAME transaction/connection as the original command. Existing
// facts are left to the money orchestrator's original idempotence validation.
export async function validateNewExpenses(client,companyId,expenses){
 requireUuid(companyId,'Empresa');
 if(!Array.isArray(expenses))throw httpError(400,'Los gastos deben ser un arreglo.');
 const ids=new Set();
 for(const expense of expenses){
  requireObject(expense,'Gasto');
  if(expense.evento_id){
   requireUuid(expense.evento_id,'Evento de gasto');
   const old=await client.query('SELECT id FROM reciclaje2.hechos_dinero WHERE company_id=$1 AND evento_id=$2',[companyId,expense.evento_id]);
   if(old.rows.length)continue;
  }
  ids.add(requireUuid(expense.tipo_gasto_id,'Categoría de gasto').toLowerCase());
 }
 if(!ids.size)return;
 const categories=(await client.query('SELECT id,nombre,activo FROM reciclaje2.tipos_gasto WHERE id=ANY($1::uuid[]) ORDER BY id FOR SHARE',[[...ids].sort()])).rows;
 for(const id of ids){
  const category=categories.find(item=>item.id===id);
  if(!category||!category.activo||!expenseCategoryRule(companyId,category.nombre).available)throw httpError(400,'La categoría de gasto no está activa o no está disponible para la empresa autenticada.');
 }
}
