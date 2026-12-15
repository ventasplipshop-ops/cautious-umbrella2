import {expenseCatalog,expensePresentation,validateNewExpenses} from '../expense-categories.js';
import {saleDebtUsdService} from './sale-debt-usd.js';
import { companyCatalogsService } from './company-catalogs.js';
import { companyTransfersService } from './company-transfers.js';
import { materialReturnsService } from './material-returns.js';
import { commercialConfirmationService } from './commercial-confirmation.js';
export const calls = {
  listarOperaciones: "SELECT reciclaje2.listar_operaciones($1,$2,$3,$4,$5,$6,$7,$8,$9,$10,$11) AS data",
  obtenerOperacion: "SELECT reciclaje2.obtener_operacion($1,$2) AS data",
  listarSalidas: "SELECT reciclaje2.listar_salidas($1,$2,$3,$4,$5,$6,$7,$8) AS data",
  obtenerSalida: "SELECT reciclaje2.obtener_salida($1,$2) AS data",
  listarCaja: "SELECT reciclaje2.listar_movimientos_caja($1,$2,$3,$4,$5,$6,$7,$8,$9,$10,$11) AS data",
  listarGastos: "SELECT reciclaje2.listar_gastos($1,$2,$3,$4,$5,$6,$7,$8,$9) AS data",
  listarPresupuestosGastos: "SELECT reciclaje2.listar_presupuestos_gastos($1,$2) AS data",
  upsertPresupuestoGasto: "SELECT reciclaje2.upsert_presupuesto_gasto($1,$2,$3,$4) AS data",
  resumen: "SELECT reciclaje2.obtener_resumen_operativo($1,$2) AS data",
  inventario: "SELECT reciclaje2.listar_inventario($1,$2,$3,$4,$5) AS data",
  movimientosStock: "SELECT reciclaje2.listar_movimientos_stock($1,$2,$3,$4,$5,$6,$7,$8,$9,$10,$11) AS data",
  finanzas: "SELECT reciclaje2.listar_finanzas($1,$2,$3,$4,$5,$6,$7,$8,$9,$10,$11,$12) AS data",
  estadoFinanza: "SELECT reciclaje2.obtener_estado_finanza($1,$2) AS data",
  catalogos: "SELECT reciclaje2.listar_catalogos($1) AS data",
  socios: "SELECT reciclaje2.buscar_socios($1,$2,$3,$4,$5,$6,$7) AS data",
  transportistas: "SELECT reciclaje2.buscar_transportistas($1,$2,$3,$4,$5) AS data",
  materiales: "SELECT reciclaje2.buscar_materiales($1,$2,$3,$4,$5,$6,$7) AS data",
  depositos: "SELECT reciclaje2.listar_depositos($1,$2,$3) AS data",
  precios: "SELECT reciclaje2.listar_precios_socio($1,$2,$3) AS data",
  configuracion: "SELECT reciclaje2.upsert_configuracion($1,$2,$3,$4::jsonb) AS data",
  operacion: "SELECT reciclaje2.orquestar_operacion($1,$2,$3,$4::jsonb) AS data",
  ajustarCantidadesOperacion: "SELECT reciclaje2.ajustar_cantidades_operacion_en_proceso($1,$2,$3,$4,$5::jsonb) AS data",
  dinero: "SELECT reciclaje2.orquestar_dinero($1,$2,$3,$4::jsonb) AS data",
  inventarioAccion: "SELECT reciclaje2.orquestar_inventario($1,$2,$3,$4::jsonb) AS data",
  finanzasAccion: "SELECT reciclaje2.orquestar_finanzas($1,$2,$3,$4::jsonb) AS data"
};
export function createSqlService(db) {
 const service={...saleDebtUsdService(db),...companyCatalogsService(db),...companyTransfersService(db),...materialReturnsService(db),...commercialConfirmationService(db),...Object.fromEntries(Object.entries(calls).map(([name,text])=>[name,async(...params)=>{const {rows}=await db.query(text,params);return rows[0]?.data??null;}]))};
 async function expenseCommand(name,params,expenses){
  const [company,eventId]=params,c=await db.connect();
  try{
   await c.query('BEGIN');
   const money=name==='dinero';
   await c.query(`SELECT pg_advisory_xact_lock(hashtextextended($1,${money?0:20}))`,[company+':'+eventId]);
   const old=await c.query(money?'SELECT id FROM reciclaje2.hechos_dinero WHERE company_id=$1 AND evento_id=$2':'SELECT id FROM reciclaje2.eventos_operacion WHERE company_id=$1 AND evento_id=$2',[company,eventId]);
   if(!old.rows.length)await validateNewExpenses(c,company,expenses);
   const result=(await c.query(calls[name],params)).rows[0]?.data??null;
   await c.query('COMMIT');return result;
  }catch(error){await c.query('ROLLBACK');throw error;}finally{c.release();}
 }
 return {...service,
  catalogos:async company=>expenseCatalog(company,await service.catalogos(company)),
  listarGastos:async(...args)=>expensePresentation(await service.listarGastos(...args)),
  listarCaja:async(...args)=>expensePresentation(await service.listarCaja(...args)),
  dinero:(...args)=>['gasto','gasto_pendiente'].includes(args[2])?expenseCommand('dinero',args,[{...args[3],evento_id:args[1]}]):service.dinero(...args),
  operacion:(...args)=>args[2]==='finalizar_salida'?expenseCommand('operacion',args,args[3]?.gastos??[]):service.operacion(...args),
 };
}
