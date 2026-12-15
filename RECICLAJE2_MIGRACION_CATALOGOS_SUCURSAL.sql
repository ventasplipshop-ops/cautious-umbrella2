-- RECICLAJE2_MIGRACION_CATALOGOS_SUCURSAL.sql
-- PostgreSQL 14. EJECUCION MANUAL; este archivo no fue ejecutado.
-- Ejecutar completo, con una cuenta administradora, en ventana de mantenimiento.
-- Se bloquean las tablas de reciclaje2 contra escrituras durante la transaccion.
-- No mueve operaciones, existencias, dinero, obligaciones ni gastos historicos.
-- No altera tablas permanentes, funciones, restricciones, triggers ni orquestadores.
-- Las tablas TEMP son exclusivamente de trabajo y desaparecen al COMMIT.
--
-- CONFIGURACION: el nombre siguiente debe coincidir con RECICLAJE2_SUCURSAL_NAME
-- del backend. 'sucursal' es su valor predeterminado en el repositorio. PostgreSQL
-- no puede consultar las variables de entorno del proceso Node. Si fue cambiado,
-- ajustar UNICAMENTE usuario_sucursal en el INSERT de configuracion siguiente.
-- Las categorias globales se informan por ese sufijo; nunca se renombran ni borran.
--
-- Materiales: el portal actual ofrece TODOS los activos, por eso se copian todos
-- los activos de Principal. Tambien se conservan, inactivos, los materiales que
-- requieren los precios preferenciales de los socios seleccionados.
-- Categorias/unidades/configuracion del material se copian en metadata y unidad:
-- no existe una columna independiente categoria en la definicion del repositorio.
-- No se copian depositos, stock ni transportistas: no hay clasificacion inequivoca.
-- IMPORTANTE: el portal actual filtra socios por _sucursal. Este SQL NO cambia
-- frontend: los nombres limpios requieren que ese filtro se sustituya por el
-- contexto empresarial antes de utilizarlos desde el portal simplificado.
--
-- La correspondencia queda en metadata para materiales y en un bloque separado
-- de observaciones para socios/precios, conservando el texto original. No hay
-- tabla permanente nueva. UUID destino determinista, comprobado contra colisiones.
-- Reejecutar no actualiza ni sobreescribe catalogos destino ya migrados: una
-- divergencia respecto del respaldo provoca ROLLBACK y exige revision manual.
--
-- Los precios originales se CONSERVAN como configuracion del socio historico.
-- Constituyen referencias dependientes: ese socio se desactiva en Principal.
-- Solo se borra un socio original sin referencias detectadas y con copia verificada.
-- Nunca se confia en ON DELETE CASCADE para limpiar registros.

BEGIN;
SET LOCAL lock_timeout = '20s';
SET LOCAL statement_timeout = '15min';
SET LOCAL row_security = off;
SET LOCAL timezone = 'UTC';
SET LOCAL search_path = pg_catalog, pg_temp;

CREATE TEMP TABLE _r2_config (
 origen uuid NOT NULL, destino uuid NOT NULL, usuario_sucursal text NOT NULL
) ON COMMIT DROP;
INSERT INTO _r2_config VALUES (
 '11111111-1111-1111-1111-111111111111',
 '22222222-2222-4222-8222-222222222222',
 'sucursal'
);
CREATE TEMP TABLE _r2_map (
 entidad text NOT NULL CHECK (entidad IN ('socio','material','precio_socio')),
 origen_id uuid NOT NULL, destino_id uuid NOT NULL,
 original jsonb NOT NULL, nuevo boolean NOT NULL DEFAULT false,
 resultado text NOT NULL DEFAULT 'CONSERVADO_DESTINO',
 PRIMARY KEY(entidad,origen_id), UNIQUE(entidad,destino_id)
) ON COMMIT DROP;
CREATE TEMP TABLE _r2_dependencias (
 socio_id uuid NOT NULL, referencia text NOT NULL, clase text NOT NULL,
 PRIMARY KEY(socio_id,referencia,clase)
) ON COMMIT DROP;
CREATE TEMP TABLE _r2_categorias ON COMMIT DROP AS
 SELECT NULL::uuid id, NULL::text nombre, NULL::text clasificacion WITH NO DATA;

DO $preflight$
DECLARE r record; v_actual text[]; v_esperado text[];
BEGIN
 IF current_setting('server_version_num')::integer < 140000 THEN
  RAISE EXCEPTION 'Requiere PostgreSQL 14 o posterior';
 END IF;
 IF current_setting('session_replication_role') <> 'origin' THEN
  RAISE EXCEPTION 'session_replication_role debe ser origin; no se permite omitir integridad';
 END IF;
 IF EXISTS(SELECT 1 FROM pg_temp._r2_config cfg WHERE cfg.origen=cfg.destino OR btrim(cfg.usuario_sucursal)='') THEN
  RAISE EXCEPTION 'Configuracion de empresas/usuario invalida';
 END IF;
 IF to_regprocedure('reciclaje2.upsert_configuracion(uuid,text,uuid,jsonb)') IS NULL THEN
  RAISE EXCEPTION 'Falta upsert_configuracion(uuid,text,uuid,jsonb)';
 END IF;
 -- Exigir las columnas reales conocidas; abortar ante ampliaciones no evaluadas.
 FOR r IN SELECT * FROM (VALUES
  ('socios','id,company_id,codigo,nombre,documento,telefono,direccion,observaciones,activo,latitud,longitud,es_socio_compra,es_socio_venta,created_at,updated_at'),
  ('materiales','id,company_id,codigo,nombre,unidad,metadata,activo,precio_base,precio_mayorista,imagen_url,compuesto,created_at,updated_at'),
  ('materiales_precios_usd','material_id,precio_minorista,precio_mayorista,created_at,updated_at'),
  ('precios_socios','id,company_id,socio_id,material_id,precio,moneda_id,observaciones,created_at,updated_at'),
  ('tipos_gasto','id,codigo,nombre,activo,created_at,updated_at')
 ) AS defs(tabla,columnas) LOOP
  IF NOT EXISTS(SELECT 1 FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace
                WHERE n.nspname='reciclaje2' AND c.relname=r.tabla AND c.relkind='r') THEN
   RAISE EXCEPTION 'Tabla ausente o estructura no soportada: reciclaje2.%',r.tabla;
  END IF;
  SELECT array_agg(a.attname::text ORDER BY a.attname) INTO v_actual FROM pg_attribute a
   WHERE a.attrelid=to_regclass(format('reciclaje2.%I',r.tabla)) AND a.attnum>0 AND NOT a.attisdropped;
  SELECT array_agg(cols.nombre ORDER BY cols.nombre) INTO v_esperado FROM unnest(string_to_array(r.columnas,',')) AS cols(nombre);
  IF v_actual IS DISTINCT FROM v_esperado THEN
   RAISE EXCEPTION 'Columnas no coinciden en %. Esperadas: %; actuales: %',r.tabla,v_esperado,v_actual;
  END IF;
 END LOOP;
 -- Bloqueo estable: evita altas/modificaciones de referencias durante la copia y baja.
 FOR r IN SELECT n.nspname,c.relname FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace
           WHERE n.nspname='reciclaje2' AND c.relkind IN ('r','p') ORDER BY n.nspname,c.relname LOOP
  EXECUTE format('LOCK TABLE %I.%I IN SHARE ROW EXCLUSIVE MODE',r.nspname,r.relname);
 END LOOP;
 -- Referencias FK externas al esquema tambien deben quedar estables.
 FOR r IN SELECT DISTINCT n.nspname,c.relname FROM pg_constraint fk
  JOIN pg_class c ON c.oid=fk.conrelid JOIN pg_namespace n ON n.oid=c.relnamespace
  WHERE fk.contype='f' AND fk.confrelid='reciclaje2.socios'::regclass
    AND n.nspname<>'reciclaje2' ORDER BY n.nspname,c.relname LOOP
  EXECUTE format('LOCK TABLE %I.%I IN SHARE ROW EXCLUSIVE MODE',r.nspname,r.relname);
 END LOOP;
 IF EXISTS(SELECT 1 FROM pg_trigger t WHERE t.tgrelid IN
  ('reciclaje2.socios'::regclass,'reciclaje2.materiales'::regclass,
   'reciclaje2.precios_socios'::regclass,'reciclaje2.materiales_precios_usd'::regclass)
   AND NOT t.tgisinternal AND t.tgenabled<>'D' AND (t.tgtype::integer & 28)<>0) THEN
  RAISE EXCEPTION 'Hay triggers de escritura personalizados en los maestros: revisar sus efectos antes de migrar';
 END IF;
 IF EXISTS(SELECT 1 FROM pg_rewrite rw WHERE rw.ev_class IN
  ('reciclaje2.socios'::regclass,'reciclaje2.materiales'::regclass,
   'reciclaje2.precios_socios'::regclass,'reciclaje2.materiales_precios_usd'::regclass)
   AND rw.rulename<>'_RETURN') THEN
  RAISE EXCEPTION 'Hay reglas de escritura personalizadas no evaluadas';
 END IF;
 IF EXISTS(SELECT 1 FROM pg_constraint fk WHERE fk.contype='f' AND NOT fk.convalidated
  AND (fk.conrelid IN ('reciclaje2.socios'::regclass,'reciclaje2.precios_socios'::regclass,
  'reciclaje2.materiales_precios_usd'::regclass) OR fk.confrelid='reciclaje2.socios'::regclass)) THEN
  RAISE EXCEPTION 'Existen claves foraneas no validadas';
 END IF;
 IF EXISTS(SELECT 1 FROM pg_trigger t JOIN pg_constraint k ON k.oid=t.tgconstraint
  WHERE k.contype='f' AND t.tgenabled NOT IN ('O','A')
   AND (k.confrelid='reciclaje2.socios'::regclass OR k.conrelid IN
    ('reciclaje2.socios'::regclass,'reciclaje2.precios_socios'::regclass,'reciclaje2.materiales_precios_usd'::regclass))) THEN
  RAISE EXCEPTION 'Hay triggers de integridad deshabilitados o configurados solo para replica';
 END IF;
END;
$preflight$;

DO $plan$
DECLARE r record; j jsonb; c record; v_original jsonb; hash_id text; id_destino uuid;
 v_matches text[]; v_patron constant text := '\[RECICLAJE2_CATALOGOS_SUCURSAL_V1:(\{[^\r\n]*\})\]';
BEGIN
 SELECT cfg.* INTO STRICT c FROM pg_temp._r2_config cfg;
 -- Recuperar la correspondencia incluso si el socio original ya fue eliminado.
 FOR r IN
  SELECT 'socio'::text entidad,s.id,s.observaciones notas,NULL::jsonb metadata FROM reciclaje2.socios s WHERE s.company_id=c.destino
  UNION ALL SELECT 'precio_socio',p.id,p.observaciones,NULL::jsonb FROM reciclaje2.precios_socios p WHERE p.company_id=c.destino
  UNION ALL SELECT 'material',m.id,NULL::text,m.metadata FROM reciclaje2.materiales m WHERE m.company_id=c.destino
 LOOP
  j:=NULL;
  IF r.entidad='material' THEN
   IF r.metadata ? '_migracion_catalogos_sucursal_v1' THEN j:=r.metadata->'_migracion_catalogos_sucursal_v1'; END IF;
  ELSIF strpos(COALESCE(r.notas,''),'RECICLAJE2_CATALOGOS_SUCURSAL_V1:')>0 THEN
   IF (SELECT count(*) FROM regexp_matches(r.notas,v_patron,'g'))<>1 THEN
    RAISE EXCEPTION 'Marcador de correspondencia ambiguo o incompleto en % %',r.entidad,r.id;
   END IF;
   v_matches:=regexp_match(r.notas,v_patron);j:=v_matches[1]::jsonb;
  END IF;
  IF j IS NOT NULL THEN
   IF jsonb_typeof(j)<>'object' OR j->>'version' IS DISTINCT FROM '1'
    OR j->>'entidad' IS DISTINCT FROM r.entidad
    OR j->>'empresa_origen' IS DISTINCT FROM c.origen::text
    OR j->>'empresa_destino' IS DISTINCT FROM c.destino::text
    OR jsonb_typeof(j->'original') IS DISTINCT FROM 'object'
    OR j->'original'->>'company_id' IS DISTINCT FROM c.origen::text THEN
    RAISE EXCEPTION 'Correspondencia incompatible en % %',r.entidad,r.id;
   END IF;
   v_original:=j->'original';
   hash_id:=md5('reciclaje2:catalogos-sucursal:v1:'||r.entidad||':'||c.origen||':'||c.destino||':'||(v_original->>'id'));
   id_destino:=overlay(overlay(hash_id placing '3' from 13 for 1) placing '8' from 17 for 1)::uuid;
   IF id_destino IS DISTINCT FROM r.id OR j->>'destino_id' IS DISTINCT FROM r.id::text THEN
    RAISE EXCEPTION 'UUID de correspondencia inconsistente: % %',r.entidad,r.id;
   END IF;
   INSERT INTO pg_temp._r2_map(entidad,origen_id,destino_id,original)
    VALUES(r.entidad,(v_original->>'id')::uuid,r.id,v_original);
  END IF;
 END LOOP;
 -- Nuevos socios: sufijo literal, insensible a mayusculas y con trim equivalente al portal.
 FOR r IN SELECT to_jsonb(s) datos FROM reciclaje2.socios s
  WHERE s.company_id=c.origen AND right(lower(btrim(s.nombre)),9)='_sucursal' ORDER BY s.id LOOP
  v_original:=r.datos;
  IF btrim(left(btrim(v_original->>'nombre'),length(btrim(v_original->>'nombre'))-9))='' THEN
   RAISE EXCEPTION 'Socio sin nombre luego de quitar sufijo: %',v_original->>'id';
  END IF;
  IF strpos(COALESCE(v_original->>'observaciones',''),'RECICLAJE2_CATALOGOS_SUCURSAL_V1:')>0 THEN
   RAISE EXCEPTION 'Socio origen ya contiene un marcador reservado: %',v_original->>'id';
  END IF;
  hash_id:=md5('reciclaje2:catalogos-sucursal:v1:socio:'||c.origen||':'||c.destino||':'||(v_original->>'id'));
  id_destino:=overlay(overlay(hash_id placing '3' from 13 for 1) placing '8' from 17 for 1)::uuid;
  INSERT INTO pg_temp._r2_map(entidad,origen_id,destino_id,original)
   VALUES('socio',(v_original->>'id')::uuid,id_destino,v_original) ON CONFLICT(entidad,origen_id) DO NOTHING;
 END LOOP;
 -- Precios de TODOS los socios seleccionados, tambien los socios previamente migrados.
 IF EXISTS(SELECT 1 FROM reciclaje2.precios_socios p JOIN pg_temp._r2_map s ON s.entidad='socio' AND s.origen_id=p.socio_id
  LEFT JOIN reciclaje2.materiales m ON m.id=p.material_id
  WHERE p.company_id<>c.origen OR m.id IS NULL OR m.company_id<>c.origen) THEN
  RAISE EXCEPTION 'Precio preferencial cruza empresas o referencia material inexistente';
 END IF;
 FOR r IN SELECT to_jsonb(p) datos FROM reciclaje2.precios_socios p
  JOIN pg_temp._r2_map s ON s.entidad='socio' AND s.origen_id=p.socio_id WHERE p.company_id=c.origen ORDER BY p.id LOOP
  v_original:=r.datos;
  IF strpos(COALESCE(v_original->>'observaciones',''),'RECICLAJE2_CATALOGOS_SUCURSAL_V1:')>0 THEN
   RAISE EXCEPTION 'Precio origen contiene marcador reservado: %',v_original->>'id';
  END IF;
  hash_id:=md5('reciclaje2:catalogos-sucursal:v1:precio_socio:'||c.origen||':'||c.destino||':'||(v_original->>'id'));
  id_destino:=overlay(overlay(hash_id placing '3' from 13 for 1) placing '8' from 17 for 1)::uuid;
  INSERT INTO pg_temp._r2_map(entidad,origen_id,destino_id,original)
   VALUES('precio_socio',(v_original->>'id')::uuid,id_destino,v_original) ON CONFLICT(entidad,origen_id) DO NOTHING;
 END LOOP;
 FOR r IN SELECT to_jsonb(m) datos FROM reciclaje2.materiales m WHERE m.company_id=c.origen
  AND (m.activo OR EXISTS(SELECT 1 FROM pg_temp._r2_map p WHERE p.entidad='precio_socio' AND p.original->>'material_id'=m.id::text)) ORDER BY m.id LOOP
  v_original:=r.datos;
  IF v_original->'metadata' ? '_migracion_catalogos_sucursal_v1' THEN
   RAISE EXCEPTION 'Material origen contiene metadata de migracion reservada: %',v_original->>'id';
  END IF;
  hash_id:=md5('reciclaje2:catalogos-sucursal:v1:material:'||c.origen||':'||c.destino||':'||(v_original->>'id'));
  id_destino:=overlay(overlay(hash_id placing '3' from 13 for 1) placing '8' from 17 for 1)::uuid;
  INSERT INTO pg_temp._r2_map(entidad,origen_id,destino_id,original)
   VALUES('material',(v_original->>'id')::uuid,id_destino,v_original) ON CONFLICT(entidad,origen_id) DO NOTHING;
 END LOOP;
 -- No usar nombres para fusionar identidades. Las colisiones exigen decision manual.
 IF EXISTS(SELECT 1 FROM pg_temp._r2_map mp WHERE mp.entidad='socio'
  GROUP BY lower(btrim(left(btrim(mp.original->>'nombre'),length(btrim(mp.original->>'nombre'))-9))) HAVING count(*)>1) THEN
  RAISE EXCEPTION 'Hay socios origen con el mismo nombre limpio; resolver su identidad antes de migrar';
 END IF;
 IF EXISTS(SELECT 1 FROM reciclaje2.socios s JOIN pg_temp._r2_map p ON p.entidad='socio'
  AND s.company_id=c.destino AND s.id<>p.destino_id
  AND (s.codigo=p.original->>'codigo' OR lower(btrim(s.nombre))=lower(btrim(left(btrim(p.original->>'nombre'),length(btrim(p.original->>'nombre'))-9))))) THEN
  RAISE EXCEPTION 'Un socio destino existente colisiona por codigo o nombre; no se fusionan UUID automaticamente';
 END IF;
 IF EXISTS(SELECT 1 FROM reciclaje2.materiales m JOIN pg_temp._r2_map p ON p.entidad='material'
  AND m.company_id=c.destino AND m.codigo=p.original->>'codigo' AND m.id<>p.destino_id) THEN
  RAISE EXCEPTION 'Un codigo de material destino existe sin correspondencia UUID compatible';
 END IF;
 INSERT INTO pg_temp._r2_categorias
 SELECT t.id,t.nombre,CASE
  WHEN right(lower(btrim(t.nombre)),length(btrim(c.usuario_sucursal))+1)='_'||lower(btrim(c.usuario_sucursal)) THEN 'USUARIO_SUCURSAL_GLOBAL_CONSERVADA'
  WHEN strpos(btrim(t.nombre),'_')=0 THEN 'GENERAL_GLOBAL_COMPARTIDA'
  ELSE 'OTRO_SUFIJO_GLOBAL_CONSERVADA' END FROM reciclaje2.tipos_gasto t;
END;
$plan$;

DO $copiar$
DECLARE p record; c record; j jsonb; esperado jsonb; actual jsonb; fuente jsonb;
 tabla text; notas text; v_patron constant text := '\[RECICLAJE2_CATALOGOS_SUCURSAL_V1:(\{[^\r\n]*\})\]';
BEGIN
 SELECT cfg.* INTO STRICT c FROM pg_temp._r2_config cfg;
 FOR p IN SELECT mp.* FROM pg_temp._r2_map mp ORDER BY CASE mp.entidad WHEN 'material' THEN 1 WHEN 'socio' THEN 2 ELSE 3 END,mp.origen_id LOOP
  tabla:=CASE p.entidad WHEN 'material' THEN 'materiales' WHEN 'socio' THEN 'socios' ELSE 'precios_socios' END;
  EXECUTE format('SELECT to_jsonb(t) FROM reciclaje2.%I t WHERE t.id=$1',tabla) INTO fuente USING p.origen_id;
  IF fuente IS NOT NULL AND
   (CASE WHEN p.entidad='socio' THEN fuente-ARRAY['activo','updated_at'] ELSE fuente-'updated_at' END)
   IS DISTINCT FROM
   (CASE WHEN p.entidad='socio' THEN p.original-ARRAY['activo','updated_at'] ELSE p.original-'updated_at' END) THEN
   RAISE EXCEPTION 'Cambio en el origen respecto de la migracion anterior: % %',p.entidad,p.origen_id;
  END IF;
  IF fuente IS NULL AND p.entidad<>'socio' THEN
   RAISE EXCEPTION 'Falta un material o precio original previamente migrado: % %',p.entidad,p.origen_id;
  END IF;
  j:=jsonb_build_object('version',1,'entidad',p.entidad,'empresa_origen',c.origen,'empresa_destino',c.destino,
   'destino_id',p.destino_id,'original',p.original);
  esperado:=p.original||jsonb_build_object('id',p.destino_id,'company_id',c.destino);
  IF p.entidad='material' THEN
   esperado:=esperado||jsonb_build_object('metadata',(p.original->'metadata')||jsonb_build_object('_migracion_catalogos_sucursal_v1',j));
  ELSE
   notas:=COALESCE(p.original->>'observaciones','');
   notas:=notas||CASE WHEN notas='' THEN '' ELSE E'\n' END||'[RECICLAJE2_CATALOGOS_SUCURSAL_V1:'||j::text||']';
   esperado:=esperado||jsonb_build_object('observaciones',notas);
   IF p.entidad='socio' THEN
    esperado:=esperado||jsonb_build_object('nombre',btrim(left(btrim(p.original->>'nombre'),length(btrim(p.original->>'nombre'))-9)));
   ELSE
    IF NOT EXISTS(SELECT 1 FROM pg_temp._r2_map mp WHERE mp.entidad='socio' AND mp.origen_id=(p.original->>'socio_id')::uuid)
     OR NOT EXISTS(SELECT 1 FROM pg_temp._r2_map mp WHERE mp.entidad='material' AND mp.origen_id=(p.original->>'material_id')::uuid) THEN
     RAISE EXCEPTION 'Falta correspondencia de socio/material en precio %',p.origen_id;
    END IF;
    esperado:=esperado||jsonb_build_object(
     'socio_id',(SELECT mp.destino_id FROM pg_temp._r2_map mp WHERE mp.entidad='socio' AND mp.origen_id=(p.original->>'socio_id')::uuid),
     'material_id',(SELECT mp.destino_id FROM pg_temp._r2_map mp WHERE mp.entidad='material' AND mp.origen_id=(p.original->>'material_id')::uuid));
   END IF;
  END IF;
  EXECUTE format('SELECT to_jsonb(t) FROM reciclaje2.%I t WHERE t.id=$1',tabla) INTO actual USING p.destino_id;
  IF actual IS NOT NULL THEN
   -- No aceptar un UUID preexistente sin su marcador, ni sobreescribir cambios.
   IF actual-ARRAY['created_at','updated_at'] IS DISTINCT FROM esperado-ARRAY['created_at','updated_at'] THEN
    RAISE EXCEPTION 'Colision o cambio en destino: % %; no se sobreescribe',p.entidad,p.destino_id;
   END IF;
  ELSE
   IF NOT p.nuevo AND fuente IS NULL THEN RAISE EXCEPTION 'Destino y origen ausentes para %',p.origen_id; END IF;
   IF p.entidad='material' THEN
    INSERT INTO reciclaje2.materiales SELECT * FROM jsonb_populate_record(NULL::reciclaje2.materiales,esperado);
   ELSIF p.entidad='socio' THEN
    INSERT INTO reciclaje2.socios SELECT * FROM jsonb_populate_record(NULL::reciclaje2.socios,esperado);
   ELSE
    IF EXISTS(SELECT 1 FROM reciclaje2.precios_socios ps WHERE ps.company_id=c.destino
      AND ps.socio_id=(esperado->>'socio_id')::uuid AND ps.material_id=(esperado->>'material_id')::uuid) THEN
     RAISE EXCEPTION 'Precio destino ya configurado sin correspondencia compatible para %',p.origen_id;
    END IF;
    INSERT INTO reciclaje2.precios_socios SELECT * FROM jsonb_populate_record(NULL::reciclaje2.precios_socios,esperado);
   END IF;
   UPDATE pg_temp._r2_map AS mp SET nuevo=true,resultado='COPIADO' WHERE mp.entidad=p.entidad AND mp.origen_id=p.origen_id;
  END IF;
 END LOOP;
 -- Referencias USD: sin convertir ARS, sin cambiar catalogo fuente y sin upsert destructivo.
 FOR p IN SELECT m.origen_id,m.destino_id,u.precio_minorista,u.precio_mayorista,u.created_at,u.updated_at
  FROM pg_temp._r2_map m JOIN reciclaje2.materiales_precios_usd u ON u.material_id=m.origen_id WHERE m.entidad='material' LOOP
  IF EXISTS(SELECT 1 FROM reciclaje2.materiales_precios_usd usd WHERE usd.material_id=p.destino_id) THEN
   IF EXISTS(SELECT 1 FROM reciclaje2.materiales_precios_usd usd WHERE usd.material_id=p.destino_id
     AND (usd.precio_minorista IS DISTINCT FROM p.precio_minorista OR usd.precio_mayorista IS DISTINCT FROM p.precio_mayorista)) THEN
    RAISE EXCEPTION 'Referencia USD destino diferente en %',p.destino_id;
   END IF;
  ELSE
   -- Un destino de una ejecucion anterior sin su USD no se completa silenciosamente.
   IF NOT (SELECT mp.nuevo FROM pg_temp._r2_map mp WHERE mp.entidad='material' AND mp.origen_id=p.origen_id) THEN
    RAISE EXCEPTION 'Referencia USD ausente en material previamente migrado: %',p.destino_id;
   END IF;
   INSERT INTO reciclaje2.materiales_precios_usd VALUES(p.destino_id,p.precio_minorista,p.precio_mayorista,p.created_at,p.updated_at);
  END IF;
 END LOOP;
 IF EXISTS(SELECT 1 FROM pg_temp._r2_map m JOIN reciclaje2.materiales_precios_usd d ON d.material_id=m.destino_id
  LEFT JOIN reciclaje2.materiales_precios_usd o ON o.material_id=m.origen_id WHERE m.entidad='material' AND o.material_id IS NULL) THEN
  RAISE EXCEPTION 'Referencia USD destino sin equivalente en origen';
 END IF;
END;
$copiar$;

DO $referencias_y_bajas$
DECLARE r record; s record; c record; tiene boolean; condicion text;
BEGIN
 SELECT cfg.* INTO STRICT c FROM pg_temp._r2_config cfg;
 -- Todas las FK reales, incluso compuestas y fuera del esquema. Si hay una fila
 -- dependiente, se conserva el socio; jamas se ejecuta su cascada de eliminacion.
 FOR r IN SELECT fk.oid,fk.conrelid,fk.conkey,fk.confkey,n.nspname,cl.relname FROM pg_constraint fk
  JOIN pg_class cl ON cl.oid=fk.conrelid JOIN pg_namespace n ON n.oid=cl.relnamespace
  WHERE fk.contype='f' AND fk.confrelid='reciclaje2.socios'::regclass ORDER BY fk.oid LOOP
  SELECT string_agg(format('d.%I = o.%I',a.attname,b.attname),' AND ' ORDER BY k.i) INTO condicion
   FROM generate_subscripts(r.conkey,1) k(i)
   JOIN pg_attribute a ON a.attrelid=r.conrelid AND a.attnum=r.conkey[k.i]
   JOIN pg_attribute b ON b.attrelid='reciclaje2.socios'::regclass AND b.attnum=r.confkey[k.i];
  FOR s IN SELECT mp.origen_id FROM pg_temp._r2_map mp WHERE mp.entidad='socio' LOOP
   EXECUTE format('SELECT EXISTS(SELECT 1 FROM %I.%I d JOIN reciclaje2.socios o ON %s WHERE o.id=$1)',r.nspname,r.relname,condicion) INTO tiene USING s.origen_id;
   IF tiene THEN INSERT INTO pg_temp._r2_dependencias VALUES(s.origen_id,format('%I.%I',r.nspname,r.relname),'FK') ON CONFLICT DO NOTHING; END IF;
  END LOOP;
 END LOOP;
 -- Referencias polimorficas (finanzas/hechos/caja), JSONB de operaciones/viajes,
 -- y otros UUID: no siempre estan respaldadas por FK. Una coincidencia dudosa
 -- conserva el registro; nunca justifica eliminarlo ni trasladar su historia.
 FOR r IN SELECT n.nspname,cl.relname,a.attname,a.atttypid
  FROM pg_attribute a JOIN pg_class cl ON cl.oid=a.attrelid JOIN pg_namespace n ON n.oid=cl.relnamespace
  WHERE n.nspname='reciclaje2' AND cl.relkind IN ('r','p') AND a.attnum>0 AND NOT a.attisdropped
   AND (a.atttypid IN ('uuid'::regtype,'jsonb'::regtype,'json'::regtype)
      OR (a.atttypid IN ('text'::regtype,'varchar'::regtype) AND
         (a.attname ~ '(socio|responsable|comprador|proveedor).*id'
          OR (a.attname IN ('observaciones','detalles') AND cl.relname NOT IN ('socios','precios_socios','materiales')))))
   AND NOT (cl.relname='socios' AND a.attname='id')
  ORDER BY cl.relname,a.attname LOOP
  FOR s IN SELECT mp.origen_id FROM pg_temp._r2_map mp WHERE mp.entidad='socio' LOOP
   IF r.atttypid='uuid'::regtype THEN
    EXECUTE format('SELECT EXISTS(SELECT 1 FROM %I.%I WHERE %I=$1)',r.nspname,r.relname,r.attname) INTO tiene USING s.origen_id;
   ELSE
    EXECUTE format('SELECT EXISTS(SELECT 1 FROM %I.%I WHERE strpos(lower(%I::text),$1)>0)',r.nspname,r.relname,r.attname) INTO tiene USING s.origen_id::text;
   END IF;
   IF tiene THEN INSERT INTO pg_temp._r2_dependencias VALUES(s.origen_id,format('%I.%I.%I',r.nspname,r.relname,r.attname),'UUID_O_JSON') ON CONFLICT DO NOTHING; END IF;
  END LOOP;
 END LOOP;
 FOR s IN SELECT p.*,o.activo FROM pg_temp._r2_map p JOIN reciclaje2.socios o ON o.id=p.origen_id
  WHERE p.entidad='socio' ORDER BY p.origen_id LOOP
  IF NOT EXISTS(SELECT 1 FROM reciclaje2.socios so WHERE so.id=s.destino_id AND so.company_id=c.destino) THEN
   RAISE EXCEPTION 'No se puede retirar un origen sin destino confirmado: %',s.origen_id;
  END IF;
  IF EXISTS(SELECT 1 FROM pg_temp._r2_dependencias dep WHERE dep.socio_id=s.origen_id) THEN
   IF s.activo THEN
    -- Misma baja logica disponible en la aplicacion; conservar todos los campos.
    PERFORM reciclaje2.upsert_configuracion(c.origen,'socio',s.origen_id,
     (SELECT to_jsonb(o)-ARRAY['id','company_id','created_at','updated_at']||jsonb_build_object('activo',false)
      FROM reciclaje2.socios o WHERE o.id=s.origen_id AND o.company_id=c.origen));
    UPDATE pg_temp._r2_map AS mp SET resultado='DESACTIVADO_CON_REFERENCIAS' WHERE mp.entidad='socio' AND mp.origen_id=s.origen_id;
   ELSE
    UPDATE pg_temp._r2_map AS mp SET resultado='CONSERVADO_INACTIVO_CON_REFERENCIAS' WHERE mp.entidad='socio' AND mp.origen_id=s.origen_id;
   END IF;
  ELSE
   DELETE FROM reciclaje2.socios AS so WHERE so.id=s.origen_id AND so.company_id=c.origen;
   IF NOT FOUND THEN RAISE EXCEPTION 'No se elimino el socio sin referencias %',s.origen_id; END IF;
   UPDATE pg_temp._r2_map AS mp SET resultado='ORIGEN_ELIMINADO_SIN_REFERENCIAS' WHERE mp.entidad='socio' AND mp.origen_id=s.origen_id;
  END IF;
 END LOOP;
END;
$referencias_y_bajas$;

SET CONSTRAINTS ALL IMMEDIATE;

DO $postflight$
DECLARE c record;
BEGIN
 SELECT cfg.* INTO STRICT c FROM pg_temp._r2_config cfg;
 IF EXISTS(SELECT 1 FROM reciclaje2.socios so WHERE so.company_id=c.origen AND so.activo AND right(lower(btrim(so.nombre)),9)='_sucursal') THEN
  RAISE EXCEPTION 'Quedan socios Sucursal activos en Principal';
 END IF;
 IF EXISTS(SELECT 1 FROM pg_temp._r2_map p LEFT JOIN reciclaje2.socios s ON s.id=p.destino_id AND s.company_id=c.destino
  WHERE p.entidad='socio' AND (s.id IS NULL OR right(lower(btrim(s.nombre)),9)='_sucursal')) THEN
  RAISE EXCEPTION 'Falta un socio destino o no se limpio su sufijo';
 END IF;
 IF EXISTS(SELECT 1 FROM pg_temp._r2_map p LEFT JOIN reciclaje2.materiales m ON m.id=p.destino_id AND m.company_id=c.destino
  LEFT JOIN reciclaje2.materiales o ON o.id=p.origen_id AND o.company_id=c.origen
  WHERE p.entidad='material' AND (m.id IS NULL OR o.id IS NULL)) THEN
  RAISE EXCEPTION 'No se conservaron ambos materiales origen/destino';
 END IF;
 IF EXISTS(SELECT 1 FROM pg_temp._r2_map x LEFT JOIN reciclaje2.precios_socios p ON p.id=x.destino_id
  LEFT JOIN reciclaje2.socios s ON s.id=p.socio_id LEFT JOIN reciclaje2.materiales m ON m.id=p.material_id
  WHERE x.entidad='precio_socio' AND (p.id IS NULL OR p.company_id<>c.destino OR s.company_id IS DISTINCT FROM c.destino OR m.company_id IS DISTINCT FROM c.destino)) THEN
  RAISE EXCEPTION 'Precio preferencial sin socio/material de destino valido';
 END IF;
 IF EXISTS(SELECT 1 FROM pg_temp._r2_categorias t FULL JOIN reciclaje2.tipos_gasto a ON a.id=t.id WHERE a.id IS NULL OR t.id IS NULL OR a.nombre IS DISTINCT FROM t.nombre) THEN
  RAISE EXCEPTION 'Se altero inesperadamente el catalogo global de tipos de gasto';
 END IF;
 RAISE NOTICE 'Validaciones completadas. Ninguna operacion, deuda, existencia o movimiento historico fue trasladado.';
END;
$postflight$;

-- Resultados de esta ejecucion. Un COMMIT exitoso confirma TODOS los resultados.
SELECT entidad,
 count(*) AS correspondencias_verificadas,
 count(*) FILTER (WHERE nuevo) AS copiados_en_esta_ejecucion,
 count(*) FILTER (WHERE NOT nuevo) AS ya_copiados_sin_duplicar,
 count(*) FILTER (WHERE resultado='DESACTIVADO_CON_REFERENCIAS') AS originales_desactivados,
 count(*) FILTER (WHERE resultado='ORIGEN_ELIMINADO_SIN_REFERENCIAS') AS originales_eliminados,
 count(*) FILTER (WHERE resultado IN ('DESACTIVADO_CON_REFERENCIAS','CONSERVADO_INACTIVO_CON_REFERENCIAS')) AS originales_conservados_por_referencias,
 count(*) FILTER (WHERE entidad='socio' AND EXISTS(
  SELECT 1 FROM pg_temp._r2_dependencias d WHERE d.socio_id=_r2_map.origen_id
   AND d.referencia NOT LIKE 'reciclaje2.precios_socios%')) AS socios_con_referencias_adicionales_a_precios
FROM pg_temp._r2_map GROUP BY entidad ORDER BY entidad;
SELECT count(*) AS socios_trasladados_verificados FROM pg_temp._r2_map WHERE entidad='socio';
SELECT count(*) AS referencias_usd_verificadas,
 count(*) FILTER (WHERE m.nuevo) AS referencias_usd_copiadas_en_esta_ejecucion
FROM pg_temp._r2_map m JOIN reciclaje2.materiales_precios_usd u ON u.material_id=m.destino_id WHERE m.entidad='material';
-- Exportar/guardar esta correspondencia junto al resultado de la ejecucion.
-- Tambien queda persistida en los marcadores de los registros destino.
SELECT entidad,origen_id AS uuid_principal,destino_id AS uuid_sucursal,original->>'codigo' AS codigo,resultado
FROM pg_temp._r2_map ORDER BY entidad,codigo,origen_id;
SELECT * FROM pg_temp._r2_dependencias ORDER BY socio_id,referencia,clase;
SELECT id,nombre,clasificacion FROM pg_temp._r2_categorias ORDER BY clasificacion,nombre,id;
SELECT clasificacion,count(*) AS categorias_globales_conservadas FROM pg_temp._r2_categorias GROUP BY clasificacion ORDER BY clasificacion;
COMMIT;
