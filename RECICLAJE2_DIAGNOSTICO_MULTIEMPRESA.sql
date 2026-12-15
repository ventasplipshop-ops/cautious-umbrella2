-- PostgreSQL 14. EXCLUSIVAMENTE LECTURA. Ejecutar completo con ON_ERROR_STOP.
-- No crea objetos, no modifica configuracion ni invoca comandos de escritura.
-- Sin contrasenas, tokens, documentos, telefonos, domicilios ni observaciones libres.
-- Nombres empresariales: etiquetas suministradas, no una tabla maestra de empresas.
-- Los UUID identifican pertenencia registrada; nombres/sufijos son solo indicios.
-- Los getters utilizados tienen exclusivamente lecturas en sus fuentes existentes.
-- Si una definicion requerida no existe, detenerse: un informe incompleto NO
-- demuestra ausencia de datos. No hay LIMIT ni paginacion de resultados.
BEGIN TRANSACTION ISOLATION LEVEL REPEATABLE READ READ ONLY;

SELECT '00.01 CONTEXTO DE EJECUCION' AS seccion;
SELECT current_database() base_consultada,current_timestamp fecha_snapshot,version() version_postgresql,
 current_setting('transaction_read_only') solo_lectura,
 current_setting('transaction_isolation') aislamiento,current_setting('TimeZone') zona_horaria;

SELECT '00.02 LIMITES Y CRITERIOS DEL INFORME' AS seccion;
SELECT v.tema,v.alcance FROM (VALUES
 ('Empresas y autorizaciones','Se configuran en backend/env, no en una tabla empresarial de reciclaje2. SQL no confirma UUID o autorizaciones efectivos del backend.'),
 ('Principal','UUID objetivo suministrado: 11111111-1111-1111-1111-111111111111'),
 ('Crovara','UUID objetivo suministrado: 22222222-2222-4222-8222-222222222222'),
 ('Deposito predeterminado','No existe columna predeterminado. El frontend elige un UNICO deposito activo cuyo codigo o nombre normalizado sea PRINCIPAL.'),
 ('Otros defaults','ARS y EFECTIVO se eligen de catalogos activos univocos. El formulario puede conservar una seleccion manual.'),
 ('Referencia diaria','Es orientativa y se guarda en localStorage; SQL no puede consultar esa referencia del navegador.'),
 ('Historicos','Un sufijo, categoria de usuario o nombre Crovara NO prueba que corresponda reasignar company_id.'),
 ('Caja y Finanzas','No tienen deposito_id. Un vinculo logístico con un deposito NO prueba propiedad del dinero o deuda.'),
 ('Catalogos globales','tipos_gasto, monedas, formas_pago, tipos_operacion y etapas_operacion no pertenecen a company_id.'),
 ('Permisos','RLS y privilegios pueden limitar resultados. Revisar 01.03; lectura parcial no permite concluir inexistencia.'),
 ('Deposito antiguo','Se buscan Crovara/Sucursal por nombre o codigo dentro de Principal. Validar los UUID resultantes; puede haber varios candidatos.'),
 ('Catalogos migrados','Su copia no traslada existencias, depositos, operaciones, Caja, deudas ni gastos.'),
 ('Funciones','Solo obtener_estado_finanza y obtener_posicion_fondos se invocan; sus fuentes son de lectura. READ ONLY bloquea escrituras persistentes.'),
 ('Monedas y unidades','No se convierten ni suman monedas o unidades diferentes. No se revalorizan historicos.')
) v(tema,alcance);

SELECT '01.01 UUID DE EMPRESAS DETECTADOS Y REGISTROS POR TABLA' AS seccion;
WITH empresas(company_id,etiqueta) AS (VALUES
 ('11111111-1111-1111-1111-111111111111'::uuid,'Principal'),
 ('22222222-2222-4222-8222-222222222222'::uuid,'Crovara')),
datos AS (
 SELECT t.company_id,'socios' tabla,count(*) registros FROM reciclaje2.socios t GROUP BY t.company_id
 UNION ALL SELECT t.company_id,'materiales',count(*) FROM reciclaje2.materiales t GROUP BY t.company_id
 UNION ALL SELECT t.company_id,'depositos',count(*) FROM reciclaje2.depositos t GROUP BY t.company_id
 UNION ALL SELECT t.company_id,'transportistas',count(*) FROM reciclaje2.transportistas t GROUP BY t.company_id
 UNION ALL SELECT t.company_id,'precios_socios',count(*) FROM reciclaje2.precios_socios t GROUP BY t.company_id
 UNION ALL SELECT t.company_id,'operaciones',count(*) FROM reciclaje2.operaciones t GROUP BY t.company_id
 UNION ALL SELECT t.company_id,'movimientos_stock',count(*) FROM reciclaje2.movimientos_stock t GROUP BY t.company_id
 UNION ALL SELECT t.company_id,'salidas_transporte',count(*) FROM reciclaje2.salidas_transporte t GROUP BY t.company_id
 UNION ALL SELECT t.company_id,'hechos_dinero',count(*) FROM reciclaje2.hechos_dinero t GROUP BY t.company_id
 UNION ALL SELECT t.company_id,'movimientos_caja',count(*) FROM reciclaje2.movimientos_caja t GROUP BY t.company_id
 UNION ALL SELECT t.company_id,'finanzas',count(*) FROM reciclaje2.finanzas t GROUP BY t.company_id
 UNION ALL SELECT t.company_id,'presupuestos_gastos',count(*) FROM reciclaje2.presupuestos_gastos t GROUP BY t.company_id
 UNION ALL SELECT t.company_id,'eventos_operacion',count(*) FROM reciclaje2.eventos_operacion t GROUP BY t.company_id)
SELECT COALESCE(e.company_id,d.company_id) company_id,COALESCE(e.etiqueta,'OTRA_EMPRESA_DETECTADA') etiqueta_informativa,
 d.tabla,COALESCE(d.registros,0) registros,
 CASE WHEN d.tabla IS NULL THEN 'SIN_REGISTROS_VISIBLES_EN_TABLAS_REVISADAS' END alerta
FROM empresas e FULL JOIN datos d ON d.company_id=e.company_id ORDER BY 2,3;

SELECT '01.02 CLASIFICACION REAL DE CATALOGOS' AS seccion;
SELECT c.relname catalogo,
 CASE WHEN EXISTS(SELECT 1 FROM pg_attribute a WHERE a.attrelid=c.oid AND a.attname='company_id' AND a.attnum>0 AND NOT a.attisdropped)
 THEN 'POR_COMPANY_ID' WHEN c.relname='materiales_precios_usd' THEN 'HEREDA_EMPRESA_DEL_MATERIAL' ELSE 'GLOBAL' END pertenencia
FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace
WHERE n.nspname='reciclaje2' AND c.relname IN ('socios','materiales','materiales_precios_usd','depositos','transportistas','precios_socios','tipos_gasto','monedas','formas_pago','tipos_operacion','etapas_operacion','tipos_cambio','presupuestos_gastos')
ORDER BY c.relname;

SELECT '01.03 VISIBILIDAD: PRIVILEGIOS Y RLS' AS seccion;
SELECT c.relname objeto,c.relkind::text tipo,c.relrowsecurity rls_habilitado,c.relforcerowsecurity rls_forzado,
 has_table_privilege(c.oid,'SELECT') permiso_select,count(pol.oid) politicas_rls
FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace LEFT JOIN pg_policy pol ON pol.polrelid=c.oid
WHERE n.nspname='reciclaje2' AND c.relkind IN ('r','p','v','m')
GROUP BY c.oid,c.relname,c.relkind,c.relrowsecurity,c.relforcerowsecurity ORDER BY c.relname;

SELECT '01.04 ESTRUCTURAS DE CONFIGURACION Y GETTERS EXISTENTES' AS seccion;
SELECT c.table_name,c.column_name,c.data_type FROM information_schema.columns c
WHERE c.table_schema='reciclaje2' AND (c.table_name ~* '(config|empresa|usuario|sucursal)' OR c.column_name ~* '(predeterminado|default|configuracion)')
ORDER BY c.table_name,c.ordinal_position;
SELECT p.proname,pg_get_function_identity_arguments(p.oid) parametros,p.provolatile volatilidad_declarada
FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace WHERE n.nspname='reciclaje2'
AND p.proname IN ('obtener_estado_finanza','obtener_posicion_fondos','listar_catalogos','listar_inventario') ORDER BY p.proname;

SELECT '01.05 DEPOSITOS, ESTADO Y DEFAULT DEL FRONTEND' AS seccion;
WITH empresas(company_id,etiqueta) AS (VALUES
 ('11111111-1111-1111-1111-111111111111'::uuid,'Principal'),('22222222-2222-4222-8222-222222222222'::uuid,'Crovara'))
SELECT e.etiqueta,e.company_id,d.id deposito_id,d.codigo,d.nombre,d.activo,d.created_at,d.updated_at,
 a.candidatos candidatos_default,
 CASE WHEN d.id IS NULL THEN 'SIN_DEPOSITOS_VISIBLES'
 WHEN a.candidatos=0 THEN 'SIN_DEFAULT_AUTOMATICO'
 WHEN a.candidatos>1 THEN 'DEFAULT_AMBIGUO'
 WHEN d.activo AND (upper(btrim(d.codigo))='PRINCIPAL' OR upper(btrim(d.nombre))='PRINCIPAL') THEN 'DEFAULT_UNICO_FRONTEND'
 ELSE 'NO_DEFAULT' END diagnostico
FROM empresas e LEFT JOIN reciclaje2.depositos d ON d.company_id=e.company_id
CROSS JOIN LATERAL (SELECT count(*) candidatos FROM reciclaje2.depositos x WHERE x.company_id=e.company_id AND x.activo
 AND (upper(btrim(x.codigo))='PRINCIPAL' OR upper(btrim(x.nombre))='PRINCIPAL')) a ORDER BY e.etiqueta,d.nombre,d.id;

SELECT '01.06 CANDIDATOS DEFAULT ARS Y EFECTIVO' AS seccion;
SELECT 'ARS' tipo,m.id,m.codigo,m.nombre,m.activo,
 (SELECT count(*) FROM reciclaje2.monedas x WHERE x.activo AND upper(btrim(x.codigo))='ARS') candidatos_activos
FROM reciclaje2.monedas m WHERE upper(btrim(m.codigo))='ARS'
UNION ALL SELECT 'EFECTIVO',f.id,f.codigo,f.nombre,f.activo,
 (SELECT count(*) FROM reciclaje2.formas_pago x WHERE x.activo AND (upper(btrim(x.codigo))='EFECTIVO' OR upper(btrim(x.nombre))='EFECTIVO'))
FROM reciclaje2.formas_pago f WHERE upper(btrim(f.codigo))='EFECTIVO' OR upper(btrim(f.nombre))='EFECTIVO';

SELECT '02.01 MATERIALES, METADATA DE CATEGORIA, PRECIOS ARS Y REFERENCIAS USD' AS seccion;
SELECT m.company_id,m.id material_id,m.codigo,m.nombre,m.unidad,m.activo,m.compuesto,
 m.metadata->'categoria' categoria_metadata,m.metadata->'categorias' categorias_metadata,m.metadata->'category' category_metadata,
 m.precio_base minorista_ars_catalogo,m.precio_mayorista mayorista_ars_catalogo,
 u.precio_minorista referencia_minorista_usd,u.precio_mayorista referencia_mayorista_usd,
 m.metadata ? '_migracion_catalogos_sucursal_v1' con_marcador_migracion,m.created_at,m.updated_at
FROM reciclaje2.materiales m LEFT JOIN reciclaje2.materiales_precios_usd u ON u.material_id=m.id
WHERE m.company_id IN ('11111111-1111-1111-1111-111111111111','22222222-2222-4222-8222-222222222222') ORDER BY m.company_id,m.nombre,m.id;

SELECT '02.02 CLIENTES Y PROVEEDORES; SIN DATOS PERSONALES ADICIONALES' AS seccion;
SELECT s.company_id,s.id socio_id,s.codigo,s.nombre,s.activo,s.es_socio_compra,s.es_socio_venta,
 strpos(COALESCE(s.observaciones,''),'RECICLAJE2_CATALOGOS_SUCURSAL_V1:')>0 con_marcador_migracion,s.created_at,s.updated_at
FROM reciclaje2.socios s WHERE s.company_id IN ('11111111-1111-1111-1111-111111111111','22222222-2222-4222-8222-222222222222') ORDER BY s.company_id,s.nombre,s.id;

SELECT '02.03 PRECIOS PREFERENCIALES Y EMPRESAS DE SUS REFERENCIAS' AS seccion;
SELECT p.company_id,p.id precio_id,p.socio_id,s.company_id empresa_socio,s.nombre socio,s.activo socio_activo,
 p.material_id,m.company_id empresa_material,m.nombre material,m.unidad,m.activo material_activo,p.precio,p.moneda_id,mo.codigo moneda,p.updated_at
FROM reciclaje2.precios_socios p LEFT JOIN reciclaje2.socios s ON s.id=p.socio_id LEFT JOIN reciclaje2.materiales m ON m.id=p.material_id LEFT JOIN reciclaje2.monedas mo ON mo.id=p.moneda_id
WHERE p.company_id IN ('11111111-1111-1111-1111-111111111111','22222222-2222-4222-8222-222222222222') ORDER BY p.company_id,s.nombre,m.nombre,p.id;

SELECT '02.04 TRANSPORTISTAS' AS seccion;
SELECT t.company_id,t.id transportista_id,t.codigo,t.nombre,t.activo,t.created_at,t.updated_at FROM reciclaje2.transportistas t
WHERE t.company_id IN ('11111111-1111-1111-1111-111111111111','22222222-2222-4222-8222-222222222222') ORDER BY t.company_id,t.nombre,t.id;

SELECT '02.05 CATALOGOS GLOBALES; SIN COMPANY_ID' AS seccion;
SELECT 'tipos_gasto' catalogo,t.id,t.codigo,t.nombre,t.activo FROM reciclaje2.tipos_gasto t
UNION ALL SELECT 'monedas',t.id,t.codigo,t.nombre,t.activo FROM reciclaje2.monedas t
UNION ALL SELECT 'formas_pago',t.id,t.codigo,t.nombre,t.activo FROM reciclaje2.formas_pago t
UNION ALL SELECT 'tipos_operacion',t.id,t.codigo,t.nombre,t.activo FROM reciclaje2.tipos_operacion t
UNION ALL SELECT 'etapas_operacion',t.id,t.codigo,t.nombre,t.activo FROM reciclaje2.etapas_operacion t ORDER BY 1,4,2;

SELECT '02.06 CORRESPONDENCIAS DE MATERIALES EN METADATA' AS seccion;
SELECT m.company_id empresa_actual,m.id destino_actual,m.codigo,m.nombre,m.unidad,
 j.meta->>'empresa_origen' empresa_origen_declarada,j.meta->>'empresa_destino' empresa_destino_declarada,
 j.meta->'original'->>'id' origen_declarado,j.meta->>'destino_id' destino_declarado,
 o.id origen_existente,o.company_id empresa_origen_real,o.activo origen_activo,
 CASE WHEN jsonb_typeof(j.meta)<>'object' OR j.meta->>'version' IS DISTINCT FROM '1' OR j.meta->>'entidad' IS DISTINCT FROM 'material' THEN 'MARCADOR_INCOMPATIBLE'
 WHEN j.meta->>'destino_id' IS DISTINCT FROM m.id::text OR j.meta->>'empresa_destino' IS DISTINCT FROM m.company_id::text THEN 'DESTINO_NO_COINCIDE'
 WHEN o.id IS NULL THEN 'ORIGEN_NO_LOCALIZADO'
 WHEN j.meta->>'empresa_origen' IS DISTINCT FROM o.company_id::text OR j.meta->'original'->>'company_id' IS DISTINCT FROM o.company_id::text THEN 'EMPRESA_ORIGEN_NO_COINCIDE'
 WHEN lower(btrim(m.unidad))<>lower(btrim(o.unidad)) THEN 'UNIDADES_DIFERENTES'
 ELSE 'CORRESPONDENCIA_ESTRUCTURAL_VALIDA' END validacion
FROM reciclaje2.materiales m CROSS JOIN LATERAL (SELECT m.metadata->'_migracion_catalogos_sucursal_v1' meta) j
LEFT JOIN reciclaje2.materiales o ON o.id::text=j.meta->'original'->>'id'
WHERE m.company_id IN ('11111111-1111-1111-1111-111111111111','22222222-2222-4222-8222-222222222222') AND m.metadata ? '_migracion_catalogos_sucursal_v1' ORDER BY m.company_id,m.nombre,m.id;


SELECT '02.07 CORRESPONDENCIAS EN OBSERVACIONES; EXTRAER SOLO UUID SIN EXPONER TEXTO LIBRE' AS seccion;
WITH notas AS (
 SELECT 'socio'::text entidad,s.company_id,s.id,s.codigo,
 substring(s.observaciones FROM '\[RECICLAJE2_CATALOGOS_SUCURSAL_V1:(\{[^\r\n]*\})\]') marcador
 FROM reciclaje2.socios s WHERE s.company_id IN ('11111111-1111-1111-1111-111111111111','22222222-2222-4222-8222-222222222222') AND strpos(COALESCE(s.observaciones,''),'RECICLAJE2_CATALOGOS_SUCURSAL_V1:')>0
 UNION ALL SELECT 'precio_socio',p.company_id,p.id,NULL::text,
 substring(p.observaciones FROM '\[RECICLAJE2_CATALOGOS_SUCURSAL_V1:(\{[^\r\n]*\})\]')
 FROM reciclaje2.precios_socios p WHERE p.company_id IN ('11111111-1111-1111-1111-111111111111','22222222-2222-4222-8222-222222222222') AND strpos(COALESCE(p.observaciones,''),'RECICLAJE2_CATALOGOS_SUCURSAL_V1:')>0),
fragmentos AS (
 SELECT n.entidad,n.company_id,n.id,n.codigo,
 substring(n.marcador FROM '"original"[[:space:]]*:[[:space:]]*\{[[:space:]]*"id"[[:space:]]*:[[:space:]]*"([0-9a-fA-F-]{36})"') origen_uuid,
 substring(n.marcador FROM '"destino_id"[[:space:]]*:[[:space:]]*"([0-9a-fA-F-]{36})"') destino_uuid,
 substring(n.marcador FROM '"empresa_origen"[[:space:]]*:[[:space:]]*"([0-9a-fA-F-]{36})"') empresa_origen_uuid,
 substring(n.marcador FROM '"empresa_destino"[[:space:]]*:[[:space:]]*"([0-9a-fA-F-]{36})"') empresa_destino_uuid
 FROM notas n)
SELECT f.*,
 CASE WHEN f.origen_uuid IS NULL THEN 'MARCADOR_NO_INTERPRETABLE; NO_SE_CONVIERTE_TEXTO_LIBRE_A_JSON'
 WHEN lower(f.destino_uuid) IS DISTINCT FROM f.id::text OR lower(f.empresa_destino_uuid) IS DISTINCT FROM f.company_id::text THEN 'DESTINO_NO_COINCIDE'
 ELSE 'UUID_EXTRAIDOS_DE_BLOQUE_EXPLICITO' END validacion,
 CASE WHEN f.entidad='socio' THEN EXISTS(SELECT 1 FROM reciclaje2.socios s WHERE s.id::text=lower(f.origen_uuid))
 ELSE EXISTS(SELECT 1 FROM reciclaje2.precios_socios p WHERE p.id::text=lower(f.origen_uuid)) END origen_conservado,
 'Un socio origen ausente puede haber sido eliminado por no tener dependencias. Un bloque malformado se informa sin intentar parsearlo como JSON.' interpretacion
FROM fragmentos f ORDER BY f.entidad,f.company_id,f.id;


SELECT '02.08 MATERIALES SIN CORRESPONDENCIA EXPLICITA' AS seccion;
SELECT 'ORIGEN_ACTIVO_SIN_MAPA_DESTINO' caso,s.company_id,s.id,s.codigo,s.nombre,s.unidad
FROM reciclaje2.materiales s WHERE s.company_id='11111111-1111-1111-1111-111111111111' AND s.activo
AND NOT EXISTS(SELECT 1 FROM reciclaje2.materiales d WHERE d.company_id='22222222-2222-4222-8222-222222222222'
 AND d.metadata->'_migracion_catalogos_sucursal_v1'->'original'->>'id'=s.id::text
 AND d.metadata->'_migracion_catalogos_sucursal_v1'->>'empresa_origen'=s.company_id::text
 AND d.metadata->'_migracion_catalogos_sucursal_v1'->>'destino_id'=d.id::text)
UNION ALL SELECT 'DESTINO_SIN_MARCADOR: PUEDE_SER_ALTA_NUEVA',d.company_id,d.id,d.codigo,d.nombre,d.unidad
FROM reciclaje2.materiales d WHERE d.company_id='22222222-2222-4222-8222-222222222222' AND NOT(d.metadata ? '_migracion_catalogos_sucursal_v1') ORDER BY 1,2,5;


SELECT '02.09 ACTIVOS E INACTIVOS POR CATALOGO' AS seccion;
SELECT r.* FROM (SELECT 'socios'::text catalogo,t.company_id,count(*) total,count(*) FILTER(WHERE t.activo) activos,count(*) FILTER(WHERE NOT t.activo) inactivos FROM reciclaje2.socios t WHERE t.company_id IN ('11111111-1111-1111-1111-111111111111','22222222-2222-4222-8222-222222222222') GROUP BY t.company_id UNION ALL SELECT 'materiales'::text catalogo,t.company_id,count(*) total,count(*) FILTER(WHERE t.activo) activos,count(*) FILTER(WHERE NOT t.activo) inactivos FROM reciclaje2.materiales t WHERE t.company_id IN ('11111111-1111-1111-1111-111111111111','22222222-2222-4222-8222-222222222222') GROUP BY t.company_id UNION ALL SELECT 'depositos'::text catalogo,t.company_id,count(*) total,count(*) FILTER(WHERE t.activo) activos,count(*) FILTER(WHERE NOT t.activo) inactivos FROM reciclaje2.depositos t WHERE t.company_id IN ('11111111-1111-1111-1111-111111111111','22222222-2222-4222-8222-222222222222') GROUP BY t.company_id UNION ALL SELECT 'transportistas'::text catalogo,t.company_id,count(*) total,count(*) FILTER(WHERE t.activo) activos,count(*) FILTER(WHERE NOT t.activo) inactivos FROM reciclaje2.transportistas t WHERE t.company_id IN ('11111111-1111-1111-1111-111111111111','22222222-2222-4222-8222-222222222222') GROUP BY t.company_id) r ORDER BY r.catalogo,r.company_id;


SELECT '02.10 POSIBLES DUPLICADOS POR NOMBRE; NO DEMUESTRAN IDENTIDAD' AS seccion;
SELECT r.*,'NO_FUSIONAR_NI_REASIGNAR_AUTOMATICAMENTE' interpretacion FROM (SELECT 'socios'::text catalogo,t.company_id,lower(btrim(t.nombre)) nombre_normalizado,count(*) cantidad,array_agg(t.id ORDER BY t.id) ids,count(*) FILTER(WHERE t.activo) activos FROM reciclaje2.socios t WHERE t.company_id IN ('11111111-1111-1111-1111-111111111111','22222222-2222-4222-8222-222222222222') GROUP BY t.company_id,lower(btrim(t.nombre)) HAVING count(*)>1 UNION ALL SELECT 'materiales'::text catalogo,t.company_id,lower(btrim(t.nombre)) nombre_normalizado,count(*) cantidad,array_agg(t.id ORDER BY t.id) ids,count(*) FILTER(WHERE t.activo) activos FROM reciclaje2.materiales t WHERE t.company_id IN ('11111111-1111-1111-1111-111111111111','22222222-2222-4222-8222-222222222222') GROUP BY t.company_id,lower(btrim(t.nombre)) HAVING count(*)>1 UNION ALL SELECT 'depositos'::text catalogo,t.company_id,lower(btrim(t.nombre)) nombre_normalizado,count(*) cantidad,array_agg(t.id ORDER BY t.id) ids,count(*) FILTER(WHERE t.activo) activos FROM reciclaje2.depositos t WHERE t.company_id IN ('11111111-1111-1111-1111-111111111111','22222222-2222-4222-8222-222222222222') GROUP BY t.company_id,lower(btrim(t.nombre)) HAVING count(*)>1 UNION ALL SELECT 'transportistas'::text catalogo,t.company_id,lower(btrim(t.nombre)) nombre_normalizado,count(*) cantidad,array_agg(t.id ORDER BY t.id) ids,count(*) FILTER(WHERE t.activo) activos FROM reciclaje2.transportistas t WHERE t.company_id IN ('11111111-1111-1111-1111-111111111111','22222222-2222-4222-8222-222222222222') GROUP BY t.company_id,lower(btrim(t.nombre)) HAVING count(*)>1) r ORDER BY r.catalogo,r.company_id,r.nombre_normalizado;


SELECT '02.11 RESTOS DE SUFIJOS Y ROTULOS; SOLO INDICIOS' AS seccion;
SELECT 'socio' tipo,s.company_id,s.id,s.nombre,s.activo,'SUFIJO_LEGADO_NO_ES_EMPRESA_NI_PERMISO' interpretacion FROM reciclaje2.socios s WHERE s.company_id IN ('11111111-1111-1111-1111-111111111111','22222222-2222-4222-8222-222222222222') AND right(lower(btrim(s.nombre)),9)='_sucursal'
UNION ALL SELECT 'categoria_global',NULL::uuid,t.id,t.nombre,t.activo,'EL_ULTIMO_GUION_BAJO_NO_PRUEBA_QUE_EL_SUFIJO_SEA_UN_USUARIO' FROM reciclaje2.tipos_gasto t WHERE strpos(t.nombre,'_')>0
UNION ALL SELECT 'deposito_candidato',d.company_id,d.id,d.nombre,d.activo,'NOMBRE_CROVARA_O_SUCURSAL: VALIDAR_UUID' FROM reciclaje2.depositos d WHERE d.company_id IN ('11111111-1111-1111-1111-111111111111','22222222-2222-4222-8222-222222222222') AND (lower(d.nombre) LIKE '%crovara%' OR lower(d.nombre) LIKE '%sucursal%') ORDER BY 1,2,4;


SELECT '03.01 INVENTARIO: EMPRESAS SIN MOVIMIENTOS TAMBIEN APARECEN' AS seccion;
WITH empresas(company_id,etiqueta) AS (VALUES ('11111111-1111-1111-1111-111111111111'::uuid,'Principal'),('22222222-2222-4222-8222-222222222222'::uuid,'Crovara'))
SELECT e.etiqueta,e.company_id,
 (SELECT count(*) FROM reciclaje2.depositos d WHERE d.company_id=e.company_id) depositos,
 (SELECT count(*) FROM reciclaje2.materiales m WHERE m.company_id=e.company_id) materiales,
 (SELECT count(*) FROM reciclaje2.movimientos_stock ms WHERE ms.company_id=e.company_id) movimientos_stock,
 CASE WHEN NOT EXISTS(SELECT 1 FROM reciclaje2.movimientos_stock ms WHERE ms.company_id=e.company_id) THEN 'SIN_MOVIMIENTOS_VISIBLES; COPIAR_CATALOGOS_NO_CREA_STOCK' ELSE 'VER_EXISTENCIAS_POR_MATERIAL_Y_DEPOSITO' END diagnostico
FROM empresas e ORDER BY e.etiqueta;


SELECT '03.02 EXISTENCIAS REALES POR EMPRESA DEPOSITO Y MATERIAL' AS seccion;
WITH stock AS (SELECT ms.company_id,ms.deposito_id,ms.material_id,sum(ms.cantidad) existencia,count(*) movimientos,min(ms.created_at) primero,max(ms.created_at) ultimo FROM reciclaje2.movimientos_stock ms WHERE ms.company_id IN ('11111111-1111-1111-1111-111111111111','22222222-2222-4222-8222-222222222222') GROUP BY ms.company_id,ms.deposito_id,ms.material_id)
SELECT s.company_id,s.deposito_id,d.nombre deposito,d.activo deposito_activo,s.material_id,m.nombre material,m.unidad,m.activo material_activo,s.existencia,s.movimientos,s.primero,s.ultimo,
 CASE WHEN s.existencia<0 THEN 'STOCK_NEGATIVO' WHEN NOT d.activo AND s.existencia<>0 THEN 'DEPOSITO_INACTIVO_CON_STOCK' END alerta
FROM stock s LEFT JOIN reciclaje2.depositos d ON d.id=s.deposito_id LEFT JOIN reciclaje2.materiales m ON m.id=s.material_id ORDER BY s.company_id,d.nombre,m.nombre,s.material_id;


SELECT '03.03 MOVIMIENTOS HISTORICOS AGRUPADOS; NO SUMAR MATERIALES DISTINTOS' AS seccion;
SELECT ms.company_id,ms.deposito_id,d.nombre deposito,ms.material_id,m.nombre material,m.unidad,ms.tipo,
 count(*) movimientos,sum(ms.cantidad) cantidad_neta,sum(CASE WHEN ms.cantidad>0 THEN ms.cantidad ELSE 0 END) entradas,
 sum(CASE WHEN ms.cantidad<0 THEN -ms.cantidad ELSE 0 END) salidas,min(ms.created_at) desde,max(ms.created_at) hasta
FROM reciclaje2.movimientos_stock ms LEFT JOIN reciclaje2.depositos d ON d.id=ms.deposito_id LEFT JOIN reciclaje2.materiales m ON m.id=ms.material_id
WHERE ms.company_id IN ('11111111-1111-1111-1111-111111111111','22222222-2222-4222-8222-222222222222') GROUP BY ms.company_id,ms.deposito_id,d.nombre,ms.material_id,m.nombre,m.unidad,ms.tipo ORDER BY ms.company_id,d.nombre,m.nombre,ms.tipo;


SELECT '03.04 ANTIGUO CROVARA: UUID CANDIDATOS Y STOCK' AS seccion;
WITH antiguos AS (SELECT d.* FROM reciclaje2.depositos d WHERE d.company_id='11111111-1111-1111-1111-111111111111'
 AND (lower(d.nombre) LIKE '%crovara%' OR lower(d.codigo) LIKE '%crovara%' OR lower(d.nombre) LIKE '%sucursal%' OR lower(d.codigo) LIKE '%sucursal%')),stock AS (SELECT ms.company_id,ms.deposito_id,ms.material_id,sum(ms.cantidad) existencia,count(*) movimientos,min(ms.created_at) primero,max(ms.created_at) ultimo FROM reciclaje2.movimientos_stock ms WHERE ms.company_id IN ('11111111-1111-1111-1111-111111111111','22222222-2222-4222-8222-222222222222') GROUP BY ms.company_id,ms.deposito_id,ms.material_id)
SELECT d.company_id,d.id deposito_id,d.codigo,d.nombre,d.activo,(SELECT count(*) FROM antiguos) candidatos,
 s.material_id,m.nombre material,m.unidad,s.existencia,s.movimientos,
 'CANDIDATO_POR_NOMBRE; PERTENENCIA_REGISTRADA_SIGUE_EN_PRINCIPAL' evidencia
FROM antiguos d LEFT JOIN stock s ON s.company_id=d.company_id AND s.deposito_id=d.id LEFT JOIN reciclaje2.materiales m ON m.id=s.material_id ORDER BY d.nombre,m.nombre,s.material_id;


SELECT '03.05 TRASLADOS INTERNOS QUE TOCAN EL ANTIGUO CROVARA' AS seccion;
WITH antiguos AS (SELECT d.* FROM reciclaje2.depositos d WHERE d.company_id='11111111-1111-1111-1111-111111111111'
 AND (lower(d.nombre) LIKE '%crovara%' OR lower(d.codigo) LIKE '%crovara%' OR lower(d.nombre) LIKE '%sucursal%' OR lower(d.codigo) LIKE '%sucursal%'))
SELECT ms.company_id,ms.movimiento_grupo_id,ms.material_id,m.nombre material,m.unidad,count(*) movimientos,sum(ms.cantidad) neto_del_grupo,
 jsonb_agg(jsonb_build_object('deposito_id',ms.deposito_id,'deposito',d.nombre,'cantidad',ms.cantidad,'movimiento_id',ms.id) ORDER BY ms.created_at,ms.id) recorrido,
 'EVIDENCIA_ESTRUCTURAL: GRUPO_EN_PRINCIPAL; NO_ES_TRASLADO_INTEREMPRESA' evidencia
FROM reciclaje2.movimientos_stock ms LEFT JOIN reciclaje2.depositos d ON d.id=ms.deposito_id LEFT JOIN reciclaje2.materiales m ON m.id=ms.material_id
WHERE ms.company_id='11111111-1111-1111-1111-111111111111' AND ms.movimiento_grupo_id IS NOT NULL
AND EXISTS(SELECT 1 FROM reciclaje2.movimientos_stock x JOIN antiguos a ON a.id=x.deposito_id AND a.company_id=x.company_id WHERE x.company_id=ms.company_id AND x.movimiento_grupo_id=ms.movimiento_grupo_id AND x.tipo='traslado')
GROUP BY ms.company_id,ms.movimiento_grupo_id,ms.material_id,m.nombre,m.unidad ORDER BY ms.movimiento_grupo_id,ms.material_id;

SELECT '03.06 OPERACIONES ACTIVAS ASOCIADAS AL DEPOSITO ANTIGUO' AS seccion;
WITH antiguos AS (SELECT d.id,d.company_id,d.nombre,d.activo FROM reciclaje2.depositos d WHERE d.company_id='11111111-1111-1111-1111-111111111111' AND (lower(d.nombre) LIKE '%crovara%' OR lower(d.codigo) LIKE '%crovara%' OR lower(d.nombre) LIKE '%sucursal%' OR lower(d.codigo) LIKE '%sucursal%'))
SELECT o.company_id,o.id operacion_id,o.referencia,t.codigo tipo,e.codigo etapa,o.deposito_id,so.salida_id,st.deposito_id deposito_viaje,st.estado estado_viaje,
 o.socio_id,o.transportista_id,o.grupo_dinero_id,o.grupo_transporte_id,o.monto,o.moneda_id
FROM reciclaje2.operaciones o JOIN reciclaje2.tipos_operacion t ON t.id=o.tipo_operacion_id JOIN reciclaje2.etapas_operacion e ON e.id=o.etapa_operacion_id
LEFT JOIN reciclaje2.salida_operaciones so ON so.company_id=o.company_id AND so.operacion_id=o.id AND so.estado='activa'
LEFT JOIN reciclaje2.salidas_transporte st ON st.company_id=so.company_id AND st.id=so.salida_id
WHERE NOT o.eliminada AND e.codigo IN ('PRECARGA','EN_PROCESO') AND
 (EXISTS(SELECT 1 FROM antiguos d WHERE d.id=o.deposito_id AND d.company_id=o.company_id) OR EXISTS(SELECT 1 FROM antiguos d WHERE d.id=st.deposito_id AND d.company_id=st.company_id)) ORDER BY o.created_at,o.id;


SELECT '03.07 VIAJES DEL DEPOSITO ANTIGUO; INCLUYE VIAJES SIN CARGAS' AS seccion;
WITH antiguos AS (SELECT d.id,d.company_id,d.nombre,d.activo FROM reciclaje2.depositos d WHERE d.company_id='11111111-1111-1111-1111-111111111111' AND (lower(d.nombre) LIKE '%crovara%' OR lower(d.codigo) LIKE '%crovara%' OR lower(d.nombre) LIKE '%sucursal%' OR lower(d.codigo) LIKE '%sucursal%'))
SELECT st.company_id,st.id viaje_id,st.deposito_id,st.estado,st.transportista_id,st.grupo_dinero_id,st.grupo_transporte_id,st.fecha_salida,st.fecha_finalizacion,
 (SELECT count(*) FROM reciclaje2.salida_operaciones so WHERE so.company_id=st.company_id AND so.salida_id=st.id AND so.estado='activa') cargas_activas
FROM reciclaje2.salidas_transporte st JOIN antiguos d ON d.id=st.deposito_id AND d.company_id=st.company_id ORDER BY st.fecha_salida,st.id;


SELECT '03.08 COMPROMISOS DE STOCK; NO SE DESCUENTAN DOS VECES SALIDAS REGISTRADAS' AS seccion;
WITH antiguos AS (SELECT d.id,d.company_id,d.nombre,d.activo FROM reciclaje2.depositos d WHERE d.company_id='11111111-1111-1111-1111-111111111111' AND (lower(d.nombre) LIKE '%crovara%' OR lower(d.codigo) LIKE '%crovara%' OR lower(d.nombre) LIKE '%sucursal%' OR lower(d.codigo) LIKE '%sucursal%')),compromisos AS (
 SELECT o.company_id,o.id operacion_id,o.deposito_id,om.material_id,sum(om.cantidad) acordado,
 COALESCE(f.despachado_neto,0) despachado_neto,greatest(sum(om.cantidad)-greatest(COALESCE(f.despachado_neto,0),0),0) comprometido_no_despachado
 FROM reciclaje2.operaciones o JOIN reciclaje2.tipos_operacion t ON t.id=o.tipo_operacion_id JOIN reciclaje2.etapas_operacion e ON e.id=o.etapa_operacion_id
 JOIN reciclaje2.operacion_materiales om ON om.operacion_id=o.id AND om.company_id=o.company_id
 LEFT JOIN LATERAL (SELECT sum(CASE WHEN ms.tipo='salida' THEN abs(ms.cantidad) ELSE -abs(ms.cantidad) END) despachado_neto FROM reciclaje2.movimientos_stock ms WHERE ms.company_id=o.company_id AND ms.operacion_id=o.id AND ms.material_id=om.material_id) f ON true
 WHERE o.company_id IN ('11111111-1111-1111-1111-111111111111','22222222-2222-4222-8222-222222222222') AND NOT o.eliminada AND t.codigo='VENTA' AND e.codigo IN ('PRECARGA','EN_PROCESO')
 GROUP BY o.company_id,o.id,o.deposito_id,om.material_id,f.despachado_neto)
SELECT cp.company_id,cp.deposito_id,d.nombre deposito,cp.operacion_id,o.referencia,cp.material_id,m.nombre material,m.unidad,
 cp.acordado,cp.despachado_neto,cp.comprometido_no_despachado,
 EXISTS(SELECT 1 FROM antiguos a WHERE a.id=cp.deposito_id AND a.company_id=cp.company_id) antiguo_candidato,
 CASE WHEN cp.deposito_id IS NULL THEN 'FALTA_DEPOSITO; COMPROMISO_NO_DISTRIBUIBLE' END alerta
FROM compromisos cp JOIN reciclaje2.operaciones o ON o.id=cp.operacion_id LEFT JOIN reciclaje2.depositos d ON d.id=cp.deposito_id LEFT JOIN reciclaje2.materiales m ON m.id=cp.material_id
ORDER BY cp.company_id,d.nombre,cp.operacion_id,cp.material_id;


SELECT '03.09 DEVOLUCIONES NO RESUELTAS Y AJUSTES PENDIENTES' AS seccion;
WITH antiguos AS (SELECT d.id,d.company_id,d.nombre,d.activo FROM reciclaje2.depositos d WHERE d.company_id='11111111-1111-1111-1111-111111111111' AND (lower(d.nombre) LIKE '%crovara%' OR lower(d.codigo) LIKE '%crovara%' OR lower(d.nombre) LIKE '%sucursal%' OR lower(d.codigo) LIKE '%sucursal%')),devoluciones AS (
 SELECT o.company_id,o.id operacion_id,o.deposito_id,e.codigo etapa,o.eliminada,r.registro,l.linea
 FROM reciclaje2.operaciones o JOIN reciclaje2.etapas_operacion e ON e.id=o.etapa_operacion_id
 CROSS JOIN LATERAL jsonb_array_elements(CASE WHEN jsonb_typeof(o.detalles->'devoluciones_materiales'->'registros')='array' THEN o.detalles->'devoluciones_materiales'->'registros' ELSE '[]'::jsonb END) r(registro)
 CROSS JOIN LATERAL jsonb_array_elements(CASE WHEN jsonb_typeof(r.registro->'lineas')='array' THEN r.registro->'lineas' ELSE '[]'::jsonb END) l(linea)
 WHERE o.company_id IN ('11111111-1111-1111-1111-111111111111','22222222-2222-4222-8222-222222222222')),
retenciones AS (SELECT dv.company_id,dv.operacion_id,dv.registro->>'id' devolucion_id,dv.linea->'ajuste_negativo'->>'deposito_id' deposito_id,dv.linea->>'material_id' material_id,
 CASE WHEN dv.linea->'ajuste_negativo'->'datos'->>'cantidad' ~ '^-?[0-9]+([.][0-9]+)?$' THEN abs((dv.linea->'ajuste_negativo'->'datos'->>'cantidad')::numeric) END cantidad
 FROM devoluciones dv WHERE NOT dv.eliminada AND dv.etapa='FINALIZADA' AND dv.linea->'ajuste_negativo'->>'estado'='PENDIENTE_AJUSTE')
SELECT dv.company_id,dv.operacion_id,dv.etapa,dv.eliminada,dv.registro->>'id' devolucion_id,dv.registro->>'salida_id' viaje_id,
 dv.registro->>'deposito_origen_id' deposito_origen_id,dv.registro->>'transportista_id' transportista_id,dv.registro->>'socio_id' socio_id,
 dv.linea->>'material_id' material_id,dv.linea->>'unidad' unidad_historica_si_disponible,m.unidad unidad_catalogo_actual,
 dv.linea->>'cantidad_enviada' enviada,dv.linea->>'cantidad_devuelta' devuelta,dv.linea->>'cantidad_retornada' retornada,dv.linea->>'cantidad_pendiente' pendiente,
 dv.linea->>'estado' estado_linea,dv.linea->'ajuste_negativo'->>'estado' estado_ajuste,dv.linea->'ajuste_negativo'->>'evento_id' evento_ajuste,
 EXISTS(SELECT 1 FROM antiguos a WHERE a.company_id=dv.company_id AND (a.id=dv.deposito_id OR a.id::text=dv.registro->>'deposito_origen_id' OR a.id::text=dv.linea->'ajuste_negativo'->>'deposito_id')) asociado_antiguo
FROM devoluciones dv LEFT JOIN reciclaje2.materiales m ON m.id::text=dv.linea->>'material_id'
WHERE dv.linea->>'estado' IS DISTINCT FROM 'RESUELTA' OR dv.linea->'ajuste_negativo'->>'estado'='PENDIENTE_AJUSTE' ORDER BY dv.company_id,dv.operacion_id,dv.linea->>'material_id';


SELECT '03.10 DISPONIBILIDAD DERIVADA: FISICO, COMPROMISOS Y RETENCIONES' AS seccion;
WITH compromisos AS (
 SELECT o.company_id,o.id operacion_id,o.deposito_id,om.material_id,sum(om.cantidad) acordado,
 COALESCE(f.despachado_neto,0) despachado_neto,greatest(sum(om.cantidad)-greatest(COALESCE(f.despachado_neto,0),0),0) comprometido_no_despachado
 FROM reciclaje2.operaciones o JOIN reciclaje2.tipos_operacion t ON t.id=o.tipo_operacion_id JOIN reciclaje2.etapas_operacion e ON e.id=o.etapa_operacion_id
 JOIN reciclaje2.operacion_materiales om ON om.operacion_id=o.id AND om.company_id=o.company_id
 LEFT JOIN LATERAL (SELECT sum(CASE WHEN ms.tipo='salida' THEN abs(ms.cantidad) ELSE -abs(ms.cantidad) END) despachado_neto FROM reciclaje2.movimientos_stock ms WHERE ms.company_id=o.company_id AND ms.operacion_id=o.id AND ms.material_id=om.material_id) f ON true
 WHERE o.company_id IN ('11111111-1111-1111-1111-111111111111','22222222-2222-4222-8222-222222222222') AND NOT o.eliminada AND t.codigo='VENTA' AND e.codigo IN ('PRECARGA','EN_PROCESO')
 GROUP BY o.company_id,o.id,o.deposito_id,om.material_id,f.despachado_neto),devoluciones AS (
 SELECT o.company_id,o.id operacion_id,o.deposito_id,e.codigo etapa,o.eliminada,r.registro,l.linea
 FROM reciclaje2.operaciones o JOIN reciclaje2.etapas_operacion e ON e.id=o.etapa_operacion_id
 CROSS JOIN LATERAL jsonb_array_elements(CASE WHEN jsonb_typeof(o.detalles->'devoluciones_materiales'->'registros')='array' THEN o.detalles->'devoluciones_materiales'->'registros' ELSE '[]'::jsonb END) r(registro)
 CROSS JOIN LATERAL jsonb_array_elements(CASE WHEN jsonb_typeof(r.registro->'lineas')='array' THEN r.registro->'lineas' ELSE '[]'::jsonb END) l(linea)
 WHERE o.company_id IN ('11111111-1111-1111-1111-111111111111','22222222-2222-4222-8222-222222222222')),
retenciones AS (SELECT dv.company_id,dv.operacion_id,dv.registro->>'id' devolucion_id,dv.linea->'ajuste_negativo'->>'deposito_id' deposito_id,dv.linea->>'material_id' material_id,
 CASE WHEN dv.linea->'ajuste_negativo'->'datos'->>'cantidad' ~ '^-?[0-9]+([.][0-9]+)?$' THEN abs((dv.linea->'ajuste_negativo'->'datos'->>'cantidad')::numeric) END cantidad
 FROM devoluciones dv WHERE NOT dv.eliminada AND dv.etapa='FINALIZADA' AND dv.linea->'ajuste_negativo'->>'estado'='PENDIENTE_AJUSTE'),
stock AS (SELECT ms.company_id,ms.deposito_id,ms.material_id,sum(ms.cantidad) existencia FROM reciclaje2.movimientos_stock ms WHERE ms.company_id IN ('11111111-1111-1111-1111-111111111111','22222222-2222-4222-8222-222222222222') GROUP BY ms.company_id,ms.deposito_id,ms.material_id),
reservado AS (SELECT cp.company_id,cp.deposito_id,cp.material_id,sum(cp.comprometido_no_despachado) cantidad FROM compromisos cp GROUP BY cp.company_id,cp.deposito_id,cp.material_id),
retenido AS (SELECT re.company_id,d.id deposito_id,m.id material_id,sum(re.cantidad) cantidad,count(*) FILTER(WHERE re.cantidad IS NULL) invalidas
 FROM retenciones re JOIN reciclaje2.depositos d ON d.id::text=re.deposito_id AND d.company_id=re.company_id JOIN reciclaje2.materiales m ON m.id::text=re.material_id AND m.company_id=re.company_id GROUP BY re.company_id,d.id,m.id),
claves AS (SELECT s.company_id,s.deposito_id,s.material_id FROM stock s UNION SELECT r.company_id,r.deposito_id,r.material_id FROM reservado r WHERE r.deposito_id IS NOT NULL UNION SELECT r.company_id,r.deposito_id,r.material_id FROM retenido r)
SELECT k.company_id,k.deposito_id,d.nombre deposito,k.material_id,m.nombre material,m.unidad,COALESCE(s.existencia,0) fisico,
 COALESCE(c.cantidad,0) comprometido_no_despachado,COALESCE(r.cantidad,0) ajuste_negativo_pendiente,COALESCE(r.invalidas,0) retenciones_no_interpretables,
 CASE WHEN COALESCE(r.invalidas,0)>0 THEN NULL ELSE COALESCE(s.existencia,0)-COALESCE(c.cantidad,0)-COALESCE(r.cantidad,0) END saldo_estimado_sin_recortar,
 CASE WHEN COALESCE(r.invalidas,0)>0 THEN NULL ELSE greatest(COALESCE(s.existencia,0)-COALESCE(c.cantidad,0)-COALESCE(r.cantidad,0),0) END disponible_estimado,
 'Informativo: no crea reservas ni altera stock' alcance
FROM claves k LEFT JOIN stock s USING(company_id,deposito_id,material_id) LEFT JOIN reservado c USING(company_id,deposito_id,material_id) LEFT JOIN retenido r USING(company_id,deposito_id,material_id)
LEFT JOIN reciclaje2.depositos d ON d.id=k.deposito_id LEFT JOIN reciclaje2.materiales m ON m.id=k.material_id ORDER BY k.company_id,d.nombre,m.nombre;


SELECT '03.11 TRASLADOS ENTRE EMPRESAS Y CONTRAPARTES PERSISTIDAS' AS seccion;
SELECT e.company_id,e.evento_id traslado_o_reversion_id,e.accion,e.created_at,e.completed_at,
 e.datos->>'empresa_origen_id' empresa_origen,e.datos->>'empresa_destino_id' empresa_destino,e.datos->>'traslado_original_id' traslado_original_id,
 e.resultado->>'referencia' referencia,e.resultado->>'deposito_origen_id' deposito_origen,e.resultado->>'deposito_destino_id' deposito_destino,p.company_id empresa_contraparte,
 CASE WHEN p.id IS NULL THEN 'FALTA_CONTRAPARTE' WHEN e.datos IS DISTINCT FROM p.datos OR e.resultado IS DISTINCT FROM p.resultado THEN 'CONTRAPARTES_DIFERENTES'
 WHEN e.completed_at IS NULL OR p.completed_at IS NULL THEN 'INCOMPLETO' ELSE 'PAR_EMPRESARIAL_COINCIDENTE' END integridad
FROM reciclaje2.eventos_operacion e LEFT JOIN reciclaje2.eventos_operacion p ON p.evento_id=e.evento_id AND p.accion=e.accion AND p.company_id<>e.company_id
WHERE e.company_id IN ('11111111-1111-1111-1111-111111111111','22222222-2222-4222-8222-222222222222') AND e.accion IN ('traslado_interempresa','reversion_traslado_empresa') ORDER BY e.created_at,e.evento_id,e.company_id;


SELECT '04.01 CAJA POR EMPRESA MONEDA Y MEDIO; INCLUYE MEDIO NO IDENTIFICADO' AS seccion;
SELECT mc.company_id,mc.moneda_id,m.codigo moneda,mc.forma_pago_id,COALESCE(fp.nombre,'SIN_MEDIO_IDENTIFICADO') medio,count(*) movimientos,
 sum(CASE WHEN mc.tipo='entrada' THEN mc.monto ELSE 0 END) entradas,sum(CASE WHEN mc.tipo='salida' THEN mc.monto ELSE 0 END) salidas,
 sum(CASE WHEN mc.tipo='entrada' THEN mc.monto WHEN mc.tipo='salida' THEN -mc.monto ELSE 0 END) saldo,
 count(*) FILTER(WHERE mc.tipo NOT IN ('entrada','salida')) tipos_no_reconocidos,min(mc.created_at) desde,max(mc.created_at) hasta
FROM reciclaje2.movimientos_caja mc LEFT JOIN reciclaje2.monedas m ON m.id=mc.moneda_id LEFT JOIN reciclaje2.formas_pago fp ON fp.id=mc.forma_pago_id
WHERE mc.company_id IN ('11111111-1111-1111-1111-111111111111','22222222-2222-4222-8222-222222222222') GROUP BY mc.company_id,mc.moneda_id,m.codigo,mc.forma_pago_id,fp.nombre ORDER BY mc.company_id,m.codigo,fp.nombre NULLS LAST;


SELECT '04.02 EMPRESAS SIN MOVIMIENTOS DE CAJA' AS seccion;
WITH empresas(company_id,etiqueta) AS (VALUES ('11111111-1111-1111-1111-111111111111'::uuid,'Principal'),('22222222-2222-4222-8222-222222222222'::uuid,'Crovara'))
SELECT e.etiqueta,e.company_id,count(mc.id) movimientos,CASE WHEN count(mc.id)=0 THEN 'SIN_MOVIMIENTOS_VISIBLES; CATALOGOS_NO_TRASLADAN_CAJA' ELSE 'VER_SALDOS_POR_MONEDA_Y_MEDIO' END diagnostico
FROM empresas e LEFT JOIN reciclaje2.movimientos_caja mc ON mc.company_id=e.company_id GROUP BY e.etiqueta,e.company_id ORDER BY e.etiqueta;


SELECT '04.03 CUSTODIA FISICA POR GRUPO Y MONEDA; GETTER EXISTENTE' AS seccion;
WITH grupos AS (SELECT h.company_id,h.grupo_dinero_id FROM reciclaje2.hechos_dinero h WHERE h.company_id IN ('11111111-1111-1111-1111-111111111111','22222222-2222-4222-8222-222222222222') AND h.grupo_dinero_id IS NOT NULL
 UNION SELECT st.company_id,st.grupo_dinero_id FROM reciclaje2.salidas_transporte st WHERE st.company_id IN ('11111111-1111-1111-1111-111111111111','22222222-2222-4222-8222-222222222222'))
SELECT g.company_id,g.grupo_dinero_id,st.id viaje_id,st.estado estado_viaje,st.transportista_id,st.deposito_id,
 pos.p->>'moneda_id' moneda_id,pos.p->>'codigo' moneda,pos.p->>'saldo' saldo_fisico,
 CASE WHEN pos.p IS NULL THEN 'SIN_POSICIONES_REPORTADAS; REVISAR_HECHOS_DEL_GRUPO'
 WHEN (pos.p->>'saldo')::numeric<>0 AND st.estado='finalizada' THEN 'VIAJE_FINALIZADO_CON_SALDO_FISICO' ELSE 'POSICION_POR_MONEDA' END diagnostico
FROM grupos g CROSS JOIN LATERAL (SELECT reciclaje2.obtener_posicion_fondos(g.company_id,g.grupo_dinero_id) j) estado
LEFT JOIN LATERAL jsonb_array_elements(CASE WHEN jsonb_typeof(estado.j->'posicion_por_moneda')='array' THEN estado.j->'posicion_por_moneda' ELSE '[]'::jsonb END) pos(p) ON true
LEFT JOIN reciclaje2.salidas_transporte st ON st.company_id=g.company_id AND st.grupo_dinero_id=g.grupo_dinero_id ORDER BY g.company_id,g.grupo_dinero_id,pos.p->>'codigo';


SELECT '04.04 OBLIGACIONES Y SALDOS DEL MOTOR FINANCIERO EXISTENTE' AS seccion;
WITH antiguos AS (SELECT d.id,d.company_id,d.nombre,d.activo FROM reciclaje2.depositos d WHERE d.company_id='11111111-1111-1111-1111-111111111111' AND (lower(d.nombre) LIKE '%crovara%' OR lower(d.codigo) LIKE '%crovara%' OR lower(d.nombre) LIKE '%sucursal%' OR lower(d.codigo) LIKE '%sucursal%')),estados AS (SELECT f.*,reciclaje2.obtener_estado_finanza(f.company_id,f.id) estado_actual FROM reciclaje2.finanzas f WHERE f.company_id IN ('11111111-1111-1111-1111-111111111111','22222222-2222-4222-8222-222222222222'))
SELECT f.company_id,f.id finanza_id,f.tipo,f.operacion_id,f.responsable_tipo,to_jsonb(f)->>'responsable_id' responsable_id,
 f.moneda_id,m.codigo moneda,f.monto_original,f.tipo_cambio cotizacion_historica,f.estado_actual->>'monto_aplicado' aplicado_moneda_original,
 f.estado_actual->>'saldo' saldo_actual,f.estado_actual->>'estado_derivado' estado_derivado,f.estado estado_persistido,f.fecha_emision,f.fecha_vencimiento,o.deposito_id deposito_operacion,
 EXISTS(SELECT 1 FROM antiguos d WHERE d.id=o.deposito_id AND d.company_id=o.company_id) vinculo_deposito_antiguo
FROM estados f LEFT JOIN reciclaje2.monedas m ON m.id=f.moneda_id LEFT JOIN reciclaje2.operaciones o ON o.id=f.operacion_id ORDER BY f.company_id,f.tipo,m.codigo,f.fecha_emision,f.id;


SELECT '04.05 RESUMEN DE DEUDAS SIN SUMAR MONEDAS DIFERENTES' AS seccion;
WITH estados AS (SELECT f.*,reciclaje2.obtener_estado_finanza(f.company_id,f.id) estado_actual FROM reciclaje2.finanzas f WHERE f.company_id IN ('11111111-1111-1111-1111-111111111111','22222222-2222-4222-8222-222222222222'))
SELECT f.company_id,f.tipo,f.moneda_id,m.codigo moneda,count(*) obligaciones,count(*) FILTER(WHERE f.estado_actual->>'estado_derivado'='anulada') anuladas,
 sum((f.estado_actual->>'saldo')::numeric) FILTER(WHERE f.estado_actual->>'estado_derivado'<>'anulada') saldo_sin_anuladas,
 count(*) FILTER(WHERE (f.estado_actual->>'saldo')::numeric>0 AND f.estado_actual->>'estado_derivado'<>'anulada') pendientes,
 count(*) FILTER(WHERE (f.estado_actual->>'saldo')::numeric<0) saldos_negativos
FROM estados f LEFT JOIN reciclaje2.monedas m ON m.id=f.moneda_id GROUP BY f.company_id,f.tipo,f.moneda_id,m.codigo ORDER BY f.company_id,f.tipo,m.codigo;


SELECT '04.06 APLICACIONES HISTORICAS ENTRE MONEDAS; NO REVALORIZADAS' AS seccion;
SELECT h.company_id,h.id hecho_id,h.finanza_id,h.operacion_id,h.tipo,h.created_at,h.monto importe_movimiento_registrado,h.moneda_id moneda_fisica_id,m.codigo moneda_fisica,
 h.tipo_cambio cotizacion_fisica_historica,h.monto_aplicado importe_aplicado_original,f.moneda_id moneda_obligacion_id,fm.codigo moneda_obligacion,h.tipo_cambio_aplicacion,h.tipo_cambio_id,h.tipo_cambio_aplicacion_id,h.impacto_caja,mc.id movimiento_caja_id,mc.forma_pago_id
FROM reciclaje2.hechos_dinero h LEFT JOIN reciclaje2.finanzas f ON f.id=h.finanza_id LEFT JOIN reciclaje2.monedas m ON m.id=h.moneda_id LEFT JOIN reciclaje2.monedas fm ON fm.id=f.moneda_id
LEFT JOIN reciclaje2.movimientos_caja mc ON mc.company_id=h.company_id AND mc.hecho_dinero_id=h.id WHERE h.company_id IN ('11111111-1111-1111-1111-111111111111','22222222-2222-4222-8222-222222222222') AND h.tipo IN ('pago','cobro') ORDER BY h.company_id,h.finanza_id,h.created_at,h.id;


SELECT '04.07 GASTOS POR CATEGORIA GLOBAL MONEDA Y ORIGEN' AS seccion;
SELECT h.company_id,h.tipo_gasto_id,t.nombre categoria_global,h.moneda_id,m.codigo moneda,h.tipo,h.origen_fondos,count(*) hechos,sum(h.monto) importe_moneda_original,
 min(h.created_at) desde,max(h.created_at) hasta,count(*) FILTER(WHERE h.operacion_id IS NOT NULL) con_operacion,count(*) FILTER(WHERE h.grupo_dinero_id IS NOT NULL) con_grupo_dinero
FROM reciclaje2.hechos_dinero h LEFT JOIN reciclaje2.tipos_gasto t ON t.id=h.tipo_gasto_id LEFT JOIN reciclaje2.monedas m ON m.id=h.moneda_id
WHERE h.company_id IN ('11111111-1111-1111-1111-111111111111','22222222-2222-4222-8222-222222222222') AND h.tipo IN ('gasto','gasto_pendiente') GROUP BY h.company_id,h.tipo_gasto_id,t.nombre,h.moneda_id,m.codigo,h.tipo,h.origen_fondos ORDER BY h.company_id,t.nombre,m.codigo,h.tipo;


SELECT '04.08 PRESUPUESTOS POR EMPRESA Y MONEDA' AS seccion;
SELECT p.company_id,p.id,p.periodo,p.moneda_id,m.codigo moneda,p.limite,p.updated_at FROM reciclaje2.presupuestos_gastos p LEFT JOIN reciclaje2.monedas m ON m.id=p.moneda_id WHERE p.company_id IN ('11111111-1111-1111-1111-111111111111','22222222-2222-4222-8222-222222222222') ORDER BY p.company_id,p.periodo,m.codigo;


SELECT '04.09 COTIZACIONES HISTORICAS; NO REFERENCIA DIARIA DEL NAVEGADOR' AS seccion;
SELECT tc.company_id,tc.moneda_id,m.codigo moneda,count(*) cotizaciones,min(tc.fecha) primera_fecha,max(tc.fecha) ultima_fecha,min(tc.tipo_cambio) minimo_historico,max(tc.tipo_cambio) maximo_historico FROM reciclaje2.tipos_cambio tc LEFT JOIN reciclaje2.monedas m ON m.id=tc.moneda_id WHERE tc.company_id IN ('11111111-1111-1111-1111-111111111111','22222222-2222-4222-8222-222222222222') GROUP BY tc.company_id,tc.moneda_id,m.codigo ORDER BY tc.company_id,m.codigo;

SELECT '04.10 HISTORICOS DE PRINCIPAL: VINCULO ESTRUCTURAL VS INDICIO TEXTUAL' AS seccion;
WITH antiguos AS (SELECT d.id,d.company_id,d.nombre,d.activo FROM reciclaje2.depositos d WHERE d.company_id='11111111-1111-1111-1111-111111111111' AND (lower(d.nombre) LIKE '%crovara%' OR lower(d.codigo) LIKE '%crovara%' OR lower(d.nombre) LIKE '%sucursal%' OR lower(d.codigo) LIKE '%sucursal%'))
SELECT o.id operacion_id,o.company_id,o.referencia,o.deposito_id,o.socio_id,o.created_at,e.codigo etapa,o.eliminada,
 EXISTS(SELECT 1 FROM antiguos d WHERE d.id=o.deposito_id AND d.company_id=o.company_id) vinculo_por_uuid_deposito,
 o.detalles->>'canal' canal_registrado,right(lower(btrim(COALESCE(s.nombre,''))),9)='_sucursal' socio_con_sufijo,
 CASE WHEN EXISTS(SELECT 1 FROM antiguos d WHERE d.id=o.deposito_id AND d.company_id=o.company_id) THEN 'CONCLUYENTE_SOLO_DEL_VINCULO_CON_UUID_DEPOSITO_CANDIDATO'
 WHEN o.detalles->>'canal'='portal_sucursal' THEN 'CONCLUYENTE_SOLO_DEL_CANAL_DECLARADO_PORTAL_SUCURSAL'
 ELSE 'SOLO_INDICIO_TEXTUAL_NO_EXCLUSIVO' END evidencia,
 'No prueba otra propiedad empresarial. company_id sigue siendo Principal; no reasignar operacion, Caja ni deuda automaticamente.' alcance
FROM reciclaje2.operaciones o LEFT JOIN reciclaje2.socios s ON s.id=o.socio_id LEFT JOIN reciclaje2.etapas_operacion e ON e.id=o.etapa_operacion_id
WHERE o.company_id='11111111-1111-1111-1111-111111111111' AND
 (EXISTS(SELECT 1 FROM antiguos d WHERE d.id=o.deposito_id AND d.company_id=o.company_id) OR o.detalles->>'canal'='portal_sucursal'
 OR right(lower(btrim(COALESCE(s.nombre,''))),9)='_sucursal' OR lower(COALESCE(o.referencia,'')) LIKE '%sucursal%' OR lower(COALESCE(o.referencia,'')) LIKE '%crovara%')
ORDER BY o.created_at,o.id;


SELECT '04.11 CAJA VINCULADA A OPERACIONES DEL DEPOSITO ANTIGUO' AS seccion;
WITH antiguos AS (SELECT d.id,d.company_id,d.nombre,d.activo FROM reciclaje2.depositos d WHERE d.company_id='11111111-1111-1111-1111-111111111111' AND (lower(d.nombre) LIKE '%crovara%' OR lower(d.codigo) LIKE '%crovara%' OR lower(d.nombre) LIKE '%sucursal%' OR lower(d.codigo) LIKE '%sucursal%'))
SELECT mc.company_id,mc.id movimiento_id,mc.created_at,mc.operacion_id,o.deposito_id,mc.finanza_id,mc.hecho_dinero_id,mc.tipo,mc.monto,mc.moneda_id,m.codigo moneda,mc.forma_pago_id,
 'VINCULO_LOGISTICO_POR_UUID; CAJA_NO_TIENE_DEPOSITO; NO_DEMUESTRA_PERTENENCIA_DEL_DINERO_A_CROVARA' evidencia
FROM reciclaje2.movimientos_caja mc JOIN reciclaje2.operaciones o ON o.id=mc.operacion_id AND o.company_id=mc.company_id
JOIN antiguos d ON d.id=o.deposito_id AND d.company_id=o.company_id LEFT JOIN reciclaje2.monedas m ON m.id=mc.moneda_id
ORDER BY mc.created_at,mc.id;


SELECT '04.12 GASTOS EN PRINCIPAL CON ROTULOS ANTIGUOS; SOLO INDICIOS' AS seccion;
SELECT h.company_id,h.id hecho_id,h.created_at,h.tipo,h.tipo_gasto_id,t.nombre categoria_global,h.operacion_id,h.grupo_dinero_id,h.finanza_id,h.monto,h.moneda_id,
 CASE WHEN lower(t.nombre) LIKE '%crovara%' OR right(lower(btrim(t.nombre)),9)='_sucursal' THEN 'CATEGORIA_GLOBAL_CON_ROTULO: INDICIO_NO_EXCLUSIVO'
 ELSE 'REFERENCIA_TEXTUAL_LEGADA: INDICIO_NO_EXCLUSIVO' END evidencia
FROM reciclaje2.hechos_dinero h LEFT JOIN reciclaje2.tipos_gasto t ON t.id=h.tipo_gasto_id
WHERE h.company_id='11111111-1111-1111-1111-111111111111' AND h.tipo IN ('gasto','gasto_pendiente')
AND (lower(t.nombre) LIKE '%crovara%' OR right(lower(btrim(t.nombre)),9)='_sucursal'
 OR EXISTS(SELECT 1 FROM reciclaje2.movimientos_caja mc WHERE mc.company_id=h.company_id AND mc.hecho_dinero_id=h.id AND (lower(COALESCE(mc.referencia,'')) LIKE '%sucursal%' OR lower(COALESCE(mc.referencia,'')) LIKE '%crovara%')))
ORDER BY h.created_at,h.id;


SELECT '04.13 TRAZABILIDAD DE DEUDAS APLICADAS Y MOVIMIENTOS BRUTOS' AS seccion;
SELECT h.company_id,h.id hecho_id,h.finanza_id,h.operacion_id,h.created_at,h.tipo,h.monto,h.moneda_id,h.monto_aplicado,
 strpos(lower(COALESCE(h.observaciones,'')),'sin intercambio')>0 indicio_textual_sin_intercambio_independiente,
 strpos(lower(COALESCE(h.observaciones,'')),'bruto')>0 indicio_textual_movimiento_bruto,
 'Indicadores textuales de trazabilidad; no cambian ni reclasifican el saldo contable registrado' interpretacion
FROM reciclaje2.hechos_dinero h WHERE h.company_id IN ('11111111-1111-1111-1111-111111111111','22222222-2222-4222-8222-222222222222') AND h.tipo IN ('pago','cobro')
AND (strpos(lower(COALESCE(h.observaciones,'')),'sin intercambio')>0 OR strpos(lower(COALESCE(h.observaciones,'')),'bruto')>0)
ORDER BY h.company_id,h.created_at,h.id;


SELECT '05.01 REFERENCIAS AUSENTES O ENTRE EMPRESAS DISTINTAS' AS seccion;
SELECT x.* FROM (
SELECT 'operaciones.socio_id -> socios'::text relacion,t.company_id empresa_registro,t.id registro_id,t.socio_id referencia_id,r.company_id empresa_referenciada,CASE WHEN r.id IS NULL THEN 'REFERENCIA_AUSENTE_O_NO_VISIBLE' ELSE 'CRUCE_ENTRE_EMPRESAS' END inconsistencia FROM reciclaje2.operaciones t LEFT JOIN reciclaje2.socios r ON r.id=t.socio_id WHERE t.company_id IN ('11111111-1111-1111-1111-111111111111','22222222-2222-4222-8222-222222222222') AND t.socio_id IS NOT NULL AND (r.id IS NULL OR r.company_id IS DISTINCT FROM t.company_id)
UNION ALL
SELECT 'operaciones.transportista_id -> transportistas'::text relacion,t.company_id empresa_registro,t.id registro_id,t.transportista_id referencia_id,r.company_id empresa_referenciada,CASE WHEN r.id IS NULL THEN 'REFERENCIA_AUSENTE_O_NO_VISIBLE' ELSE 'CRUCE_ENTRE_EMPRESAS' END inconsistencia FROM reciclaje2.operaciones t LEFT JOIN reciclaje2.transportistas r ON r.id=t.transportista_id WHERE t.company_id IN ('11111111-1111-1111-1111-111111111111','22222222-2222-4222-8222-222222222222') AND t.transportista_id IS NOT NULL AND (r.id IS NULL OR r.company_id IS DISTINCT FROM t.company_id)
UNION ALL
SELECT 'operaciones.deposito_id -> depositos'::text relacion,t.company_id empresa_registro,t.id registro_id,t.deposito_id referencia_id,r.company_id empresa_referenciada,CASE WHEN r.id IS NULL THEN 'REFERENCIA_AUSENTE_O_NO_VISIBLE' ELSE 'CRUCE_ENTRE_EMPRESAS' END inconsistencia FROM reciclaje2.operaciones t LEFT JOIN reciclaje2.depositos r ON r.id=t.deposito_id WHERE t.company_id IN ('11111111-1111-1111-1111-111111111111','22222222-2222-4222-8222-222222222222') AND t.deposito_id IS NOT NULL AND (r.id IS NULL OR r.company_id IS DISTINCT FROM t.company_id)
UNION ALL
SELECT 'operacion_materiales.operacion_id -> operaciones'::text relacion,t.company_id empresa_registro,t.id registro_id,t.operacion_id referencia_id,r.company_id empresa_referenciada,CASE WHEN r.id IS NULL THEN 'REFERENCIA_AUSENTE_O_NO_VISIBLE' ELSE 'CRUCE_ENTRE_EMPRESAS' END inconsistencia FROM reciclaje2.operacion_materiales t LEFT JOIN reciclaje2.operaciones r ON r.id=t.operacion_id WHERE t.company_id IN ('11111111-1111-1111-1111-111111111111','22222222-2222-4222-8222-222222222222') AND t.operacion_id IS NOT NULL AND (r.id IS NULL OR r.company_id IS DISTINCT FROM t.company_id)
UNION ALL
SELECT 'operacion_materiales.material_id -> materiales'::text relacion,t.company_id empresa_registro,t.id registro_id,t.material_id referencia_id,r.company_id empresa_referenciada,CASE WHEN r.id IS NULL THEN 'REFERENCIA_AUSENTE_O_NO_VISIBLE' ELSE 'CRUCE_ENTRE_EMPRESAS' END inconsistencia FROM reciclaje2.operacion_materiales t LEFT JOIN reciclaje2.materiales r ON r.id=t.material_id WHERE t.company_id IN ('11111111-1111-1111-1111-111111111111','22222222-2222-4222-8222-222222222222') AND t.material_id IS NOT NULL AND (r.id IS NULL OR r.company_id IS DISTINCT FROM t.company_id)
UNION ALL
SELECT 'precios_socios.socio_id -> socios'::text relacion,t.company_id empresa_registro,t.id registro_id,t.socio_id referencia_id,r.company_id empresa_referenciada,CASE WHEN r.id IS NULL THEN 'REFERENCIA_AUSENTE_O_NO_VISIBLE' ELSE 'CRUCE_ENTRE_EMPRESAS' END inconsistencia FROM reciclaje2.precios_socios t LEFT JOIN reciclaje2.socios r ON r.id=t.socio_id WHERE t.company_id IN ('11111111-1111-1111-1111-111111111111','22222222-2222-4222-8222-222222222222') AND t.socio_id IS NOT NULL AND (r.id IS NULL OR r.company_id IS DISTINCT FROM t.company_id)
UNION ALL
SELECT 'precios_socios.material_id -> materiales'::text relacion,t.company_id empresa_registro,t.id registro_id,t.material_id referencia_id,r.company_id empresa_referenciada,CASE WHEN r.id IS NULL THEN 'REFERENCIA_AUSENTE_O_NO_VISIBLE' ELSE 'CRUCE_ENTRE_EMPRESAS' END inconsistencia FROM reciclaje2.precios_socios t LEFT JOIN reciclaje2.materiales r ON r.id=t.material_id WHERE t.company_id IN ('11111111-1111-1111-1111-111111111111','22222222-2222-4222-8222-222222222222') AND t.material_id IS NOT NULL AND (r.id IS NULL OR r.company_id IS DISTINCT FROM t.company_id)
UNION ALL
SELECT 'movimientos_stock.deposito_id -> depositos'::text relacion,t.company_id empresa_registro,t.id registro_id,t.deposito_id referencia_id,r.company_id empresa_referenciada,CASE WHEN r.id IS NULL THEN 'REFERENCIA_AUSENTE_O_NO_VISIBLE' ELSE 'CRUCE_ENTRE_EMPRESAS' END inconsistencia FROM reciclaje2.movimientos_stock t LEFT JOIN reciclaje2.depositos r ON r.id=t.deposito_id WHERE t.company_id IN ('11111111-1111-1111-1111-111111111111','22222222-2222-4222-8222-222222222222') AND t.deposito_id IS NOT NULL AND (r.id IS NULL OR r.company_id IS DISTINCT FROM t.company_id)
UNION ALL
SELECT 'movimientos_stock.material_id -> materiales'::text relacion,t.company_id empresa_registro,t.id registro_id,t.material_id referencia_id,r.company_id empresa_referenciada,CASE WHEN r.id IS NULL THEN 'REFERENCIA_AUSENTE_O_NO_VISIBLE' ELSE 'CRUCE_ENTRE_EMPRESAS' END inconsistencia FROM reciclaje2.movimientos_stock t LEFT JOIN reciclaje2.materiales r ON r.id=t.material_id WHERE t.company_id IN ('11111111-1111-1111-1111-111111111111','22222222-2222-4222-8222-222222222222') AND t.material_id IS NOT NULL AND (r.id IS NULL OR r.company_id IS DISTINCT FROM t.company_id)
UNION ALL
SELECT 'movimientos_stock.operacion_id -> operaciones'::text relacion,t.company_id empresa_registro,t.id registro_id,t.operacion_id referencia_id,r.company_id empresa_referenciada,CASE WHEN r.id IS NULL THEN 'REFERENCIA_AUSENTE_O_NO_VISIBLE' ELSE 'CRUCE_ENTRE_EMPRESAS' END inconsistencia FROM reciclaje2.movimientos_stock t LEFT JOIN reciclaje2.operaciones r ON r.id=t.operacion_id WHERE t.company_id IN ('11111111-1111-1111-1111-111111111111','22222222-2222-4222-8222-222222222222') AND t.operacion_id IS NOT NULL AND (r.id IS NULL OR r.company_id IS DISTINCT FROM t.company_id)
UNION ALL
SELECT 'movimientos_stock.operacion_material_id -> operacion_materiales'::text relacion,t.company_id empresa_registro,t.id registro_id,t.operacion_material_id referencia_id,r.company_id empresa_referenciada,CASE WHEN r.id IS NULL THEN 'REFERENCIA_AUSENTE_O_NO_VISIBLE' ELSE 'CRUCE_ENTRE_EMPRESAS' END inconsistencia FROM reciclaje2.movimientos_stock t LEFT JOIN reciclaje2.operacion_materiales r ON r.id=t.operacion_material_id WHERE t.company_id IN ('11111111-1111-1111-1111-111111111111','22222222-2222-4222-8222-222222222222') AND t.operacion_material_id IS NOT NULL AND (r.id IS NULL OR r.company_id IS DISTINCT FROM t.company_id)
UNION ALL
SELECT 'movimientos_stock.salida_id -> salidas_transporte'::text relacion,t.company_id empresa_registro,t.id registro_id,t.salida_id referencia_id,r.company_id empresa_referenciada,CASE WHEN r.id IS NULL THEN 'REFERENCIA_AUSENTE_O_NO_VISIBLE' ELSE 'CRUCE_ENTRE_EMPRESAS' END inconsistencia FROM reciclaje2.movimientos_stock t LEFT JOIN reciclaje2.salidas_transporte r ON r.id=t.salida_id WHERE t.company_id IN ('11111111-1111-1111-1111-111111111111','22222222-2222-4222-8222-222222222222') AND t.salida_id IS NOT NULL AND (r.id IS NULL OR r.company_id IS DISTINCT FROM t.company_id)
UNION ALL
SELECT 'movimientos_stock.evento_operacion_id -> eventos_operacion'::text relacion,t.company_id empresa_registro,t.id registro_id,t.evento_operacion_id referencia_id,r.company_id empresa_referenciada,CASE WHEN r.id IS NULL THEN 'REFERENCIA_AUSENTE_O_NO_VISIBLE' ELSE 'CRUCE_ENTRE_EMPRESAS' END inconsistencia FROM reciclaje2.movimientos_stock t LEFT JOIN reciclaje2.eventos_operacion r ON r.id=t.evento_operacion_id WHERE t.company_id IN ('11111111-1111-1111-1111-111111111111','22222222-2222-4222-8222-222222222222') AND t.evento_operacion_id IS NOT NULL AND (r.id IS NULL OR r.company_id IS DISTINCT FROM t.company_id)
UNION ALL
SELECT 'finanzas.operacion_id -> operaciones'::text relacion,t.company_id empresa_registro,t.id registro_id,t.operacion_id referencia_id,r.company_id empresa_referenciada,CASE WHEN r.id IS NULL THEN 'REFERENCIA_AUSENTE_O_NO_VISIBLE' ELSE 'CRUCE_ENTRE_EMPRESAS' END inconsistencia FROM reciclaje2.finanzas t LEFT JOIN reciclaje2.operaciones r ON r.id=t.operacion_id WHERE t.company_id IN ('11111111-1111-1111-1111-111111111111','22222222-2222-4222-8222-222222222222') AND t.operacion_id IS NOT NULL AND (r.id IS NULL OR r.company_id IS DISTINCT FROM t.company_id)
UNION ALL
SELECT 'finanzas.hecho_dinero_id -> hechos_dinero'::text relacion,t.company_id empresa_registro,t.id registro_id,t.hecho_dinero_id referencia_id,r.company_id empresa_referenciada,CASE WHEN r.id IS NULL THEN 'REFERENCIA_AUSENTE_O_NO_VISIBLE' ELSE 'CRUCE_ENTRE_EMPRESAS' END inconsistencia FROM reciclaje2.finanzas t LEFT JOIN reciclaje2.hechos_dinero r ON r.id=t.hecho_dinero_id WHERE t.company_id IN ('11111111-1111-1111-1111-111111111111','22222222-2222-4222-8222-222222222222') AND t.hecho_dinero_id IS NOT NULL AND (r.id IS NULL OR r.company_id IS DISTINCT FROM t.company_id)
UNION ALL
SELECT 'finanza_vencimientos.finanza_id -> finanzas'::text relacion,t.company_id empresa_registro,t.id registro_id,t.finanza_id referencia_id,r.company_id empresa_referenciada,CASE WHEN r.id IS NULL THEN 'REFERENCIA_AUSENTE_O_NO_VISIBLE' ELSE 'CRUCE_ENTRE_EMPRESAS' END inconsistencia FROM reciclaje2.finanza_vencimientos t LEFT JOIN reciclaje2.finanzas r ON r.id=t.finanza_id WHERE t.company_id IN ('11111111-1111-1111-1111-111111111111','22222222-2222-4222-8222-222222222222') AND t.finanza_id IS NOT NULL AND (r.id IS NULL OR r.company_id IS DISTINCT FROM t.company_id)
UNION ALL
SELECT 'hechos_dinero.operacion_id -> operaciones'::text relacion,t.company_id empresa_registro,t.id registro_id,t.operacion_id referencia_id,r.company_id empresa_referenciada,CASE WHEN r.id IS NULL THEN 'REFERENCIA_AUSENTE_O_NO_VISIBLE' ELSE 'CRUCE_ENTRE_EMPRESAS' END inconsistencia FROM reciclaje2.hechos_dinero t LEFT JOIN reciclaje2.operaciones r ON r.id=t.operacion_id WHERE t.company_id IN ('11111111-1111-1111-1111-111111111111','22222222-2222-4222-8222-222222222222') AND t.operacion_id IS NOT NULL AND (r.id IS NULL OR r.company_id IS DISTINCT FROM t.company_id)
UNION ALL
SELECT 'hechos_dinero.finanza_id -> finanzas'::text relacion,t.company_id empresa_registro,t.id registro_id,t.finanza_id referencia_id,r.company_id empresa_referenciada,CASE WHEN r.id IS NULL THEN 'REFERENCIA_AUSENTE_O_NO_VISIBLE' ELSE 'CRUCE_ENTRE_EMPRESAS' END inconsistencia FROM reciclaje2.hechos_dinero t LEFT JOIN reciclaje2.finanzas r ON r.id=t.finanza_id WHERE t.company_id IN ('11111111-1111-1111-1111-111111111111','22222222-2222-4222-8222-222222222222') AND t.finanza_id IS NOT NULL AND (r.id IS NULL OR r.company_id IS DISTINCT FROM t.company_id)
UNION ALL
SELECT 'hechos_dinero.tipo_cambio_id -> tipos_cambio'::text relacion,t.company_id empresa_registro,t.id registro_id,t.tipo_cambio_id referencia_id,r.company_id empresa_referenciada,CASE WHEN r.id IS NULL THEN 'REFERENCIA_AUSENTE_O_NO_VISIBLE' ELSE 'CRUCE_ENTRE_EMPRESAS' END inconsistencia FROM reciclaje2.hechos_dinero t LEFT JOIN reciclaje2.tipos_cambio r ON r.id=t.tipo_cambio_id WHERE t.company_id IN ('11111111-1111-1111-1111-111111111111','22222222-2222-4222-8222-222222222222') AND t.tipo_cambio_id IS NOT NULL AND (r.id IS NULL OR r.company_id IS DISTINCT FROM t.company_id)
UNION ALL
SELECT 'hechos_dinero.tipo_cambio_aplicacion_id -> tipos_cambio'::text relacion,t.company_id empresa_registro,t.id registro_id,t.tipo_cambio_aplicacion_id referencia_id,r.company_id empresa_referenciada,CASE WHEN r.id IS NULL THEN 'REFERENCIA_AUSENTE_O_NO_VISIBLE' ELSE 'CRUCE_ENTRE_EMPRESAS' END inconsistencia FROM reciclaje2.hechos_dinero t LEFT JOIN reciclaje2.tipos_cambio r ON r.id=t.tipo_cambio_aplicacion_id WHERE t.company_id IN ('11111111-1111-1111-1111-111111111111','22222222-2222-4222-8222-222222222222') AND t.tipo_cambio_aplicacion_id IS NOT NULL AND (r.id IS NULL OR r.company_id IS DISTINCT FROM t.company_id)
UNION ALL
SELECT 'movimientos_caja.operacion_id -> operaciones'::text relacion,t.company_id empresa_registro,t.id registro_id,t.operacion_id referencia_id,r.company_id empresa_referenciada,CASE WHEN r.id IS NULL THEN 'REFERENCIA_AUSENTE_O_NO_VISIBLE' ELSE 'CRUCE_ENTRE_EMPRESAS' END inconsistencia FROM reciclaje2.movimientos_caja t LEFT JOIN reciclaje2.operaciones r ON r.id=t.operacion_id WHERE t.company_id IN ('11111111-1111-1111-1111-111111111111','22222222-2222-4222-8222-222222222222') AND t.operacion_id IS NOT NULL AND (r.id IS NULL OR r.company_id IS DISTINCT FROM t.company_id)
UNION ALL
SELECT 'movimientos_caja.finanza_id -> finanzas'::text relacion,t.company_id empresa_registro,t.id registro_id,t.finanza_id referencia_id,r.company_id empresa_referenciada,CASE WHEN r.id IS NULL THEN 'REFERENCIA_AUSENTE_O_NO_VISIBLE' ELSE 'CRUCE_ENTRE_EMPRESAS' END inconsistencia FROM reciclaje2.movimientos_caja t LEFT JOIN reciclaje2.finanzas r ON r.id=t.finanza_id WHERE t.company_id IN ('11111111-1111-1111-1111-111111111111','22222222-2222-4222-8222-222222222222') AND t.finanza_id IS NOT NULL AND (r.id IS NULL OR r.company_id IS DISTINCT FROM t.company_id)
UNION ALL
SELECT 'movimientos_caja.hecho_dinero_id -> hechos_dinero'::text relacion,t.company_id empresa_registro,t.id registro_id,t.hecho_dinero_id referencia_id,r.company_id empresa_referenciada,CASE WHEN r.id IS NULL THEN 'REFERENCIA_AUSENTE_O_NO_VISIBLE' ELSE 'CRUCE_ENTRE_EMPRESAS' END inconsistencia FROM reciclaje2.movimientos_caja t LEFT JOIN reciclaje2.hechos_dinero r ON r.id=t.hecho_dinero_id WHERE t.company_id IN ('11111111-1111-1111-1111-111111111111','22222222-2222-4222-8222-222222222222') AND t.hecho_dinero_id IS NOT NULL AND (r.id IS NULL OR r.company_id IS DISTINCT FROM t.company_id)
UNION ALL
SELECT 'salidas_transporte.transportista_id -> transportistas'::text relacion,t.company_id empresa_registro,t.id registro_id,t.transportista_id referencia_id,r.company_id empresa_referenciada,CASE WHEN r.id IS NULL THEN 'REFERENCIA_AUSENTE_O_NO_VISIBLE' ELSE 'CRUCE_ENTRE_EMPRESAS' END inconsistencia FROM reciclaje2.salidas_transporte t LEFT JOIN reciclaje2.transportistas r ON r.id=t.transportista_id WHERE t.company_id IN ('11111111-1111-1111-1111-111111111111','22222222-2222-4222-8222-222222222222') AND t.transportista_id IS NOT NULL AND (r.id IS NULL OR r.company_id IS DISTINCT FROM t.company_id)
UNION ALL
SELECT 'salidas_transporte.deposito_id -> depositos'::text relacion,t.company_id empresa_registro,t.id registro_id,t.deposito_id referencia_id,r.company_id empresa_referenciada,CASE WHEN r.id IS NULL THEN 'REFERENCIA_AUSENTE_O_NO_VISIBLE' ELSE 'CRUCE_ENTRE_EMPRESAS' END inconsistencia FROM reciclaje2.salidas_transporte t LEFT JOIN reciclaje2.depositos r ON r.id=t.deposito_id WHERE t.company_id IN ('11111111-1111-1111-1111-111111111111','22222222-2222-4222-8222-222222222222') AND t.deposito_id IS NOT NULL AND (r.id IS NULL OR r.company_id IS DISTINCT FROM t.company_id)
UNION ALL
SELECT 'salida_operaciones.salida_id -> salidas_transporte'::text relacion,t.company_id empresa_registro,t.id registro_id,t.salida_id referencia_id,r.company_id empresa_referenciada,CASE WHEN r.id IS NULL THEN 'REFERENCIA_AUSENTE_O_NO_VISIBLE' ELSE 'CRUCE_ENTRE_EMPRESAS' END inconsistencia FROM reciclaje2.salida_operaciones t LEFT JOIN reciclaje2.salidas_transporte r ON r.id=t.salida_id WHERE t.company_id IN ('11111111-1111-1111-1111-111111111111','22222222-2222-4222-8222-222222222222') AND t.salida_id IS NOT NULL AND (r.id IS NULL OR r.company_id IS DISTINCT FROM t.company_id)
UNION ALL
SELECT 'salida_operaciones.operacion_id -> operaciones'::text relacion,t.company_id empresa_registro,t.id registro_id,t.operacion_id referencia_id,r.company_id empresa_referenciada,CASE WHEN r.id IS NULL THEN 'REFERENCIA_AUSENTE_O_NO_VISIBLE' ELSE 'CRUCE_ENTRE_EMPRESAS' END inconsistencia FROM reciclaje2.salida_operaciones t LEFT JOIN reciclaje2.operaciones r ON r.id=t.operacion_id WHERE t.company_id IN ('11111111-1111-1111-1111-111111111111','22222222-2222-4222-8222-222222222222') AND t.operacion_id IS NOT NULL AND (r.id IS NULL OR r.company_id IS DISTINCT FROM t.company_id)
UNION ALL
SELECT 'eventos_operacion.operacion_id -> operaciones'::text relacion,t.company_id empresa_registro,t.id registro_id,t.operacion_id referencia_id,r.company_id empresa_referenciada,CASE WHEN r.id IS NULL THEN 'REFERENCIA_AUSENTE_O_NO_VISIBLE' ELSE 'CRUCE_ENTRE_EMPRESAS' END inconsistencia FROM reciclaje2.eventos_operacion t LEFT JOIN reciclaje2.operaciones r ON r.id=t.operacion_id WHERE t.company_id IN ('11111111-1111-1111-1111-111111111111','22222222-2222-4222-8222-222222222222') AND t.operacion_id IS NOT NULL AND (r.id IS NULL OR r.company_id IS DISTINCT FROM t.company_id)
) x ORDER BY x.relacion,x.empresa_registro,x.registro_id;


SELECT '05.02 RESPONSABLES POLIMORFICOS: VALIDAR POR UUID, NUNCA POR NOMBRE' AS seccion;
SELECT x.* FROM (SELECT 'finanzas'::text tabla,t.company_id,t.id registro_id,t.responsable_tipo,to_jsonb(t)->>'responsable_id' responsable_id,r.company_id empresa_responsable,CASE WHEN r.id IS NULL THEN 'RESPONSABLE_NO_LOCALIZADO_O_NO_VISIBLE' ELSE 'RESPONSABLE_OTRA_EMPRESA' END inconsistencia FROM reciclaje2.finanzas t LEFT JOIN reciclaje2.socios r ON r.id::text=to_jsonb(t)->>'responsable_id' WHERE t.company_id IN ('11111111-1111-1111-1111-111111111111','22222222-2222-4222-8222-222222222222') AND t.responsable_tipo IN ('socio','cliente','proveedor') AND to_jsonb(t)->>'responsable_id' IS NOT NULL AND (r.id IS NULL OR r.company_id IS DISTINCT FROM t.company_id)
UNION ALL
SELECT 'finanzas'::text tabla,t.company_id,t.id registro_id,t.responsable_tipo,to_jsonb(t)->>'responsable_id' responsable_id,r.company_id empresa_responsable,CASE WHEN r.id IS NULL THEN 'RESPONSABLE_NO_LOCALIZADO_O_NO_VISIBLE' ELSE 'RESPONSABLE_OTRA_EMPRESA' END inconsistencia FROM reciclaje2.finanzas t LEFT JOIN reciclaje2.transportistas r ON r.id::text=to_jsonb(t)->>'responsable_id' WHERE t.company_id IN ('11111111-1111-1111-1111-111111111111','22222222-2222-4222-8222-222222222222') AND t.responsable_tipo ='transportista' AND to_jsonb(t)->>'responsable_id' IS NOT NULL AND (r.id IS NULL OR r.company_id IS DISTINCT FROM t.company_id)
UNION ALL
SELECT 'hechos_dinero'::text tabla,t.company_id,t.id registro_id,t.responsable_tipo,to_jsonb(t)->>'responsable_id' responsable_id,r.company_id empresa_responsable,CASE WHEN r.id IS NULL THEN 'RESPONSABLE_NO_LOCALIZADO_O_NO_VISIBLE' ELSE 'RESPONSABLE_OTRA_EMPRESA' END inconsistencia FROM reciclaje2.hechos_dinero t LEFT JOIN reciclaje2.socios r ON r.id::text=to_jsonb(t)->>'responsable_id' WHERE t.company_id IN ('11111111-1111-1111-1111-111111111111','22222222-2222-4222-8222-222222222222') AND t.responsable_tipo IN ('socio','cliente','proveedor') AND to_jsonb(t)->>'responsable_id' IS NOT NULL AND (r.id IS NULL OR r.company_id IS DISTINCT FROM t.company_id)
UNION ALL
SELECT 'hechos_dinero'::text tabla,t.company_id,t.id registro_id,t.responsable_tipo,to_jsonb(t)->>'responsable_id' responsable_id,r.company_id empresa_responsable,CASE WHEN r.id IS NULL THEN 'RESPONSABLE_NO_LOCALIZADO_O_NO_VISIBLE' ELSE 'RESPONSABLE_OTRA_EMPRESA' END inconsistencia FROM reciclaje2.hechos_dinero t LEFT JOIN reciclaje2.transportistas r ON r.id::text=to_jsonb(t)->>'responsable_id' WHERE t.company_id IN ('11111111-1111-1111-1111-111111111111','22222222-2222-4222-8222-222222222222') AND t.responsable_tipo ='transportista' AND to_jsonb(t)->>'responsable_id' IS NOT NULL AND (r.id IS NULL OR r.company_id IS DISTINCT FROM t.company_id)
UNION ALL
SELECT 'movimientos_caja'::text tabla,t.company_id,t.id registro_id,t.responsable_tipo,to_jsonb(t)->>'responsable_id' responsable_id,r.company_id empresa_responsable,CASE WHEN r.id IS NULL THEN 'RESPONSABLE_NO_LOCALIZADO_O_NO_VISIBLE' ELSE 'RESPONSABLE_OTRA_EMPRESA' END inconsistencia FROM reciclaje2.movimientos_caja t LEFT JOIN reciclaje2.socios r ON r.id::text=to_jsonb(t)->>'responsable_id' WHERE t.company_id IN ('11111111-1111-1111-1111-111111111111','22222222-2222-4222-8222-222222222222') AND t.responsable_tipo IN ('socio','cliente','proveedor') AND to_jsonb(t)->>'responsable_id' IS NOT NULL AND (r.id IS NULL OR r.company_id IS DISTINCT FROM t.company_id)
UNION ALL
SELECT 'movimientos_caja'::text tabla,t.company_id,t.id registro_id,t.responsable_tipo,to_jsonb(t)->>'responsable_id' responsable_id,r.company_id empresa_responsable,CASE WHEN r.id IS NULL THEN 'RESPONSABLE_NO_LOCALIZADO_O_NO_VISIBLE' ELSE 'RESPONSABLE_OTRA_EMPRESA' END inconsistencia FROM reciclaje2.movimientos_caja t LEFT JOIN reciclaje2.transportistas r ON r.id::text=to_jsonb(t)->>'responsable_id' WHERE t.company_id IN ('11111111-1111-1111-1111-111111111111','22222222-2222-4222-8222-222222222222') AND t.responsable_tipo ='transportista' AND to_jsonb(t)->>'responsable_id' IS NOT NULL AND (r.id IS NULL OR r.company_id IS DISTINCT FROM t.company_id)) x ORDER BY x.tabla,x.company_id,x.registro_id;


SELECT '05.03 OBLIGACIONES SIN UUID DEL RESPONSABLE' AS seccion;
SELECT f.company_id,f.responsable_tipo,count(*) obligaciones,
 'No se relacionan con socios por nombre. Revisar el origen y aplicaciones; los datos historicos pueden carecer del UUID.' limitacion
FROM reciclaje2.finanzas f WHERE f.company_id IN ('11111111-1111-1111-1111-111111111111','22222222-2222-4222-8222-222222222222') AND to_jsonb(f)->>'responsable_id' IS NULL GROUP BY f.company_id,f.responsable_tipo ORDER BY f.company_id,f.responsable_tipo;


SELECT '05.04 CATALOGOS OPERATIVOS FALTANTES: CUENTAS EXPLICITAS POR EMPRESA' AS seccion;
WITH empresas(company_id,etiqueta) AS (VALUES ('11111111-1111-1111-1111-111111111111'::uuid,'Principal'),('22222222-2222-4222-8222-222222222222'::uuid,'Crovara'))
SELECT e.etiqueta,e.company_id,
 (SELECT count(*) FROM reciclaje2.depositos d WHERE d.company_id=e.company_id AND d.activo) depositos_activos,
 (SELECT count(*) FROM reciclaje2.materiales m WHERE m.company_id=e.company_id AND m.activo) materiales_activos,
 (SELECT count(*) FROM reciclaje2.socios s WHERE s.company_id=e.company_id AND s.activo AND s.es_socio_compra) proveedores_activos,
 (SELECT count(*) FROM reciclaje2.socios s WHERE s.company_id=e.company_id AND s.activo AND s.es_socio_venta) clientes_activos,
 (SELECT count(*) FROM reciclaje2.transportistas t WHERE t.company_id=e.company_id AND t.activo) transportistas_activos,
 (SELECT count(*) FROM reciclaje2.monedas m WHERE m.activo AND upper(btrim(m.codigo))='ARS') candidatos_moneda_default,
 (SELECT count(*) FROM reciclaje2.formas_pago f WHERE f.activo AND (upper(btrim(f.codigo))='EFECTIVO' OR upper(btrim(f.nombre))='EFECTIVO')) candidatos_medio_default,
 (SELECT count(*) FROM reciclaje2.tipos_gasto t WHERE t.activo) categorias_globales_activas,
 'Cero registros no demuestra fallo de autenticacion; revisar tambien permisos de lectura' alcance
FROM empresas e ORDER BY e.etiqueta;


SELECT '05.05 DEPENDENCIAS DEL ANTIGUO DEPOSITO: HISTORIA VS USO ACTIVO' AS seccion;
WITH antiguos AS (SELECT d.id,d.company_id,d.nombre,d.activo FROM reciclaje2.depositos d WHERE d.company_id='11111111-1111-1111-1111-111111111111' AND (lower(d.nombre) LIKE '%crovara%' OR lower(d.codigo) LIKE '%crovara%' OR lower(d.nombre) LIKE '%sucursal%' OR lower(d.codigo) LIKE '%sucursal%'))
SELECT d.company_id,d.id deposito_id,d.nombre,d.activo,
 (SELECT count(*) FROM reciclaje2.movimientos_stock ms WHERE ms.company_id=d.company_id AND ms.deposito_id=d.id) movimientos_historicos,
 (SELECT count(*) FROM (SELECT ms.material_id FROM reciclaje2.movimientos_stock ms WHERE ms.company_id=d.company_id AND ms.deposito_id=d.id GROUP BY ms.material_id HAVING sum(ms.cantidad)<>0) s) materiales_con_stock_no_cero,
 (SELECT count(*) FROM reciclaje2.operaciones o WHERE o.company_id=d.company_id AND o.deposito_id=d.id) operaciones_historicas,
 (SELECT count(*) FROM reciclaje2.operaciones o JOIN reciclaje2.etapas_operacion e ON e.id=o.etapa_operacion_id WHERE o.company_id=d.company_id AND o.deposito_id=d.id AND NOT o.eliminada AND e.codigo IN ('PRECARGA','EN_PROCESO')) operaciones_activas,
 (SELECT count(*) FROM reciclaje2.salidas_transporte st WHERE st.company_id=d.company_id AND st.deposito_id=d.id) viajes_historicos,
 (SELECT count(*) FROM reciclaje2.salidas_transporte st WHERE st.company_id=d.company_id AND st.deposito_id=d.id AND st.estado='abierta') viajes_abiertos,
 'FK historicas impiden borrado fisico, no activo=false por si mismas. Stock, operaciones activas, viajes y devoluciones requieren resolucion operativa antes de una baja.' interpretacion
FROM antiguos d ORDER BY d.nombre,d.id;


SELECT '05.06 FK REALES QUE REFERENCIAN DEPOSITOS' AS seccion;
SELECT n.nspname esquema,c.relname tabla,k.conname restriccion,k.convalidated validada,pg_get_constraintdef(k.oid) definicion
FROM pg_constraint k JOIN pg_class c ON c.oid=k.conrelid JOIN pg_namespace n ON n.oid=c.relnamespace
WHERE k.contype='f' AND k.confrelid='reciclaje2.depositos'::regclass ORDER BY n.nspname,c.relname,k.conname;


SELECT '05.07 REFERENCIAS USD HUERFANAS' AS seccion;
SELECT u.material_id referencia_usd_sin_material_visible FROM reciclaje2.materiales_precios_usd u LEFT JOIN reciclaje2.materiales m ON m.id=u.material_id WHERE m.id IS NULL;


SELECT '05.08 DEVOLUCIONES MALFORMADAS; NO SE VUELCA EL CONTENIDO' AS seccion;
SELECT o.company_id,o.id operacion_id,jsonb_typeof(o.detalles->'devoluciones_materiales') tipo_bloque,
 o.detalles->'devoluciones_materiales'->>'version' version,jsonb_typeof(o.detalles->'devoluciones_materiales'->'registros') tipo_registros,'BLOQUE_INCOMPATIBLE_CON_VERSION_1' diagnostico
FROM reciclaje2.operaciones o WHERE o.company_id IN ('11111111-1111-1111-1111-111111111111','22222222-2222-4222-8222-222222222222') AND o.detalles ? 'devoluciones_materiales'
AND (jsonb_typeof(o.detalles->'devoluciones_materiales') IS DISTINCT FROM 'object' OR o.detalles->'devoluciones_materiales'->>'version' IS DISTINCT FROM '1' OR jsonb_typeof(o.detalles->'devoluciones_materiales'->'registros') IS DISTINCT FROM 'array') ORDER BY o.company_id,o.id;


SELECT '05.09 GRUPOS DE CUSTODIA AUSENTES Y TIPOS DE CAJA NO RECONOCIDOS' AS seccion;
SELECT 'HECHO_CUSTODIA_SIN_GRUPO' incidencia,h.company_id,h.id registro_id,h.tipo,h.moneda_id,h.monto FROM reciclaje2.hechos_dinero h WHERE h.company_id IN ('11111111-1111-1111-1111-111111111111','22222222-2222-4222-8222-222222222222') AND h.tipo IN ('entrega','devolucion') AND h.grupo_dinero_id IS NULL
UNION ALL SELECT 'TIPO_CAJA_NO_RECONOCIDO',mc.company_id,mc.id,mc.tipo,mc.moneda_id,mc.monto FROM reciclaje2.movimientos_caja mc WHERE mc.company_id IN ('11111111-1111-1111-1111-111111111111','22222222-2222-4222-8222-222222222222') AND mc.tipo NOT IN ('entrada','salida') ORDER BY 1,2,3;


SELECT '05.10 GRUPOS FISICOS COMPARTIDOS ENTRE EMPRESAS; REVISAR' AS seccion;
SELECT ms.movimiento_grupo_id,count(DISTINCT ms.company_id) empresas,array_agg(DISTINCT ms.company_id) company_ids,count(*) movimientos
FROM reciclaje2.movimientos_stock ms WHERE ms.movimiento_grupo_id IS NOT NULL
AND EXISTS(SELECT 1 FROM reciclaje2.movimientos_stock x WHERE x.movimiento_grupo_id=ms.movimiento_grupo_id AND x.company_id IN ('11111111-1111-1111-1111-111111111111','22222222-2222-4222-8222-222222222222'))
GROUP BY ms.movimiento_grupo_id HAVING count(DISTINCT ms.company_id)>1 ORDER BY ms.movimiento_grupo_id;


SELECT '05.11 CANTIDADES Y ESTADOS INCONSISTENTES EN RETORNOS' AS seccion;
WITH lineas AS (
 SELECT o.company_id,o.id operacion_id,r.registro->>'id' devolucion_id,l.linea->>'material_id' material_id,l.linea->>'estado' estado,
 l.linea->>'cantidad_devuelta' devuelta,l.linea->>'cantidad_retornada' retornada,l.linea->>'cantidad_pendiente' pendiente,
 l.linea->'ajuste_negativo'->>'estado' ajuste
 FROM reciclaje2.operaciones o
 CROSS JOIN LATERAL jsonb_array_elements(CASE WHEN jsonb_typeof(o.detalles->'devoluciones_materiales'->'registros')='array' THEN o.detalles->'devoluciones_materiales'->'registros' ELSE '[]'::jsonb END) r(registro)
 CROSS JOIN LATERAL jsonb_array_elements(CASE WHEN jsonb_typeof(r.registro->'lineas')='array' THEN r.registro->'lineas' ELSE '[]'::jsonb END) l(linea)
 WHERE o.company_id IN ('11111111-1111-1111-1111-111111111111','22222222-2222-4222-8222-222222222222')),
valores AS (SELECT x.*,
 CASE WHEN x.devuelta ~ '^-?[0-9]+([.][0-9]+)?$' THEN x.devuelta::numeric END devuelta_n,
 CASE WHEN x.retornada ~ '^-?[0-9]+([.][0-9]+)?$' THEN x.retornada::numeric END retornada_n,
 CASE WHEN x.pendiente ~ '^-?[0-9]+([.][0-9]+)?$' THEN x.pendiente::numeric END pendiente_n FROM lineas x)
SELECT v.* FROM valores v WHERE v.devuelta_n IS NULL OR v.retornada_n IS NULL OR v.pendiente_n IS NULL OR v.devuelta_n<0 OR v.retornada_n<0 OR v.pendiente_n<0
OR v.retornada_n>v.devuelta_n OR v.pendiente_n IS DISTINCT FROM v.devuelta_n-v.retornada_n OR (v.estado='RESUELTA' AND (v.pendiente_n<>0 OR v.ajuste='PENDIENTE_AJUSTE')) ORDER BY v.company_id,v.operacion_id,v.material_id;



SELECT '05.12 RETORNOS POSTERIORES Y AJUSTES POSITIVOS PENDIENTES POR DEPOSITO' AS seccion;
WITH retornos AS (
 SELECT o.company_id,o.id operacion_id,r.registro->>'id' devolucion_id,r.registro->>'salida_id' viaje_id,
 l.linea->>'material_id' material_id,re.retorno
 FROM reciclaje2.operaciones o
 CROSS JOIN LATERAL jsonb_array_elements(CASE WHEN jsonb_typeof(o.detalles->'devoluciones_materiales'->'registros')='array' THEN o.detalles->'devoluciones_materiales'->'registros' ELSE '[]'::jsonb END) r(registro)
 CROSS JOIN LATERAL jsonb_array_elements(CASE WHEN jsonb_typeof(r.registro->'lineas')='array' THEN r.registro->'lineas' ELSE '[]'::jsonb END) l(linea)
 CROSS JOIN LATERAL jsonb_array_elements(CASE WHEN jsonb_typeof(l.linea->'retornos')='array' THEN l.linea->'retornos' ELSE '[]'::jsonb END) re(retorno)
 WHERE o.company_id IN ('11111111-1111-1111-1111-111111111111','22222222-2222-4222-8222-222222222222'))
SELECT re.company_id,re.operacion_id,re.devolucion_id,re.viaje_id,re.material_id,
 re.retorno->>'id' retorno_id,re.retorno->>'deposito_id' deposito_id,d.nombre deposito,re.retorno->>'cantidad' cantidad,
 re.retorno->>'fecha' fecha,re.retorno->>'estado' estado,re.retorno->>'evento_id' evento_ajuste_id,
 ev.id evento_inventario_encontrado,ev.completed_at ajuste_completado,
 (SELECT count(*) FROM reciclaje2.movimientos_stock ms WHERE ms.company_id=re.company_id AND ms.evento_operacion_id=ev.id) movimientos_encontrados,
 CASE WHEN re.retorno->>'estado'='PENDIENTE_AJUSTE' THEN 'AJUSTE_POSITIVO_PENDIENTE; REVISAR_ANTES_DE_DESACTIVAR_DEPOSITO' ELSE 'RETORNO_REGISTRADO' END diagnostico
FROM retornos re LEFT JOIN reciclaje2.depositos d ON d.id::text=re.retorno->>'deposito_id'
LEFT JOIN reciclaje2.eventos_operacion ev ON ev.company_id=re.company_id AND ev.evento_id::text=re.retorno->>'evento_id'
ORDER BY re.company_id,re.operacion_id,re.material_id,re.retorno->>'id';

SELECT '05.13 CATEGORIA HISTORICA EN OBSERVACIONES: SOLO MARCADOR SIN TEXTO LIBRE' AS seccion;
SELECT h.company_id,h.id hecho_id,h.tipo,h.tipo_gasto_id,t.nombre categoria_persistida,
 substring(h.observaciones FROM '^\[GASTO_CATEGORIA:([^\]\r\n]+)\]') categoria_textual_legada,
 'INDICIO_TEXTUAL_HISTORICO; NO_IDENTIFICA_EMPRESA_NI_USUARIO_REAL' evidencia
FROM reciclaje2.hechos_dinero h LEFT JOIN reciclaje2.tipos_gasto t ON t.id=h.tipo_gasto_id
WHERE h.company_id IN ('11111111-1111-1111-1111-111111111111','22222222-2222-4222-8222-222222222222')
AND h.tipo IN ('gasto','gasto_pendiente') AND h.observaciones LIKE '[GASTO_CATEGORIA:%'
ORDER BY h.company_id,h.created_at,h.id;

SELECT '05.14 OBLIGACIONES DEL SOCIO COPIADO A CROVARA; LA HISTORIA SIGUE EN PRINCIPAL' AS seccion;
WITH notas AS (
 SELECT s.id destino_socio_id,
 substring(s.observaciones FROM '\[RECICLAJE2_CATALOGOS_SUCURSAL_V1:(\{[^\r\n]*\})\]') marcador
 FROM reciclaje2.socios s WHERE s.company_id='22222222-2222-4222-8222-222222222222'
 AND strpos(COALESCE(s.observaciones,''),'RECICLAJE2_CATALOGOS_SUCURSAL_V1:')>0),
mapas AS (SELECT n.destino_socio_id,
 substring(n.marcador FROM '"original"[[:space:]]*:[[:space:]]*\{[[:space:]]*"id"[[:space:]]*:[[:space:]]*"([0-9a-fA-F-]{36})"') origen_socio_id,
 substring(n.marcador FROM '"empresa_origen"[[:space:]]*:[[:space:]]*"([0-9a-fA-F-]{36})"') empresa_origen_uuid
 FROM notas n)
SELECT f.company_id,f.id finanza_id,f.tipo,f.operacion_id,to_jsonb(f)->>'responsable_id' socio_original_id,
 m.destino_socio_id,f.moneda_id,f.monto_original,
 'VINCULO_EXPLICITO_CON_SOCIO_COPIADO; NO_PRUEBA_QUE_LA_DEUDA_DEBA_TRASLADARSE' alcance
FROM reciclaje2.finanzas f JOIN mapas m ON lower(m.origen_socio_id)=to_jsonb(f)->>'responsable_id'
WHERE f.company_id='11111111-1111-1111-1111-111111111111' AND f.responsable_tipo IN ('socio','cliente','proveedor')
AND lower(m.empresa_origen_uuid)=f.company_id::text ORDER BY f.id,m.destino_socio_id;

SELECT '99 FIN DEL DIAGNOSTICO COMPLETO: SOLO LECTURA' AS seccion,current_timestamp fecha_snapshot,current_setting('transaction_read_only') solo_lectura;
COMMIT;
