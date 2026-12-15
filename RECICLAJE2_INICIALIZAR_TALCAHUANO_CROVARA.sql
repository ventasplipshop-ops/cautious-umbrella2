-- PostgreSQL 14. Ejecutar con psql -X -v ON_ERROR_STOP=1.
-- Inicializacion unica. Si Talcahuano ya contiene datos, aborta sin cambios.
BEGIN;
SET LOCAL lock_timeout = '10s';
SET LOCAL search_path = pg_catalog, reciclaje2;
DO $$
DECLARE
 origen constant uuid := '11111111-1111-1111-1111-111111111111';
 tal constant uuid := '33333333-3333-4333-8333-333333333333';
 cro constant uuid := '22222222-2222-4222-8222-222222222222';
 r record; hay boolean; n bigint;
BEGIN
 -- Bloquear escrituras concurrentes durante la inicializacion.
 FOR r IN SELECT c.relname FROM pg_class c JOIN pg_namespace ns ON ns.oid=c.relnamespace
 WHERE ns.nspname='reciclaje2' AND c.relkind IN ('r','p') AND EXISTS
 (SELECT 1 FROM pg_attribute a WHERE a.attrelid=c.oid AND a.attname='company_id' AND a.attnum>0 AND NOT a.attisdropped)
 ORDER BY c.relname LOOP
 EXECUTE format('LOCK TABLE reciclaje2.%I IN SHARE ROW EXCLUSIVE MODE',r.relname);
 EXECUTE format('SELECT EXISTS(SELECT 1 FROM reciclaje2.%I WHERE company_id=$1)',r.relname) INTO hay USING tal;
 IF hay THEN RAISE EXCEPTION 'Talcahuano ya contiene datos en %; no se sobrescribe',r.relname; END IF;
 END LOOP;
 LOCK TABLE reciclaje2.materiales_precios_usd IN SHARE ROW EXCLUSIVE MODE;
 IF NOT EXISTS(SELECT 1 FROM reciclaje2.materiales WHERE company_id=origen) OR NOT EXISTS(SELECT 1 FROM reciclaje2.materiales WHERE company_id=cro) THEN
 RAISE EXCEPTION 'Faltan catalogos de origen o Crovara'; END IF;
 IF EXISTS(SELECT 1 FROM reciclaje2.depositos WHERE company_id=cro) THEN
 RAISE EXCEPTION 'Crovara ya tiene depositos; revisar antes de continuar'; END IF;
 CREATE TEMP TABLE mapa_catalogos(entidad text, origen_id uuid, destino_id uuid UNIQUE, PRIMARY KEY(entidad,origen_id)) ON COMMIT DROP;
 INSERT INTO mapa_catalogos SELECT 'material',id,gen_random_uuid() FROM reciclaje2.materiales WHERE company_id=origen;
 INSERT INTO mapa_catalogos SELECT 'socio',id,gen_random_uuid() FROM reciclaje2.socios WHERE company_id=origen;
 INSERT INTO mapa_catalogos SELECT 'transportista',id,gen_random_uuid() FROM reciclaje2.transportistas WHERE company_id=origen;
 INSERT INTO mapa_catalogos SELECT 'precio',id,gen_random_uuid() FROM reciclaje2.precios_socios WHERE company_id=origen;
 INSERT INTO reciclaje2.depositos(company_id,codigo,nombre,activo) VALUES(tal,'PRINCIPAL','Talcahuano',true),(cro,'PRINCIPAL','Crovara',true);
 INSERT INTO reciclaje2.materiales
 SELECT (jsonb_populate_record(NULL::reciclaje2.materiales,to_jsonb(s)||jsonb_build_object('id',m.destino_id,'company_id',tal,'metadata',s.metadata||jsonb_build_object('_migracion_catalogos_talcahuano_v1',jsonb_build_object('version',1,'empresa_origen',origen,'empresa_destino',tal,'origen_id',s.id,'destino_id',m.destino_id))))).* 
 FROM reciclaje2.materiales s JOIN mapa_catalogos m ON m.entidad='material' AND m.origen_id=s.id WHERE s.company_id=origen;
 INSERT INTO reciclaje2.socios
 SELECT (jsonb_populate_record(NULL::reciclaje2.socios,to_jsonb(s)||jsonb_build_object('id',m.destino_id,'company_id',tal))).*
 FROM reciclaje2.socios s JOIN mapa_catalogos m ON m.entidad='socio' AND m.origen_id=s.id WHERE s.company_id=origen;
 INSERT INTO reciclaje2.transportistas
 SELECT (jsonb_populate_record(NULL::reciclaje2.transportistas,to_jsonb(s)||jsonb_build_object('id',m.destino_id,'company_id',tal))).*
 FROM reciclaje2.transportistas s JOIN mapa_catalogos m ON m.entidad='transportista' AND m.origen_id=s.id WHERE s.company_id=origen;
 IF EXISTS(SELECT 1 FROM reciclaje2.precios_socios p WHERE p.company_id=origen AND (NOT EXISTS(SELECT 1 FROM mapa_catalogos m WHERE m.entidad='socio' AND m.origen_id=p.socio_id) OR NOT EXISTS(SELECT 1 FROM mapa_catalogos m WHERE m.entidad='material' AND m.origen_id=p.material_id))) THEN
 RAISE EXCEPTION 'Precio preferencial sin correspondencia local'; END IF;
 INSERT INTO reciclaje2.precios_socios
 SELECT (jsonb_populate_record(NULL::reciclaje2.precios_socios,to_jsonb(p)||jsonb_build_object('id',mp.destino_id,'company_id',tal,'socio_id',ms.destino_id,'material_id',mm.destino_id))).*
 FROM reciclaje2.precios_socios p JOIN mapa_catalogos mp ON mp.entidad='precio' AND mp.origen_id=p.id JOIN mapa_catalogos ms ON ms.entidad='socio' AND ms.origen_id=p.socio_id JOIN mapa_catalogos mm ON mm.entidad='material' AND mm.origen_id=p.material_id WHERE p.company_id=origen;
 INSERT INTO reciclaje2.materiales_precios_usd
 SELECT (jsonb_populate_record(NULL::reciclaje2.materiales_precios_usd,to_jsonb(u)||jsonb_build_object('material_id',m.destino_id))).*
 FROM reciclaje2.materiales_precios_usd u JOIN mapa_catalogos m ON m.entidad='material' AND m.origen_id=u.material_id;
 FOR r IN SELECT * FROM (VALUES ('materiales'),('socios'),('transportistas'),('precios_socios')) v(tabla) LOOP
 EXECUTE format('SELECT (SELECT count(*) FROM reciclaje2.%I WHERE company_id=$1)=(SELECT count(*) FROM reciclaje2.%I WHERE company_id=$2)',r.tabla,r.tabla) INTO hay USING origen,tal;
 IF NOT hay THEN RAISE EXCEPTION 'Conteo diferente en %',r.tabla; END IF;
 END LOOP;
 SELECT count(*) INTO n FROM reciclaje2.materiales_precios_usd u JOIN mapa_catalogos m ON m.entidad='material' AND m.origen_id=u.material_id;
 IF n <> (SELECT count(*) FROM reciclaje2.materiales_precios_usd u JOIN reciclaje2.materiales m ON m.id=u.material_id WHERE m.company_id=tal) THEN RAISE EXCEPTION 'Conteo USD diferente'; END IF;
END $$;
SELECT company_id,id,codigo,nombre,activo FROM reciclaje2.depositos WHERE company_id IN ('33333333-3333-4333-8333-333333333333','22222222-2222-4222-8222-222222222222');
SELECT entidad,count(*) copiados FROM mapa_catalogos GROUP BY entidad ORDER BY entidad;
SELECT entidad,origen_id,destino_id FROM mapa_catalogos ORDER BY entidad,origen_id;
COMMIT;
