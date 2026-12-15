import {CONVERSION_ACTION,usdFromArs} from './sale-debt-usd.js';
import { createHash } from 'node:crypto';
import { httpError, requireUuid } from '../http.js';

const ACTION = 'confirmar_comercial_venta';
const fail = message => { throw httpError(409, message); };
const rounded = (n,d) => (n+d/2n)/d;
function scaled(value,decimals,label) {
  if(typeof value!=='string'&&typeof value!=='number')throw httpError(400,`${label} no válido.`);
  const s=String(value); const match=s.match(/^(\d+)(?:\.(\d+))?$/);
  if(!match||match[1].length>14-decimals||(match[2]?.length??0)>decimals)throw httpError(400,`${label} admite hasta ${decimals} decimales.`);
  return BigInt(match[1]+(match[2]??'').padEnd(decimals,'0'));
}
const money = n => `${n/100n}.${String(n%100n).padStart(2,'0')}`;
const uuidFor = (event,label) => { const h=createHash('sha256').update(event+':'+label).digest('hex');return `${h.slice(0,8)}-${h.slice(8,12)}-5${h.slice(13,16)}-a${h.slice(17,20)}-${h.slice(20,32)}`; };
export function validateCommercialConfirmation(input, purchase=false) {
  if(!input||typeof input!=='object'||Array.isArray(input)||Object.keys(input).some(k=>!['monto_anterior','motivo','observaciones','lineas'].includes(k)))throw httpError(400,'Confirmación comercial no válida.');
  if(typeof input.motivo!=='string'||!input.motivo.trim()||input.motivo.length>2000)throw httpError(400,'Indicá el motivo de la confirmación.');
  if(input.observaciones!=null&&(typeof input.observaciones!=='string'||input.observaciones.length>10000))throw httpError(400,'Observaciones no válidas.');
  scaled(input.monto_anterior,2,'Total anterior');
  if(!Array.isArray(input.lineas)||!input.lineas.length||input.lineas.length>500)throw httpError(400,'Indicá las líneas de la venta.');
  const ids=new Set();
  for(const l of input.lineas){
    if(!l||Object.keys(l).some(k=>!['id','cantidad','precio_unitario','cantidad_anterior','precio_anterior'].includes(k)))throw httpError(400,'Línea de confirmación no válida.');
    requireUuid(l.id,'Línea');if(ids.has(l.id))throw httpError(400,'Línea duplicada.');ids.add(l.id);
    if(!purchase&&scaled(l.cantidad,3,'Peso reconocido')<=0n)throw httpError(400,'El peso reconocido debe ser positivo.');
    scaled(l.precio_unitario,2,'Precio definitivo');scaled(l.cantidad_anterior,3,'Peso anterior');scaled(l.precio_anterior,2,'Precio anterior');
  }
  return {monto_anterior:input.monto_anterior,motivo:input.motivo.trim(),observaciones:input.observaciones??'',lineas:input.lineas};
}

// Solo consultas parametrizadas y funciones individuales ya existentes. Nunca
// llama a finalización ni dinero físico. Compras ajusta solo la diferencia física.
export function commercialConfirmationService(pool) {
  async function pending(company,{limit=25,offset=0,search='',tipo='VENTA'}={}) {
    requireUuid(company,'Empresa');
    if(!['COMPRA','VENTA'].includes(tipo))throw httpError(400,'Tipo de confirmación no válido.');
    if(!Number.isInteger(limit)||limit<1||limit>100||!Number.isInteger(offset)||offset<0)throw httpError(400,'Paginación no válida.');
    const {rows}=await pool.query(`WITH eligible AS (
      SELECT o.id,o.created_at FROM reciclaje2.operaciones o
      JOIN reciclaje2.tipos_operacion t ON t.id=o.tipo_operacion_id
      JOIN reciclaje2.etapas_operacion e ON e.id=o.etapa_operacion_id
      LEFT JOIN reciclaje2.socios s ON s.company_id=o.company_id AND s.id=o.socio_id
      WHERE o.company_id=$1 AND NOT o.eliminada AND t.codigo=$5 AND e.codigo='FINALIZADA'
        AND (EXISTS (SELECT 1 FROM reciclaje2.salida_operaciones so JOIN reciclaje2.salidas_transporte st ON st.company_id=so.company_id AND st.id=so.salida_id WHERE so.company_id=o.company_id AND so.operacion_id=o.id AND so.estado='activa' AND st.estado='finalizada') OR (o.detalles #>> '{confirmacion_comercial,origen}'='directa' AND (o.detalles #> '{confirmacion_comercial,aplazada}'='true'::jsonb OR o.detalles #>> '{confirmacion_comercial,estado}'='pendiente_automatica')))
        AND (o.detalles #> '{confirmacion_comercial,confirmada}') IS DISTINCT FROM 'true'::jsonb
        AND ($4='' OR concat_ws(' ',o.referencia,s.nombre) ILIKE '%'||$4||'%')
    ), page AS (SELECT id,created_at FROM eligible ORDER BY created_at DESC,id DESC LIMIT $2 OFFSET $3)
    SELECT jsonb_build_object('total',(SELECT count(*) FROM eligible),'items',COALESCE((SELECT jsonb_agg(reciclaje2.obtener_operacion($1,id) ORDER BY created_at DESC,id DESC) FROM page),'[]'::jsonb)) data`,[company,limit,offset,String(search).trim(),tipo]);
    const page=rows[0].data;
    if(tipo==='COMPRA'&&page.items.length){const info=await purchaseFinancials(pool,company,page.items.map(x=>x.id));for(const item of page.items)item.confirmacion_finanzas=info.find(x=>x.operacion_id===item.id)??null;}
    return page;
  }
  async function confirm(company,user,operationId,eventId,input,purchase=false,automatic=false) {
    requireUuid(company,'Empresa');requireUuid(operationId,'Operación');requireUuid(eventId,'Evento');
    if(!automatic&&user?.role!=='admin')throw httpError(403,'Solo un administrador puede confirmar comercialmente una venta.');
    requireUuid(user.id??user.user_id,'Usuario');
    if(user.company_id&&user.company_id!==company)throw httpError(403,'La sesión no corresponde a esta empresa.');
    const data={...validateCommercialConfirmation(input,purchase),usuario_id:user.id??user.user_id,operacion_id:operationId};
    const action=purchase?'confirmar_recepcion_compra':ACTION;
    const c=await pool.connect();
    try {
      await c.query('BEGIN');
      await c.query('SELECT pg_advisory_xact_lock(hashtextextended($1,20))',[company+':'+eventId]);
      const oldEvent=(await c.query(`SELECT accion,datos,resultado,completed_at FROM reciclaje2.eventos_operacion WHERE company_id=$1 AND evento_id=$2`,[company,eventId])).rows[0];
      if(oldEvent){
        const equal=(await c.query('SELECT $1::jsonb=$2::jsonb AS equal',[JSON.stringify(oldEvent.datos),JSON.stringify(data)])).rows[0].equal;
        if(oldEvent.accion!==action||!equal||!oldEvent.completed_at||!oldEvent.resultado)fail('El evento ya existe con otros datos o no está completo.');
        await c.query('COMMIT');return oldEvent.resultado;
      }
      const op=(await c.query(`SELECT o.*,t.codigo tipo_codigo,e.codigo etapa_codigo,s.nombre socio_nombre,m.codigo moneda_codigo
        FROM reciclaje2.operaciones o JOIN reciclaje2.tipos_operacion t ON t.id=o.tipo_operacion_id JOIN reciclaje2.etapas_operacion e ON e.id=o.etapa_operacion_id
        LEFT JOIN reciclaje2.socios s ON s.company_id=o.company_id AND s.id=o.socio_id LEFT JOIN reciclaje2.monedas m ON m.id=o.moneda_id
        WHERE o.company_id=$1 AND o.id=$2 FOR UPDATE OF o`,[company,operationId])).rows[0];
      if(!op||op.eliminada||op.tipo_codigo!==(purchase?'COMPRA':'VENTA')||op.etapa_codigo!=='FINALIZADA')fail(purchase?'La operación no es una compra finalizada de esta empresa.':'La operación no es una venta finalizada de esta empresa.');
      const trip=(await c.query("SELECT EXISTS(SELECT 1 FROM reciclaje2.salida_operaciones so JOIN reciclaje2.salidas_transporte st ON st.company_id=so.company_id AND st.id=so.salida_id WHERE so.company_id=$1 AND so.operacion_id=$2 AND so.estado='activa' AND st.estado='finalizada') present",[company,operationId])).rows[0].present;
      const marker=op.detalles?.confirmacion_comercial;
      if(!trip&&!(marker?.origen==='directa'&&(marker.aplazada===true||marker.estado==='pendiente_automatica')))fail('Las operaciones directas históricas no requieren confirmación manual.');
      if(op.detalles?.confirmacion_comercial?.confirmada===true)fail(purchase?'La compra ya está confirmada.':'La venta ya está confirmada comercialmente.');
      if(!op.socio_id||!op.socio_nombre||!['ARS','USD'].includes(op.moneda_codigo))fail(purchase?'No se identificó el proveedor o la moneda de la compra.':'No se identificó el cliente o la moneda comercial de la venta.');
      const lines=(await c.query('SELECT * FROM reciclaje2.operacion_materiales WHERE company_id=$1 AND operacion_id=$2 ORDER BY id FOR UPDATE',[company,operationId])).rows;
      const before=scaled(op.monto,2,'Total registrado');
      if(scaled(data.monto_anterior,2,'Total anterior')!==before||lines.length!==data.lineas.length)fail('La venta cambió. Recargá el detalle antes de confirmar.');
      if(!trip&&marker?.estado==='pendiente_automatica'){
        if(eventId!==marker.evento_confirmacion_id)fail('La recuperación debe conservar el identificador de confirmación original.');
        return await confirmDirect(c,company,user,op,lines,eventId,data,action);
      }
      if(purchase)return await confirmPurchase(c,company,user,op,lines,eventId,data,action);
      let total=0n;
      const changes=lines.map(l=>{
        const incoming=data.lineas.find(i=>i.id===l.id);if(!incoming)fail('No se pueden agregar ni quitar materiales durante la confirmación.');
        if(scaled(incoming.cantidad_anterior,3,'Peso anterior')!==scaled(l.cantidad,3,'Peso registrado')||scaled(incoming.precio_anterior,2,'Precio anterior')!==scaled(l.precio_unitario,2,'Precio registrado'))fail('Una línea cambió. Recargá la venta antes de confirmar.');
        const subtotal=rounded(scaled(incoming.cantidad,3,'Peso reconocido')*scaled(incoming.precio_unitario,2,'Precio definitivo'),1000n);total+=subtotal;
        return {id:l.id,material_id:l.material_id,cantidad_anterior:l.cantidad,cantidad:incoming.cantidad,precio_anterior:l.precio_unitario,precio_unitario:incoming.precio_unitario,subtotal_anterior:l.subtotal,subtotal:money(subtotal)};
      });
      if(total>99999999999999n)fail('El total supera la precisión admitida.');
      const rate=scaled(op.tipo_cambio,6,'Cotización histórica');if(rate<=0n)fail('Falta la cotización histórica de la venta.');
      const base=rounded(total*rate,1000000n);if(base>99999999999999n)fail('El equivalente histórico supera la precisión admitida.');
      const date=(await c.query('SELECT now() fecha')).rows[0].fecha;
      const finances=[];
      const saveFinance=async(f,amount,state)=>{
        const previous=f.monto_original;
        const {rows}=await c.query(`SELECT to_jsonb(reciclaje2.upsert_finanza($1,$2,$3,$4,$5,$6,$7,$8,$9,$10,$11,$12,$13,$14)) data`,[f.id,company,f.operacion_id,f.tipo,f.responsable_tipo,f.responsable_nombre,f.concepto,money(amount),f.moneda_id,f.tipo_cambio,f.fecha_emision,f.fecha_vencimiento,state,f.observaciones]);
        finances.push({id:f.id,tipo:f.tipo,moneda_id:f.moneda_id,anterior:previous,nuevo:rows[0].data.monto_original,estado:state});
      };
      const createFinance=async(type,amount,currency=op.moneda_id,exchangeRate=op.tipo_cambio)=>{
        const payload={tipo:type,operacion_id:operationId,responsable_tipo:'socio',responsable_id:op.socio_id,concepto:type==='por_pagar'?'Exceso cobrado tras confirmación comercial de venta':'Diferencia por confirmación comercial de venta',monto_original:money(amount),moneda_id:currency,tipo_cambio:exchangeRate,observaciones:`Confirmación comercial ${eventId}, venta ${operationId}. No registra movimiento de Caja.`};
        const result=(await c.query('SELECT reciclaje2.orquestar_finanzas($1,$2,$3,$4::jsonb) data',[company,uuidFor(eventId,type),'crear_obligacion',JSON.stringify(payload)])).rows[0].data;
        finances.push({id:result.finanza.id,tipo:type,moneda_id:currency,anterior:null,nuevo:result.finanza.monto_original,estado:'pendiente'});
      };
      if(total!==before){
        const liquidations=(await c.query(`SELECT * FROM reciclaje2.hechos_dinero WHERE company_id=$1 AND operacion_id=$2 AND tipo='liquidacion_operacion' ORDER BY id`,[company,operationId])).rows;
        if(liquidations.length!==1)fail('No se puede reconciliar la venta sin una liquidación comercial original inequívoca.');
        const l=liquidations[0];
        if(l.moneda_id!==op.moneda_id||scaled(l.monto,2,'Liquidación')!==before||l.monto_pendiente==null)fail('La liquidación original y los valores comerciales no coinciden. Se requiere revisión específica.');
        const pendingAmount=scaled(l.monto_pendiente,2,'Pendiente original');if(pendingAmount>before)fail('La liquidación histórica no es coherente.');
        const initial=before-pendingAmount;
        const related=(await c.query(`SELECT * FROM reciclaje2.finanzas WHERE company_id=$1 AND operacion_id=$2 AND hecho_dinero_id=$3 ORDER BY id FOR UPDATE`,[company,operationId,l.id])).rows;
        if(related.length!==(pendingAmount>0n?1:0))fail('Existen obligaciones múltiples o falta la obligación original; no se puede distribuir esta corrección automáticamente.');
        const f=related[0];
        const conversions=(await c.query('SELECT resultado FROM reciclaje2.eventos_operacion WHERE company_id=$1 AND operacion_id=$2 AND accion=$3 AND completed_at IS NOT NULL',[company,operationId,CONVERSION_ACTION])).rows;
        if(conversions.length>1)fail('La conversión de deuda no es inequívoca.');
        const conversion=conversions[0]?.resultado?.conversion;
        if(conversion){
          if(!f||f.id!==conversion.finanza_id||conversion.liquidacion_id!==l.id||conversion.moneda_original_id!==op.moneda_id||f.moneda_id!==conversion.moneda_destino_id||f.tipo!=='por_cobrar'||f.responsable_tipo!=='socio'||f.responsable_id!==op.socio_id||f.estado==='anulada'||scaled(conversion.importe_original_ars,2,'Pendiente ARS')!==pendingAmount||scaled(f.monto_original,2,'Deuda USD')!==scaled(conversion.importe_usd,2,'Deuda fijada'))fail('La deuda convertida fue modificada o no coincide con la liquidación original.');
          const agreed=scaled(conversion.cotizacion,6,'Cotización acordada');if(agreed<=0n)fail('Cotización de deuda no válida.');
          const applied=scaled((await c.query("SELECT COALESCE(sum(monto_aplicado),0) aplicado FROM reciclaje2.hechos_dinero WHERE company_id=$1 AND finanza_id=$2 AND tipo='cobro'",[company,f.id])).rows[0].aplicado,2,'Cobros USD históricos');
          if(applied>scaled(conversion.importe_usd,2,'Deuda original USD'))fail('Los cobros superan la obligación original.');
          const required=usdFromArs(total>initial?total-initial:0n,agreed),target=required>applied?required:applied;
          if(target!==scaled(f.monto_original,2,'Deuda USD')){
            if((await c.query('SELECT id FROM reciclaje2.finanza_vencimientos WHERE company_id=$1 AND finanza_id=$2 FOR UPDATE',[company,f.id])).rows.length)fail('La obligación tiene vencimientos; se requiere revisar el plan antes de confirmar.');
            await saveFinance(f,target>0n?target:scaled(f.monto_original,2,'Deuda USD'),target===0n?'anulada':target===applied?'saldada':applied>0n?'parcial':'pendiente');
          }
          if(applied>required)await createFinance('por_pagar',applied-required,f.moneda_id,conversion.cotizacion);
          if(total<initial)await createFinance('por_pagar',initial-total);
        }else{
        let applied=0n;
        if(f){
          if(f.tipo!=='por_cobrar'||f.moneda_id!==op.moneda_id||f.responsable_tipo!=='socio'||f.responsable_id!==op.socio_id||f.estado==='anulada'||scaled(f.monto_original,2,'Obligación')!==pendingAmount)fail('La obligación original fue modificada o no corresponde inequívocamente al cliente y moneda de la venta.');
          applied=scaled((await c.query(`SELECT COALESCE(sum(monto_aplicado),0) aplicado FROM reciclaje2.hechos_dinero WHERE company_id=$1 AND finanza_id=$2 AND tipo='cobro'`,[company,f.id])).rows[0].aplicado,2,'Cobros históricos');
          if(applied>pendingAmount)fail('Las aplicaciones históricas superan la obligación original.');
        }
        const collected=initial+applied;
        const target=total>collected?total-initial:applied;
        if(f){
          if(target!==pendingAmount){
            const plans=await c.query('SELECT id FROM reciclaje2.finanza_vencimientos WHERE company_id=$1 AND finanza_id=$2 ORDER BY id FOR UPDATE',[company,f.id]);
            if(plans.rows.length)fail('La obligación tiene vencimientos. No se confirmó: su corrección requiere definir cómo conservar el plan existente.');
            await saveFinance(f,target>0n?target:pendingAmount,target===0n?'anulada':target===applied?'saldada':applied>0n?'parcial':'pendiente');
          }
        }else if(total>collected)await createFinance('por_cobrar',total-collected);
        if(total<collected)await createFinance('por_pagar',collected-total);
        }
      }
      const physical=(await c.query(`SELECT operacion_material_id,sum(abs(cantidad)) cantidad FROM reciclaje2.movimientos_stock WHERE company_id=$1 AND operacion_id=$2 AND tipo='salida' GROUP BY operacion_material_id`,[company,operationId])).rows;
      const audit={version:1,evento_id:eventId,fecha:date,usuario_id:data.usuario_id,usuario_nombre:user.nombre??null,motivo:data.motivo,observaciones:data.observaciones,moneda_id:op.moneda_id,moneda_codigo:op.moneda_codigo,monto_anterior:op.monto,monto_definitivo:money(total),diferencia:money(total>=before?total-before:before-total),sentido:total>before?'aumenta':total<before?'disminuye':'sin_diferencias',lineas:changes.map(l=>({...l,peso_fisico_enviado:physical.find(p=>p.operacion_material_id===l.id)?.cantidad??null})),obligaciones:finances};
      for(const change of changes){const l=lines.find(l=>l.id===change.id);await c.query('SELECT reciclaje2.upsert_operacion_material($1,$2,$3,$4,$5,$6,$7,$8)',[l.id,company,operationId,l.material_id,change.cantidad,change.precio_unitario,change.subtotal,l.observaciones]);}
      const result={operacion:await persistConfirmation(c,company,op,eventId,audit,{monto:money(total),monto_ars:money(base)}),confirmacion:audit};
      await c.query(`INSERT INTO reciclaje2.eventos_operacion(company_id,evento_id,accion,operacion_id,datos,resultado,completed_at) VALUES($1,$2,$3,$4,$5::jsonb,$6::jsonb,now())`,[company,eventId,ACTION,operationId,JSON.stringify(data),JSON.stringify(result)]);
      await c.query('COMMIT');return result;
    }catch(error){await c.query('ROLLBACK');throw error;}finally{c.release();}
  }
  return {finalizarDirectaConfirmada:(...args)=>finalizeDirect(pool,confirm,...args),listarConfirmacionesPendientes:pending,confirmarVentaComercial:confirm,confirmarCompraRecibida:(...args)=>confirm(...args,true)};
}

async function purchaseFinancials(c,company,ids){
 const {rows}=await c.query(`SELECT l.operacion_id,
  CASE WHEN count(*) OVER(PARTITION BY l.operacion_id)=1 THEN
    COALESCE((SELECT round((COALESCE(sum(h.monto_base) FILTER(WHERE h.tipo='pago_fisico_operacion'),0)-COALESCE(sum(h.monto_base) FILTER(WHERE h.tipo='vuelto_recibido'),0))/NULLIF(l.tipo_cambio,0),2) FROM reciclaje2.hechos_dinero h WHERE h.company_id=$1 AND h.operacion_id=l.operacion_id AND h.tipo IN ('pago_fisico_operacion','vuelto_recibido') HAVING count(*)>0),l.monto-l.monto_pendiente)
    +COALESCE((SELECT sum(h.monto_aplicado) FROM reciclaje2.hechos_dinero h JOIN reciclaje2.finanzas f ON f.company_id=h.company_id AND f.id=h.finanza_id WHERE f.company_id=$1 AND f.hecho_dinero_id=l.id AND f.tipo='por_pagar' AND h.tipo='pago'),0) END pagado,
  CASE WHEN count(*) OVER(PARTITION BY l.operacion_id)=1 THEN COALESCE((SELECT sum((reciclaje2.obtener_estado_finanza($1,f.id)->>'saldo')::numeric) FROM reciclaje2.finanzas f WHERE f.company_id=$1 AND f.hecho_dinero_id=l.id AND f.tipo='por_pagar' AND f.estado<>'anulada'),0) END pendiente
 FROM reciclaje2.hechos_dinero l WHERE l.company_id=$1 AND l.operacion_id=ANY($2::uuid[]) AND l.tipo='liquidacion_operacion'`,[company,ids]);
 return rows.filter((r,i)=>rows.findIndex(x=>x.operacion_id===r.operacion_id)===i);
}
async function confirmPurchase(c,company,user,op,lines,eventId,data,action){
 const recorded=(await c.query('SELECT * FROM reciclaje2.movimientos_stock WHERE company_id=$1 AND operacion_id=$2 ORDER BY id FOR UPDATE',[company,op.id])).rows;
 const changes=lines.map(l=>{
  const incoming=data.lineas.find(x=>x.id===l.id);if(!incoming)fail('No se pueden agregar ni quitar materiales.');
  if(scaled(incoming.cantidad_anterior,3,'Peso anterior')!==scaled(l.cantidad,3,'Peso registrado')||scaled(incoming.precio_anterior,2,'Precio anterior')!==scaled(l.precio_unitario,2,'Precio registrado'))fail('Una línea cambió. Recargá la compra.');
  if(scaled(incoming.precio_unitario,2,'Precio')!==scaled(l.precio_unitario,2,'Precio registrado'))fail('La confirmación de compra no permite cambiar precios.');
  const movements=recorded.filter(m=>m.operacion_material_id===l.id);
  if(!movements.length||new Set(movements.map(m=>m.deposito_id)).size!==1||movements.some(m=>m.material_id!==l.material_id||!['entrada','ajuste'].includes(m.tipo)))fail('No se puede identificar inequívocamente el peso y depósito ya recibidos de cada línea.');
  const previous=movements.reduce((s,m)=>s+(String(m.cantidad).startsWith('-')?-scaled(String(m.cantidad).slice(1),3,'Peso registrado'):scaled(m.cantidad,3,'Peso registrado')),0n),received=scaled(incoming.cantidad,3,'Peso recibido');
  return {id:l.id,material_id:l.material_id,deposito_id:movements[0].deposito_id,cantidad_anterior:l.cantidad,cantidad:incoming.cantidad,precio_anterior:l.precio_unitario,precio_unitario:l.precio_unitario,subtotal_anterior:l.subtotal,subtotal:l.subtotal,peso_fisico_registrado:Number(previous)/1000,diferencia_stock:Number(received-previous)/1000};
 });
 // Same lock namespace and stable ordering as the existing inventory orchestrator.
 for(const key of [...new Set(changes.map(l=>l.deposito_id+':'+l.material_id))].sort())await c.query('SELECT pg_advisory_xact_lock(hashtextextended($1,21))',[company+':'+key]);
 const adjustments=[];
 for(const l of [...changes].sort((a,b)=>b.diferencia_stock-a.diferencia_stock)){if(l.diferencia_stock===0)continue;
  const payload={deposito_id:l.deposito_id,material_id:l.material_id,cantidad:l.diferencia_stock,motivo:`Confirmación de recepción de compra ${op.id}, línea ${l.id}, evento ${eventId}. Peso ya registrado ${l.peso_fisico_registrado}; recibido ${l.cantidad}. ${data.observaciones}`,movimiento_grupo_id:uuidFor(eventId,'grupo:'+l.id)};
  const result=(await c.query('SELECT reciclaje2.orquestar_inventario($1,$2,$3,$4::jsonb) data',[company,uuidFor(eventId,'stock:'+l.id),'ajuste',JSON.stringify(payload)])).rows[0].data;adjustments.push({linea_id:l.id,...result});
 }
 const date=(await c.query('SELECT now() fecha')).rows[0].fecha;
 const finance=(await purchaseFinancials(c,company,[op.id]))[0]??null;
 const audit={version:1,tipo:'COMPRA',evento_id:eventId,fecha:date,usuario_id:data.usuario_id,usuario_nombre:user.nombre??null,motivo:'Confirmación del peso recibido de compra',observaciones:data.observaciones,moneda_id:op.moneda_id,moneda_codigo:op.moneda_codigo,monto_anterior:op.monto,monto_definitivo:op.monto,lineas:changes,obligaciones:[],finanzas:finance,ajustes_inventario:adjustments};
 const result={operacion:await persistConfirmation(c,company,op,eventId,audit),confirmacion:audit};
 await c.query(`INSERT INTO reciclaje2.eventos_operacion(company_id,evento_id,accion,operacion_id,datos,resultado,completed_at) VALUES($1,$2,$3,$4,$5::jsonb,$6::jsonb,now())`,[company,eventId,action,op.id,JSON.stringify(data),JSON.stringify(result)]);
 await c.query('COMMIT');return result;
}


// One existing confirmation writer for sales, purchases and direct recovery.
async function persistConfirmation(c,company,op,eventId,audit,commercial={}){
 const notes=`${op.observaciones??''}${op.observaciones?'\n':''}[RECICLAJE2_CONFIRMACION_COMERCIAL_V1]\n${JSON.stringify(audit)}\n[/RECICLAJE2_CONFIRMACION_COMERCIAL_V1]`;
 const details={...op.detalles,confirmacion_comercial:{...op.detalles?.confirmacion_comercial,confirmada:true,estado:'confirmada',automatica:audit.automatica===true,fecha:audit.fecha,usuario_id:audit.usuario_id,evento_id:eventId}};
 const values={...op,...commercial};
 await saveOperation(c,company,values,notes,details);
 return (await c.query('SELECT reciclaje2.obtener_operacion($1,$2) data',[company,op.id])).rows[0].data;
}
async function saveOperation(c,company,op,notes,details){
 await c.query('SELECT reciclaje2.upsert_operacion($1,$2,$3,$4,$5,$6,$7,$8,$9,$10,$11,$12,$13,$14,$15,$16,$17,$18,$19,$20::jsonb)',[op.id,company,op.tipo_operacion_id,op.etapa_operacion_id,op.socio_id,op.grupo_transporte_id,op.grupo_dinero_id,op.transportista_id,op.deposito_id,op.direccion,op.ubicacion,op.monto,op.moneda_id,op.tipo_cambio,op.monto_ars,op.forma_pago_id,op.referencia,op.descripcion,notes,JSON.stringify(details)]);
}
async function confirmDirect(c,company,user,op,lines,eventId,data,action){
 // Auto-confirmation/recovery only accepts the unchanged finalized commercial values.
 for(const l of lines){const i=data.lineas.find(x=>x.id===l.id);if(!i||scaled(i.cantidad,3,'Peso confirmado')!==scaled(l.cantidad,3,'Peso registrado')||scaled(i.cantidad_anterior,3,'Peso anterior')!==scaled(l.cantidad,3,'Peso registrado')||scaled(i.precio_unitario,2,'Precio confirmado')!==scaled(l.precio_unitario,2,'Precio registrado')||scaled(i.precio_anterior,2,'Precio anterior')!==scaled(l.precio_unitario,2,'Precio registrado'))fail('La recuperación automática no permite cambiar valores de la operación.');}
 const detail=(await c.query('SELECT reciclaje2.obtener_operacion($1,$2) data',[company,op.id])).rows[0].data;
 const date=(await c.query('SELECT now() fecha')).rows[0].fecha;
 const physicalFor=id=>{const movements=(detail.recepcion_fisica??[]).filter(m=>m.operacion_material_id===id&&m.tipo===(detail.tipo.codigo==='COMPRA'?'entrada':'salida'));return movements.length?movements.reduce((sum,m)=>sum+Math.abs(Number(m.cantidad)),0):null;};
 const audit={version:1,automatica:true,finanzas:op.tipo_codigo==='COMPRA'?(await purchaseFinancials(c,company,[op.id]))[0]??null:null,tipo:op.tipo_codigo,evento_id:eventId,fecha:date,usuario_id:data.usuario_id,usuario_nombre:user.nombre??null,motivo:data.motivo,observaciones:data.observaciones,moneda_id:op.moneda_id,moneda_codigo:op.moneda_codigo,monto_anterior:op.monto,monto_definitivo:op.monto,diferencia:'0.00',sentido:'sin_diferencias',obligaciones:[],lineas:lines.map(l=>({id:l.id,material_id:l.material_id,cantidad_anterior:l.cantidad,cantidad:l.cantidad,precio_anterior:l.precio_unitario,precio_unitario:l.precio_unitario,subtotal_anterior:l.subtotal,subtotal:l.subtotal,...(op.tipo_codigo==='COMPRA'?{peso_fisico_registrado:physicalFor(l.id)}:{peso_fisico_enviado:physicalFor(l.id)})}))};
 const result={operacion:await persistConfirmation(c,company,op,eventId,audit),confirmacion:audit};
 const rootId=op.detalles.confirmacion_comercial.evento_finalizacion_id;
 const root=(await c.query('SELECT resultado FROM reciclaje2.eventos_operacion WHERE company_id=$1 AND evento_id=$2',[company,rootId])).rows[0];
 if(root)await c.query('UPDATE reciclaje2.eventos_operacion SET resultado=$3::jsonb WHERE company_id=$1 AND evento_id=$2',[company,rootId,JSON.stringify({...root.resultado,operacion:{...root.resultado.operacion,detalles:result.operacion.detalles,observaciones:result.operacion.observaciones},confirmacion:audit})]);
 await c.query(`INSERT INTO reciclaje2.eventos_operacion(company_id,evento_id,accion,operacion_id,datos,resultado,completed_at) VALUES($1,$2,$3,$4,$5::jsonb,$6::jsonb,now())`,[company,eventId,action,op.id,JSON.stringify(data),JSON.stringify(result)]);
 await c.query('COMMIT');return result;
}
async function finalizeDirect(pool,confirm,company,user,eventId,action,payload){
 requireUuid(company,'Empresa');requireUuid(eventId,'Evento');requireUuid(user?.id??user?.user_id,'Usuario');
 if(user.company_id&&user.company_id!==company)throw httpError(403,'La sesión no corresponde a esta empresa.');
 if(!['finalizar_compra_directa','finalizar_venta_directa'].includes(action))throw httpError(400,'Acción directa no válida.');
 if(payload.validar_mas_adelante!==undefined&&typeof payload.validar_mas_adelante!=='boolean')throw httpError(400,'La decisión de validación debe ser booleana.');
 const c=await pool.connect();let result,detail;
 try{
  await c.query('BEGIN');
  await c.query('SELECT pg_advisory_xact_lock(hashtextextended($1,20))',[company+':'+eventId]);
  const existing=(await c.query('SELECT * FROM reciclaje2.eventos_operacion WHERE company_id=$1 AND evento_id=$2',[company,eventId])).rows[0];
  if(existing){
   const equal=(await c.query('SELECT $1::jsonb=$2::jsonb AS equal',[JSON.stringify(existing.datos),JSON.stringify(payload)])).rows[0].equal;
   if(existing.accion!==action||!equal||!existing.completed_at)fail('evento_id ya utilizado con datos diferentes o incompleto');
   result=existing.resultado;
  }else{
   result=(await c.query('SELECT reciclaje2.orquestar_operacion($1,$2,$3,$4::jsonb) data',[company,eventId,action,JSON.stringify(payload)])).rows[0].data;
   const op=(await c.query('SELECT * FROM reciclaje2.operaciones WHERE company_id=$1 AND id=$2 FOR UPDATE',[company,payload.operacion_id])).rows[0];
   if(!op)fail('No se encontró la operación finalizada.');
   const finalDetail=(await c.query('SELECT reciclaje2.obtener_operacion($1,$2) data',[company,op.id])).rows[0].data;
   const values={monto_anterior:Number(op.monto),motivo:'Confirmación automática de operación directa al finalizar',observaciones:'',lineas:finalDetail.materiales.map(l=>({id:l.operacion_material_id,cantidad:String(l.cantidad),cantidad_anterior:Number(l.cantidad),precio_unitario:String(l.precio_unitario),precio_anterior:Number(l.precio_unitario)}))};
   const marker={confirmada:false,origen:'directa',aplazada:payload.validar_mas_adelante===true,estado:payload.validar_mas_adelante===true?'aplazada':'pendiente_automatica',evento_finalizacion_id:eventId,evento_confirmacion_id:uuidFor(eventId,'confirmacion'),usuario_id:user.id??user.user_id,datos_confirmacion:values};
   await saveOperation(c,company,op,op.observaciones,{...op.detalles,confirmacion_comercial:marker});
   result={...result,operacion:{...result.operacion,detalles:{...op.detalles,confirmacion_comercial:marker}}};
   await c.query('UPDATE reciclaje2.eventos_operacion SET resultado=$3::jsonb WHERE company_id=$1 AND evento_id=$2',[company,eventId,JSON.stringify(result)]);
  }
  detail=(await c.query('SELECT reciclaje2.obtener_operacion($1,$2) data',[company,payload.operacion_id])).rows[0].data;
  await c.query('COMMIT');
 }catch(e){await c.query('ROLLBACK');throw e;}finally{c.release();}
 // Finalization is already committed. Only confirmation is recoverable from here.
 const marker=detail.detalles?.confirmacion_comercial;
 if(marker?.origen!=='directa'||marker.aplazada||marker.confirmada)return {...result,operacion:{...result.operacion,detalles:detail.detalles,observaciones:detail.observaciones}};
 try{
  const confirmed=await confirm(company,user,payload.operacion_id,marker.evento_confirmacion_id,marker.datos_confirmacion,detail.tipo.codigo==='COMPRA',true);
  return {...result,operacion:{...result.operacion,detalles:confirmed.operacion.detalles,observaciones:confirmed.operacion.observaciones},confirmacion:confirmed.confirmacion};
 }catch(e){return {...result,confirmacion_pendiente:true,confirmacion_error:e.message,operacion:{...result.operacion,detalles:detail.detalles,observaciones:detail.observaciones}};}
}
