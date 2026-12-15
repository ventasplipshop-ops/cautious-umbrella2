import {Router} from 'express';
import sql from '../services/sql.js';
import {asyncHandler,requireUuid} from '../http.js';
const router=Router();
router.get('/materiales/:id/sincronizacion',asyncHandler(async(q,r)=>r.json(await sql.estadoSincronizacionMaterial(q.companyId,q.auth,requireUuid(q.params.id,'Material')))));
router.post('/materiales/:id/sincronizacion',asyncHandler(async(q,r)=>r.json(await sql.sincronizarMaterial(q.companyId,q.auth,requireUuid(q.params.id,'Material'),q.body))));
router.get('/configuracion/deposito-principal',asyncHandler(async(q,r)=>r.json(await sql.configuracionPrincipal(q.companyId,q.auth))));
router.put('/configuracion/deposito-principal',asyncHandler(async(q,r)=>r.json(await sql.guardarPrincipal(q.companyId,q.auth,q.body))));
export default router;
