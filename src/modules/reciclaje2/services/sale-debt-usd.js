import {httpError,requireObject,requireUuid} from '../http.js';
const ACTION='fijar_deuda_usd';
const fail=message=>{throw httpError(409,message);};
const one=async(c,sql,args)=>(await c.query(sql,args)).rows[0];
export function decimal(value,places,label){const match=String(value??'').match(/^(\d+)(?:\.(\d+))?$/);if(!match||match[1].length>14-places||(match[2]?.length??0)>places)throw httpError(400,`${label} no válido.`);return BigInt(match[1]+(match[2]??'').padEnd(places,'0'));}
export const cents=n=>`${n/100n}.${String(n%100n).padStart(2,'0')}`;
export const usdFromArs=(amount,rate)=>(amount*1000000n+rate/2n)/rate;
export const CONVERSION_ACTION=ACTION;
export function saleDebtUsdService(pool){
 async function convert(company,user,operationId,eventId,input){
  requireUuid(company,'Empresa');requireUuid(operationId,'Operación');requireUuid(eventId,'Evento');requireUuid(user?.id,'Usuario');requireObject(input);
  if(user.role!=='admin'||user.company_id!==company)throw httpError(403,'Se requiere una sesión administrativa de la empresa activa.');
  if(Object.keys(input).some(k=>!['salida_id','cotizacion'].includes(k)))throw httpError(400,'Datos de conversión no admitidos.');
  if(input.salida_id!==undefined)requireUuid(input.salida_id,'Viaje');const rate=decimal(input.cotizacion,6,'Cotización');if(rate<=0n)throw httpError(400,'La cotización debe ser positiva.');
  const data={operacion_id:operationId,...(input.salida_id?{salida_id:input.salida_id}:{}),cotizacion:`${rate/1000000n}.${String(rate%1000000n).padStart(6,'0')}`,usuario_id:user.id};
  const c=await pool.connect();try{
   await c.query('BEGIN');await c.query('SELECT pg_advisory_xact_lock(hashtextextended($1,20))',[company+':'+eventId]);
   const old=await one(c,'SELECT * FROM reciclaje2.eventos_operacion WHERE company_id=$1 AND evento_id=$2',[company,eventId]);
   if(old){const equal=(await one(c,'SELECT $1::jsonb=$2::jsonb equal',[JSON.stringify(old.datos),JSON.stringify(data)])).equal;if(old.accion!==ACTION||!equal||!old.completed_at||!old.resultado)fail('El evento de conversión ya existe con otros datos o no está completo.');await c.query('COMMIT');return old.resultado;}
   const op=await one(c,`SELECT o.*,t.codigo tipo,e.codigo etapa,m.codigo moneda FROM reciclaje2.operaciones o JOIN reciclaje2.tipos_operacion t ON t.id=o.tipo_operacion_id JOIN reciclaje2.etapas_operacion e ON e.id=o.etapa_operacion_id JOIN reciclaje2.monedas m ON m.id=o.moneda_id WHERE o.company_id=$1 AND o.id=$2 FOR UPDATE OF o`,[company,operationId]);
   if(!op||op.eliminada||op.tipo!=='VENTA'||op.etapa!=='FINALIZADA'||op.moneda!=='ARS')fail('Se requiere una venta ARS finalizada de esta empresa.');
   let trip=null;
   if(input.salida_id){
    if(op.detalles?.confirmacion_comercial?.confirmada===true)fail('La venta ya fue confirmada comercialmente.');
    trip=await one(c,`SELECT st.* FROM reciclaje2.salidas_transporte st JOIN reciclaje2.salida_operaciones so ON so.company_id=st.company_id AND so.salida_id=st.id WHERE st.company_id=$1 AND st.id=$2 AND so.operacion_id=$3 AND so.estado='activa' AND st.estado='finalizada'`,[company,input.salida_id,operationId]);
    if(!trip)fail('La venta no pertenece al viaje finalizado indicado.');
   }else{
    const direct=await one(c,"SELECT evento_id FROM reciclaje2.eventos_operacion WHERE company_id=$1 AND accion='finalizar_venta_directa' AND completed_at IS NOT NULL AND datos->>'operacion_id'=$2",[company,operationId]);
    if(!direct||await one(c,"SELECT id FROM reciclaje2.salida_operaciones WHERE company_id=$1 AND operacion_id=$2 AND estado='activa' LIMIT 1",[company,operationId]))fail('Se requiere una venta directa finalizada sin viaje asociado.');
    const marker=op.detalles?.confirmacion_comercial;
    if(marker?.confirmada===true&&!(marker.origen==='directa'&&marker.automatica===true))fail('La venta ya tuvo una confirmación comercial manual.');
   }
   if(await one(c,'SELECT id FROM reciclaje2.eventos_operacion WHERE company_id=$1 AND operacion_id=$2 AND accion=$3',[company,operationId,ACTION]))fail('La deuda ya fue convertida. Recuperá el evento de conversión original.');
   const liquidations=(await c.query("SELECT * FROM reciclaje2.hechos_dinero WHERE company_id=$1 AND operacion_id=$2 AND tipo='liquidacion_operacion' ORDER BY id FOR UPDATE",[company,operationId])).rows;
   if(liquidations.length!==1)fail('No se identificó una única liquidación original.');const l=liquidations[0];
   if(l.moneda_id!==op.moneda_id||(trip&&l.grupo_transporte_id!==trip.grupo_transporte_id)||decimal(l.monto_pendiente,2,'Pendiente')<=0n)fail('La liquidación no tiene un pendiente ARS válido de esta venta.');
   const finances=(await c.query('SELECT * FROM reciclaje2.finanzas WHERE company_id=$1 AND operacion_id=$2 AND hecho_dinero_id=$3 ORDER BY id FOR UPDATE',[company,operationId,l.id])).rows;
   if(finances.length!==1)fail('No se identificó inequívocamente la obligación recién generada.');const f=finances[0];
   if(f.tipo!=='por_cobrar'||f.estado!=='pendiente'||f.moneda_id!==op.moneda_id||f.responsable_tipo!=='socio'||f.responsable_id!==op.socio_id||decimal(f.monto_original,2,'Obligación')!==decimal(l.monto_pendiente,2,'Pendiente'))fail('La obligación original fue modificada o no corresponde al cliente de la venta.');
   if(await one(c,"SELECT id FROM reciclaje2.hechos_dinero WHERE company_id=$1 AND finanza_id=$2 AND tipo IN('pago','cobro') LIMIT 1",[company,f.id]))fail('La obligación ya tiene aplicaciones; no se puede cambiar su moneda.');
   if(await one(c,'SELECT id FROM reciclaje2.finanza_vencimientos WHERE company_id=$1 AND finanza_id=$2 LIMIT 1',[company,f.id]))fail('La obligación tiene vencimientos; no se puede convertir sin revisar su plan.');
   const usd=await one(c,"SELECT id FROM reciclaje2.monedas WHERE codigo='USD'");if(!usd)fail('No está disponible la moneda USD.');
   const original=decimal(f.monto_original,2,'Obligación'),amount=usdFromArs(original,rate);if(amount<=0n||amount>99999999999999n)fail('El importe convertido no es positivo o excede la precisión monetaria.');
   const fmt=n=>Number(n).toLocaleString('es-AR',{minimumFractionDigits:2,maximumFractionDigits:2});
   const note=`Deuda generada originalmente por ARS ${fmt(cents(original))}. Por acuerdo comercial se fija en USD ${fmt(cents(amount))}, utilizando una cotización de ARS ${Number(data.cotizacion).toLocaleString('es-AR',{maximumFractionDigits:6})} por USD. ${trip?`Viaje ${trip.id}`:'Venta rápida'}, operación ${operationId}.`;
   const observations=[f.observaciones,note].filter(Boolean).join('\n');
   // Preserve every other obligation field, including its historical exchange rate.
   const updated=(await one(c,'SELECT to_jsonb(reciclaje2.upsert_finanza($1,$2,$3,$4,$5,$6,$7,$8,$9,$10,$11,$12,$13,$14)) data',[f.id,company,f.operacion_id,f.tipo,f.responsable_tipo,f.responsable_nombre,f.concepto,cents(amount),usd.id,f.tipo_cambio,f.fecha_emision,f.fecha_vencimiento,f.estado,observations])).data;
   const conversion={evento_id:eventId,finanza_id:f.id,operacion_id:operationId,salida_id:input.salida_id??null,liquidacion_id:l.id,importe_original_ars:cents(original),importe_usd:cents(amount),cotizacion:data.cotizacion,moneda_original_id:f.moneda_id,moneda_destino_id:usd.id,usuario_id:user.id};const result={finanza:updated,conversion};
   await c.query('INSERT INTO reciclaje2.eventos_operacion(company_id,evento_id,accion,operacion_id,datos,resultado,completed_at) VALUES($1,$2,$3,$4,$5::jsonb,$6::jsonb,now())',[company,eventId,ACTION,operationId,JSON.stringify(data),JSON.stringify(result)]);
   await c.query('COMMIT');return result;
  }catch(e){await c.query('ROLLBACK');throw e;}finally{c.release();}
 }
 return {fijarDeudaVentaUsd:convert};
}
