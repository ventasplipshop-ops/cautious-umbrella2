import crypto from "crypto";

import { httpError, requireObject, requireUuid } from "./http.js";



export const OPERATION_ACTIONS = [

  "registrar_operacion", "actualizar_operacion", "preparar_salida",

  "agregar_a_salida", "cancelar_operacion", "eliminar_operacion",

  "cancelar_salida", "finalizar_salida", "finalizar_compra_directa", "finalizar_venta_directa",

];



function uuidFromKey(key, scope) {

  const bytes = crypto.createHash("sha256").update(`${scope}:${key}`).digest().subarray(0, 16);

  bytes[6] = (bytes[6] & 0x0f) | 0x50;

  bytes[8] = (bytes[8] & 0x3f) | 0x80;

  const hex = bytes.toString("hex");

  return `${hex.slice(0,8)}-${hex.slice(8,12)}-${hex.slice(12,16)}-${hex.slice(16,20)}-${hex.slice(20)}`;

}



export function mainEventId(clientKey) {

  if (!clientKey) return crypto.randomUUID();

  try { return requireUuid(clientKey, "Idempotency-Key"); }

  catch { return uuidFromKey(clientKey, "reciclaje2:operacion"); }

}



export function prepareQuantityAdjustment(body, headerKey, operationId) {

  const input = requireObject(body, "body");

  const operacionId = requireUuid(operationId, "operacion_id");

  const salidaId = requireUuid(input.salida_id, "salida_id");

  const legacy = input.modo === undefined;

  const modo = legacy ? "cantidad" : String(input.modo);

  if (!["cantidad", "precio", "cantidad_y_precio"].includes(modo)) {

    throw httpError(400, "modo debe ser cantidad, precio o cantidad_y_precio.");

  }

  const motivo = legacy ? undefined : String(input.motivo ?? "").trim();

  if (!legacy && !motivo) throw httpError(400, "motivo es obligatorio.");

  const observacion = input.observacion == null ? undefined : String(input.observacion).trim();

  const topAllowed = new Set(["salida_id", "modo", "motivo", "observacion", "lineas"]);

  if (Object.keys(input).some((key) => !topAllowed.has(key))) {

    throw httpError(400, "El ajuste no admite cambios de cabecera, materiales, moneda ni totales.");

  }

  if (!Array.isArray(input.lineas) || input.lineas.length === 0) {

    throw httpError(400, "lineas requiere al menos un ajuste.");

  }

  const lineas = input.lineas.map((raw, index) => {

    const item = requireObject(raw, `lineas[${index}]`);

    const fields = modo === "cantidad"

      ? ["operacion_material_id", "cantidad_anterior", "cantidad_nueva"]

      : modo === "precio"

        ? ["operacion_material_id", "precio_anterior", "precio_nuevo"]

        : ["operacion_material_id", "cantidad_anterior", "cantidad_nueva", "precio_anterior", "precio_nuevo"];

    const allowed = new Set(fields);

    if (Object.keys(item).some((key) => !allowed.has(key))) {

      throw httpError(400, `lineas[${index}] contiene campos no admitidos para el modo ${modo}.`);

    }

    requireUuid(item.operacion_material_id, `lineas[${index}].operacion_material_id`);

    for (const field of fields.slice(1)) {

      if (!(field in item)) throw httpError(400, `lineas[${index}].${field} es obligatorio.`);

      if (!Number.isFinite(Number(item[field])) || Number(item[field]) <= 0) {

        if (field.startsWith("precio") && Number(item[field]) === 0) continue;

        throw httpError(400, `lineas[${index}].${field} debe ser ${field.startsWith("precio") ? "mayor o igual a cero" : "positiva"}.`);

      }

    }

    return Object.fromEntries(fields.map((field) => [field, field === "operacion_material_id" ? item[field] : Number(item[field])]));

  });

  return {

    eventoId: mainEventId(headerKey), operacionId, salidaId, lineas, modo, motivo, observacion,

    ajuste: legacy ? lineas : { modo, motivo, ...(observacion ? { observacion } : {}), lineas },

  };

}



function cancellationRefunds(data, eventId, action) {

  if ('devolucion' in data && 'devoluciones' in data) throw httpError(400, 'Informá devolucion o devoluciones, no ambas.');

  const multiple = 'devoluciones' in data;

  if (!multiple && !('devolucion' in data)) return data;

  if (multiple && !Array.isArray(data.devoluciones)) throw httpError(400, 'devoluciones debe ser un array.');

  const currencies = new Set();

  const refunds = (multiple ? data.devoluciones : [data.devolucion]).map((raw, index) => {

    const refund = requireObject(raw, 'devolucion');

    requireUuid(refund.moneda_id, 'devolucion.moneda_id');

    if (!Number.isFinite(Number(refund.monto)) || Number(refund.monto) <= 0) throw httpError(400, 'La devolución requiere importe positivo.');

    if (currencies.has(refund.moneda_id)) throw httpError(400, 'No repetir monedas en devoluciones.');

    currencies.add(refund.moneda_id);

    return { ...refund, evento_id: uuidFromKey(eventId, `reciclaje2:${action}:devolucion${multiple ? ':' + refund.moneda_id : ''}`) };

  });

  return { ...data, ...(multiple ? { devoluciones: refunds } : { devolucion: refunds[0] }) };

}

function validateCancellation(data, eventId) {

  requireUuid(data.operacion_id, 'datos.operacion_id');

  if (typeof data.motivo !== 'string' || !data.motivo.trim()) throw httpError(400, 'datos.motivo es obligatorio.');

  return cancellationRefunds(data, eventId, 'cancelar_operacion');

}

function validateSalidaCancellation(data, eventId) {

  requireUuid(data.salida_id, 'datos.salida_id');

  if (typeof data.motivo !== 'string' || !data.motivo.trim()) throw httpError(400, 'datos.motivo es obligatorio.');

  return cancellationRefunds(data, eventId, 'cancelar_salida');

}

function validateLogicalDeletion(data, eventId) {

  requireUuid(data.operacion_id, 'datos.operacion_id');

  return cancellationRefunds(data, eventId, 'eliminar_operacion');

}



function withTechnicalEvent(value, eventId, scope, { requireRate = true } = {}) {

  const item = requireObject(value, scope);

  if (item.monto === undefined || item.moneda_id === undefined || (requireRate && item.tipo_cambio === undefined)) {

    throw httpError(400, `${scope} requiere monto, moneda_id${requireRate ? " y tipo_cambio" : ""}.`);

  }

  requireUuid(item.moneda_id, `${scope}.moneda_id`);

  return { ...item, evento_id: uuidFromKey(eventId, `reciclaje2:finalizar_salida:${scope}`) };

}



function prepareFinalization(data, eventId) {

  requireUuid(data.salida_id, "datos.salida_id");

  const physical = Array.isArray(data.fisico) ? data.fisico.map((raw, index) => {

    const item = requireObject(raw, `datos.fisico[${index}]`);

    if (item.operacion_id !== undefined && item.operacion_id !== null) {

      requireUuid(item.operacion_id, `datos.fisico[${index}].operacion_id`);

    }

    if (item.operacion_material_id !== undefined && item.operacion_material_id !== null) {

      requireUuid(item.operacion_material_id, `datos.fisico[${index}].operacion_material_id`);

      if (!item.operacion_id) throw httpError(400, `datos.fisico[${index}].operacion_id es obligatorio cuando se informa operacion_material_id.`);

    }

    return item;

  }) : [];

  const liquidations = Array.isArray(data.liquidaciones) ? data.liquidaciones : [];

  const prepared = {

    ...data,

    fisico: physical,

    liquidaciones: liquidations.map((raw, index) => {

      const item = requireObject(raw, `datos.liquidaciones[${index}]`);

      requireUuid(item.operacion_id, `datos.liquidaciones[${index}].operacion_id`);

      if (item.modelo_version !== undefined && Number(item.modelo_version) !== 2) {

        throw httpError(400, `datos.liquidaciones[${index}].modelo_version debe ser 2.`);

      }

      const stable = `${item.operacion_id}:${index}`;

      return {

        ...item,

        evento_id: uuidFromKey(eventId, `reciclaje2:finalizar_salida:liquidacion:${stable}`),

        pagos_fisicos: (Array.isArray(item.pagos_fisicos) ? item.pagos_fisicos : []).map((x, i) =>

          withTechnicalEvent(x, eventId, `pago:${stable}:${i}`)),

        vueltos: (Array.isArray(item.vueltos) ? item.vueltos : []).map((x, i) =>

          withTechnicalEvent(x, eventId, `vuelto:${stable}:${i}`)),

      };

    }),

    gastos: (Array.isArray(data.gastos) ? data.gastos : []).map((x, i) => withTechnicalEvent(x, eventId, `gasto:${i}`)),

  };

  if (Array.isArray(data.devoluciones)) prepared.devoluciones = data.devoluciones.map((x, i) => withTechnicalEvent(x, eventId, `devolucion:${i}`, { requireRate: false }));

  else if (data.devolucion) prepared.devolucion = withTechnicalEvent(data.devolucion, eventId, "devolucion:legacy", { requireRate: false });

  if (Array.isArray(data.diferencias)) prepared.diferencias = data.diferencias.map((x, i) => withTechnicalEvent(x, eventId, `diferencia:${i}`, { requireRate: false }));

  else if (data.diferencia) prepared.diferencia = withTechnicalEvent(data.diferencia, eventId, "diferencia:legacy", { requireRate: false });

  return prepared;

}



function prepareDirectPurchase(data, eventId, action = "finalizar_compra_directa") {
  if(data.validar_mas_adelante!==undefined&&typeof data.validar_mas_adelante!=="boolean")throw httpError(400,"validar_mas_adelante debe ser booleano.");
  const sale = action === "finalizar_venta_directa";
  const direction = sale ? "salida" : "entrada";

  requireUuid(data.operacion_id, "datos.operacion_id");

  if (!Array.isArray(data.fisico) || data.fisico.length === 0) {

    throw httpError(400, "datos.fisico requiere al menos una recepción.");

  }

  const physical = data.fisico.map((raw, index) => {

    const item = requireObject(raw, `datos.fisico[${index}]`);

    requireUuid(item.operacion_material_id, `datos.fisico[${index}].operacion_material_id`);

    requireUuid(item.material_id, `datos.fisico[${index}].material_id`);

    requireUuid(item.deposito_id, `datos.fisico[${index}].deposito_id`);

    if (item.tipo !== undefined && item.tipo !== direction) throw httpError(400, "Tipo de movimiento incompatible con la operación directa.");

    if (!Number.isFinite(Number(item.cantidad)) || (sale ? Number(item.cantidad) >= 0 : Number(item.cantidad) <= 0)) throw httpError(400, "Signo físico incompatible con la operación directa.");

    return { ...item, tipo: direction };

  });

  if (data.pagos !== undefined && data.pago !== undefined) throw httpError(400, 'Informar pago o pagos, no ambos.');
  const multiple = data.pagos !== undefined;
  if (multiple && !Array.isArray(data.pagos)) throw httpError(400, 'datos.pagos debe ser un array.');
  const payments = (multiple ? data.pagos : data.pago == null ? [] : [data.pago]).map((raw, index) => {
    const label = multiple ? `datos.pagos[${index}]` : 'datos.pago';
    const item = requireObject(raw, label);
    if (!Number.isFinite(Number(item.monto)) || Number(item.monto) <= 0) throw httpError(400, `${label}.monto debe ser positivo.`);
    requireUuid(item.moneda_id, `${label}.moneda_id`);
    requireUuid(item.forma_pago_id, `${label}.forma_pago_id`);
    if (!Number.isFinite(Number(item.tipo_cambio)) || Number(item.tipo_cambio) <= 0) throw httpError(400, `${label}.tipo_cambio debe ser positivo.`);
    const humanPayment = { ...item };
    delete humanPayment.evento_id;
    delete humanPayment.origen_fondos;
    delete humanPayment.grupo_dinero_id;
    delete humanPayment.grupo_transporte_id;
    return { ...humanPayment, origen_fondos: 'caja', evento_id: uuidFromKey(eventId, multiple ? `reciclaje2:${action}:pago:${index}` : `reciclaje2:${action}:pago`) };
  });

  const contract = { ...data };

  delete contract.liquidacion_evento_id;

  delete contract.movimiento_grupo_id;

  return {

    ...contract,

    fisico: physical,

    ...(multiple ? { pagos: payments } : payments.length ? { pago: payments[0] } : {}),

    liquidacion_evento_id: uuidFromKey(eventId, `reciclaje2:${action}:liquidacion`),

  };

}



export function prepareOperationCommand(body, headerKey) {

  requireObject(body, "body");

  if (!OPERATION_ACTIONS.includes(body.accion)) throw httpError(400, "acción no admitida.");

  let data = requireObject(body.datos);

  const eventId = mainEventId(headerKey || body.evento_id);

  if (body.accion === "cancelar_operacion") data = validateCancellation(data, eventId);

  if (body.accion === "cancelar_salida") data = validateSalidaCancellation(data, eventId);

  if (body.accion === "eliminar_operacion") data = validateLogicalDeletion(data, eventId);

  if (body.accion === "finalizar_salida") data = prepareFinalization(data, eventId);

  if (["finalizar_compra_directa", "finalizar_venta_directa"].includes(body.accion)) data = prepareDirectPurchase(data, eventId, body.accion);

  return { eventoId: eventId, accion: body.accion, datos: data, idempotencyKey: eventId };

}

