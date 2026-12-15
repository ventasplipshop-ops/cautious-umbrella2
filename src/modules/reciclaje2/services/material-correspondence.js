import {httpError} from '../http.js';
// Only retained to preserve historical metadata during ordinary catalog edits.
export const SYNC_KEY='_sincronizacion_materiales_v1';
// UUIDs, names, units and metadata never establish identity. No code normalization.
export function mappedMaterial(source,destinations,_sourceCompany,destinationCompany){
 if(typeof source.codigo!=='string'||!source.codigo.trim())return null;
 const candidates=destinations.filter(d=>d.codigo===source.codigo&&(!d.company_id||d.company_id===destinationCompany));
 if(candidates.length>1)throw httpError(409,'Hay códigos de material duplicados en la empresa destino.');
 return candidates[0]?.id??null;
}
