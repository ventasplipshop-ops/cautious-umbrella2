import { Router } from "express";
import sql from "../services/sql.js";
import { asyncHandler, command } from "../http.js";
import { prepareOperationCommand, prepareQuantityAdjustment } from "../operation-command.js";
function actions(service,allowed){const x=Router();x.post("/",asyncHandler(async(q,r)=>{const c=command(q.body,allowed);r.json(await service(q.companyId,c.eventoId,c.accion,c.datos));}));return x;}
export const operaciones=Router();
operaciones.post("/",asyncHandler(async(q,r)=>{
  const c=prepareOperationCommand(q.body,q.get?.("idempotency-key"));
  r.set?.("X-Idempotency-Key",c.idempotencyKey);
  r.set?.("X-Evento-Id",c.eventoId);
  r.json(await (['finalizar_compra_directa','finalizar_venta_directa'].includes(c.accion)
    ? sql.finalizarDirectaConfirmada(q.companyId,q.auth,c.eventoId,c.accion,c.datos)
    : c.accion==='finalizar_salida' ? sql.finalizarSalidaConDevoluciones(q.companyId,q.auth,c.eventoId,c.accion,c.datos) : sql.operacion(q.companyId,c.eventoId,c.accion,c.datos)));
}));
export const ajustesOperacion=Router();
ajustesOperacion.post("/:operacion_id/ajustar-cantidades",asyncHandler(async(q,r)=>{
  const c=prepareQuantityAdjustment(q.body,q.get?.("idempotency-key"),q.params.operacion_id);
  r.set?.("X-Idempotency-Key",c.eventoId);
  r.set?.("X-Evento-Id",c.eventoId);
  r.json(await sql.ajustarCantidadesOperacion(q.companyId,c.eventoId,c.salidaId,c.operacionId,JSON.stringify(c.ajuste)));
}));
ajustesOperacion.post("/:operacion_id/confirmacion-comercial",asyncHandler(async(q,r)=>{
  const c=command(q.body,["confirmar_comercial_venta"]);
  r.json(await sql.confirmarVentaComercial(q.companyId,q.auth,q.params.operacion_id,c.eventoId,c.datos));
}));
ajustesOperacion.post("/:operacion_id/confirmacion-compra",asyncHandler(async(q,r)=>{
  const c=command(q.body,["confirmar_recepcion_compra"]);
  r.json(await sql.confirmarCompraRecibida(q.companyId,q.auth,q.params.operacion_id,c.eventoId,c.datos));
}));
ajustesOperacion.post('/:operacion_id/fijar-deuda-usd',asyncHandler(async(q,r)=>{
 const c=command(q.body,['fijar_deuda_usd']);
 r.json(await sql.fijarDeudaVentaUsd(q.companyId,q.auth,q.params.operacion_id,c.eventoId,c.datos));
}));
export const dinero=actions(sql.dinero,["entrega","devolucion","justificacion_operacion","gasto","gasto_pendiente","cobro","pago","diferencia","ajuste","liquidacion_operacion","pago_fisico_operacion","vuelto_recibido"]);
export const inventario=actions(sql.inventarioAccion,["ajuste","transferencia","transformacion"]);
export const finanzas=actions(sql.finanzasAccion,["crear_obligacion","definir_plan_pago","modificar_plan_pago","anular_obligacion"]);

ajustesOperacion.post('/:operacion_id/devoluciones-materiales',asyncHandler(async(q,r)=>{
 const c=command(q.body,['declarar','retorno_viaje','preparar_retorno']);
 r.json(await sql.devolucionMaterial(q.companyId,q.auth,q.params.operacion_id,c.eventoId,c.accion,c.datos));
}));
ajustesOperacion.post('/:operacion_id/devoluciones-materiales/ejecutar',asyncHandler(async(q,r)=>{
 r.json(await sql.ejecutarAjusteDevolucion(q.companyId,q.auth,q.params.operacion_id,q.body));
}));
