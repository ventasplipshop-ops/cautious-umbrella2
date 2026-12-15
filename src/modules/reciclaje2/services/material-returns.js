import {validateNewExpenses} from '../expense-categories.js';
import { createHash } from 'node:crypto';
import { httpError, requireUuid, requireObject } from '../http.js';
const KEY = 'devoluciones_materiales';
const fail = m => { throw httpError(409, m); };
const uuid = (id, label) => { const h = createHash('sha256').update(id + ':' + label).digest('hex'); return `${h.slice(0, 8)}-${h.slice(8, 12)}-5${h.slice(13, 16)}-a${h.slice(17, 20)}-${h.slice(20, 32)}`; };
const qty = (v, label = 'Cantidad') => { if (!['string', 'number'].includes(typeof v) || !/^\d+(?:\.\d{1,3})?$/.test(String(v)))
    throw httpError(400, label + ' debe ser no negativa y admitir hasta 3 decimales.'); const n = Math.round(Number(v) * 1000); if (!Number.isSafeInteger(n) || n > 99999999999999)
    throw httpError(400, label + ' fuera de rango.'); return n; };
const num = n => n / 1000;
const actor = (company, user) => { requireUuid(company, 'Empresa'); requireUuid(user?.id ?? user?.user_id, 'Usuario'); if (user?.role !== 'admin' || (user.company_id && user.company_id !== company))
    throw httpError(403, 'Se requiere autorización administrativa de la empresa.'); return user.id ?? user.user_id; };
const block = op => { const b = op.detalles?.[KEY]; if (b == null)
    return { version: 1, registros: [] }; if (b.version !== 1 || !Array.isArray(b.registros))
    fail('El registro de devoluciones requiere revisión de compatibilidad.'); return structuredClone(b); };
const one = async (c, sql, p) => (await c.query(sql, p)).rows[0];
function status(r, finalized) { for (const l of r.lineas) {
    l.cantidad_pendiente = num(qty(l.cantidad_devuelta) - qty(l.cantidad_retornada));
    const pending = l.ajuste_negativo?.estado === 'PENDIENTE_AJUSTE' || l.retornos.some(a => a.estado === 'PENDIENTE_AJUSTE');
    l.estado = !finalized ? 'DECLARADA' : pending ? 'PENDIENTE_AJUSTE' : l.cantidad_pendiente === 0 ? 'RESUELTA' : l.cantidad_retornada > 0 ? 'RETORNO_PARCIAL' : 'PENDIENTE_RETORNO';
} r.estado = !finalized ? 'DECLARADA' : r.lineas.some(l => l.estado === 'PENDIENTE_AJUSTE') ? 'PENDIENTE_AJUSTE' : r.lineas.every(l => l.estado === 'RESUELTA') ? 'RESUELTA' : r.lineas.some(l => l.cantidad_retornada > 0) ? 'RETORNO_PARCIAL' : 'PENDIENTE_RETORNO'; }
async function save(c, company, op, b, note) { const detalles = { ...op.detalles, [KEY]: b }; const notes = [op.observaciones, note].filter(Boolean).join('\n'); await c.query('SELECT reciclaje2.upsert_operacion($1,$2,$3,$4,$5,$6,$7,$8,$9,$10,$11,$12,$13,$14,$15,$16,$17,$18,$19,$20::jsonb)', [op.id, company, op.tipo_operacion_id, op.etapa_operacion_id, op.socio_id, op.grupo_transporte_id, op.grupo_dinero_id, op.transportista_id, op.deposito_id, op.direccion, op.ubicacion, op.monto, op.moneda_id, op.tipo_cambio, op.monto_ars, op.forma_pago_id, op.referencia, op.descripcion, notes, JSON.stringify(detalles)]); op.detalles = detalles; op.observaciones = notes; }
async function context(c, company, id, salidaId) { requireUuid(id, 'Operación'); requireUuid(salidaId, 'Viaje'); const trip = await one(c, 'SELECT * FROM reciclaje2.salidas_transporte WHERE company_id=$1 AND id=$2 FOR UPDATE', [company, salidaId]); if (!trip)
    fail('El viaje no pertenece a la empresa.'); const op = await one(c, `SELECT o.*,t.codigo tipo_codigo,e.codigo etapa_codigo FROM reciclaje2.operaciones o JOIN reciclaje2.tipos_operacion t ON t.id=o.tipo_operacion_id JOIN reciclaje2.etapas_operacion e ON e.id=o.etapa_operacion_id WHERE o.company_id=$1 AND o.id=$2 FOR UPDATE OF o`, [company, id]); if (!op || op.eliminada || op.tipo_codigo !== 'VENTA' || !['EN_PROCESO', 'FINALIZADA'].includes(op.etapa_codigo))
    fail('Solo se admiten ventas con transporte en proceso o finalizadas.'); const link = await one(c, "SELECT id FROM reciclaje2.salida_operaciones WHERE company_id=$1 AND salida_id=$2 AND operacion_id=$3 AND estado='activa'", [company, salidaId, id]); if (!link || op.grupo_transporte_id !== trip.grupo_transporte_id || op.transportista_id !== trip.transportista_id)
    fail('La venta no pertenece al viaje y transportista indicados.'); const driver = await one(c, 'SELECT id,nombre FROM reciclaje2.transportistas WHERE company_id=$1 AND id=$2', [company, trip.transportista_id]), buyer = await one(c, 'SELECT id,nombre FROM reciclaje2.socios WHERE company_id=$1 AND id=$2', [company, op.socio_id]); if (!driver || !buyer)
    fail('No se identificó el transportista o comprador real.'); return { trip, op, driver, buyer, link }; }
async function depot(c, company, id) { requireUuid(id, 'Depósito'); if (!await one(c, 'SELECT id FROM reciclaje2.depositos WHERE company_id=$1 AND id=$2 AND activo', [company, id]))
    fail('Seleccioná un depósito activo de la empresa.'); }
async function event(c, company, id, action, data, opId, work) { requireUuid(id, 'Evento'); await c.query('SELECT pg_advisory_xact_lock(hashtextextended($1,20))', [company + ':' + id]); const previous = await one(c, 'SELECT * FROM reciclaje2.eventos_operacion WHERE company_id=$1 AND evento_id=$2', [company, id]); if (previous) {
    const equal = (await one(c, 'SELECT $1::jsonb=$2::jsonb same', [JSON.stringify(previous.datos), JSON.stringify(data)])).same;
    if (previous.operacion_id !== opId || previous.accion !== action || !equal || !previous.completed_at)
        fail('El evento ya existe con otros datos o está incompleto.');
    return previous.resultado;
} const result = await work(); await c.query('INSERT INTO reciclaje2.eventos_operacion(company_id,evento_id,accion,operacion_id,datos,resultado,completed_at) VALUES($1,$2,$3,$4,$5::jsonb,$6::jsonb,now())', [company, id, action, opId, JSON.stringify(data), JSON.stringify(result)]); return result; }
export function materialReturnsService(db) {
    async function command(company, user, opId, eventId, action, input) {
        const userId = actor(company, user);
        requireObject(input);
        const allowed = { declarar: ['salida_id', 'devolucion_id', 'revision', 'lineas', 'observaciones'], retorno_viaje: ['salida_id', 'devolucion_id', 'revision', 'lineas', 'observaciones'], preparar_retorno: ['salida_id', 'devolucion_id', 'revision', 'linea_id', 'cantidad', 'deposito_id', 'observaciones'] }[action];
        if (!allowed || Object.keys(input).some(k => !allowed.includes(k)))
            throw httpError(400, 'Comando de devolución no válido.');
        const data = { ...input, usuario_id: userId };
        const c = await db.connect();
        try {
            await c.query('BEGIN');
            const result = await event(c, company, eventId, 'dev_material_' + action, data, opId, async () => {
                const { trip, op, driver, buyer, link } = await context(c, company, opId, input.salida_id), b = block(op), date = (await one(c, 'SELECT now() fecha')).fecha;
                requireUuid(input.devolucion_id, 'Devolución');
                let r = b.registros.find(x => x.id === input.devolucion_id);
                if (!r && b.registros.some(x => x.salida_id === trip.id))
                    fail('La carga ya tiene una devolución. Actualizá antes de continuar.');
                if (r && r.salida_id !== trip.id)
                    fail('La devolución pertenece a otro viaje.');
                if ((r?.revision ?? 0) !== input.revision)
                    fail('La devolución cambió. Actualizá antes de continuar.');
                if (input.observaciones !== undefined && (typeof input.observaciones !== 'string' || input.observaciones.length > 10000))
                    throw httpError(400, 'Observaciones inválidas.');
                if (action === 'declarar') {
                    if (trip.estado !== 'abierta' || op.etapa_codigo !== 'EN_PROCESO')
                        fail('La declaración comercial requiere un viaje abierto.');
                    const lines = (await c.query('SELECT om.*,m.nombre,m.unidad FROM reciclaje2.operacion_materiales om JOIN reciclaje2.materiales m ON m.id=om.material_id AND m.company_id=om.company_id WHERE om.company_id=$1 AND om.operacion_id=$2 ORDER BY om.id', [company, opId])).rows;
                    if (!Array.isArray(input.lineas) || input.lineas.length !== lines.length || new Set(input.lineas.map(l => l.linea_id)).size !== lines.length)
                        fail('Deben informarse exactamente los materiales de la carga.');
                    const origin = op.deposito_id ?? trip.deposito_id;
                    await depot(c, company, origin);
                    const next = lines.map(l => { const incoming = input.lineas.find(x => x.linea_id === l.id); if (!incoming || Object.keys(incoming).some(k => !['linea_id', 'cantidad_devuelta'].includes(k)))
                        fail('Línea de devolución inválida.'); const previous = r?.lineas.find(x => x.linea_id === l.id), sent = qty(previous?.cantidad_enviada ?? l.cantidad), returned = qty(incoming.cantidad_devuelta); if (returned > sent)
                        fail('La devolución supera la cantidad enviada.'); if (sent - returned <= 0)
                        fail('La cantidad definitiva debe ser mayor que cero. Si la devolución es total, eliminá el material o la carga mediante el mecanismo correspondiente, o ingresá una cantidad positiva.'); const unchanged = previous && qty(previous.cantidad_devuelta) === returned; return { linea_id: l.id, material_id: l.material_id, nombre: l.nombre, unidad: l.unidad, cantidad_enviada: num(sent), cantidad_devuelta: num(returned), cantidad_definitiva: num(sent - returned), cantidad_retornada: unchanged ? previous.cantidad_retornada : 0, cantidad_retornada_viaje: unchanged ? previous.cantidad_retornada_viaje : null, cantidad_pendiente: num(returned), ajuste_negativo: null, retornos: [], estado: 'DECLARADA' }; });
                    if (!r) {
                        r = { id: input.devolucion_id, salida_id: trip.id, operacion_id: opId, carga_id: link.id, transportista_id: driver.id, transportista_nombre: driver.nombre, socio_id: buyer.id, socio_nombre: buyer.nombre, deposito_origen_id: origin, fecha: date, usuario_id: userId, revision: 0, lineas: [], historial: [], observaciones: '' };
                        b.registros.push(r);
                    }
                    r.historial.push({ accion: 'declarar', fecha: date, usuario_id: userId, lineas: next.map(l => ({ linea_id: l.linea_id, cantidad_devuelta: l.cantidad_devuelta, cantidad_definitiva: l.cantidad_definitiva })) });
                    r.lineas = next;
                }
                else if (action === 'retorno_viaje') {
                    if (!r || trip.estado !== 'abierta')
                        fail('La devolución no está disponible en un viaje abierto.');
                    if (!Array.isArray(input.lineas) || input.lineas.length !== r.lineas.length || new Set(input.lineas.map(l => l.linea_id)).size !== r.lineas.length)
                        fail('Completá el retorno físico de todos los materiales.');
                    for (const l of r.lineas) {
                        const i = input.lineas.find(x => x.linea_id === l.linea_id);
                        if (!i || Object.keys(i).some(k => !['linea_id', 'cantidad_retornada'].includes(k)))
                            fail('Línea de retorno físico inválida.');
                        const n = qty(i.cantidad_retornada);
                        if (n > qty(l.cantidad_devuelta))
                            fail('El retorno físico supera la devolución del comprador.');
                        l.cantidad_retornada_viaje = num(n);
                        l.cantidad_retornada = num(n);
                        l.ajuste_negativo = null;
                    }
                    r.historial.push({ accion: 'retorno_viaje', fecha: date, usuario_id: userId, lineas: r.lineas.map(l => ({ linea_id: l.linea_id, cantidad_retornada: l.cantidad_retornada })) });
                }
                else {
                    if (!r || trip.estado !== 'finalizada' || op.etapa_codigo !== 'FINALIZADA')
                        fail('Los retornos posteriores requieren el viaje finalizado.');
                    const l = r.lineas.find(x => x.linea_id === input.linea_id);
                    if (!l || l.ajuste_negativo?.estado === 'PENDIENTE_AJUSTE' || l.retornos.some(x => x.estado === 'PENDIENTE_AJUSTE'))
                        fail('Recuperá primero el ajuste pendiente de este material.');
                    const n = qty(input.cantidad);
                    if (n <= 0 || n > qty(l.cantidad_pendiente))
                        fail('El retorno debe ser positivo y no superar la cantidad pendiente.');
                    await depot(c, company, input.deposito_id);
                    const adjustmentId = uuid(eventId, 'inventario');
                    l.retornos.push({ id: eventId, evento_id: adjustmentId, cantidad: num(n), deposito_id: input.deposito_id, fecha: date, usuario_id: userId, estado: 'PENDIENTE_AJUSTE', movimientos: [], datos: { deposito_id: input.deposito_id, material_id: l.material_id, cantidad: num(n), motivo: 'Retorno físico de material pendiente de devolución', movimiento_grupo_id: uuid(adjustmentId, 'grupo'), devolucion_id: r.id, operacion_id: opId, salida_id: trip.id, linea_id: l.linea_id, transportista_id: driver.id, socio_id: buyer.id, usuario_id: userId } });
                }
                r.revision++;
                r.actualizada_en = date;
                r.actualizada_por = userId;
                if (input.observaciones !== undefined)
                    r.observaciones = input.observaciones;
                status(r, trip.estado === 'finalizada');
                await save(c, company, op, b, `Devolución de material · ${buyer.nombre} · ${driver.nombre}: ${r.lineas.filter(l => l.cantidad_devuelta > 0).map(l => `${l.nombre}: enviados ${l.cantidad_enviada}, devueltos ${l.cantidad_devuelta}, venta ${l.cantidad_definitiva}, retornados ${l.cantidad_retornada}, pendientes ${l.cantidad_pendiente} ${l.unidad}`).join('; ')}.${input.observaciones ? ' ' + input.observaciones : ''}`);
                return { registro: r };
            });
            await c.query('COMMIT');
            return result;
        }
        catch (e) {
            await c.query('ROLLBACK');
            throw e;
        }
        finally {
            c.release();
        }
    }
    async function execute(company, user, opId, input) {
        const userId = actor(company, user);
        requireObject(input);
        if (Object.keys(input).some(k => !['salida_id', 'devolucion_id', 'linea_id', 'retorno_id'].includes(k)))
            throw httpError(400, 'Recuperación de ajuste inválida.');
        const c = await db.connect();
        try {
            await c.query('BEGIN');
            const { trip, op } = await context(c, company, opId, input.salida_id);
            if (trip.estado !== 'finalizada' || op.etapa_codigo !== 'FINALIZADA')
                fail('El ajuste solo puede ejecutarse después de finalizar el viaje.');
            const b = block(op), r = b.registros.find(x => x.id === input.devolucion_id), l = r?.lineas.find(x => x.linea_id === input.linea_id);
            if (!l)
                fail('No se encontró el material de la devolución.');
            const a = input.retorno_id ? l.retornos.find(x => x.id === input.retorno_id) : l.ajuste_negativo;
            if (!a)
                fail('No hay un ajuste preparado para recuperar.');
            if (a.estado === 'CONFIRMADO') {
                await c.query('COMMIT');
                return { registro: r };
            }
            await one(c, 'SELECT reciclaje2.orquestar_inventario($1,$2,$3,$4::jsonb) data', [company, a.evento_id, 'ajuste', JSON.stringify(a.datos)]);
            const physical = (await c.query('SELECT id,cantidad,deposito_id,material_id FROM reciclaje2.movimientos_stock WHERE company_id=$1 AND evento_operacion_id=(SELECT id FROM reciclaje2.eventos_operacion WHERE company_id=$1 AND evento_id=$2)', [company, a.evento_id])).rows;
            if (physical.length !== 1 || Number(physical[0].cantidad) !== Number(a.datos.cantidad) || physical[0].deposito_id !== a.datos.deposito_id || physical[0].material_id !== l.material_id)
                fail('El resultado del ajuste no coincide con la devolución.');
            a.estado = 'CONFIRMADO';
            a.movimientos = physical.map(m => m.id);
            a.confirmado_en = (await one(c, 'SELECT now() fecha')).fecha;
            a.confirmado_por = userId;
            if (input.retorno_id)
                l.cantidad_retornada = num(qty(l.cantidad_retornada) + qty(a.cantidad));
            r.historial.push({ accion: input.retorno_id ? 'retorno_fisico' : 'ajuste_pendiente_retorno', linea_id: l.linea_id, evento_id: a.evento_id, movimientos: a.movimientos, cantidad: a.datos.cantidad, deposito_id: a.datos.deposito_id, fecha: a.confirmado_en, usuario_id: userId });
            r.revision++;
            status(r, true);
            await save(c, company, op, b, `${input.retorno_id ? 'Retorno físico' : 'Retiro de disponibilidad por retorno pendiente'}: ${l.nombre}, ${Math.abs(a.datos.cantidad)} ${l.unidad}. Estado: ${r.estado}.`);
            await c.query('COMMIT');
            return { registro: r };
        }
        catch (e) {
            await c.query('ROLLBACK');
            throw e;
        }
        finally {
            c.release();
        }
    }
    async function finalize(company, user, eventId, action, data) {
        requireUuid(data.salida_id, 'Viaje');
        const c = await db.connect();
        let released = false;
        try {
            await c.query('BEGIN');
            await c.query('SELECT pg_advisory_xact_lock(hashtextextended($1,20))', [company + ':' + eventId]);
            const old = await one(c, 'SELECT id FROM reciclaje2.eventos_operacion WHERE company_id=$1 AND evento_id=$2', [company, eventId]);
            if (old) {
                const result = (await one(c, 'SELECT reciclaje2.orquestar_operacion($1,$2,$3,$4::jsonb) data', [company, eventId, action, JSON.stringify(data)])).data;
                await c.query('COMMIT');
                return result;
            }
            await validateNewExpenses(c, company, data.gastos ?? []);
            const trip = await one(c, 'SELECT * FROM reciclaje2.salidas_transporte WHERE company_id=$1 AND id=$2 FOR UPDATE', [company, data.salida_id]);
            if (!trip)
                fail('No se encontró el viaje.');
            const operations = (await c.query("SELECT o.* FROM reciclaje2.operaciones o JOIN reciclaje2.salida_operaciones so ON so.company_id=o.company_id AND so.operacion_id=o.id WHERE so.company_id=$1 AND so.salida_id=$2 AND so.estado='activa' ORDER BY o.id FOR UPDATE OF o", [company, trip.id])).rows;
            const finalDate = (await one(c, 'SELECT now() fecha')).fecha;
            const updates = [];
            for (const op of operations) {
                const b = block(op), records = b.registros.filter(r => r.salida_id === trip.id);
                if (records.length)
                    actor(company, user);
                for (const r of records) {
                    for (const l of r.lineas) {
                        const actual = await one(c, 'SELECT cantidad FROM reciclaje2.operacion_materiales WHERE company_id=$1 AND operacion_id=$2 AND id=$3', [company, op.id, l.linea_id]);
                        if (!actual || qty(actual.cantidad) !== qty(l.cantidad_definitiva))
                            fail('La cantidad comercial no coincide con la devolución declarada. Revisá Recepción.');
                        if (l.cantidad_retornada_viaje == null && l.cantidad_devuelta > 0)
                            fail('Indicá si el transportista devolvió físicamente cada material en Dinero.');
                        l.cantidad_retornada = l.cantidad_retornada_viaje ?? 0;
                        const n = qty(l.cantidad_devuelta) - qty(l.cantidad_retornada);
                        if (n > 0) {
                            const fisico = (data.fisico ?? []).filter(p => p.operacion_id === op.id && p.operacion_material_id === l.linea_id);
                            if (fisico.length !== 1 || fisico[0].tipo !== 'salida' || qty(Math.abs(fisico[0].cantidad)) !== qty(l.cantidad_definitiva))
                                fail('No se identificó una salida física inequívoca para el material devuelto.');
                            const dep = fisico[0].deposito_id ?? trip.deposito_id;
                            await depot(c, company, dep);
                            const id = uuid(r.id, 'negativo:' + l.linea_id);
                            l.ajuste_negativo = { evento_id: id, cantidad: -num(n), deposito_id: dep, estado: 'PENDIENTE_AJUSTE', fecha: finalDate, usuario_id: user.id ?? user.user_id, movimientos: [], datos: { deposito_id: dep, material_id: l.material_id, cantidad: -num(n), motivo: 'Material devuelto por el comprador, pendiente de retorno físico', movimiento_grupo_id: uuid(id, 'grupo'), devolucion_id: r.id, operacion_id: op.id, salida_id: trip.id, linea_id: l.linea_id, transportista_id: r.transportista_id, socio_id: r.socio_id, usuario_id: user.id ?? user.user_id } };
                        }
                    }
                    status(r, true);
                    r.revision++;
                    r.actualizada_en = finalDate;
                    r.actualizada_por = user.id ?? user.user_id;
                    r.historial.push({ accion: 'finalizacion_viaje', fecha: finalDate, usuario_id: user.id ?? user.user_id, evento_id: eventId });
                }
                if (records.length)
                    updates.push({ op, b });
            }
            const result = (await one(c, 'SELECT reciclaje2.orquestar_operacion($1,$2,$3,$4::jsonb) data', [company, eventId, action, JSON.stringify(data)])).data;
            for (const { op, b } of updates) {
                const fresh = await one(c, 'SELECT * FROM reciclaje2.operaciones WHERE company_id=$1 AND id=$2', [company, op.id]);
                await save(c, company, fresh, b, 'Rendición finalizada. Devolución de materiales registrada; los ajustes pendientes se recuperan desde Inventario.');
            }
            await c.query('COMMIT');
            c.release();
            released = true;
            // Inventory adjustments are independent transactions AFTER trip finalization.
            // A failed attempt leaves its durable intent and hold available for recovery.
            for (const { op, b } of updates)
                for (const r of b.registros.filter(x => x.salida_id === trip.id))
                    for (const l of r.lineas)
                        if (l.ajuste_negativo?.estado === 'PENDIENTE_AJUSTE') {
                            try {
                                await execute(company, user, op.id, { salida_id: trip.id, devolucion_id: r.id, linea_id: l.linea_id });
                            }
                            catch { /* Durable PENDIENTE_AJUSTE; never repeat the finalized trip. */ }
                        }
            return result;
        }
        catch (e) {
            if (!released)
                await c.query('ROLLBACK');
            throw e;
        }
        finally {
            if (!released)
                c.release();
        }
    }
    async function list(company, { estado = 'pendientes', busqueda = '', limit = 25, offset = 0 } = {}) { requireUuid(company, 'Empresa'); if (!Number.isInteger(limit) || limit < 1 || limit > 200 || !Number.isInteger(offset) || offset < 0)
        throw httpError(400, 'Paginación inválida.'); const rows = (await db.query(`SELECT o.id,o.referencia,o.detalles,e.codigo etapa FROM reciclaje2.operaciones o JOIN reciclaje2.tipos_operacion t ON t.id=o.tipo_operacion_id JOIN reciclaje2.etapas_operacion e ON e.id=o.etapa_operacion_id WHERE o.company_id=$1 AND NOT o.eliminada AND t.codigo='VENTA' AND o.detalles ? $2 ORDER BY o.created_at DESC,o.id`, [company, KEY])).rows; const all = []; for (const op of rows) {
        for (const r of block(op).registros) {
            for (const l of r.lineas) {
                if (!l.cantidad_devuelta)
                    continue;
                all.push({ operacion_id: op.id, referencia: op.referencia, registro: r, linea: l, etapa: op.etapa });
            }
        }
    } const q = busqueda.toLocaleLowerCase(); const filtered = all.filter(x => (estado === 'todos' || estado === 'pendientes' ? estado === 'todos' || x.linea.estado !== 'RESUELTA' : x.linea.estado === estado) && (!q || [x.registro.transportista_nombre, x.registro.socio_nombre, x.linea.nombre].some(s => String(s ?? '').toLocaleLowerCase().includes(q)))); return { total: filtered.length, limit, offset, items: filtered.slice(offset, offset + limit) }; }
    async function holds(company, connection = db) { requireUuid(company, 'Empresa'); const rows = (await connection.query(`SELECT o.detalles FROM reciclaje2.operaciones o JOIN reciclaje2.etapas_operacion e ON e.id=o.etapa_operacion_id WHERE o.company_id=$1 AND NOT o.eliminada AND e.codigo='FINALIZADA' AND o.detalles ? $2`, [company, KEY])).rows; const result = []; for (const op of rows)
        for (const r of block(op).registros)
            for (const l of r.lineas)
                if (l.ajuste_negativo?.estado === 'PENDIENTE_AJUSTE')
                    result.push({ deposito_id: l.ajuste_negativo.deposito_id, material_id: l.material_id, cantidad: Math.abs(l.ajuste_negativo.datos.cantidad) }); return result; }
    async function inventory(company, ...filters) { requireUuid(company, 'Empresa'); const c = await db.connect(); try {
        await c.query('BEGIN ISOLATION LEVEL REPEATABLE READ READ ONLY');
        const rows = (await one(c, 'SELECT reciclaje2.listar_inventario($1,$2,$3,$4,$5) data', [company, ...filters])).data;
        const pending = await holds(company, c);
        const result = rows.map(row => ({ ...row, pendiente_ajuste_devolucion: pending.filter(h => h.deposito_id === row.deposito_id && h.material_id === row.material_id).reduce((n, h) => n + h.cantidad, 0) }));
        await c.query('COMMIT');
        return result;
    }
    catch (e) {
        await c.query('ROLLBACK');
        throw e;
    }
    finally {
        c.release();
    } }
    return { inventarioConDevoluciones: inventory, devolucionMaterial: command, ejecutarAjusteDevolucion: execute, finalizarSalidaConDevoluciones: finalize, listarDevolucionesMaterial: list, retencionesDevolucion: holds };
}
