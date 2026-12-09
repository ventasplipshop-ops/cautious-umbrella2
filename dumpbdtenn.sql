--
-- PostgreSQL database dump
--

\restrict wjux4o4QpJQEK2meZPJAZ4irG4UtOjbqImNiuopGj2Mg9LuHHyll9lZ8lyWlUdJ

-- Dumped from database version 14.24 (Ubuntu 14.24-0ubuntu0.22.04.1)
-- Dumped by pg_dump version 14.24 (Ubuntu 14.24-0ubuntu0.22.04.1)

SET statement_timeout = 0;
SET lock_timeout = 0;
SET idle_in_transaction_session_timeout = 0;
SET client_encoding = 'UTF8';
SET standard_conforming_strings = on;
SELECT pg_catalog.set_config('search_path', '', false);
SET check_function_bodies = false;
SET xmloption = content;
SET client_min_messages = warning;
SET row_security = off;

--
-- Name: tenant; Type: SCHEMA; Schema: -; Owner: postgres
--

CREATE SCHEMA tenant;


ALTER SCHEMA tenant OWNER TO postgres;

--
-- Name: adjust_stock(uuid, uuid, integer, text); Type: FUNCTION; Schema: tenant; Owner: postgres
--

CREATE FUNCTION tenant.adjust_stock(p_company_id uuid, p_product_id uuid, p_quantity integer, p_reason text) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    AS $$
DECLARE
  v_user uuid;
BEGIN
  v_user := current_setting('app.user_id', true)::uuid;

  INSERT INTO tenant.stock_movements (
    company_id,
    product_id,
    movement_type,
    quantity,
    reason,
    created_by
  )
  VALUES (
    p_company_id,
    p_product_id,
    'adjustment',
    p_quantity,
    p_reason,
    v_user
  );

  UPDATE tenant.products
  SET stock = stock + p_quantity
  WHERE id = p_product_id
    AND company_id = p_company_id;
END;
$$;


ALTER FUNCTION tenant.adjust_stock(p_company_id uuid, p_product_id uuid, p_quantity integer, p_reason text) OWNER TO postgres;

--
-- Name: bootstrap_company(text, text, text, text, text, text); Type: FUNCTION; Schema: tenant; Owner: postgres
--

CREATE FUNCTION tenant.bootstrap_company(p_bootstrap_key text, p_company_name text, p_company_slug text, p_admin_email text, p_admin_password text, p_admin_nombre text) RETURNS TABLE(company_id uuid, user_id uuid)
    LANGUAGE plpgsql SECURITY DEFINER
    AS $$
declare
  v_company_id uuid;
  v_user_id uuid;
  v_expected_key text;
begin

  -- 🔐 leer clave esperada desde config
  v_expected_key := current_setting('app.bootstrap_key', true);

  if v_expected_key is null or v_expected_key <> p_bootstrap_key then
    raise exception 'invalid bootstrap key';
  end if;

  insert into tenant.companies (name, slug)
  values (p_company_name, p_company_slug)
  returning id into v_company_id;

  insert into tenant.users (
    company_id,
    email,
    password,
    nombre,
    tipo_usuario
  )
  values (
    v_company_id,
    p_admin_email,
    p_admin_password,
    p_admin_nombre,
    'admin'
  )
  returning id into v_user_id;

  -- 🚀 SEED CRM DEFAULT
  perform tenant.crm_seed_default(v_company_id);

  return query
  select v_company_id, v_user_id;

end;
$$;


ALTER FUNCTION tenant.bootstrap_company(p_bootstrap_key text, p_company_name text, p_company_slug text, p_admin_email text, p_admin_password text, p_admin_nombre text) OWNER TO postgres;

--
-- Name: bootstrap_demo_company(); Type: FUNCTION; Schema: tenant; Owner: postgres
--

CREATE FUNCTION tenant.bootstrap_demo_company() RETURNS TABLE(company_id uuid, user_id uuid)
    LANGUAGE plpgsql SECURITY DEFINER
    AS $$
declare
  v_company_id uuid;
  v_user_id uuid;
  v_slug text := 'demo_' || substr(gen_random_uuid()::text,1,8);
  v_now timestamptz := now();
  v_active_demos int;
begin

  perform set_config('search_path', 'tenant, public', true);

  -- 🔥 1️⃣ Contar demos activas
  select count(*)::int
  into v_active_demos
  from tenant.companies
  where is_demo = true
    and demo_expires_at > now();

  if v_active_demos >= 10 then
    raise exception 'demo_capacity_reached'
      using errcode = 'P0001';
  end if;

  -- 2️⃣ Crear empresa demo
  insert into tenant.companies(
    name,
    slug,
    is_demo,
    demo_expires_at
  )
  values (
    'Demo Company',
    v_slug,
    true,
    v_now + interval '30 minutes'
  )
  returning id into v_company_id;

  -- 3️⃣ Crear usuario admin demo
  insert into tenant.users(
    company_id,
    email,
    password,
    nombre,
    tipo_usuario
  )
  values (
    v_company_id,
    v_slug || '@demo.local',
    crypt(gen_random_uuid()::text, gen_salt('bf')),
    'Demo',
    'admin'
  )
  returning id into v_user_id;

  -- 🚀 SEED CRM DEFAULT
  perform tenant.crm_seed_default(v_company_id);

  return query
  select v_company_id, v_user_id;

end;
$$;


ALTER FUNCTION tenant.bootstrap_demo_company() OWNER TO postgres;

--
-- Name: calculate_combo_stock(uuid); Type: FUNCTION; Schema: tenant; Owner: postgres
--

CREATE FUNCTION tenant.calculate_combo_stock(p_product_id uuid) RETURNS integer
    LANGUAGE plpgsql
    AS $$
declare
  v_component jsonb;
  v_min_stock integer := null;
  v_component_stock integer;
  v_qty integer;
begin

  for v_component in
    select *
    from jsonb_array_elements(
      (
        select coalesce(metadata->'components','[]'::jsonb)
        from tenant.product_metadata
        where product_id = p_product_id
      )
    )
  loop

    v_qty := (v_component->>'quantity')::int;

    select stock
    into v_component_stock
    from tenant.products
    where id = (v_component->>'product_id')::uuid;

    v_component_stock := floor(v_component_stock / v_qty);

    if v_min_stock is null or v_component_stock < v_min_stock then
      v_min_stock := v_component_stock;
    end if;

  end loop;

  return coalesce(v_min_stock, 0);
end;
$$;


ALTER FUNCTION tenant.calculate_combo_stock(p_product_id uuid) OWNER TO postgres;

--
-- Name: cancel_order(uuid, uuid); Type: FUNCTION; Schema: tenant; Owner: postgres
--

CREATE FUNCTION tenant.cancel_order(p_company_id uuid, p_order_id uuid) RETURNS boolean
    LANGUAGE plpgsql SECURITY DEFINER
    AS $$
declare
    v_order tenant.orders;
    v_item record;
begin

    -- =========================================
    -- VALIDAR
    -- =========================================

    select *
    into v_order
    from tenant.orders
    where id = p_order_id
      and company_id = p_company_id
      and status = 'reserved'
    for update;

    if not found then
        raise exception 'order_not_found';
    end if;

    -- =========================================
    -- LIBERAR STOCK
    -- =========================================

    for v_item in
        select *
        from tenant.order_items
        where order_id = p_order_id
    loop

        update tenant.products
        set reserved_stock =
            greatest(
                0,
                reserved_stock - v_item.quantity
            )
        where id = v_item.product_id
          and company_id = p_company_id;

    end loop;

    -- =========================================
    -- CANCELAR
    -- =========================================

    update tenant.orders
    set
        status = 'cancelled',
        cancelled_at = now()
    where id = p_order_id;

    return true;

end;
$$;


ALTER FUNCTION tenant.cancel_order(p_company_id uuid, p_order_id uuid) OWNER TO postgres;

--
-- Name: cancel_sale(uuid, uuid); Type: FUNCTION; Schema: tenant; Owner: postgres
--

CREATE FUNCTION tenant.cancel_sale(p_company_id uuid, p_sale_id uuid) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    AS $$
DECLARE
  v_role text;
  v_item record;
BEGIN

  v_role := current_setting('app.current_role', true);

  IF v_role NOT IN ('admin', 'supervisor') THEN
    RAISE EXCEPTION 'forbidden';
  END IF;

  -- 🔁 devolver stock
  FOR v_item IN
    SELECT product_id, quantity
    FROM tenant.sale_items
    WHERE sale_id = p_sale_id
  LOOP

    UPDATE tenant.products
    SET stock = stock + v_item.quantity
    WHERE id = v_item.product_id
      AND company_id = p_company_id;

    INSERT INTO tenant.stock_movements (
      company_id,
      product_id,
      movement_type,
      quantity,
      reference_id
    )
    VALUES (
      p_company_id,
      v_item.product_id,
      'cancel',
      v_item.quantity,
      p_sale_id
    );

  END LOOP;

  -- 🔥 marcar cancelada
  UPDATE tenant.sales
  SET status = 'cancelled'
  WHERE id = p_sale_id
    AND company_id = p_company_id;

END;
$$;


ALTER FUNCTION tenant.cancel_sale(p_company_id uuid, p_sale_id uuid) OWNER TO postgres;

--
-- Name: cash_closing_report(uuid, date); Type: FUNCTION; Schema: tenant; Owner: postgres
--

CREATE FUNCTION tenant.cash_closing_report(p_company_id uuid, p_date date DEFAULT CURRENT_DATE) RETURNS jsonb
    LANGUAGE plpgsql SECURITY DEFINER
    AS $$
DECLARE
    v_role text;
BEGIN
    -- Configurar contexto
    PERFORM set_config('search_path', 'tenant, public', true);
    PERFORM set_config('row_security', 'off', true);

    v_role := current_setting('app.current_role', true);

    -- Solo administradores y supervisores
    IF v_role NOT IN ('admin', 'supervisor') THEN
        RAISE EXCEPTION 'forbidden';
    END IF;

    RETURN (
        SELECT COALESCE(jsonb_agg(row_to_json(t)), '[]'::jsonb)
        FROM (
            SELECT
                u.id AS user_id,
                u.nombre AS operador,
                u.codigo_empleado,
                MIN(s.created_at) AS hora_ingreso,
                MAX(s.created_at) AS hora_ultima_venta,
                COUNT(s.id) AS total_ventas,
                COALESCE(SUM(s.total) FILTER (
                    WHERE s.payment_method = 'cash'
                ), 0) AS efectivo,
                COALESCE(SUM(s.total) FILTER (
                    WHERE s.payment_method = 'card'
                ), 0) AS tarjeta,
                COALESCE(SUM(s.total) FILTER (
                    WHERE s.payment_method = 'transfer'
                ), 0) AS transferencia,
                COALESCE(SUM(s.total), 0) AS total_facturado
            FROM tenant.users u
            LEFT JOIN tenant.sales s
                ON s.created_by = u.id
                AND s.company_id = p_company_id
                AND s.created_at::date = p_date
                AND COALESCE(s.status, 'pending') IN ('pending', 'confirmed')
            WHERE u.company_id = p_company_id
              AND u.tipo_usuario IN ('operador', 'supervisor', 'admin')
            GROUP BY u.id, u.nombre, u.codigo_empleado
        ) t
    );
END;
$$;


ALTER FUNCTION tenant.cash_closing_report(p_company_id uuid, p_date date) OWNER TO postgres;

--
-- Name: cleanup_expired_demos(); Type: FUNCTION; Schema: tenant; Owner: postgres
--

CREATE FUNCTION tenant.cleanup_expired_demos() RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    AS $$
DECLARE
  v_company_id uuid;
BEGIN
  FOR v_company_id IN
    SELECT id
    FROM tenant.companies
    WHERE is_demo = true
      AND demo_expires_at < now()
  LOOP
    -- Eliminar movimientos de stock
    DELETE FROM tenant.stock_movements
    WHERE company_id = v_company_id;

    -- Eliminar items de venta
    DELETE FROM tenant.sale_items
    WHERE sale_id IN (
      SELECT id FROM tenant.sales
      WHERE company_id = v_company_id
    );

    -- Eliminar ventas
    DELETE FROM tenant.sales
    WHERE company_id = v_company_id;

    -- Eliminar productos
    DELETE FROM tenant.products
    WHERE company_id = v_company_id;

    -- Eliminar usuarios
    DELETE FROM tenant.users
    WHERE company_id = v_company_id;

    -- Eliminar datos del CRM
    DELETE FROM tenant.crm_activities WHERE company_id = v_company_id;
    DELETE FROM tenant.crm_contacts WHERE company_id = v_company_id;
    DELETE FROM tenant.crm_leads WHERE company_id = v_company_id;
    DELETE FROM tenant.crm_stages WHERE company_id = v_company_id;
    DELETE FROM tenant.crm_pipelines WHERE company_id = v_company_id;

    -- Eliminar perfil
    DELETE FROM tenant.company_profile
    WHERE company_id = v_company_id;

    -- Finalmente eliminar la empresa
    DELETE FROM tenant.companies
    WHERE id = v_company_id;
  END LOOP;
END;
$$;


ALTER FUNCTION tenant.cleanup_expired_demos() OWNER TO postgres;

--
-- Name: confirm_order(uuid, uuid, text); Type: FUNCTION; Schema: tenant; Owner: postgres
--

CREATE FUNCTION tenant.confirm_order(p_company_id uuid, p_order_id uuid, p_payment_method text DEFAULT 'transfer'::text) RETURNS uuid
    LANGUAGE plpgsql SECURITY DEFINER
    AS $$
declare
    v_order tenant.orders;
    v_items jsonb;
    v_sale_id uuid;
    v_item record;
begin

    -- =========================================
    -- VALIDAR ORDER
    -- =========================================

    select *
    into v_order
    from tenant.orders
    where id = p_order_id
      and company_id = p_company_id
      and status = 'reserved'
      and expires_at > now()
    for update;

    if not found then
        raise exception 'order_not_available';
    end if;

    -- =========================================
    -- ARMAR ITEMS JSON
    -- =========================================

    select jsonb_agg(
        jsonb_build_object(
            'product_id', oi.product_id,
            'quantity', oi.quantity,
            'price', oi.unit_price
        )
    )
    into v_items
    from tenant.order_items oi
    where oi.order_id = p_order_id;

    if v_items is null then
        raise exception 'empty_order';
    end if;

    -- =========================================
    -- CREAR SALE
    -- =========================================

    v_sale_id := tenant.create_sale(
        p_company_id,
        v_items,
        p_payment_method
    );

    -- =========================================
    -- LIBERAR RESERVED STOCK
    -- =========================================

    for v_item in
        select *
        from tenant.order_items
        where order_id = p_order_id
    loop

        update tenant.products
        set reserved_stock =
            greatest(
                0,
                reserved_stock - v_item.quantity
            )
        where id = v_item.product_id
          and company_id = p_company_id;

    end loop;

    -- =========================================
    -- CERRAR ORDER
    -- =========================================

    update tenant.orders
    set
        status = 'paid',
        confirmed_at = now()
    where id = p_order_id;

    return v_sale_id;

end;
$$;


ALTER FUNCTION tenant.confirm_order(p_company_id uuid, p_order_id uuid, p_payment_method text) OWNER TO postgres;

--
-- Name: confirm_sale(uuid, uuid); Type: FUNCTION; Schema: tenant; Owner: postgres
--

CREATE FUNCTION tenant.confirm_sale(p_company_id uuid, p_sale_id uuid) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    AS $$
DECLARE
  v_role text;
BEGIN

  v_role := current_setting('app.current_role', true);

  -- solo admin o caja
  IF v_role NOT IN ('admin','supervisor') THEN
    RAISE EXCEPTION 'forbidden';
  END IF;

  UPDATE tenant.sales
  SET status = 'confirmed'
  WHERE id = p_sale_id
    AND company_id = p_company_id;

END;
$$;


ALTER FUNCTION tenant.confirm_sale(p_company_id uuid, p_sale_id uuid) OWNER TO postgres;

SET default_tablespace = '';

SET default_table_access_method = heap;

--
-- Name: company_profile; Type: TABLE; Schema: tenant; Owner: postgres
--

CREATE TABLE tenant.company_profile (
    company_id uuid NOT NULL,
    profile_data jsonb DEFAULT '{}'::jsonb NOT NULL,
    profile_stage integer DEFAULT 0 NOT NULL,
    profile_completed boolean DEFAULT false NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL
);


ALTER TABLE tenant.company_profile OWNER TO postgres;

--
-- Name: create_company_profile(uuid, jsonb); Type: FUNCTION; Schema: tenant; Owner: postgres
--

CREATE FUNCTION tenant.create_company_profile(p_company_id uuid, p_profile_data jsonb) RETURNS tenant.company_profile
    LANGUAGE plpgsql SECURITY DEFINER
    AS $$
declare
  v_profile tenant.company_profile;
begin
  insert into tenant.company_profile (
    company_id,
    profile_data,
    profile_stage,
    profile_completed
  )
  values (
    p_company_id,
    coalesce(p_profile_data, '{}'::jsonb),
    1,
    false
  )
  returning * into v_profile;

  return v_profile;
exception
  when unique_violation then
    raise exception 'company profile already exists'
      using errcode = '23505';
end;
$$;


ALTER FUNCTION tenant.create_company_profile(p_company_id uuid, p_profile_data jsonb) OWNER TO postgres;

--
-- Name: orders; Type: TABLE; Schema: tenant; Owner: postgres
--

CREATE TABLE tenant.orders (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    company_id uuid NOT NULL,
    lead_id uuid NOT NULL,
    status text DEFAULT 'reserved'::text NOT NULL,
    total numeric(12,2) DEFAULT 0 NOT NULL,
    expires_at timestamp with time zone DEFAULT (now() + '24:00:00'::interval) NOT NULL,
    created_by uuid,
    confirmed_by uuid,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    confirmed_at timestamp with time zone,
    cancelled_at timestamp with time zone,
    expired_at timestamp with time zone,
    notes text,
    CONSTRAINT orders_status_check CHECK ((status = ANY (ARRAY['reserved'::text, 'paid'::text, 'cancelled'::text, 'expired'::text])))
);


ALTER TABLE tenant.orders OWNER TO postgres;

--
-- Name: create_order_from_lead(uuid, uuid, uuid); Type: FUNCTION; Schema: tenant; Owner: postgres
--

CREATE FUNCTION tenant.create_order_from_lead(p_company_id uuid, p_lead_id uuid, p_created_by uuid) RETURNS tenant.orders
    LANGUAGE plpgsql SECURITY DEFINER
    AS $$
declare
    v_order tenant.orders;
begin

    -- =========================================
    -- VALIDAR LEAD
    -- =========================================
    if not exists (
        select 1
        from tenant.crm_leads l
        where l.id = p_lead_id
          and l.company_id = p_company_id
    ) then
        raise exception 'lead_not_found';
    end if;

    -- =========================================
    -- CANCELAR ÓRDENES RESERVADAS VENCIDAS
    -- =========================================
    update tenant.orders
    set
        status = 'expired',
        expired_at = now()
    where company_id = p_company_id
      and status = 'reserved'
      and expires_at < now();

    -- =========================================
    -- BUSCAR ÚLTIMA ORDEN DEL LEAD
    -- =========================================
    select *
    into v_order
    from tenant.orders
    where company_id = p_company_id
      and lead_id = p_lead_id
    order by created_at desc
    limit 1;

    -- =========================================
    -- VALIDAR ÚLTIMA ORDEN
    -- =========================================
    if found then

        if v_order.status = 'confirmed' then
            raise exception 'order_already_confirmed';
        end if;

        if v_order.status = 'paid' then
            raise exception 'order_already_paid';
        end if;

        if v_order.status = 'reserved'
           and v_order.expires_at > now()
        then
            return v_order;
        end if;

    end if;

    -- =========================================
    -- CREAR ORDER
    -- =========================================
    insert into tenant.orders (
        company_id,
        lead_id,
        status,
        expires_at,
        created_by
    )
    values (
        p_company_id,
        p_lead_id,
        'reserved',
        now() + interval '24 hours',
        p_created_by
    )
    returning *
    into v_order;

    return v_order;

end;
$$;


ALTER FUNCTION tenant.create_order_from_lead(p_company_id uuid, p_lead_id uuid, p_created_by uuid) OWNER TO postgres;

--
-- Name: products; Type: TABLE; Schema: tenant; Owner: postgres
--

CREATE TABLE tenant.products (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    company_id uuid NOT NULL,
    name text NOT NULL,
    price numeric(12,2) NOT NULL,
    stock integer DEFAULT 0 NOT NULL,
    image_url text,
    is_active boolean DEFAULT true NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    parent_product_id uuid,
    variant_code text,
    reserved_stock integer DEFAULT 0 NOT NULL,
    CONSTRAINT products_price_check CHECK ((price >= (0)::numeric)),
    CONSTRAINT products_reserved_stock_check CHECK ((reserved_stock >= 0)),
    CONSTRAINT products_stock_check CHECK ((stock >= 0))
);


ALTER TABLE tenant.products OWNER TO postgres;

--
-- Name: create_product(uuid, text, numeric, integer, jsonb); Type: FUNCTION; Schema: tenant; Owner: postgres
--

CREATE FUNCTION tenant.create_product(p_company_id uuid, p_name text, p_price numeric, p_stock integer DEFAULT 0, p_metadata jsonb DEFAULT '{}'::jsonb) RETURNS tenant.products
    LANGUAGE plpgsql SECURITY DEFINER
    AS $$
declare
  v_product tenant.products;
  v_metadata jsonb;
begin

  -- 🔥 asegurar metadata y type por defecto
  v_metadata := coalesce(p_metadata, '{}'::jsonb);

  if not (v_metadata ? 'type') then
    v_metadata := v_metadata || jsonb_build_object('type', 'simple');
  end if;

  insert into tenant.products (
    company_id, name, price, stock
  )
  values (
    p_company_id, p_name, p_price, coalesce(p_stock, 0)
  )
  returning * into v_product;

  insert into tenant.product_metadata (
    product_id,
    metadata
  )
  values (
    v_product.id,
    v_metadata
  );

  return v_product;
end;
$$;


ALTER FUNCTION tenant.create_product(p_company_id uuid, p_name text, p_price numeric, p_stock integer, p_metadata jsonb) OWNER TO postgres;

--
-- Name: create_reserved_order(uuid, uuid, uuid); Type: FUNCTION; Schema: tenant; Owner: postgres
--

CREATE FUNCTION tenant.create_reserved_order(p_company_id uuid, p_lead_id uuid, p_created_by uuid) RETURNS tenant.orders
    LANGUAGE plpgsql SECURITY DEFINER
    AS $$
declare
    v_order tenant.orders;
begin

    -- VALIDAR LEAD

    if not exists (
        select 1
        from tenant.crm_leads
        where id = p_lead_id
          and company_id = p_company_id
    ) then
        raise exception 'lead_not_found';
    end if;

    -- SI YA HAY UNA RESERVED ACTIVA
    -- DEVOLVERLA

    select *
    into v_order
    from tenant.orders
    where company_id = p_company_id
      and lead_id = p_lead_id
      and status = 'reserved'
      and expires_at > now()
    order by created_at desc
    limit 1;

    if found then
        return v_order;
    end if;

    -- CREAR RESERVED NUEVA

    insert into tenant.orders (
        company_id,
        lead_id,
        status,
        expires_at,
        created_by
    )
    values (
        p_company_id,
        p_lead_id,
        'reserved',
        now() + interval '24 hours',
        p_created_by
    )
    returning *
    into v_order;

    return v_order;

end;
$$;


ALTER FUNCTION tenant.create_reserved_order(p_company_id uuid, p_lead_id uuid, p_created_by uuid) OWNER TO postgres;

--
-- Name: create_sale(uuid, jsonb, text); Type: FUNCTION; Schema: tenant; Owner: postgres
--

CREATE FUNCTION tenant.create_sale(p_company_id uuid, p_items jsonb, p_payment_method text) RETURNS uuid
    LANGUAGE plpgsql SECURITY DEFINER
    AS $$
declare
  v_sale_id uuid;
  v_item jsonb;
  v_total numeric := 0;
  v_current_stock integer;
  v_user uuid;

  -- tipo producto principal
  v_type text;

  -- combo
  v_component jsonb;
  v_component_type text;

begin

  perform set_config('search_path', 'tenant, public', true);
  perform set_config('row_security', 'off', true);

  v_user := current_setting('app.user_id', true)::uuid;

  insert into tenant.sales (company_id, total, payment_method, created_by)
  values (p_company_id, 0, p_payment_method, v_user)
  returning id into v_sale_id;

  for v_item in select * from jsonb_array_elements(p_items)
  loop

    -- 🔥 tipo producto
    select coalesce(m.metadata->>'type', 'simple')
    into v_type
    from tenant.products p
    left join tenant.product_metadata m
      on m.product_id = p.id
    where p.id = (v_item->>'product_id')::uuid
      and p.company_id = p_company_id;

    if v_type is null then
      raise exception 'product not found';
    end if;

    -- 🔒 validar stock SOLO simple
    if v_type = 'simple' then

      select stock
      into v_current_stock
      from tenant.products
      where id = (v_item->>'product_id')::uuid
        and company_id = p_company_id
      for update;

      if v_current_stock < (v_item->>'quantity')::int then
        raise exception 'insufficient stock';
      end if;

    end if;

    -- ✔ guardar venta SIEMPRE
    insert into tenant.sale_items (
      sale_id,
      product_id,
      quantity,
      unit_price,
      subtotal
    )
    values (
      v_sale_id,
      (v_item->>'product_id')::uuid,
      (v_item->>'quantity')::int,
      (v_item->>'price')::numeric,
      (v_item->>'quantity')::int * (v_item->>'price')::numeric
    );

    -- 🔥 simple → descuenta normal
    if v_type = 'simple' then

      insert into tenant.stock_movements (
        company_id,
        product_id,
        movement_type,
        quantity,
        reference_id
      )
      values (
        p_company_id,
        (v_item->>'product_id')::uuid,
        'sale',
        -((v_item->>'quantity')::int),
        v_sale_id
      );

      update tenant.products
      set stock = stock - (v_item->>'quantity')::int
      where id = (v_item->>'product_id')::uuid
        and company_id = p_company_id;

    end if;

    -- 🔥 combo → recorrer componentes (SIN CAMBIOS)
    if v_type = 'combo' then

      for v_component in
        select *
        from jsonb_array_elements(
          (
            select coalesce(m.metadata->'components', '[]'::jsonb)
            from tenant.product_metadata m
            where m.product_id = (v_item->>'product_id')::uuid
          )
        )
      loop

        -- tipo del componente
        select coalesce(m2.metadata->>'type', 'simple')
        into v_component_type
        from tenant.products p2
        left join tenant.product_metadata m2
          on m2.product_id = p2.id
        where p2.id = (v_component->>'product_id')::uuid
          and p2.company_id = p_company_id;

        -- 🔥 SOLO simple descuenta
        if v_component_type = 'simple' then

          select stock
          into v_current_stock
          from tenant.products
          where id = (v_component->>'product_id')::uuid
            and company_id = p_company_id
          for update;

          if v_current_stock < ((v_component->>'quantity')::int * (v_item->>'quantity')::int) then
            raise exception 'insufficient stock (combo component)';
          end if;

          insert into tenant.stock_movements (
            company_id,
            product_id,
            movement_type,
            quantity,
            reference_id
          )
          values (
            p_company_id,
            (v_component->>'product_id')::uuid,
            'sale',
            -((v_component->>'quantity')::int * (v_item->>'quantity')::int),
            v_sale_id
          );

          update tenant.products
          set stock = stock - ((v_component->>'quantity')::int * (v_item->>'quantity')::int)
          where id = (v_component->>'product_id')::uuid
            and company_id = p_company_id;

        end if;

      end loop;

    end if;

    -- total
    v_total := v_total +
      ((v_item->>'quantity')::int * (v_item->>'price')::numeric);

  end loop;

  update tenant.sales
  set total = v_total
  where id = v_sale_id;

  return v_sale_id;
end;
$$;


ALTER FUNCTION tenant.create_sale(p_company_id uuid, p_items jsonb, p_payment_method text) OWNER TO postgres;

--
-- Name: users; Type: TABLE; Schema: tenant; Owner: postgres
--

CREATE TABLE tenant.users (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    company_id uuid NOT NULL,
    email text NOT NULL,
    password text NOT NULL,
    nombre text,
    apellido text,
    avatar text,
    codigo_empleado text,
    tipo_usuario text,
    active boolean DEFAULT true NOT NULL,
    created_at timestamp without time zone DEFAULT now()
);


ALTER TABLE tenant.users OWNER TO postgres;

--
-- Name: create_user(uuid, text, text, text); Type: FUNCTION; Schema: tenant; Owner: postgres
--

CREATE FUNCTION tenant.create_user(p_company_id uuid, p_nombre text, p_tipo_usuario text, p_password text) RETURNS tenant.users
    LANGUAGE plpgsql SECURITY DEFINER
    AS $$
declare
  v_role text;
  v_user tenant.users;
  v_email text;
  v_codigo text;
begin

  v_role := current_setting('app.current_role', true);

  if v_role <> 'admin' then
    raise exception 'forbidden';
  end if;

  if p_tipo_usuario not in ('operador','supervisor') then
    raise exception 'invalid role';
  end if;

  -- 🔥 email interno
  v_email := lower(replace(p_nombre, ' ', '')) 
             || '_' 
             || substr(gen_random_uuid()::text,1,6) 
             || '@local';

  -- 🔥 codigo empleado (6 chars alfanuméricos)
  v_codigo := upper(substr(md5(random()::text), 1, 6));

  insert into tenant.users (
    company_id,
    nombre,
    tipo_usuario,
    password,
    email,
    codigo_empleado
  )
  values (
    p_company_id,
    p_nombre,
    p_tipo_usuario,
    p_password,
    v_email,
    v_codigo
  )
  returning * into v_user;

  return v_user;

end;
$$;


ALTER FUNCTION tenant.create_user(p_company_id uuid, p_nombre text, p_tipo_usuario text, p_password text) OWNER TO postgres;

--
-- Name: create_user_simple(uuid, text); Type: FUNCTION; Schema: tenant; Owner: postgres
--

CREATE FUNCTION tenant.create_user_simple(p_company_id uuid, p_nombre text) RETURNS tenant.users
    LANGUAGE plpgsql SECURITY DEFINER
    AS $$
DECLARE
  v_role text;
  v_user tenant.users;
BEGIN

  -- validar admin
  v_role := current_setting('app.current_role', true);

  IF v_role <> 'admin' THEN
    RAISE EXCEPTION 'forbidden';
  END IF;

  INSERT INTO tenant.users (
    company_id,
    nombre,
    tipo_usuario
  )
  VALUES (
    p_company_id,
    p_nombre,
    'vendedor'
  )
  RETURNING * INTO v_user;

  RETURN v_user;

END;
$$;


ALTER FUNCTION tenant.create_user_simple(p_company_id uuid, p_nombre text) OWNER TO postgres;

--
-- Name: crm_activities; Type: TABLE; Schema: tenant; Owner: postgres
--

CREATE TABLE tenant.crm_activities (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    company_id uuid NOT NULL,
    lead_id uuid NOT NULL,
    user_id uuid NOT NULL,
    note text NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    type text DEFAULT 'note'::text
);


ALTER TABLE tenant.crm_activities OWNER TO postgres;

--
-- Name: crm_add_activity(uuid, uuid, text); Type: FUNCTION; Schema: tenant; Owner: postgres
--

CREATE FUNCTION tenant.crm_add_activity(p_company_id uuid, p_lead_id uuid, p_note text) RETURNS tenant.crm_activities
    LANGUAGE plpgsql SECURITY DEFINER
    AS $$
declare
  v_user uuid;
  v_row tenant.crm_activities;
begin

  perform set_config('search_path','tenant, public',true);
  perform set_config('row_security','off',true);

  v_user := current_setting('app.user_id', true)::uuid;

  insert into tenant.crm_activities(
    company_id,
    lead_id,
    user_id,
    note
  )
  values (
    p_company_id,
    p_lead_id,
    v_user,
    p_note
  )
  returning * into v_row;

  return v_row;
end;
$$;


ALTER FUNCTION tenant.crm_add_activity(p_company_id uuid, p_lead_id uuid, p_note text) OWNER TO postgres;

--
-- Name: crm_contacts; Type: TABLE; Schema: tenant; Owner: postgres
--

CREATE TABLE tenant.crm_contacts (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    company_id uuid NOT NULL,
    lead_id uuid NOT NULL,
    type text NOT NULL,
    value text NOT NULL,
    label text,
    is_primary boolean DEFAULT false,
    created_at timestamp with time zone DEFAULT now()
);


ALTER TABLE tenant.crm_contacts OWNER TO postgres;

--
-- Name: crm_add_contact(uuid, uuid, text, text, text, boolean); Type: FUNCTION; Schema: tenant; Owner: postgres
--

CREATE FUNCTION tenant.crm_add_contact(p_company_id uuid, p_lead_id uuid, p_type text, p_value text, p_label text DEFAULT NULL::text, p_is_primary boolean DEFAULT false) RETURNS tenant.crm_contacts
    LANGUAGE plpgsql
    AS $$
DECLARE
  v_row tenant.crm_contacts;
BEGIN

  INSERT INTO tenant.crm_contacts (
    company_id,
    lead_id,
    type,
    value,
    label,
    is_primary
  )
  VALUES (
    p_company_id,
    p_lead_id,
    p_type,
    p_value,
    p_label,
    p_is_primary
  )
  RETURNING * INTO v_row;

  RETURN v_row;

END;
$$;


ALTER FUNCTION tenant.crm_add_contact(p_company_id uuid, p_lead_id uuid, p_type text, p_value text, p_label text, p_is_primary boolean) OWNER TO postgres;

--
-- Name: crm_leads; Type: TABLE; Schema: tenant; Owner: postgres
--

CREATE TABLE tenant.crm_leads (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    company_id uuid NOT NULL,
    pipeline_id uuid NOT NULL,
    stage_id uuid NOT NULL,
    assigned_to uuid,
    title text NOT NULL,
    contact_name text,
    value numeric(14,2),
    status text DEFAULT 'open'::text NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    created_by uuid,
    address text,
    dni text,
    email text
);


ALTER TABLE tenant.crm_leads OWNER TO postgres;

--
-- Name: crm_create_lead(uuid, uuid, uuid, text, uuid); Type: FUNCTION; Schema: tenant; Owner: postgres
--

CREATE FUNCTION tenant.crm_create_lead(p_company_id uuid, p_pipeline_id uuid, p_stage_id uuid, p_title text, p_assigned_to uuid DEFAULT NULL::uuid) RETURNS tenant.crm_leads
    LANGUAGE plpgsql SECURITY DEFINER
    AS $$
declare
  v_role text;
  v_user uuid;
  v_row tenant.crm_leads;
begin

  perform set_config('search_path','tenant, public',true);
  perform set_config('row_security','off',true);

  v_role := current_setting('app.current_role', true);
  v_user := current_setting('app.user_id', true)::uuid;

  if v_role not in ('admin','vendedor') then
    raise exception 'forbidden';
  end if;

  insert into tenant.crm_leads(
    company_id,
    pipeline_id,
    stage_id,
    assigned_to,
    title
  )
  values (
    p_company_id,
    p_pipeline_id,
    p_stage_id,
    coalesce(p_assigned_to,v_user),
    p_title
  )
  returning * into v_row;

  return v_row;
end;
$$;


ALTER FUNCTION tenant.crm_create_lead(p_company_id uuid, p_pipeline_id uuid, p_stage_id uuid, p_title text, p_assigned_to uuid) OWNER TO postgres;

--
-- Name: crm_pipelines; Type: TABLE; Schema: tenant; Owner: postgres
--

CREATE TABLE tenant.crm_pipelines (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    company_id uuid NOT NULL,
    name text NOT NULL,
    is_default boolean DEFAULT false NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL
);


ALTER TABLE tenant.crm_pipelines OWNER TO postgres;

--
-- Name: crm_create_pipeline(uuid, text); Type: FUNCTION; Schema: tenant; Owner: postgres
--

CREATE FUNCTION tenant.crm_create_pipeline(p_company_id uuid, p_name text) RETURNS tenant.crm_pipelines
    LANGUAGE plpgsql SECURITY DEFINER
    AS $$
declare
  v_role text;
  v_row tenant.crm_pipelines;
begin

  perform set_config('search_path','tenant, public',true);
  perform set_config('row_security','off',true);

  v_role := current_setting('app.current_role', true);

  if v_role <> 'admin' then
    raise exception 'forbidden';
  end if;

  insert into tenant.crm_pipelines(company_id,name)
  values (p_company_id,p_name)
  returning * into v_row;

  return v_row;
end;
$$;


ALTER FUNCTION tenant.crm_create_pipeline(p_company_id uuid, p_name text) OWNER TO postgres;

--
-- Name: crm_stages; Type: TABLE; Schema: tenant; Owner: postgres
--

CREATE TABLE tenant.crm_stages (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    company_id uuid NOT NULL,
    pipeline_id uuid NOT NULL,
    name text NOT NULL,
    "position" integer NOT NULL,
    is_closed boolean DEFAULT false NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL
);


ALTER TABLE tenant.crm_stages OWNER TO postgres;

--
-- Name: crm_create_stage(uuid, uuid, text, integer); Type: FUNCTION; Schema: tenant; Owner: postgres
--

CREATE FUNCTION tenant.crm_create_stage(p_company_id uuid, p_pipeline_id uuid, p_name text, p_position integer) RETURNS tenant.crm_stages
    LANGUAGE plpgsql SECURITY DEFINER
    AS $$
declare
  v_role text;
  v_row tenant.crm_stages;
begin

  perform set_config('search_path','tenant, public',true);
  perform set_config('row_security','off',true);

  v_role := current_setting('app.current_role', true);

  if v_role <> 'admin' then
    raise exception 'forbidden';
  end if;

  insert into tenant.crm_stages(company_id,pipeline_id,name,position)
  values (p_company_id,p_pipeline_id,p_name,p_position)
  returning * into v_row;

  return v_row;
end;
$$;


ALTER FUNCTION tenant.crm_create_stage(p_company_id uuid, p_pipeline_id uuid, p_name text, p_position integer) OWNER TO postgres;

--
-- Name: crm_delete_stage(uuid, uuid, text); Type: FUNCTION; Schema: tenant; Owner: postgres
--

CREATE FUNCTION tenant.crm_delete_stage(p_company_id uuid, p_stage_id uuid, p_role text DEFAULT 'user'::text) RETURNS void
    LANGUAGE plpgsql
    AS $$
BEGIN

  IF p_role <> 'admin' THEN
    RAISE EXCEPTION 'forbidden';
  END IF;

  -- 🚫 evitar borrar si hay leads
  IF EXISTS (
    SELECT 1
    FROM tenant.crm_leads
    WHERE stage_id = p_stage_id
      AND company_id = p_company_id
  ) THEN
    RAISE EXCEPTION 'stage_has_leads';
  END IF;

  DELETE FROM tenant.crm_stages
  WHERE id = p_stage_id
    AND company_id = p_company_id;

END;
$$;


ALTER FUNCTION tenant.crm_delete_stage(p_company_id uuid, p_stage_id uuid, p_role text) OWNER TO postgres;

--
-- Name: crm_list_activities(uuid, uuid, text, uuid); Type: FUNCTION; Schema: tenant; Owner: postgres
--

CREATE FUNCTION tenant.crm_list_activities(p_company_id uuid, p_lead_id uuid, p_role text DEFAULT 'user'::text, p_user_id uuid DEFAULT NULL::uuid) RETURNS jsonb
    LANGUAGE plpgsql
    AS $$
DECLARE
  v_result jsonb;
BEGIN

  -- 🔐 validar acceso al lead
  IF NOT EXISTS (
    SELECT 1
    FROM tenant.crm_leads l
    WHERE l.id = p_lead_id
      AND l.company_id = p_company_id
      AND (
        p_role = 'admin'
        OR (p_user_id IS NOT NULL AND l.assigned_to = p_user_id)
      )
  ) THEN
    RAISE EXCEPTION 'forbidden';
  END IF;

  -- 📜 traer actividades
  SELECT coalesce(
    jsonb_agg(
      jsonb_build_object(
        'id', a.id,
        'note', a.note,
        'type', a.type,
        'created_at', a.created_at
      )
      ORDER BY a.created_at DESC
    ),
    '[]'::jsonb
  )
  INTO v_result
  FROM tenant.crm_activities a
  WHERE a.company_id = p_company_id
    AND a.lead_id = p_lead_id;

  RETURN v_result;

END;
$$;


ALTER FUNCTION tenant.crm_list_activities(p_company_id uuid, p_lead_id uuid, p_role text, p_user_id uuid) OWNER TO postgres;

--
-- Name: crm_list_board(uuid, uuid, text, uuid); Type: FUNCTION; Schema: tenant; Owner: postgres
--

CREATE FUNCTION tenant.crm_list_board(p_company_id uuid, p_assigned_to uuid DEFAULT NULL::uuid, p_role text DEFAULT 'user'::text, p_user_id uuid DEFAULT NULL::uuid) RETURNS jsonb
    LANGUAGE plpgsql
    AS $$
DECLARE
  v_kpi jsonb;
BEGIN

  -- =========================
  -- KPI
  -- =========================
  SELECT jsonb_build_object(
    'open', coalesce(count(*) FILTER (WHERE l.status = 'open'), 0),
    'won',  coalesce(count(*) FILTER (WHERE l.status = 'won'), 0),
    'lost', coalesce(count(*) FILTER (WHERE l.status = 'lost'), 0),
    'total_value_open', coalesce(sum(l.value) FILTER (WHERE l.status = 'open'), 0)
  )
  INTO v_kpi
  FROM tenant.crm_leads l
  WHERE l.company_id = p_company_id
    AND (p_assigned_to IS NULL OR l.assigned_to = p_assigned_to)
    AND (
      p_role = 'admin'
      OR (p_user_id IS NOT NULL AND l.assigned_to = p_user_id)
    );

  -- =========================
  -- BOARD CON CONTACTOS
  -- =========================
  RETURN (
    SELECT jsonb_build_object(
      'kpi', v_kpi,
      'pipelines',
      coalesce(
        jsonb_agg(
          jsonb_build_object(
            'id', p.id,
            'name', p.name,
            'stages',
            (
              SELECT coalesce(
                jsonb_agg(
                  jsonb_build_object(
                    'id', s.id,
                    'name', s.name,
                    'position', s.position,
                    'leads',
                    coalesce(
                      (
                        SELECT jsonb_agg(
                          jsonb_build_object(
                            'id', l.id,
                            'title', l.title,
                            'value', l.value,
                            'status', l.status,
                            'assigned_to', l.assigned_to,

                            'contacts',
                            coalesce(
                              (
                                SELECT jsonb_agg(
                                  jsonb_build_object(
                                    'id', c.id,
                                    'type', c.type,
                                    'value', c.value,
                                    'label', c.label,
                                    'is_primary', c.is_primary
                                  )
                                )
                                FROM tenant.crm_contacts c
                                WHERE c.lead_id = l.id
                              ),
                              '[]'::jsonb
                            )
                          )
                        )
                        FROM tenant.crm_leads l
                        WHERE l.stage_id = s.id
                          AND l.company_id = p_company_id
                          AND (p_assigned_to IS NULL OR l.assigned_to = p_assigned_to)
                          AND (
                            p_role = 'admin'
                            OR (p_user_id IS NOT NULL AND l.assigned_to = p_user_id)
                          )
                      ),
                      '[]'::jsonb
                    )
                  )
                  ORDER BY s.position
                ),
                '[]'::jsonb
              )
              FROM tenant.crm_stages s
              WHERE s.pipeline_id = p.id
                AND s.company_id = p_company_id
            )
          )
        ),
        '[]'::jsonb
      )
    )
    FROM tenant.crm_pipelines p
    WHERE p.company_id = p_company_id
  );

END;
$$;


ALTER FUNCTION tenant.crm_list_board(p_company_id uuid, p_assigned_to uuid, p_role text, p_user_id uuid) OWNER TO postgres;

--
-- Name: crm_list_contacts(uuid, uuid); Type: FUNCTION; Schema: tenant; Owner: postgres
--

CREATE FUNCTION tenant.crm_list_contacts(p_company_id uuid, p_lead_id uuid) RETURNS jsonb
    LANGUAGE sql
    AS $$
  SELECT coalesce(
    jsonb_agg(c),
    '[]'::jsonb
  )
  FROM tenant.crm_contacts c
  WHERE c.company_id = p_company_id
    AND c.lead_id = p_lead_id;
$$;


ALTER FUNCTION tenant.crm_list_contacts(p_company_id uuid, p_lead_id uuid) OWNER TO postgres;

--
-- Name: crm_move_lead(uuid, uuid, uuid); Type: FUNCTION; Schema: tenant; Owner: postgres
--

CREATE FUNCTION tenant.crm_move_lead(p_company_id uuid, p_lead_id uuid, p_new_stage_id uuid) RETURNS tenant.crm_leads
    LANGUAGE plpgsql SECURITY DEFINER
    AS $$
declare
  v_role text;
  v_user uuid;
  v_lead tenant.crm_leads;
begin

  perform set_config('search_path','tenant, public',true);
  perform set_config('row_security','off',true);

  v_role := current_setting('app.current_role', true);
  v_user := current_setting('app.user_id', true)::uuid;

  select * into v_lead
  from tenant.crm_leads
  where id = p_lead_id
  and company_id = p_company_id
  for update;

  if not found then
    raise exception 'lead not found';
  end if;

  if v_role = 'vendedor'
     and v_lead.assigned_to <> v_user then
     raise exception 'forbidden';
  end if;

  update tenant.crm_leads
  set stage_id = p_new_stage_id
  where id = p_lead_id
  returning * into v_lead;

  return v_lead;
end;
$$;


ALTER FUNCTION tenant.crm_move_lead(p_company_id uuid, p_lead_id uuid, p_new_stage_id uuid) OWNER TO postgres;

--
-- Name: crm_seed_default(uuid); Type: FUNCTION; Schema: tenant; Owner: postgres
--

CREATE FUNCTION tenant.crm_seed_default(p_company_id uuid) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    AS $$
declare
  v_pipeline_id uuid;
begin

  -- Crear pipeline default
  insert into tenant.crm_pipelines (
    company_id,
    name,
    is_default
  )
  values (
    p_company_id,
    'Pipeline Principal',
    true
  )
  returning id into v_pipeline_id;

  -- Crear stages base

  insert into tenant.crm_stages (company_id, pipeline_id, name, position)
  values
    (p_company_id, v_pipeline_id, 'Lead', 1),
    (p_company_id, v_pipeline_id, 'Contactado', 2),
    (p_company_id, v_pipeline_id, 'Propuesta', 3),
    (p_company_id, v_pipeline_id, 'Negociación', 4),
    (p_company_id, v_pipeline_id, 'Ganado', 5),
    (p_company_id, v_pipeline_id, 'Perdido', 6);

end;
$$;


ALTER FUNCTION tenant.crm_seed_default(p_company_id uuid) OWNER TO postgres;

--
-- Name: crm_seed_missing_companies(); Type: FUNCTION; Schema: tenant; Owner: postgres
--

CREATE FUNCTION tenant.crm_seed_missing_companies() RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    AS $$
declare
  v_company_id uuid;
begin

  for v_company_id in
    select c.id
    from tenant.companies c
    left join tenant.crm_pipelines p
      on p.company_id = c.id
    where p.id is null
  loop

    perform tenant.crm_seed_default(v_company_id);

  end loop;

end;
$$;


ALTER FUNCTION tenant.crm_seed_missing_companies() OWNER TO postgres;

--
-- Name: crm_set_primary_contact(uuid, uuid); Type: FUNCTION; Schema: tenant; Owner: postgres
--

CREATE FUNCTION tenant.crm_set_primary_contact(p_company_id uuid, p_contact_id uuid) RETURNS void
    LANGUAGE plpgsql
    AS $$
DECLARE
  v_lead_id uuid;
  v_type text;
BEGIN

  SELECT lead_id, type
  INTO v_lead_id, v_type
  FROM tenant.crm_contacts
  WHERE id = p_contact_id;

  -- limpiar anteriores
  UPDATE tenant.crm_contacts
  SET is_primary = false
  WHERE lead_id = v_lead_id
    AND type = v_type;

  -- set nuevo
  UPDATE tenant.crm_contacts
  SET is_primary = true
  WHERE id = p_contact_id;

END;
$$;


ALTER FUNCTION tenant.crm_set_primary_contact(p_company_id uuid, p_contact_id uuid) OWNER TO postgres;

--
-- Name: crm_update_stage(uuid, uuid, text, integer, boolean, text); Type: FUNCTION; Schema: tenant; Owner: postgres
--

CREATE FUNCTION tenant.crm_update_stage(p_company_id uuid, p_stage_id uuid, p_name text, p_position integer, p_is_closed boolean, p_role text DEFAULT 'user'::text) RETURNS tenant.crm_stages
    LANGUAGE plpgsql
    AS $$
DECLARE
  v_row tenant.crm_stages;
BEGIN

  -- 🔐 solo admin puede modificar
  IF p_role <> 'admin' THEN
    RAISE EXCEPTION 'forbidden';
  END IF;

  UPDATE tenant.crm_stages
  SET
    name = coalesce(p_name, name),
    position = coalesce(p_position, position),
    is_closed = coalesce(p_is_closed, is_closed)
  WHERE id = p_stage_id
    AND company_id = p_company_id
  RETURNING * INTO v_row;

  IF v_row IS NULL THEN
    RAISE EXCEPTION 'stage_not_found';
  END IF;

  RETURN v_row;

END;
$$;


ALTER FUNCTION tenant.crm_update_stage(p_company_id uuid, p_stage_id uuid, p_name text, p_position integer, p_is_closed boolean, p_role text) OWNER TO postgres;

--
-- Name: dashboard_admin(uuid); Type: FUNCTION; Schema: tenant; Owner: postgres
--

CREATE FUNCTION tenant.dashboard_admin(p_company_id uuid) RETURNS jsonb
    LANGUAGE plpgsql SECURITY DEFINER
    AS $$
declare
  v_role text;
  v_today jsonb;
  v_top jsonb;
  v_low jsonb;
begin
  perform set_config('search_path', 'tenant, public', true);
  perform set_config('row_security', 'off', true);

  v_role := current_setting('app.current_role', true);

  if v_role is null or v_role <> 'admin' then
    raise exception 'forbidden';
  end if;

  -- Ventas de hoy
  select json_build_object(
    'total_sales', coalesce(sum(s.total), 0),
    'transactions', coalesce(count(distinct s.id), 0),
    'total_items', coalesce(sum(si.quantity), 0)
  )
  into v_today
  from tenant.sales s
  left join tenant.sale_items si on si.sale_id = s.id
  where s.company_id = p_company_id
    and s.created_at::date = current_date;

  -- Top productos últimos 7 días
  select coalesce(json_agg(t), '[]'::json)
  into v_top
  from (
    select
      p.id as product_id,
      p.name,
      sum(si.quantity) as quantity
    from tenant.sale_items si
    join tenant.sales s on s.id = si.sale_id
    join tenant.products p on p.id = si.product_id
    where s.company_id = p_company_id
      and s.created_at >= current_date - interval '7 days'
    group by p.id, p.name
    order by quantity desc
    limit 5
  ) t;

  -- Stock bajo
  select coalesce(json_agg(t), '[]'::json)
  into v_low
  from (
    select id as product_id, name, stock
    from tenant.products
    where company_id = p_company_id
      and stock <= 5
    order by stock asc
  ) t;

  return json_build_object(
    'today', v_today,
    'top_products', v_top,
    'low_stock', v_low
  );
end;
$$;


ALTER FUNCTION tenant.dashboard_admin(p_company_id uuid) OWNER TO postgres;

--
-- Name: disable_company(uuid); Type: FUNCTION; Schema: tenant; Owner: postgres
--

CREATE FUNCTION tenant.disable_company(p_company_id uuid) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    AS $$
begin

    update tenant.companies
    set active = false
    where id = p_company_id;

end;
$$;


ALTER FUNCTION tenant.disable_company(p_company_id uuid) OWNER TO postgres;

--
-- Name: expire_orders(); Type: FUNCTION; Schema: tenant; Owner: postgres
--

CREATE FUNCTION tenant.expire_orders() RETURNS integer
    LANGUAGE plpgsql SECURITY DEFINER
    AS $$
declare
    v_order record;
    v_item record;
    v_count integer := 0;
begin

    -- =========================================
    -- BUSCAR ORDERS EXPIRADAS
    -- =========================================

    for v_order in
        select *
        from tenant.orders
        where status = 'reserved'
          and expires_at < now()
    loop

        -- =====================================
        -- LIBERAR RESERVED STOCK
        -- =====================================

        for v_item in
            select *
            from tenant.order_items
            where order_id = v_order.id
        loop

            update tenant.products
            set reserved_stock =
                greatest(
                    0,
                    reserved_stock - v_item.quantity
                )
            where id = v_item.product_id
              and company_id = v_order.company_id;

        end loop;

        -- =====================================
        -- MARCAR EXPIRADA
        -- =====================================

        update tenant.orders
        set
            status = 'expired',
            expired_at = now()
        where id = v_order.id;

        v_count := v_count + 1;

    end loop;

    return v_count;

end;
$$;


ALTER FUNCTION tenant.expire_orders() OWNER TO postgres;

--
-- Name: find_user_slugs(text); Type: FUNCTION; Schema: tenant; Owner: postgres
--

CREATE FUNCTION tenant.find_user_slugs(p_email text) RETURNS TABLE(company_id uuid, slug text, company_name text)
    LANGUAGE sql SECURITY DEFINER
    AS $$
  select
    c.id as company_id,
    c.slug,
    c.name as company_name
  from tenant.users u
  join tenant.companies c on c.id = u.company_id
  where
    lower(u.email) = lower(p_email)
    or upper(u.codigo_empleado) = upper(p_email)
  order by c.created_at asc
$$;


ALTER FUNCTION tenant.find_user_slugs(p_email text) OWNER TO postgres;

--
-- Name: get_company(uuid); Type: FUNCTION; Schema: tenant; Owner: postgres
--

CREATE FUNCTION tenant.get_company(p_company_id uuid) RETURNS jsonb
    LANGUAGE sql SECURITY DEFINER
    AS $$
select jsonb_build_object(
    'company',
    row_to_json(c),

    'profile',
    (
        select row_to_json(cp)
        from tenant.company_profile cp
        where cp.company_id = c.id
    ),

    'users',
    (
        select coalesce(
            jsonb_agg(row_to_json(u)),
            '[]'::jsonb
        )
        from tenant.users u
        where u.company_id = c.id
    )
)
from tenant.companies c
where c.id = p_company_id;
$$;


ALTER FUNCTION tenant.get_company(p_company_id uuid) OWNER TO postgres;

--
-- Name: get_company_profile(uuid); Type: FUNCTION; Schema: tenant; Owner: postgres
--

CREATE FUNCTION tenant.get_company_profile(p_company_id uuid) RETURNS tenant.company_profile
    LANGUAGE plpgsql SECURITY DEFINER
    AS $$
declare
  v_profile tenant.company_profile;
begin
  select *
  into v_profile
  from tenant.company_profile
  where company_id = p_company_id;

  return v_profile;
end;
$$;


ALTER FUNCTION tenant.get_company_profile(p_company_id uuid) OWNER TO postgres;

--
-- Name: get_demo_principal(text); Type: FUNCTION; Schema: tenant; Owner: postgres
--

CREATE FUNCTION tenant.get_demo_principal(p_company_slug text) RETURNS TABLE(company_id uuid, user_id uuid, tipo_usuario text, nombre text)
    LANGUAGE sql SECURITY DEFINER
    AS $$
  select
    c.id as company_id,
    u.id as user_id,
    u.tipo_usuario,
    coalesce(u.nombre, 'Demo') as nombre
  from tenant.companies c
  join tenant.users u on u.company_id = c.id
  where c.slug = p_company_slug
  order by
    case when u.tipo_usuario = 'admin' then 0 else 1 end,
    u.created_at asc
  limit 1;
$$;


ALTER FUNCTION tenant.get_demo_principal(p_company_slug text) OWNER TO postgres;

--
-- Name: get_order(uuid, uuid); Type: FUNCTION; Schema: tenant; Owner: postgres
--

CREATE FUNCTION tenant.get_order(p_company_id uuid, p_order_id uuid) RETURNS jsonb
    LANGUAGE sql SECURITY DEFINER
    AS $$
    select jsonb_build_object(
        'id', o.id,
        'status', o.status,
        'total', o.total,
        'expires_at', o.expires_at,
        'created_at', o.created_at,

        'items',
        coalesce(
            (
                select jsonb_agg(
                    jsonb_build_object(
                        'product_id', oi.product_id,
                        'quantity', oi.quantity,
                        'unit_price', oi.unit_price,
                        'subtotal', oi.subtotal
                    )
                )
                from tenant.order_items oi
                where oi.order_id = o.id
            ),
            '[]'::jsonb
        )
    )
    from tenant.orders o
    where o.id = p_order_id
      and o.company_id = p_company_id;
$$;


ALTER FUNCTION tenant.get_order(p_company_id uuid, p_order_id uuid) OWNER TO postgres;

--
-- Name: get_product(uuid, uuid); Type: FUNCTION; Schema: tenant; Owner: postgres
--

CREATE FUNCTION tenant.get_product(p_company_id uuid, p_product_id uuid) RETURNS TABLE(id uuid, company_id uuid, name text, price numeric, stock integer, image_url text, is_active boolean, created_at timestamp with time zone, updated_at timestamp with time zone, metadata jsonb)
    LANGUAGE sql SECURITY DEFINER
    AS $$
  select
    p.id,
    p.company_id,
    p.name,
    p.price,
    p.stock,
    p.image_url,
    p.is_active,
    p.created_at,
    p.updated_at,
    m.metadata
  from tenant.products p
  left join tenant.product_metadata m
    on m.product_id = p.id
  where p.company_id = p_company_id
    and p.id = p_product_id;
$$;


ALTER FUNCTION tenant.get_product(p_company_id uuid, p_product_id uuid) OWNER TO postgres;

--
-- Name: get_public_order(uuid, uuid); Type: FUNCTION; Schema: tenant; Owner: postgres
--

CREATE FUNCTION tenant.get_public_order(p_company_id uuid, p_lead_id uuid) RETURNS jsonb
    LANGUAGE sql SECURITY DEFINER
    AS $$
    select jsonb_build_object(

        'id', o.id,
        'status', o.status,
        'total', o.total,
        'expires_at', o.expires_at,
        'created_at', o.created_at,

        'items',
        coalesce(
            (
                select jsonb_agg(
                    jsonb_build_object(
                        'product_id', oi.product_id,
                        'quantity', oi.quantity,
                        'unit_price', oi.unit_price,
                        'subtotal', oi.subtotal
                    )
                )
                from tenant.order_items oi
                where oi.order_id = o.id
            ),
            '[]'::jsonb
        )

    )
    from tenant.orders o
    where o.company_id = p_company_id
      and o.lead_id = p_lead_id
      and o.status = 'reserved'
      and o.expires_at > now()
    order by o.created_at desc
    limit 1;
$$;


ALTER FUNCTION tenant.get_public_order(p_company_id uuid, p_lead_id uuid) OWNER TO postgres;

--
-- Name: get_sale(uuid, uuid); Type: FUNCTION; Schema: tenant; Owner: postgres
--

CREATE FUNCTION tenant.get_sale(p_company_id uuid, p_sale_id uuid) RETURNS json
    LANGUAGE sql SECURITY DEFINER
    AS $$
  select json_build_object(
    'id', s.id,
    'total', s.total,
    'payment_method', s.payment_method,
    'created_at', s.created_at,
    'items', json_agg(
      json_build_object(
        'product_id', si.product_id,
        'quantity', si.quantity,
        'unit_price', si.unit_price,
        'subtotal', si.subtotal
      )
    )
  )
  from tenant.sales s
  join tenant.sale_items si on si.sale_id = s.id
  where s.company_id = p_company_id
    and s.id = p_sale_id
  group by s.id;
$$;


ALTER FUNCTION tenant.get_sale(p_company_id uuid, p_sale_id uuid) OWNER TO postgres;

--
-- Name: init_company_profile(); Type: FUNCTION; Schema: tenant; Owner: postgres
--

CREATE FUNCTION tenant.init_company_profile() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
begin
  insert into tenant.company_profile (company_id)
  values (new.id);

  return new;
end;
$$;


ALTER FUNCTION tenant.init_company_profile() OWNER TO postgres;

--
-- Name: init_demo_data(); Type: FUNCTION; Schema: tenant; Owner: postgres
--

CREATE FUNCTION tenant.init_demo_data() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
begin
  if new.is_demo = true then
    perform tenant.seed_demo_company(new.id);
  end if;

  return new;
end;
$$;


ALTER FUNCTION tenant.init_demo_data() OWNER TO postgres;

--
-- Name: list_companies(); Type: FUNCTION; Schema: tenant; Owner: postgres
--

CREATE FUNCTION tenant.list_companies() RETURNS TABLE(id uuid, name text, slug text, is_demo boolean, created_at timestamp with time zone, users_count bigint)
    LANGUAGE sql SECURITY DEFINER
    AS $$
    select
        c.id,
        c.name,
        c.slug,
        c.is_demo,
        c.created_at,
        count(u.id) as users_count
    from tenant.companies c
    left join tenant.users u
        on u.company_id = c.id
    group by
        c.id,
        c.name,
        c.slug,
        c.is_demo,
        c.created_at
    order by c.created_at desc;
$$;


ALTER FUNCTION tenant.list_companies() OWNER TO postgres;

--
-- Name: list_inventory(uuid); Type: FUNCTION; Schema: tenant; Owner: postgres
--

CREATE FUNCTION tenant.list_inventory(p_company_id uuid) RETURNS jsonb
    LANGUAGE plpgsql SECURITY DEFINER
    AS $$
declare
  v_result jsonb;
  v_role text;
begin

  perform set_config('search_path', 'tenant, public', true);
  perform set_config('row_security', 'off', true);

  v_role := current_setting('app.current_role', true);

  if v_role is null or v_role <> 'admin' then
    raise exception 'forbidden';
  end if;

  select jsonb_agg(row_to_json(t))
  into v_result
  from (
    select
      p.id as product_id,
      p.name,
      p.price,
      p.stock,
      p.image_url,

      coalesce(m.metadata, '{}'::jsonb) as metadata, -- 🔥 NUEVO

      (p.price * p.stock) as stock_value,
      coalesce(count(sm.id), 0) as movements_count,
      max(sm.created_at) as last_movement,
      (p.stock <= 5) as is_low_stock

    from tenant.products p

    left join tenant.product_metadata m
      on m.product_id = p.id -- 🔥 JOIN metadata

    left join tenant.stock_movements sm
      on sm.product_id = p.id
      and sm.company_id = p_company_id

    where p.company_id = p_company_id

    group by
      p.id,
      p.name,
      p.price,
      p.stock,
      p.image_url,
      m.metadata -- 🔥 NECESARIO POR GROUP BY

  ) t;

  return coalesce(v_result, '[]'::jsonb);

end;
$$;


ALTER FUNCTION tenant.list_inventory(p_company_id uuid) OWNER TO postgres;

--
-- Name: list_orders(uuid); Type: FUNCTION; Schema: tenant; Owner: postgres
--

CREATE FUNCTION tenant.list_orders(p_company_id uuid) RETURNS jsonb
    LANGUAGE sql SECURITY DEFINER
    AS $$
    select coalesce(
        jsonb_agg(
            jsonb_build_object(

                -- ORDER
                'id', o.id,
                'lead_id', o.lead_id,
                'status', o.status,
                'total', o.total,
                'expires_at', o.expires_at,
                'created_at', o.created_at,
                'confirmed_at', o.confirmed_at,

                -- CLIENTE
                'customer',
                jsonb_build_object(
                    'title', l.title,
                    'contact_name', l.contact_name,
                    'email', l.email,
                    'address', l.address,
                    'dni', l.dni,

                    -- TELEFONO PRINCIPAL
                    'phone',
                    (
                        select c.value
                        from tenant.crm_contacts c
                        where c.lead_id = l.id
                          and c.company_id = p_company_id
                          and c.type = 'phone'
                        order by c.is_primary desc, c.created_at asc
                        limit 1
                    )
                ),

                -- ITEMS
                'items',
                (
                    select coalesce(
                        jsonb_agg(
                            jsonb_build_object(
                                'product_id', oi.product_id,
                                'product_name', p.name,
                                'quantity', oi.quantity,
                                'unit_price', oi.unit_price,
                                'subtotal', oi.subtotal,
                                'image_url', p.image_url
                            )
                        ),
                        '[]'::jsonb
                    )
                    from tenant.order_items oi
                    join tenant.products p
                      on p.id = oi.product_id
                    where oi.order_id = o.id
                )

            )
            order by o.created_at desc
        ),
        '[]'::jsonb
    )
    from tenant.orders o
    join tenant.crm_leads l
      on l.id = o.lead_id
     and l.company_id = o.company_id
    where o.company_id = p_company_id;
$$;


ALTER FUNCTION tenant.list_orders(p_company_id uuid) OWNER TO postgres;

--
-- Name: list_products(uuid, boolean); Type: FUNCTION; Schema: tenant; Owner: postgres
--

CREATE FUNCTION tenant.list_products(p_company_id uuid, p_only_active boolean DEFAULT false) RETURNS SETOF tenant.products
    LANGUAGE sql SECURITY DEFINER
    AS $$
  select *
  from tenant.products
  where company_id = p_company_id
    and (not p_only_active or is_active = true)
  order by created_at desc;
$$;


ALTER FUNCTION tenant.list_products(p_company_id uuid, p_only_active boolean) OWNER TO postgres;

--
-- Name: list_products_full(uuid, boolean); Type: FUNCTION; Schema: tenant; Owner: postgres
--

CREATE FUNCTION tenant.list_products_full(p_company_id uuid, p_only_active boolean DEFAULT false) RETURNS TABLE(id uuid, company_id uuid, name text, price numeric, stock integer, image_url text, is_active boolean, created_at timestamp with time zone, updated_at timestamp with time zone, metadata jsonb)
    LANGUAGE sql SECURITY DEFINER
    AS $$
select
    p.id,
    p.company_id,
    p.name,
    p.price,

    greatest(
        0,
        p.stock - p.reserved_stock
    )::integer as stock,

    p.image_url,
    p.is_active,
    p.created_at,
    p.updated_at,
    coalesce(m.metadata, '{}'::jsonb) as metadata
from tenant.products p
left join tenant.product_metadata m
    on m.product_id = p.id
where p.company_id = p_company_id
  and (
      not p_only_active
      or p.is_active = true
  )
order by p.created_at desc;
$$;


ALTER FUNCTION tenant.list_products_full(p_company_id uuid, p_only_active boolean) OWNER TO postgres;

--
-- Name: list_products_operator(uuid, boolean); Type: FUNCTION; Schema: tenant; Owner: postgres
--

CREATE FUNCTION tenant.list_products_operator(p_company_id uuid, p_only_active boolean DEFAULT false) RETURNS SETOF tenant.products
    LANGUAGE plpgsql SECURITY DEFINER
    AS $$
BEGIN
  -- Evitar problemas de RLS y search_path
  PERFORM set_config('search_path', 'tenant, public', true);
  PERFORM set_config('row_security', 'off', true);

  RETURN QUERY
  SELECT *
  FROM tenant.products
  WHERE company_id = p_company_id
    AND (NOT p_only_active OR is_active = true)
  ORDER BY created_at DESC;
END;
$$;


ALTER FUNCTION tenant.list_products_operator(p_company_id uuid, p_only_active boolean) OWNER TO postgres;

--
-- Name: list_products_operator_full(uuid, boolean); Type: FUNCTION; Schema: tenant; Owner: postgres
--

CREATE FUNCTION tenant.list_products_operator_full(p_company_id uuid, p_only_active boolean DEFAULT false) RETURNS TABLE(id uuid, company_id uuid, name text, price numeric, stock integer, image_url text, is_active boolean, created_at timestamp with time zone, updated_at timestamp with time zone, metadata jsonb)
    LANGUAGE plpgsql SECURITY DEFINER
    AS $$
begin
  perform set_config('search_path', 'tenant, public', true);
  perform set_config('row_security', 'off', true);

  return query
  select
    p.id,
    p.company_id,
    p.name,
    p.price,
    p.stock,
    p.image_url,
    p.is_active,
    p.created_at,
    p.updated_at,
    coalesce(m.metadata, '{}'::jsonb) as metadata
  from tenant.products p
  left join tenant.product_metadata m
    on m.product_id = p.id
  where p.company_id = p_company_id
    and (not p_only_active or p.is_active = true)
  order by p.created_at desc;
end;
$$;


ALTER FUNCTION tenant.list_products_operator_full(p_company_id uuid, p_only_active boolean) OWNER TO postgres;

--
-- Name: list_sales(uuid); Type: FUNCTION; Schema: tenant; Owner: postgres
--

CREATE FUNCTION tenant.list_sales(p_company_id uuid) RETURNS jsonb
    LANGUAGE sql SECURITY DEFINER
    AS $$
  select json_agg(
    json_build_object(
      'id', s.id,
      'total', s.total,
      'payment_method', s.payment_method,
      'created_at', s.created_at,
      'items', (
        select json_agg(
          json_build_object(
            'product_id', si.product_id,
            'quantity', si.quantity,
            'unit_price', si.unit_price,
            'subtotal', si.subtotal
          )
        )
        from tenant.sale_items si
        where si.sale_id = s.id
      )
    )
    order by s.created_at desc
  )
  from tenant.sales s
  where s.company_id = p_company_id;
$$;


ALTER FUNCTION tenant.list_sales(p_company_id uuid) OWNER TO postgres;

--
-- Name: list_stock_movements(uuid, uuid); Type: FUNCTION; Schema: tenant; Owner: postgres
--

CREATE FUNCTION tenant.list_stock_movements(p_company_id uuid, p_product_id uuid) RETURNS jsonb
    LANGUAGE plpgsql SECURITY DEFINER
    AS $$
declare
  v_role text;
begin
  perform set_config('search_path', 'tenant, public', true);
  perform set_config('row_security', 'off', true);

  v_role := current_setting('app.current_role', true);

  if v_role is null or v_role <> 'admin' then
    raise exception 'forbidden';
  end if;

  return (
    select coalesce(
      jsonb_agg(
        jsonb_build_object(
          'id', id,
          'movement_type', movement_type,
          'quantity', quantity,
          'reason', reason,
          'reference_id', reference_id,
          'created_at', created_at
        )
        order by created_at desc
      ),
      '[]'::jsonb
    )
    from tenant.stock_movements
    where company_id = p_company_id
      and product_id = p_product_id
  );
end;
$$;


ALTER FUNCTION tenant.list_stock_movements(p_company_id uuid, p_product_id uuid) OWNER TO postgres;

--
-- Name: login_universal(text, text); Type: FUNCTION; Schema: tenant; Owner: postgres
--

CREATE FUNCTION tenant.login_universal(p_email text, p_password text) RETURNS TABLE(user_id uuid, company_id uuid, slug text, nombre text, tipo_usuario text)
    LANGUAGE sql SECURITY DEFINER
    AS $$
    SELECT
        u.id AS user_id,
        u.company_id,
        c.slug,
        u.nombre,
        u.tipo_usuario
    FROM tenant.users u
    JOIN tenant.companies c ON c.id = u.company_id
    WHERE (
        LOWER(u.email) = LOWER(p_email)
        OR UPPER(u.codigo_empleado) = UPPER(p_email)
    )
    AND crypt(p_password, u.password) = u.password;
$$;


ALTER FUNCTION tenant.login_universal(p_email text, p_password text) OWNER TO postgres;

--
-- Name: login_user(text, text); Type: FUNCTION; Schema: tenant; Owner: postgres
--

CREATE FUNCTION tenant.login_user(p_company_slug text, p_email text) RETURNS TABLE(user_id uuid, company_id uuid, password_hash text, nombre text, tipo_usuario text)
    LANGUAGE plpgsql SECURITY DEFINER
    AS $$
BEGIN
  RETURN QUERY
  SELECT
    u.id,
    u.company_id,
    u.password,
    u.nombre,
    u.tipo_usuario
  FROM tenant.users u
  JOIN tenant.companies c ON c.id = u.company_id
  WHERE
    c.slug = p_company_slug
    AND (
      LOWER(u.email) = LOWER(p_email)
      OR UPPER(u.codigo_empleado) = UPPER(p_email)
    );
END;
$$;


ALTER FUNCTION tenant.login_user(p_company_slug text, p_email text) OWNER TO postgres;

--
-- Name: order_set_item(uuid, uuid, uuid, integer); Type: FUNCTION; Schema: tenant; Owner: postgres
--

CREATE FUNCTION tenant.order_set_item(p_company_id uuid, p_order_id uuid, p_product_id uuid, p_quantity integer) RETURNS json
    LANGUAGE plpgsql SECURITY DEFINER
    AS $$
declare
    v_order tenant.orders;
    v_product tenant.products;
    v_existing tenant.order_items;
    v_diff integer;
    v_available integer;
    v_total numeric(12,2);
begin

    -- =========================================
    -- VALIDAR CANTIDAD
    -- =========================================
    if p_quantity is null or p_quantity < 0 then
        raise exception 'invalid_quantity';
    end if;

    -- =========================================
    -- VALIDAR ORDER + LOCK
    -- =========================================
    select *
    into v_order
    from tenant.orders
    where id = p_order_id
      and company_id = p_company_id
      and status = 'reserved'
      and expires_at > now()
    for update;

    if not found then
        raise exception 'order_not_available';
    end if;

    -- =========================================
    -- VALIDAR PRODUCTO ACTIVO + LOCK
    -- =========================================
    select *
    into v_product
    from tenant.products
    where id = p_product_id
      and company_id = p_company_id
      and is_active = true
    for update;

    if not found then
        raise exception 'product_not_found';
    end if;

    -- =========================================
    -- ITEM EXISTENTE + LOCK
    -- =========================================
    select *
    into v_existing
    from tenant.order_items
    where order_id = p_order_id
      and product_id = p_product_id
    for update;

    -- =========================================
    -- CALCULAR DIFERENCIA
    -- =========================================
    v_diff := p_quantity - coalesce(v_existing.quantity, 0);

    -- =========================================
    -- VALIDAR STOCK DISPONIBLE
    -- =========================================
    v_available := v_product.stock - v_product.reserved_stock;

    if v_diff > 0 and v_available < v_diff then
        raise exception 'insufficient_stock';
    end if;

    -- =========================================
    -- ELIMINAR ITEM
    -- =========================================
    if p_quantity = 0 then

        if v_existing.id is not null then
            delete from tenant.order_items
            where id = v_existing.id;

            update tenant.products
            set reserved_stock = greatest(0, reserved_stock - v_existing.quantity)
            where id = p_product_id
              and company_id = p_company_id;
        end if;

    else

        -- =====================================
        -- INSERTAR ITEM
        -- =====================================
        if v_existing.id is null then

            insert into tenant.order_items (
                order_id,
                product_id,
                quantity,
                unit_price,
                subtotal
            )
            values (
                p_order_id,
                p_product_id,
                p_quantity,
                v_product.price,
                v_product.price * p_quantity
            );

        else

            -- =================================
            -- ACTUALIZAR ITEM
            -- =================================
            update tenant.order_items
            set
                quantity = p_quantity,
                unit_price = v_product.price,
                subtotal = v_product.price * p_quantity
            where id = v_existing.id;

        end if;

        -- =====================================
        -- AJUSTAR RESERVA
        -- =====================================
        update tenant.products
        set reserved_stock = greatest(0, reserved_stock + v_diff)
        where id = p_product_id
          and company_id = p_company_id;

    end if;

    -- =========================================
    -- RECALCULAR TOTAL
    -- =========================================
    select coalesce(sum(subtotal), 0)
    into v_total
    from tenant.order_items
    where order_id = p_order_id;

    update tenant.orders
    set total = v_total
    where id = p_order_id
      and company_id = p_company_id;

    -- =========================================
    -- RESPUESTA
    -- =========================================
    return json_build_object(
        'success', true,
        'order_id', p_order_id,
        'product_id', p_product_id,
        'quantity', p_quantity,
        'total', v_total
    );

end;
$$;


ALTER FUNCTION tenant.order_set_item(p_company_id uuid, p_order_id uuid, p_product_id uuid, p_quantity integer) OWNER TO postgres;

--
-- Name: recalculate_stock(uuid, uuid); Type: FUNCTION; Schema: tenant; Owner: postgres
--

CREATE FUNCTION tenant.recalculate_stock(p_company_id uuid, p_product_id uuid) RETURNS void
    LANGUAGE sql SECURITY DEFINER
    AS $$
  update tenant.products
  set stock = (
    select coalesce(sum(quantity), 0)
    from tenant.stock_movements
    where company_id = p_company_id
      and product_id = p_product_id
  )
  where id = p_product_id
    and company_id = p_company_id;
$$;


ALTER FUNCTION tenant.recalculate_stock(p_company_id uuid, p_product_id uuid) OWNER TO postgres;

--
-- Name: register_purchase(uuid, jsonb, text, text); Type: FUNCTION; Schema: tenant; Owner: postgres
--

CREATE FUNCTION tenant.register_purchase(p_company_id uuid, p_items jsonb, p_supplier text DEFAULT NULL::text, p_notes text DEFAULT NULL::text) RETURNS uuid
    LANGUAGE plpgsql SECURITY DEFINER
    AS $$
declare
  v_purchase_id uuid;
  v_item jsonb;

  v_subtotal numeric := 0;
  v_iva numeric := 0;
  v_total numeric := 0;

  v_user uuid;

  v_qty int;
  v_price numeric;
  v_iva_unit numeric;
  v_sub numeric;

begin

  perform set_config('search_path', 'tenant, public', true);
  perform set_config('row_security', 'off', true);

  v_user := current_setting('app.user_id', true)::uuid;

  -- 🔹 crear cabecera
  insert into tenant.purchases (
    company_id,
    supplier,
    notes,
    subtotal,
    iva,
    total,
    created_by
  )
  values (
    p_company_id,
    p_supplier,
    p_notes,
    0,
    0,
    0,
    v_user
  )
  returning id into v_purchase_id;

  -- 🔹 recorrer items
  for v_item in select * from jsonb_array_elements(p_items)
  loop

    v_qty := (v_item->>'quantity')::int;
    v_price := (v_item->>'unit_price')::numeric;

    -- IVA opcional
    v_iva_unit := coalesce((v_item->>'iva_unit')::numeric, 0);

    v_sub := v_qty * v_price;

    -- 🔹 insertar item
    insert into tenant.purchase_items (
      purchase_id,
      product_id,
      quantity,
      unit_price,
      iva_unit,
      subtotal
    )
    values (
      v_purchase_id,
      (v_item->>'product_id')::uuid,
      v_qty,
      v_price,
      v_iva_unit,
      v_sub
    );

    -- 🔹 actualizar acumuladores
    v_subtotal := v_subtotal + v_sub;
    v_iva := v_iva + (v_iva_unit * v_qty);

    -- 🔥 usar tu función existente
    perform tenant.adjust_stock(
      p_company_id,
      (v_item->>'product_id')::uuid,
      v_qty,
      'purchase'
    );

  end loop;

  v_total := v_subtotal + v_iva;

  -- 🔹 cerrar cabecera
  update tenant.purchases
  set
    subtotal = v_subtotal,
    iva = v_iva,
    total = v_total
  where id = v_purchase_id;

  return v_purchase_id;

end;
$$;


ALTER FUNCTION tenant.register_purchase(p_company_id uuid, p_items jsonb, p_supplier text, p_notes text) OWNER TO postgres;

--
-- Name: return_sale(uuid, uuid, text); Type: FUNCTION; Schema: tenant; Owner: postgres
--

CREATE FUNCTION tenant.return_sale(p_company_id uuid, p_sale_id uuid, p_reason text) RETURNS uuid
    LANGUAGE plpgsql SECURITY DEFINER
    AS $$
declare
  v_return_id uuid;
  v_item record;
begin
  -- Validar que la venta exista y pertenezca a la empresa
  if not exists (
    select 1
    from tenant.sales
    where id = p_sale_id
      and company_id = p_company_id
  ) then
    raise exception 'sale not found';
  end if;

  -- Registrar devolución
  insert into tenant.sale_returns (
    company_id,
    sale_id,
    reason
  )
  values (
    p_company_id,
    p_sale_id,
    p_reason
  )
  returning id into v_return_id;

  -- Devolver stock por cada ítem vendido
  for v_item in
    select si.product_id, si.quantity
    from tenant.sale_items si
    join tenant.sales s on s.id = si.sale_id
    where si.sale_id = p_sale_id
      and s.company_id = p_company_id
  loop
    -- movimiento de stock
    insert into tenant.stock_movements (
      company_id,
      product_id,
      movement_type,
      quantity,
      reference_id
    )
    values (
      p_company_id,
      v_item.product_id,
      'return',
      v_item.quantity,
      v_return_id
    );

    -- actualizar stock cacheado
    update tenant.products
    set stock = stock + v_item.quantity
    where id = v_item.product_id
      and company_id = p_company_id;
  end loop;

  return v_return_id;
end;
$$;


ALTER FUNCTION tenant.return_sale(p_company_id uuid, p_sale_id uuid, p_reason text) OWNER TO postgres;

--
-- Name: seed_demo_company(uuid); Type: FUNCTION; Schema: tenant; Owner: postgres
--

CREATE FUNCTION tenant.seed_demo_company(p_company_id uuid) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    AS $$
declare
  v_product_id uuid;
  v_sale_id uuid;
  v_day int;
  v_qty int;
  v_price numeric;
begin

  perform set_config('search_path', 'tenant, public', true);

  ------------------------------------------------------------------
  -- 1️⃣ Crear 5 productos demo
  ------------------------------------------------------------------
  for v_day in 1..5 loop
    insert into tenant.products(company_id, name, price, stock)
    values (
      p_company_id,
      'Producto Demo ' || v_day,
      (random()*500 + 50)::numeric(12,2),
      0
    )
    returning id, price into v_product_id, v_price;

    insert into tenant.product_metadata(product_id)
    values (v_product_id);

    -- Cargar stock inicial via movimiento
    insert into tenant.stock_movements(
      company_id,
      product_id,
      movement_type,
      quantity,
      reason
    )
    values (
      p_company_id,
      v_product_id,
      'adjustment',
      100,
      'demo initial load'
    );
  end loop;


  ------------------------------------------------------------------
  -- 2️⃣ Generar 30 días de ventas simuladas
  ------------------------------------------------------------------
  for v_day in 1..30 loop

    insert into tenant.sales(company_id, total, payment_method, created_at)
    values (
      p_company_id,
      0,
      'cash',
      now() - (30 - v_day) * interval '1 day'
    )
    returning id into v_sale_id;

    for v_product_id, v_price in
      select id, price
      from tenant.products
      where company_id = p_company_id
      order by random()
      limit 2
    loop

      v_qty := (random()*3 + 1)::int;

      insert into tenant.sale_items(
        sale_id,
        product_id,
        quantity,
        unit_price,
        subtotal
      )
      values (
        v_sale_id,
        v_product_id,
        v_qty,
        v_price,
        v_qty * v_price
      );

      insert into tenant.stock_movements(
        company_id,
        product_id,
        movement_type,
        quantity,
        reference_id,
        created_at
      )
      values (
        p_company_id,
        v_product_id,
        'sale',
        -v_qty,
        v_sale_id,
        now() - (30 - v_day) * interval '1 day'
      );

    end loop;

    -- Actualizar total de la venta
    update tenant.sales s
    set total = (
      select sum(subtotal)
      from tenant.sale_items
      where sale_id = v_sale_id
    )
    where s.id = v_sale_id;

  end loop;


  ------------------------------------------------------------------
  -- 3️⃣ Recalcular stock final correctamente
  ------------------------------------------------------------------
  update tenant.products p
  set stock = (
    select coalesce(sum(quantity),0)
    from tenant.stock_movements sm
    where sm.product_id = p.id
      and sm.company_id = p_company_id
  )
  where p.company_id = p_company_id;

end;
$$;


ALTER FUNCTION tenant.seed_demo_company(p_company_id uuid) OWNER TO postgres;

--
-- Name: set_product_image(uuid, text); Type: FUNCTION; Schema: tenant; Owner: postgres
--

CREATE FUNCTION tenant.set_product_image(p_product_id uuid, p_image_url text) RETURNS tenant.products
    LANGUAGE plpgsql SECURITY DEFINER
    AS $$
declare
  v_product tenant.products;
begin
  update tenant.products
  set image_url = p_image_url
  where id = p_product_id
  returning * into v_product;

  if not found then
    raise exception 'product not found';
  end if;

  return v_product;
end;
$$;


ALTER FUNCTION tenant.set_product_image(p_product_id uuid, p_image_url text) OWNER TO postgres;

--
-- Name: set_product_image(uuid, uuid, text); Type: FUNCTION; Schema: tenant; Owner: postgres
--

CREATE FUNCTION tenant.set_product_image(p_company_id uuid, p_product_id uuid, p_image_url text) RETURNS tenant.products
    LANGUAGE plpgsql SECURITY DEFINER
    AS $$
declare
  v_product tenant.products;
begin
  update tenant.products
  set image_url = p_image_url
  where id = p_product_id
    and company_id = p_company_id
  returning * into v_product;

  if not found then
    raise exception 'product not found';
  end if;

  return v_product;
end;
$$;


ALTER FUNCTION tenant.set_product_image(p_company_id uuid, p_product_id uuid, p_image_url text) OWNER TO postgres;

--
-- Name: touch_updated_at(); Type: FUNCTION; Schema: tenant; Owner: postgres
--

CREATE FUNCTION tenant.touch_updated_at() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
begin
  new.updated_at := now();
  return new;
end;
$$;


ALTER FUNCTION tenant.touch_updated_at() OWNER TO postgres;

--
-- Name: update_combo_stock(); Type: FUNCTION; Schema: tenant; Owner: postgres
--

CREATE FUNCTION tenant.update_combo_stock() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
declare
  v_product_id uuid;
  v_combo record;
begin

  -- 🔥 detectar origen
  if TG_TABLE_NAME = 'products' then
    v_product_id := NEW.id;
  else
    v_product_id := NEW.product_id;
  end if;

  -- 🔥 buscar combos que usan este producto
  for v_combo in
    select p.id
    from tenant.products p
    join tenant.product_metadata m
      on m.product_id = p.id
    where m.metadata->>'type' = 'combo'
      and exists (
        select 1
        from jsonb_array_elements(m.metadata->'components') comp
        where (comp->>'product_id')::uuid = v_product_id
      )
  loop

    update tenant.products
    set stock = tenant.calculate_combo_stock(v_combo.id)
    where id = v_combo.id;

  end loop;

  return null;
end;
$$;


ALTER FUNCTION tenant.update_combo_stock() OWNER TO postgres;

--
-- Name: update_company_profile(uuid, jsonb, integer, boolean); Type: FUNCTION; Schema: tenant; Owner: postgres
--

CREATE FUNCTION tenant.update_company_profile(p_company_id uuid, p_profile_data jsonb, p_profile_stage integer DEFAULT NULL::integer, p_profile_completed boolean DEFAULT NULL::boolean) RETURNS tenant.company_profile
    LANGUAGE plpgsql SECURITY DEFINER
    AS $$
declare
  v_profile tenant.company_profile;
begin
  update tenant.company_profile
  set
    profile_data =
      company_profile.profile_data || coalesce(p_profile_data, '{}'::jsonb),

    profile_stage =
      coalesce(p_profile_stage, profile_stage),

    profile_completed =
      coalesce(p_profile_completed, profile_completed)

  where company_id = p_company_id
  returning * into v_profile;

  if not found then
    raise exception 'company profile not found'
      using errcode = 'P0002';
  end if;

  return v_profile;
end;
$$;


ALTER FUNCTION tenant.update_company_profile(p_company_id uuid, p_profile_data jsonb, p_profile_stage integer, p_profile_completed boolean) OWNER TO postgres;

--
-- Name: update_product_admin(uuid, uuid, text, numeric, integer); Type: FUNCTION; Schema: tenant; Owner: postgres
--

CREATE FUNCTION tenant.update_product_admin(p_company_id uuid, p_product_id uuid, p_name text DEFAULT NULL::text, p_price numeric DEFAULT NULL::numeric, p_stock integer DEFAULT NULL::integer) RETURNS tenant.products
    LANGUAGE plpgsql SECURITY DEFINER
    AS $$
declare
  v_role text;
  v_product tenant.products;
  v_new_stock integer;
begin
  perform set_config('search_path', 'tenant, public', true);
  perform set_config('row_security', 'off', true);

  v_role := current_setting('app.current_role', true);

  if v_role is null or v_role <> 'admin' then
    raise exception 'forbidden';
  end if;

  -- 🔒 bloquear fila
  select *
  into v_product
  from tenant.products
  where id = p_product_id
    and company_id = p_company_id
  for update;

  if not found then
    raise exception 'product not found';
  end if;

  -- calcular nuevo stock
  v_new_stock := coalesce(p_stock, v_product.stock);

  if v_new_stock < 0 then
    raise exception 'stock cannot be negative';
  end if;

  -- actualizar
  update tenant.products
  set
    name  = coalesce(p_name, v_product.name),
    price = coalesce(p_price, v_product.price),
    stock = v_new_stock
  where id = p_product_id
    and company_id = p_company_id
  returning * into v_product;

  return v_product;
end;
$$;


ALTER FUNCTION tenant.update_product_admin(p_company_id uuid, p_product_id uuid, p_name text, p_price numeric, p_stock integer) OWNER TO postgres;

--
-- Name: product_metadata; Type: TABLE; Schema: tenant; Owner: postgres
--

CREATE TABLE tenant.product_metadata (
    product_id uuid NOT NULL,
    metadata jsonb DEFAULT '{}'::jsonb NOT NULL
);


ALTER TABLE tenant.product_metadata OWNER TO postgres;

--
-- Name: update_product_metadata(uuid, jsonb); Type: FUNCTION; Schema: tenant; Owner: postgres
--

CREATE FUNCTION tenant.update_product_metadata(p_product_id uuid, p_metadata jsonb) RETURNS tenant.product_metadata
    LANGUAGE plpgsql SECURITY DEFINER
    AS $$
declare
  v_row tenant.product_metadata;
begin
  update tenant.product_metadata
  set metadata = metadata || p_metadata
  where product_id = p_product_id
  returning * into v_row;

  if not found then
    raise exception 'metadata not found';
  end if;

  return v_row;
end;
$$;


ALTER FUNCTION tenant.update_product_metadata(p_product_id uuid, p_metadata jsonb) OWNER TO postgres;

--
-- Name: update_product_metadata(uuid, uuid, jsonb); Type: FUNCTION; Schema: tenant; Owner: postgres
--

CREATE FUNCTION tenant.update_product_metadata(p_company_id uuid, p_product_id uuid, p_metadata jsonb) RETURNS tenant.product_metadata
    LANGUAGE plpgsql SECURITY DEFINER
    AS $$
declare
  v_row tenant.product_metadata;
begin
  update tenant.product_metadata m
  set metadata = metadata || p_metadata
  from tenant.products p
  where p.id = m.product_id
    and p.company_id = p_company_id
    and p.id = p_product_id
  returning m.* into v_row;

  if not found then
    raise exception 'metadata not found';
  end if;

  return v_row;
end;
$$;


ALTER FUNCTION tenant.update_product_metadata(p_company_id uuid, p_product_id uuid, p_metadata jsonb) OWNER TO postgres;

--
-- Name: users_create(text, text); Type: FUNCTION; Schema: tenant; Owner: postgres
--

CREATE FUNCTION tenant.users_create(p_nombre text, p_password text DEFAULT NULL::text) RETURNS tenant.users
    LANGUAGE plpgsql SECURITY DEFINER
    AS $$
DECLARE
  v_role text;
  v_company_id uuid;
  v_user tenant.users;
BEGIN

  v_role := current_setting('app.current_role', true);
  v_company_id := current_setting('app.company_id', true)::uuid;

  IF v_role <> 'admin' THEN
    RAISE EXCEPTION 'forbidden';
  END IF;

  INSERT INTO tenant.users (
    company_id,
    nombre,
    password,
    tipo_usuario
  )
  VALUES (
    v_company_id,
    p_nombre,
    p_password,
    'vendedor'
  )
  RETURNING * INTO v_user;

  RETURN v_user;

END;
$$;


ALTER FUNCTION tenant.users_create(p_nombre text, p_password text) OWNER TO postgres;

--
-- Name: users_create(text, text, text); Type: FUNCTION; Schema: tenant; Owner: postgres
--

CREATE FUNCTION tenant.users_create(p_nombre text, p_password text, p_tipo_usuario text) RETURNS tenant.users
    LANGUAGE plpgsql SECURITY DEFINER
    AS $$
declare
  v_role text;
  v_user tenant.users;
  v_company uuid;
begin

  v_role := current_setting('app.current_role', true);
  v_company := current_setting('app.company_id', true)::uuid;

  if v_role <> 'admin' then
    raise exception 'forbidden';
  end if;

  if p_tipo_usuario not in ('operador','supervisor') then
    raise exception 'invalid_role';
  end if;

  insert into tenant.users (
    company_id,
    nombre,
    password,
    tipo_usuario
  )
  values (
    v_company,
    p_nombre,
    p_password,
    p_tipo_usuario
  )
  returning * into v_user;

  return v_user;

end;
$$;


ALTER FUNCTION tenant.users_create(p_nombre text, p_password text, p_tipo_usuario text) OWNER TO postgres;

--
-- Name: users_list(); Type: FUNCTION; Schema: tenant; Owner: postgres
--

CREATE FUNCTION tenant.users_list() RETURNS SETOF tenant.users
    LANGUAGE plpgsql SECURITY DEFINER
    AS $$
DECLARE
  v_company_id uuid;
BEGIN

  v_company_id := current_setting('app.company_id', true)::uuid;

  IF v_company_id IS NULL THEN
    RAISE EXCEPTION 'no_company_context';
  END IF;

  RETURN QUERY
  SELECT *
  FROM tenant.users
  WHERE company_id = v_company_id
  ORDER BY created_at DESC;

END;
$$;


ALTER FUNCTION tenant.users_list() OWNER TO postgres;

--
-- Name: users_update(uuid, text, text, text); Type: FUNCTION; Schema: tenant; Owner: postgres
--

CREATE FUNCTION tenant.users_update(p_user_id uuid, p_nombre text DEFAULT NULL::text, p_password text DEFAULT NULL::text, p_tipo_usuario text DEFAULT NULL::text) RETURNS tenant.users
    LANGUAGE plpgsql SECURITY DEFINER
    AS $$
DECLARE
  v_role text;
  v_company_id uuid;
  v_user tenant.users;
BEGIN

  v_role := current_setting('app.current_role', true);
  v_company_id := current_setting('app.company_id', true)::uuid;

  -- 🔐 solo admin
  IF v_role <> 'admin' THEN
    RAISE EXCEPTION 'forbidden';
  END IF;

  UPDATE tenant.users
  SET
    nombre = coalesce(p_nombre, nombre),
    password = coalesce(p_password, password),
    tipo_usuario = coalesce(p_tipo_usuario, tipo_usuario)
  WHERE id = p_user_id
    AND company_id = v_company_id
  RETURNING * INTO v_user;

  IF v_user IS NULL THEN
    RAISE EXCEPTION 'user_not_found';
  END IF;

  RETURN v_user;

END;
$$;


ALTER FUNCTION tenant.users_update(p_user_id uuid, p_nombre text, p_password text, p_tipo_usuario text) OWNER TO postgres;

--
-- Name: ai_jobs; Type: TABLE; Schema: tenant; Owner: postgres
--

CREATE TABLE tenant.ai_jobs (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    company_id uuid NOT NULL,
    product_id uuid NOT NULL,
    status text DEFAULT 'pending'::text NOT NULL,
    attempts integer DEFAULT 0,
    error text,
    created_at timestamp with time zone DEFAULT now(),
    updated_at timestamp with time zone DEFAULT now()
);


ALTER TABLE tenant.ai_jobs OWNER TO postgres;

--
-- Name: categories; Type: TABLE; Schema: tenant; Owner: postgres
--

CREATE TABLE tenant.categories (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    name text NOT NULL
);


ALTER TABLE tenant.categories OWNER TO postgres;

--
-- Name: companies; Type: TABLE; Schema: tenant; Owner: postgres
--

CREATE TABLE tenant.companies (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    name text NOT NULL,
    slug text NOT NULL,
    active boolean DEFAULT true NOT NULL,
    created_at timestamp without time zone DEFAULT now(),
    is_demo boolean DEFAULT false,
    demo_expires_at timestamp with time zone
);


ALTER TABLE tenant.companies OWNER TO postgres;

--
-- Name: company_profile2; Type: TABLE; Schema: tenant; Owner: postgres
--

CREATE TABLE tenant.company_profile2 (
    company_id uuid NOT NULL,
    company_status text,
    business_scope text,
    rubros text[],
    products_by_rubro jsonb,
    operational_complexity text,
    measurement_units text[],
    variants text[],
    detail_level text,
    movement_frequency text,
    stock_origin text,
    current_tracking_method text,
    tracking_timing text,
    actors_involved text[],
    desired_visibility text[],
    primary_loss text,
    main_pain text,
    tool_expectation text,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    profile_completed boolean DEFAULT false NOT NULL,
    CONSTRAINT company_profile_business_scope_check CHECK ((business_scope = ANY (ARRAY['single'::text, 'poly'::text]))),
    CONSTRAINT company_profile_company_status_check CHECK ((company_status = ANY (ARRAY['formal'::text, 'informal'::text, 'in_process'::text]))),
    CONSTRAINT company_profile_current_tracking_method_check CHECK ((current_tracking_method = ANY (ARRAY['none'::text, 'paper'::text, 'excel'::text, 'simple_system'::text, 'multiple'::text]))),
    CONSTRAINT company_profile_detail_level_check CHECK ((detail_level = ANY (ARRAY['basic'::text, 'medium'::text, 'detailed'::text]))),
    CONSTRAINT company_profile_movement_frequency_check CHECK ((movement_frequency = ANY (ARRAY['daily'::text, 'weekly'::text, 'occasional'::text]))),
    CONSTRAINT company_profile_operational_complexity_check CHECK ((operational_complexity = ANY (ARRAY['low'::text, 'medium'::text, 'high'::text]))),
    CONSTRAINT company_profile_primary_loss_check CHECK ((primary_loss = ANY (ARRAY['products'::text, 'time'::text, 'information'::text, 'money'::text, 'patience'::text]))),
    CONSTRAINT company_profile_stock_origin_check CHECK ((stock_origin = ANY (ARRAY['purchase'::text, 'production'::text, 'mixed'::text]))),
    CONSTRAINT company_profile_tool_expectation_check CHECK ((tool_expectation = ANY (ARRAY['simple'::text, 'safe'::text, 'understand'::text, 'adaptive'::text]))),
    CONSTRAINT company_profile_tracking_timing_check CHECK ((tracking_timing = ANY (ARRAY['moment'::text, 'end_day'::text, 'later'::text, 'never'::text])))
);


ALTER TABLE tenant.company_profile2 OWNER TO postgres;

--
-- Name: order_items; Type: TABLE; Schema: tenant; Owner: postgres
--

CREATE TABLE tenant.order_items (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    order_id uuid NOT NULL,
    product_id uuid NOT NULL,
    quantity integer NOT NULL,
    unit_price numeric(12,2) NOT NULL,
    subtotal numeric(12,2) NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT order_items_quantity_check CHECK ((quantity > 0)),
    CONSTRAINT order_items_subtotal_check CHECK ((subtotal >= (0)::numeric)),
    CONSTRAINT order_items_unit_price_check CHECK ((unit_price >= (0)::numeric))
);


ALTER TABLE tenant.order_items OWNER TO postgres;

--
-- Name: purchase_items; Type: TABLE; Schema: tenant; Owner: postgres
--

CREATE TABLE tenant.purchase_items (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    purchase_id uuid NOT NULL,
    product_id uuid NOT NULL,
    quantity integer NOT NULL,
    unit_price numeric(12,2) NOT NULL,
    iva_unit numeric(12,2) DEFAULT 0,
    subtotal numeric(14,2) NOT NULL,
    created_at timestamp with time zone DEFAULT now(),
    received_quantity integer DEFAULT 0 NOT NULL
);


ALTER TABLE tenant.purchase_items OWNER TO postgres;

--
-- Name: purchase_receipt_items; Type: TABLE; Schema: tenant; Owner: postgres
--

CREATE TABLE tenant.purchase_receipt_items (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    receipt_id uuid NOT NULL,
    purchase_item_id uuid NOT NULL,
    quantity_received integer NOT NULL,
    unit_cost numeric(12,2),
    subtotal numeric(14,2),
    notes text
);


ALTER TABLE tenant.purchase_receipt_items OWNER TO postgres;

--
-- Name: purchase_receipts; Type: TABLE; Schema: tenant; Owner: postgres
--

CREATE TABLE tenant.purchase_receipts (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    company_id uuid NOT NULL,
    purchase_id uuid NOT NULL,
    receipt_number text,
    notes text,
    received_by uuid,
    received_at timestamp with time zone DEFAULT now() NOT NULL
);


ALTER TABLE tenant.purchase_receipts OWNER TO postgres;

--
-- Name: purchases; Type: TABLE; Schema: tenant; Owner: postgres
--

CREATE TABLE tenant.purchases (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    company_id uuid NOT NULL,
    supplier text DEFAULT 'Proveedor Desconocido'::text,
    notes text,
    subtotal numeric(14,2) DEFAULT 0 NOT NULL,
    iva numeric(14,2) DEFAULT 0 NOT NULL,
    total numeric(14,2) DEFAULT 0 NOT NULL,
    created_at timestamp with time zone DEFAULT now(),
    created_by uuid,
    expected_date date,
    received_at timestamp with time zone,
    status text DEFAULT 'draft'::text NOT NULL,
    payment_status text DEFAULT 'pending'::text NOT NULL,
    supplier_id uuid,
    CONSTRAINT purchases_payment_status_check CHECK ((payment_status = ANY (ARRAY['pending'::text, 'partial'::text, 'paid'::text]))),
    CONSTRAINT purchases_status_check CHECK ((status = ANY (ARRAY['draft'::text, 'confirmed'::text, 'receiving'::text, 'received'::text, 'cancelled'::text])))
);


ALTER TABLE tenant.purchases OWNER TO postgres;

--
-- Name: sale_items; Type: TABLE; Schema: tenant; Owner: postgres
--

CREATE TABLE tenant.sale_items (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    sale_id uuid NOT NULL,
    product_id uuid NOT NULL,
    quantity integer NOT NULL,
    unit_price numeric(12,2) NOT NULL,
    subtotal numeric(12,2) NOT NULL,
    CONSTRAINT sale_items_quantity_check CHECK ((quantity > 0))
);


ALTER TABLE tenant.sale_items OWNER TO postgres;

--
-- Name: sale_returns; Type: TABLE; Schema: tenant; Owner: postgres
--

CREATE TABLE tenant.sale_returns (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    company_id uuid NOT NULL,
    sale_id uuid NOT NULL,
    reason text,
    created_at timestamp with time zone DEFAULT now() NOT NULL
);


ALTER TABLE tenant.sale_returns OWNER TO postgres;

--
-- Name: sales; Type: TABLE; Schema: tenant; Owner: postgres
--

CREATE TABLE tenant.sales (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    company_id uuid NOT NULL,
    total numeric(12,2) NOT NULL,
    payment_method text,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    created_by uuid,
    status text DEFAULT 'pending'::text
);


ALTER TABLE tenant.sales OWNER TO postgres;

--
-- Name: stock_movements; Type: TABLE; Schema: tenant; Owner: postgres
--

CREATE TABLE tenant.stock_movements (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    company_id uuid NOT NULL,
    product_id uuid NOT NULL,
    movement_type text NOT NULL,
    quantity integer NOT NULL,
    reason text,
    reference_id uuid,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    created_by uuid,
    CONSTRAINT stock_movements_movement_type_check CHECK ((movement_type = ANY (ARRAY['sale'::text, 'adjustment'::text, 'purchase'::text, 'return'::text])))
);


ALTER TABLE tenant.stock_movements OWNER TO postgres;

--
-- Name: subcategories; Type: TABLE; Schema: tenant; Owner: postgres
--

CREATE TABLE tenant.subcategories (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    category_id uuid,
    name text NOT NULL
);


ALTER TABLE tenant.subcategories OWNER TO postgres;

--
-- Name: suppliers; Type: TABLE; Schema: tenant; Owner: postgres
--

CREATE TABLE tenant.suppliers (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    company_id uuid NOT NULL,
    name text NOT NULL,
    tax_id text,
    contact_name text,
    phone text,
    email text,
    address text,
    notes text,
    is_active boolean DEFAULT true NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL
);


ALTER TABLE tenant.suppliers OWNER TO postgres;

--
-- Name: ai_jobs ai_jobs_pkey; Type: CONSTRAINT; Schema: tenant; Owner: postgres
--

ALTER TABLE ONLY tenant.ai_jobs
    ADD CONSTRAINT ai_jobs_pkey PRIMARY KEY (id);


--
-- Name: categories categories_name_key; Type: CONSTRAINT; Schema: tenant; Owner: postgres
--

ALTER TABLE ONLY tenant.categories
    ADD CONSTRAINT categories_name_key UNIQUE (name);


--
-- Name: categories categories_pkey; Type: CONSTRAINT; Schema: tenant; Owner: postgres
--

ALTER TABLE ONLY tenant.categories
    ADD CONSTRAINT categories_pkey PRIMARY KEY (id);


--
-- Name: companies companies_pkey; Type: CONSTRAINT; Schema: tenant; Owner: postgres
--

ALTER TABLE ONLY tenant.companies
    ADD CONSTRAINT companies_pkey PRIMARY KEY (id);


--
-- Name: companies companies_slug_key; Type: CONSTRAINT; Schema: tenant; Owner: postgres
--

ALTER TABLE ONLY tenant.companies
    ADD CONSTRAINT companies_slug_key UNIQUE (slug);


--
-- Name: company_profile2 company_profile_pkey; Type: CONSTRAINT; Schema: tenant; Owner: postgres
--

ALTER TABLE ONLY tenant.company_profile2
    ADD CONSTRAINT company_profile_pkey PRIMARY KEY (company_id);


--
-- Name: company_profile company_profile_pkey1; Type: CONSTRAINT; Schema: tenant; Owner: postgres
--

ALTER TABLE ONLY tenant.company_profile
    ADD CONSTRAINT company_profile_pkey1 PRIMARY KEY (company_id);


--
-- Name: crm_activities crm_activities_pkey; Type: CONSTRAINT; Schema: tenant; Owner: postgres
--

ALTER TABLE ONLY tenant.crm_activities
    ADD CONSTRAINT crm_activities_pkey PRIMARY KEY (id);


--
-- Name: crm_contacts crm_contacts_pkey; Type: CONSTRAINT; Schema: tenant; Owner: postgres
--

ALTER TABLE ONLY tenant.crm_contacts
    ADD CONSTRAINT crm_contacts_pkey PRIMARY KEY (id);


--
-- Name: crm_leads crm_leads_pkey; Type: CONSTRAINT; Schema: tenant; Owner: postgres
--

ALTER TABLE ONLY tenant.crm_leads
    ADD CONSTRAINT crm_leads_pkey PRIMARY KEY (id);


--
-- Name: crm_pipelines crm_pipelines_pkey; Type: CONSTRAINT; Schema: tenant; Owner: postgres
--

ALTER TABLE ONLY tenant.crm_pipelines
    ADD CONSTRAINT crm_pipelines_pkey PRIMARY KEY (id);


--
-- Name: crm_stages crm_stages_pkey; Type: CONSTRAINT; Schema: tenant; Owner: postgres
--

ALTER TABLE ONLY tenant.crm_stages
    ADD CONSTRAINT crm_stages_pkey PRIMARY KEY (id);


--
-- Name: order_items order_items_pkey; Type: CONSTRAINT; Schema: tenant; Owner: postgres
--

ALTER TABLE ONLY tenant.order_items
    ADD CONSTRAINT order_items_pkey PRIMARY KEY (id);


--
-- Name: orders orders_pkey; Type: CONSTRAINT; Schema: tenant; Owner: postgres
--

ALTER TABLE ONLY tenant.orders
    ADD CONSTRAINT orders_pkey PRIMARY KEY (id);


--
-- Name: product_metadata product_metadata_pkey; Type: CONSTRAINT; Schema: tenant; Owner: postgres
--

ALTER TABLE ONLY tenant.product_metadata
    ADD CONSTRAINT product_metadata_pkey PRIMARY KEY (product_id);


--
-- Name: products products_pkey; Type: CONSTRAINT; Schema: tenant; Owner: postgres
--

ALTER TABLE ONLY tenant.products
    ADD CONSTRAINT products_pkey PRIMARY KEY (id);


--
-- Name: purchase_items purchase_items_pkey; Type: CONSTRAINT; Schema: tenant; Owner: postgres
--

ALTER TABLE ONLY tenant.purchase_items
    ADD CONSTRAINT purchase_items_pkey PRIMARY KEY (id);


--
-- Name: purchase_receipt_items purchase_receipt_items_pkey; Type: CONSTRAINT; Schema: tenant; Owner: postgres
--

ALTER TABLE ONLY tenant.purchase_receipt_items
    ADD CONSTRAINT purchase_receipt_items_pkey PRIMARY KEY (id);


--
-- Name: purchase_receipts purchase_receipts_pkey; Type: CONSTRAINT; Schema: tenant; Owner: postgres
--

ALTER TABLE ONLY tenant.purchase_receipts
    ADD CONSTRAINT purchase_receipts_pkey PRIMARY KEY (id);


--
-- Name: purchases purchases_pkey; Type: CONSTRAINT; Schema: tenant; Owner: postgres
--

ALTER TABLE ONLY tenant.purchases
    ADD CONSTRAINT purchases_pkey PRIMARY KEY (id);


--
-- Name: sale_items sale_items_pkey; Type: CONSTRAINT; Schema: tenant; Owner: postgres
--

ALTER TABLE ONLY tenant.sale_items
    ADD CONSTRAINT sale_items_pkey PRIMARY KEY (id);


--
-- Name: sale_returns sale_returns_pkey; Type: CONSTRAINT; Schema: tenant; Owner: postgres
--

ALTER TABLE ONLY tenant.sale_returns
    ADD CONSTRAINT sale_returns_pkey PRIMARY KEY (id);


--
-- Name: sale_returns sale_returns_sale_id_key; Type: CONSTRAINT; Schema: tenant; Owner: postgres
--

ALTER TABLE ONLY tenant.sale_returns
    ADD CONSTRAINT sale_returns_sale_id_key UNIQUE (sale_id);


--
-- Name: sales sales_pkey; Type: CONSTRAINT; Schema: tenant; Owner: postgres
--

ALTER TABLE ONLY tenant.sales
    ADD CONSTRAINT sales_pkey PRIMARY KEY (id);


--
-- Name: stock_movements stock_movements_pkey; Type: CONSTRAINT; Schema: tenant; Owner: postgres
--

ALTER TABLE ONLY tenant.stock_movements
    ADD CONSTRAINT stock_movements_pkey PRIMARY KEY (id);


--
-- Name: subcategories subcategories_category_id_name_key; Type: CONSTRAINT; Schema: tenant; Owner: postgres
--

ALTER TABLE ONLY tenant.subcategories
    ADD CONSTRAINT subcategories_category_id_name_key UNIQUE (category_id, name);


--
-- Name: subcategories subcategories_pkey; Type: CONSTRAINT; Schema: tenant; Owner: postgres
--

ALTER TABLE ONLY tenant.subcategories
    ADD CONSTRAINT subcategories_pkey PRIMARY KEY (id);


--
-- Name: suppliers suppliers_pkey; Type: CONSTRAINT; Schema: tenant; Owner: postgres
--

ALTER TABLE ONLY tenant.suppliers
    ADD CONSTRAINT suppliers_pkey PRIMARY KEY (id);


--
-- Name: users tenant_users_company_email_key; Type: CONSTRAINT; Schema: tenant; Owner: postgres
--

ALTER TABLE ONLY tenant.users
    ADD CONSTRAINT tenant_users_company_email_key UNIQUE (company_id, email);


--
-- Name: users tenant_users_pkey; Type: CONSTRAINT; Schema: tenant; Owner: postgres
--

ALTER TABLE ONLY tenant.users
    ADD CONSTRAINT tenant_users_pkey PRIMARY KEY (id);


--
-- Name: idx_crm_contacts_company; Type: INDEX; Schema: tenant; Owner: postgres
--

CREATE INDEX idx_crm_contacts_company ON tenant.crm_contacts USING btree (company_id);


--
-- Name: idx_crm_contacts_lead; Type: INDEX; Schema: tenant; Owner: postgres
--

CREATE INDEX idx_crm_contacts_lead ON tenant.crm_contacts USING btree (lead_id);


--
-- Name: idx_order_items_order; Type: INDEX; Schema: tenant; Owner: postgres
--

CREATE INDEX idx_order_items_order ON tenant.order_items USING btree (order_id);


--
-- Name: idx_order_items_product; Type: INDEX; Schema: tenant; Owner: postgres
--

CREATE INDEX idx_order_items_product ON tenant.order_items USING btree (product_id);


--
-- Name: idx_orders_company_status; Type: INDEX; Schema: tenant; Owner: postgres
--

CREATE INDEX idx_orders_company_status ON tenant.orders USING btree (company_id, status);


--
-- Name: idx_orders_expires_at; Type: INDEX; Schema: tenant; Owner: postgres
--

CREATE INDEX idx_orders_expires_at ON tenant.orders USING btree (expires_at);


--
-- Name: idx_orders_lead; Type: INDEX; Schema: tenant; Owner: postgres
--

CREATE INDEX idx_orders_lead ON tenant.orders USING btree (lead_id);


--
-- Name: idx_products_reserved_stock; Type: INDEX; Schema: tenant; Owner: postgres
--

CREATE INDEX idx_products_reserved_stock ON tenant.products USING btree (company_id, reserved_stock);


--
-- Name: products_company_id_idx; Type: INDEX; Schema: tenant; Owner: postgres
--

CREATE INDEX products_company_id_idx ON tenant.products USING btree (company_id);


--
-- Name: products_is_active_idx; Type: INDEX; Schema: tenant; Owner: postgres
--

CREATE INDEX products_is_active_idx ON tenant.products USING btree (is_active);


--
-- Name: sale_items_product_id_idx; Type: INDEX; Schema: tenant; Owner: postgres
--

CREATE INDEX sale_items_product_id_idx ON tenant.sale_items USING btree (product_id);


--
-- Name: sale_items_sale_id_idx; Type: INDEX; Schema: tenant; Owner: postgres
--

CREATE INDEX sale_items_sale_id_idx ON tenant.sale_items USING btree (sale_id);


--
-- Name: sales_company_id_created_at_idx; Type: INDEX; Schema: tenant; Owner: postgres
--

CREATE INDEX sales_company_id_created_at_idx ON tenant.sales USING btree (company_id, created_at DESC);


--
-- Name: stock_movements_company_id_idx; Type: INDEX; Schema: tenant; Owner: postgres
--

CREATE INDEX stock_movements_company_id_idx ON tenant.stock_movements USING btree (company_id);


--
-- Name: stock_movements_product_id_created_at_idx; Type: INDEX; Schema: tenant; Owner: postgres
--

CREATE INDEX stock_movements_product_id_created_at_idx ON tenant.stock_movements USING btree (product_id, created_at DESC);


--
-- Name: unique_primary_contact; Type: INDEX; Schema: tenant; Owner: postgres
--

CREATE UNIQUE INDEX unique_primary_contact ON tenant.crm_contacts USING btree (lead_id, type) WHERE (is_primary = true);


--
-- Name: uq_order_items_order_product; Type: INDEX; Schema: tenant; Owner: postgres
--

CREATE UNIQUE INDEX uq_order_items_order_product ON tenant.order_items USING btree (order_id, product_id);


--
-- Name: users_codigo_empleado_unique; Type: INDEX; Schema: tenant; Owner: postgres
--

CREATE UNIQUE INDEX users_codigo_empleado_unique ON tenant.users USING btree (codigo_empleado) WHERE (codigo_empleado IS NOT NULL);


--
-- Name: company_profile trg_company_profile_updated; Type: TRIGGER; Schema: tenant; Owner: postgres
--

CREATE TRIGGER trg_company_profile_updated BEFORE UPDATE ON tenant.company_profile FOR EACH ROW EXECUTE FUNCTION tenant.touch_updated_at();


--
-- Name: company_profile2 trg_company_profile_updated; Type: TRIGGER; Schema: tenant; Owner: postgres
--

CREATE TRIGGER trg_company_profile_updated BEFORE UPDATE ON tenant.company_profile2 FOR EACH ROW EXECUTE FUNCTION tenant.touch_updated_at();


--
-- Name: crm_leads trg_crm_leads_updated; Type: TRIGGER; Schema: tenant; Owner: postgres
--

CREATE TRIGGER trg_crm_leads_updated BEFORE UPDATE ON tenant.crm_leads FOR EACH ROW EXECUTE FUNCTION tenant.touch_updated_at();


--
-- Name: companies trg_init_company_profile; Type: TRIGGER; Schema: tenant; Owner: postgres
--

CREATE TRIGGER trg_init_company_profile AFTER INSERT ON tenant.companies FOR EACH ROW EXECUTE FUNCTION tenant.init_company_profile();


--
-- Name: companies trg_init_demo; Type: TRIGGER; Schema: tenant; Owner: postgres
--

CREATE TRIGGER trg_init_demo AFTER INSERT ON tenant.companies FOR EACH ROW EXECUTE FUNCTION tenant.init_demo_data();


--
-- Name: products trg_products_updated_at; Type: TRIGGER; Schema: tenant; Owner: postgres
--

CREATE TRIGGER trg_products_updated_at BEFORE UPDATE ON tenant.products FOR EACH ROW EXECUTE FUNCTION tenant.touch_updated_at();


--
-- Name: products trg_update_combo_stock; Type: TRIGGER; Schema: tenant; Owner: postgres
--

CREATE TRIGGER trg_update_combo_stock AFTER UPDATE OF stock ON tenant.products FOR EACH ROW EXECUTE FUNCTION tenant.update_combo_stock();


--
-- Name: product_metadata trg_update_combo_stock_metadata; Type: TRIGGER; Schema: tenant; Owner: postgres
--

CREATE TRIGGER trg_update_combo_stock_metadata AFTER UPDATE OF metadata ON tenant.product_metadata FOR EACH ROW EXECUTE FUNCTION tenant.update_combo_stock();


--
-- Name: company_profile2 company_profile_company_id_fkey; Type: FK CONSTRAINT; Schema: tenant; Owner: postgres
--

ALTER TABLE ONLY tenant.company_profile2
    ADD CONSTRAINT company_profile_company_id_fkey FOREIGN KEY (company_id) REFERENCES tenant.companies(id) ON DELETE CASCADE;


--
-- Name: company_profile company_profile_company_id_fkey1; Type: FK CONSTRAINT; Schema: tenant; Owner: postgres
--

ALTER TABLE ONLY tenant.company_profile
    ADD CONSTRAINT company_profile_company_id_fkey1 FOREIGN KEY (company_id) REFERENCES tenant.companies(id) ON DELETE CASCADE;


--
-- Name: crm_activities crm_activities_company_fk; Type: FK CONSTRAINT; Schema: tenant; Owner: postgres
--

ALTER TABLE ONLY tenant.crm_activities
    ADD CONSTRAINT crm_activities_company_fk FOREIGN KEY (company_id) REFERENCES tenant.companies(id) ON DELETE CASCADE;


--
-- Name: crm_activities crm_activities_lead_fk; Type: FK CONSTRAINT; Schema: tenant; Owner: postgres
--

ALTER TABLE ONLY tenant.crm_activities
    ADD CONSTRAINT crm_activities_lead_fk FOREIGN KEY (lead_id) REFERENCES tenant.crm_leads(id) ON DELETE CASCADE;


--
-- Name: crm_activities crm_activities_user_fk; Type: FK CONSTRAINT; Schema: tenant; Owner: postgres
--

ALTER TABLE ONLY tenant.crm_activities
    ADD CONSTRAINT crm_activities_user_fk FOREIGN KEY (user_id) REFERENCES tenant.users(id) ON DELETE RESTRICT;


--
-- Name: crm_contacts crm_contacts_lead_fk; Type: FK CONSTRAINT; Schema: tenant; Owner: postgres
--

ALTER TABLE ONLY tenant.crm_contacts
    ADD CONSTRAINT crm_contacts_lead_fk FOREIGN KEY (lead_id) REFERENCES tenant.crm_leads(id) ON DELETE CASCADE;


--
-- Name: crm_leads crm_leads_assigned_fk; Type: FK CONSTRAINT; Schema: tenant; Owner: postgres
--

ALTER TABLE ONLY tenant.crm_leads
    ADD CONSTRAINT crm_leads_assigned_fk FOREIGN KEY (assigned_to) REFERENCES tenant.users(id) ON DELETE SET NULL;


--
-- Name: crm_leads crm_leads_company_fk; Type: FK CONSTRAINT; Schema: tenant; Owner: postgres
--

ALTER TABLE ONLY tenant.crm_leads
    ADD CONSTRAINT crm_leads_company_fk FOREIGN KEY (company_id) REFERENCES tenant.companies(id) ON DELETE CASCADE;


--
-- Name: crm_leads crm_leads_stage_fk; Type: FK CONSTRAINT; Schema: tenant; Owner: postgres
--

ALTER TABLE ONLY tenant.crm_leads
    ADD CONSTRAINT crm_leads_stage_fk FOREIGN KEY (stage_id) REFERENCES tenant.crm_stages(id) ON DELETE RESTRICT;


--
-- Name: crm_pipelines crm_pipelines_company_fk; Type: FK CONSTRAINT; Schema: tenant; Owner: postgres
--

ALTER TABLE ONLY tenant.crm_pipelines
    ADD CONSTRAINT crm_pipelines_company_fk FOREIGN KEY (company_id) REFERENCES tenant.companies(id) ON DELETE CASCADE;


--
-- Name: crm_stages crm_stages_company_fk; Type: FK CONSTRAINT; Schema: tenant; Owner: postgres
--

ALTER TABLE ONLY tenant.crm_stages
    ADD CONSTRAINT crm_stages_company_fk FOREIGN KEY (company_id) REFERENCES tenant.companies(id) ON DELETE CASCADE;


--
-- Name: crm_stages crm_stages_pipeline_fk; Type: FK CONSTRAINT; Schema: tenant; Owner: postgres
--

ALTER TABLE ONLY tenant.crm_stages
    ADD CONSTRAINT crm_stages_pipeline_fk FOREIGN KEY (pipeline_id) REFERENCES tenant.crm_pipelines(id) ON DELETE CASCADE;


--
-- Name: purchase_items fk_purchase; Type: FK CONSTRAINT; Schema: tenant; Owner: postgres
--

ALTER TABLE ONLY tenant.purchase_items
    ADD CONSTRAINT fk_purchase FOREIGN KEY (purchase_id) REFERENCES tenant.purchases(id) ON DELETE CASCADE;


--
-- Name: order_items order_items_order_fk; Type: FK CONSTRAINT; Schema: tenant; Owner: postgres
--

ALTER TABLE ONLY tenant.order_items
    ADD CONSTRAINT order_items_order_fk FOREIGN KEY (order_id) REFERENCES tenant.orders(id) ON DELETE CASCADE;


--
-- Name: order_items order_items_product_fk; Type: FK CONSTRAINT; Schema: tenant; Owner: postgres
--

ALTER TABLE ONLY tenant.order_items
    ADD CONSTRAINT order_items_product_fk FOREIGN KEY (product_id) REFERENCES tenant.products(id) ON DELETE RESTRICT;


--
-- Name: orders orders_company_fk; Type: FK CONSTRAINT; Schema: tenant; Owner: postgres
--

ALTER TABLE ONLY tenant.orders
    ADD CONSTRAINT orders_company_fk FOREIGN KEY (company_id) REFERENCES tenant.companies(id) ON DELETE CASCADE;


--
-- Name: orders orders_confirmed_by_fk; Type: FK CONSTRAINT; Schema: tenant; Owner: postgres
--

ALTER TABLE ONLY tenant.orders
    ADD CONSTRAINT orders_confirmed_by_fk FOREIGN KEY (confirmed_by) REFERENCES tenant.users(id) ON DELETE SET NULL;


--
-- Name: orders orders_created_by_fk; Type: FK CONSTRAINT; Schema: tenant; Owner: postgres
--

ALTER TABLE ONLY tenant.orders
    ADD CONSTRAINT orders_created_by_fk FOREIGN KEY (created_by) REFERENCES tenant.users(id) ON DELETE SET NULL;


--
-- Name: orders orders_lead_fk; Type: FK CONSTRAINT; Schema: tenant; Owner: postgres
--

ALTER TABLE ONLY tenant.orders
    ADD CONSTRAINT orders_lead_fk FOREIGN KEY (lead_id) REFERENCES tenant.crm_leads(id) ON DELETE RESTRICT;


--
-- Name: product_metadata product_metadata_product_fk; Type: FK CONSTRAINT; Schema: tenant; Owner: postgres
--

ALTER TABLE ONLY tenant.product_metadata
    ADD CONSTRAINT product_metadata_product_fk FOREIGN KEY (product_id) REFERENCES tenant.products(id) ON DELETE CASCADE;


--
-- Name: products products_company_id_fkey; Type: FK CONSTRAINT; Schema: tenant; Owner: postgres
--

ALTER TABLE ONLY tenant.products
    ADD CONSTRAINT products_company_id_fkey FOREIGN KEY (company_id) REFERENCES tenant.companies(id) ON DELETE CASCADE;


--
-- Name: purchases purchases_created_by_fk; Type: FK CONSTRAINT; Schema: tenant; Owner: postgres
--

ALTER TABLE ONLY tenant.purchases
    ADD CONSTRAINT purchases_created_by_fk FOREIGN KEY (created_by) REFERENCES tenant.users(id);


--
-- Name: purchases purchases_supplier_fk; Type: FK CONSTRAINT; Schema: tenant; Owner: postgres
--

ALTER TABLE ONLY tenant.purchases
    ADD CONSTRAINT purchases_supplier_fk FOREIGN KEY (supplier_id) REFERENCES tenant.suppliers(id);


--
-- Name: sale_items sale_items_product_id_fkey; Type: FK CONSTRAINT; Schema: tenant; Owner: postgres
--

ALTER TABLE ONLY tenant.sale_items
    ADD CONSTRAINT sale_items_product_id_fkey FOREIGN KEY (product_id) REFERENCES tenant.products(id);


--
-- Name: sale_items sale_items_sale_id_fkey; Type: FK CONSTRAINT; Schema: tenant; Owner: postgres
--

ALTER TABLE ONLY tenant.sale_items
    ADD CONSTRAINT sale_items_sale_id_fkey FOREIGN KEY (sale_id) REFERENCES tenant.sales(id) ON DELETE CASCADE;


--
-- Name: subcategories subcategories_category_id_fkey; Type: FK CONSTRAINT; Schema: tenant; Owner: postgres
--

ALTER TABLE ONLY tenant.subcategories
    ADD CONSTRAINT subcategories_category_id_fkey FOREIGN KEY (category_id) REFERENCES tenant.categories(id) ON DELETE CASCADE;


--
-- Name: users tenant_users_company_fkey; Type: FK CONSTRAINT; Schema: tenant; Owner: postgres
--

ALTER TABLE ONLY tenant.users
    ADD CONSTRAINT tenant_users_company_fkey FOREIGN KEY (company_id) REFERENCES tenant.companies(id) ON DELETE CASCADE;


--
-- Name: companies; Type: ROW SECURITY; Schema: tenant; Owner: postgres
--

ALTER TABLE tenant.companies ENABLE ROW LEVEL SECURITY;

--
-- Name: company_profile; Type: ROW SECURITY; Schema: tenant; Owner: postgres
--

ALTER TABLE tenant.company_profile ENABLE ROW LEVEL SECURITY;

--
-- Name: company_profile2; Type: ROW SECURITY; Schema: tenant; Owner: postgres
--

ALTER TABLE tenant.company_profile2 ENABLE ROW LEVEL SECURITY;

--
-- Name: crm_activities; Type: ROW SECURITY; Schema: tenant; Owner: postgres
--

ALTER TABLE tenant.crm_activities ENABLE ROW LEVEL SECURITY;

--
-- Name: crm_activities crm_activities_company_isolation; Type: POLICY; Schema: tenant; Owner: postgres
--

CREATE POLICY crm_activities_company_isolation ON tenant.crm_activities USING ((company_id = (current_setting('app.company_id'::text))::uuid));


--
-- Name: crm_leads crm_company_isolation; Type: POLICY; Schema: tenant; Owner: postgres
--

CREATE POLICY crm_company_isolation ON tenant.crm_leads USING ((company_id = (current_setting('app.company_id'::text))::uuid));


--
-- Name: crm_activities crm_company_isolation_activities; Type: POLICY; Schema: tenant; Owner: postgres
--

CREATE POLICY crm_company_isolation_activities ON tenant.crm_activities USING ((company_id = (current_setting('app.company_id'::text))::uuid));


--
-- Name: crm_pipelines crm_company_isolation_pipelines; Type: POLICY; Schema: tenant; Owner: postgres
--

CREATE POLICY crm_company_isolation_pipelines ON tenant.crm_pipelines USING ((company_id = (current_setting('app.company_id'::text))::uuid));


--
-- Name: crm_stages crm_company_isolation_stages; Type: POLICY; Schema: tenant; Owner: postgres
--

CREATE POLICY crm_company_isolation_stages ON tenant.crm_stages USING ((company_id = (current_setting('app.company_id'::text))::uuid));


--
-- Name: crm_leads; Type: ROW SECURITY; Schema: tenant; Owner: postgres
--

ALTER TABLE tenant.crm_leads ENABLE ROW LEVEL SECURITY;

--
-- Name: crm_leads crm_leads_company_isolation; Type: POLICY; Schema: tenant; Owner: postgres
--

CREATE POLICY crm_leads_company_isolation ON tenant.crm_leads USING ((company_id = (current_setting('app.company_id'::text))::uuid));


--
-- Name: crm_pipelines; Type: ROW SECURITY; Schema: tenant; Owner: postgres
--

ALTER TABLE tenant.crm_pipelines ENABLE ROW LEVEL SECURITY;

--
-- Name: crm_pipelines crm_pipelines_company_isolation; Type: POLICY; Schema: tenant; Owner: postgres
--

CREATE POLICY crm_pipelines_company_isolation ON tenant.crm_pipelines USING ((company_id = (current_setting('app.company_id'::text))::uuid));


--
-- Name: crm_stages; Type: ROW SECURITY; Schema: tenant; Owner: postgres
--

ALTER TABLE tenant.crm_stages ENABLE ROW LEVEL SECURITY;

--
-- Name: crm_stages crm_stages_company_isolation; Type: POLICY; Schema: tenant; Owner: postgres
--

CREATE POLICY crm_stages_company_isolation ON tenant.crm_stages USING ((company_id = (current_setting('app.company_id'::text))::uuid));


--
-- Name: product_metadata; Type: ROW SECURITY; Schema: tenant; Owner: postgres
--

ALTER TABLE tenant.product_metadata ENABLE ROW LEVEL SECURITY;

--
-- Name: product_metadata product_metadata_company_isolation; Type: POLICY; Schema: tenant; Owner: postgres
--

CREATE POLICY product_metadata_company_isolation ON tenant.product_metadata USING ((product_id IN ( SELECT products.id
   FROM tenant.products
  WHERE (products.company_id = (current_setting('app.company_id'::text))::uuid))));


--
-- Name: products; Type: ROW SECURITY; Schema: tenant; Owner: postgres
--

ALTER TABLE tenant.products ENABLE ROW LEVEL SECURITY;

--
-- Name: products products_company_isolation; Type: POLICY; Schema: tenant; Owner: postgres
--

CREATE POLICY products_company_isolation ON tenant.products USING ((company_id = (current_setting('app.company_id'::text))::uuid));


--
-- Name: products products_insert_policy; Type: POLICY; Schema: tenant; Owner: postgres
--

CREATE POLICY products_insert_policy ON tenant.products FOR INSERT WITH CHECK ((company_id = (current_setting('app.company_id'::text))::uuid));


--
-- Name: products products_select_policy; Type: POLICY; Schema: tenant; Owner: postgres
--

CREATE POLICY products_select_policy ON tenant.products FOR SELECT USING ((company_id = (current_setting('app.company_id'::text))::uuid));


--
-- Name: products products_update_policy; Type: POLICY; Schema: tenant; Owner: postgres
--

CREATE POLICY products_update_policy ON tenant.products FOR UPDATE USING ((company_id = (current_setting('app.company_id'::text))::uuid)) WITH CHECK ((company_id = (current_setting('app.company_id'::text))::uuid));


--
-- Name: sale_items; Type: ROW SECURITY; Schema: tenant; Owner: postgres
--

ALTER TABLE tenant.sale_items ENABLE ROW LEVEL SECURITY;

--
-- Name: sales; Type: ROW SECURITY; Schema: tenant; Owner: postgres
--

ALTER TABLE tenant.sales ENABLE ROW LEVEL SECURITY;

--
-- Name: stock_movements; Type: ROW SECURITY; Schema: tenant; Owner: postgres
--

ALTER TABLE tenant.stock_movements ENABLE ROW LEVEL SECURITY;

--
-- Name: users; Type: ROW SECURITY; Schema: tenant; Owner: postgres
--

ALTER TABLE tenant.users ENABLE ROW LEVEL SECURITY;

--
-- Name: SCHEMA tenant; Type: ACL; Schema: -; Owner: postgres
--

GRANT USAGE ON SCHEMA tenant TO tenant_app;


--
-- Name: FUNCTION adjust_stock(p_company_id uuid, p_product_id uuid, p_quantity integer, p_reason text); Type: ACL; Schema: tenant; Owner: postgres
--

GRANT ALL ON FUNCTION tenant.adjust_stock(p_company_id uuid, p_product_id uuid, p_quantity integer, p_reason text) TO tenant_app;


--
-- Name: FUNCTION bootstrap_company(p_bootstrap_key text, p_company_name text, p_company_slug text, p_admin_email text, p_admin_password text, p_admin_nombre text); Type: ACL; Schema: tenant; Owner: postgres
--

GRANT ALL ON FUNCTION tenant.bootstrap_company(p_bootstrap_key text, p_company_name text, p_company_slug text, p_admin_email text, p_admin_password text, p_admin_nombre text) TO tenant_app;


--
-- Name: FUNCTION bootstrap_demo_company(); Type: ACL; Schema: tenant; Owner: postgres
--

GRANT ALL ON FUNCTION tenant.bootstrap_demo_company() TO tenant_app;


--
-- Name: FUNCTION calculate_combo_stock(p_product_id uuid); Type: ACL; Schema: tenant; Owner: postgres
--

GRANT ALL ON FUNCTION tenant.calculate_combo_stock(p_product_id uuid) TO tenant_app;


--
-- Name: FUNCTION cancel_order(p_company_id uuid, p_order_id uuid); Type: ACL; Schema: tenant; Owner: postgres
--

GRANT ALL ON FUNCTION tenant.cancel_order(p_company_id uuid, p_order_id uuid) TO tenant_app;


--
-- Name: FUNCTION cancel_sale(p_company_id uuid, p_sale_id uuid); Type: ACL; Schema: tenant; Owner: postgres
--

GRANT ALL ON FUNCTION tenant.cancel_sale(p_company_id uuid, p_sale_id uuid) TO tenant_app;


--
-- Name: FUNCTION cash_closing_report(p_company_id uuid, p_date date); Type: ACL; Schema: tenant; Owner: postgres
--

GRANT ALL ON FUNCTION tenant.cash_closing_report(p_company_id uuid, p_date date) TO tenant_app;


--
-- Name: FUNCTION cleanup_expired_demos(); Type: ACL; Schema: tenant; Owner: postgres
--

GRANT ALL ON FUNCTION tenant.cleanup_expired_demos() TO tenant_app;


--
-- Name: FUNCTION confirm_order(p_company_id uuid, p_order_id uuid, p_payment_method text); Type: ACL; Schema: tenant; Owner: postgres
--

GRANT ALL ON FUNCTION tenant.confirm_order(p_company_id uuid, p_order_id uuid, p_payment_method text) TO tenant_app;


--
-- Name: FUNCTION confirm_sale(p_company_id uuid, p_sale_id uuid); Type: ACL; Schema: tenant; Owner: postgres
--

GRANT ALL ON FUNCTION tenant.confirm_sale(p_company_id uuid, p_sale_id uuid) TO tenant_app;


--
-- Name: TABLE company_profile; Type: ACL; Schema: tenant; Owner: postgres
--

GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE tenant.company_profile TO tenant_app;


--
-- Name: FUNCTION create_company_profile(p_company_id uuid, p_profile_data jsonb); Type: ACL; Schema: tenant; Owner: postgres
--

GRANT ALL ON FUNCTION tenant.create_company_profile(p_company_id uuid, p_profile_data jsonb) TO tenant_app;


--
-- Name: TABLE orders; Type: ACL; Schema: tenant; Owner: postgres
--

GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE tenant.orders TO tenant_app;


--
-- Name: FUNCTION create_order_from_lead(p_company_id uuid, p_lead_id uuid, p_created_by uuid); Type: ACL; Schema: tenant; Owner: postgres
--

GRANT ALL ON FUNCTION tenant.create_order_from_lead(p_company_id uuid, p_lead_id uuid, p_created_by uuid) TO tenant_app;


--
-- Name: TABLE products; Type: ACL; Schema: tenant; Owner: postgres
--

GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE tenant.products TO tenant_app;


--
-- Name: FUNCTION create_product(p_company_id uuid, p_name text, p_price numeric, p_stock integer, p_metadata jsonb); Type: ACL; Schema: tenant; Owner: postgres
--

GRANT ALL ON FUNCTION tenant.create_product(p_company_id uuid, p_name text, p_price numeric, p_stock integer, p_metadata jsonb) TO tenant_app;


--
-- Name: FUNCTION create_reserved_order(p_company_id uuid, p_lead_id uuid, p_created_by uuid); Type: ACL; Schema: tenant; Owner: postgres
--

GRANT ALL ON FUNCTION tenant.create_reserved_order(p_company_id uuid, p_lead_id uuid, p_created_by uuid) TO tenant_app;


--
-- Name: FUNCTION create_sale(p_company_id uuid, p_items jsonb, p_payment_method text); Type: ACL; Schema: tenant; Owner: postgres
--

GRANT ALL ON FUNCTION tenant.create_sale(p_company_id uuid, p_items jsonb, p_payment_method text) TO tenant_app;


--
-- Name: TABLE users; Type: ACL; Schema: tenant; Owner: postgres
--

GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE tenant.users TO tenant_app;


--
-- Name: FUNCTION create_user(p_company_id uuid, p_nombre text, p_tipo_usuario text, p_password text); Type: ACL; Schema: tenant; Owner: postgres
--

GRANT ALL ON FUNCTION tenant.create_user(p_company_id uuid, p_nombre text, p_tipo_usuario text, p_password text) TO tenant_app;


--
-- Name: FUNCTION create_user_simple(p_company_id uuid, p_nombre text); Type: ACL; Schema: tenant; Owner: postgres
--

GRANT ALL ON FUNCTION tenant.create_user_simple(p_company_id uuid, p_nombre text) TO tenant_app;


--
-- Name: TABLE crm_activities; Type: ACL; Schema: tenant; Owner: postgres
--

GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE tenant.crm_activities TO tenant_app;


--
-- Name: FUNCTION crm_add_activity(p_company_id uuid, p_lead_id uuid, p_note text); Type: ACL; Schema: tenant; Owner: postgres
--

GRANT ALL ON FUNCTION tenant.crm_add_activity(p_company_id uuid, p_lead_id uuid, p_note text) TO tenant_app;


--
-- Name: TABLE crm_contacts; Type: ACL; Schema: tenant; Owner: postgres
--

GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE tenant.crm_contacts TO tenant_app;


--
-- Name: FUNCTION crm_add_contact(p_company_id uuid, p_lead_id uuid, p_type text, p_value text, p_label text, p_is_primary boolean); Type: ACL; Schema: tenant; Owner: postgres
--

GRANT ALL ON FUNCTION tenant.crm_add_contact(p_company_id uuid, p_lead_id uuid, p_type text, p_value text, p_label text, p_is_primary boolean) TO tenant_app;


--
-- Name: TABLE crm_leads; Type: ACL; Schema: tenant; Owner: postgres
--

GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE tenant.crm_leads TO tenant_app;


--
-- Name: FUNCTION crm_create_lead(p_company_id uuid, p_pipeline_id uuid, p_stage_id uuid, p_title text, p_assigned_to uuid); Type: ACL; Schema: tenant; Owner: postgres
--

GRANT ALL ON FUNCTION tenant.crm_create_lead(p_company_id uuid, p_pipeline_id uuid, p_stage_id uuid, p_title text, p_assigned_to uuid) TO tenant_app;


--
-- Name: TABLE crm_pipelines; Type: ACL; Schema: tenant; Owner: postgres
--

GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE tenant.crm_pipelines TO tenant_app;


--
-- Name: FUNCTION crm_create_pipeline(p_company_id uuid, p_name text); Type: ACL; Schema: tenant; Owner: postgres
--

GRANT ALL ON FUNCTION tenant.crm_create_pipeline(p_company_id uuid, p_name text) TO tenant_app;


--
-- Name: TABLE crm_stages; Type: ACL; Schema: tenant; Owner: postgres
--

GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE tenant.crm_stages TO tenant_app;


--
-- Name: FUNCTION crm_create_stage(p_company_id uuid, p_pipeline_id uuid, p_name text, p_position integer); Type: ACL; Schema: tenant; Owner: postgres
--

GRANT ALL ON FUNCTION tenant.crm_create_stage(p_company_id uuid, p_pipeline_id uuid, p_name text, p_position integer) TO tenant_app;


--
-- Name: FUNCTION crm_delete_stage(p_company_id uuid, p_stage_id uuid, p_role text); Type: ACL; Schema: tenant; Owner: postgres
--

GRANT ALL ON FUNCTION tenant.crm_delete_stage(p_company_id uuid, p_stage_id uuid, p_role text) TO tenant_app;


--
-- Name: FUNCTION crm_list_activities(p_company_id uuid, p_lead_id uuid, p_role text, p_user_id uuid); Type: ACL; Schema: tenant; Owner: postgres
--

GRANT ALL ON FUNCTION tenant.crm_list_activities(p_company_id uuid, p_lead_id uuid, p_role text, p_user_id uuid) TO tenant_app;


--
-- Name: FUNCTION crm_list_board(p_company_id uuid, p_assigned_to uuid, p_role text, p_user_id uuid); Type: ACL; Schema: tenant; Owner: postgres
--

GRANT ALL ON FUNCTION tenant.crm_list_board(p_company_id uuid, p_assigned_to uuid, p_role text, p_user_id uuid) TO tenant_app;


--
-- Name: FUNCTION crm_list_contacts(p_company_id uuid, p_lead_id uuid); Type: ACL; Schema: tenant; Owner: postgres
--

GRANT ALL ON FUNCTION tenant.crm_list_contacts(p_company_id uuid, p_lead_id uuid) TO tenant_app;


--
-- Name: FUNCTION crm_move_lead(p_company_id uuid, p_lead_id uuid, p_new_stage_id uuid); Type: ACL; Schema: tenant; Owner: postgres
--

GRANT ALL ON FUNCTION tenant.crm_move_lead(p_company_id uuid, p_lead_id uuid, p_new_stage_id uuid) TO tenant_app;


--
-- Name: FUNCTION crm_seed_default(p_company_id uuid); Type: ACL; Schema: tenant; Owner: postgres
--

GRANT ALL ON FUNCTION tenant.crm_seed_default(p_company_id uuid) TO tenant_app;


--
-- Name: FUNCTION crm_seed_missing_companies(); Type: ACL; Schema: tenant; Owner: postgres
--

GRANT ALL ON FUNCTION tenant.crm_seed_missing_companies() TO tenant_app;


--
-- Name: FUNCTION crm_set_primary_contact(p_company_id uuid, p_contact_id uuid); Type: ACL; Schema: tenant; Owner: postgres
--

GRANT ALL ON FUNCTION tenant.crm_set_primary_contact(p_company_id uuid, p_contact_id uuid) TO tenant_app;


--
-- Name: FUNCTION crm_update_stage(p_company_id uuid, p_stage_id uuid, p_name text, p_position integer, p_is_closed boolean, p_role text); Type: ACL; Schema: tenant; Owner: postgres
--

GRANT ALL ON FUNCTION tenant.crm_update_stage(p_company_id uuid, p_stage_id uuid, p_name text, p_position integer, p_is_closed boolean, p_role text) TO tenant_app;


--
-- Name: FUNCTION dashboard_admin(p_company_id uuid); Type: ACL; Schema: tenant; Owner: postgres
--

GRANT ALL ON FUNCTION tenant.dashboard_admin(p_company_id uuid) TO tenant_app;


--
-- Name: FUNCTION disable_company(p_company_id uuid); Type: ACL; Schema: tenant; Owner: postgres
--

GRANT ALL ON FUNCTION tenant.disable_company(p_company_id uuid) TO tenant_app;


--
-- Name: FUNCTION expire_orders(); Type: ACL; Schema: tenant; Owner: postgres
--

GRANT ALL ON FUNCTION tenant.expire_orders() TO tenant_app;


--
-- Name: FUNCTION find_user_slugs(p_email text); Type: ACL; Schema: tenant; Owner: postgres
--

GRANT ALL ON FUNCTION tenant.find_user_slugs(p_email text) TO tenant_app;


--
-- Name: FUNCTION get_company(p_company_id uuid); Type: ACL; Schema: tenant; Owner: postgres
--

GRANT ALL ON FUNCTION tenant.get_company(p_company_id uuid) TO tenant_app;


--
-- Name: FUNCTION get_company_profile(p_company_id uuid); Type: ACL; Schema: tenant; Owner: postgres
--

GRANT ALL ON FUNCTION tenant.get_company_profile(p_company_id uuid) TO tenant_app;


--
-- Name: FUNCTION get_demo_principal(p_company_slug text); Type: ACL; Schema: tenant; Owner: postgres
--

GRANT ALL ON FUNCTION tenant.get_demo_principal(p_company_slug text) TO tenant_app;


--
-- Name: FUNCTION get_order(p_company_id uuid, p_order_id uuid); Type: ACL; Schema: tenant; Owner: postgres
--

GRANT ALL ON FUNCTION tenant.get_order(p_company_id uuid, p_order_id uuid) TO tenant_app;


--
-- Name: FUNCTION get_product(p_company_id uuid, p_product_id uuid); Type: ACL; Schema: tenant; Owner: postgres
--

GRANT ALL ON FUNCTION tenant.get_product(p_company_id uuid, p_product_id uuid) TO tenant_app;


--
-- Name: FUNCTION get_public_order(p_company_id uuid, p_lead_id uuid); Type: ACL; Schema: tenant; Owner: postgres
--

GRANT ALL ON FUNCTION tenant.get_public_order(p_company_id uuid, p_lead_id uuid) TO tenant_app;


--
-- Name: FUNCTION get_sale(p_company_id uuid, p_sale_id uuid); Type: ACL; Schema: tenant; Owner: postgres
--

GRANT ALL ON FUNCTION tenant.get_sale(p_company_id uuid, p_sale_id uuid) TO tenant_app;


--
-- Name: FUNCTION init_company_profile(); Type: ACL; Schema: tenant; Owner: postgres
--

GRANT ALL ON FUNCTION tenant.init_company_profile() TO tenant_app;


--
-- Name: FUNCTION init_demo_data(); Type: ACL; Schema: tenant; Owner: postgres
--

GRANT ALL ON FUNCTION tenant.init_demo_data() TO tenant_app;


--
-- Name: FUNCTION list_companies(); Type: ACL; Schema: tenant; Owner: postgres
--

GRANT ALL ON FUNCTION tenant.list_companies() TO tenant_app;


--
-- Name: FUNCTION list_inventory(p_company_id uuid); Type: ACL; Schema: tenant; Owner: postgres
--

GRANT ALL ON FUNCTION tenant.list_inventory(p_company_id uuid) TO tenant_app;


--
-- Name: FUNCTION list_orders(p_company_id uuid); Type: ACL; Schema: tenant; Owner: postgres
--

GRANT ALL ON FUNCTION tenant.list_orders(p_company_id uuid) TO tenant_app;


--
-- Name: FUNCTION list_products(p_company_id uuid, p_only_active boolean); Type: ACL; Schema: tenant; Owner: postgres
--

GRANT ALL ON FUNCTION tenant.list_products(p_company_id uuid, p_only_active boolean) TO tenant_app;


--
-- Name: FUNCTION list_products_full(p_company_id uuid, p_only_active boolean); Type: ACL; Schema: tenant; Owner: postgres
--

GRANT ALL ON FUNCTION tenant.list_products_full(p_company_id uuid, p_only_active boolean) TO tenant_app;


--
-- Name: FUNCTION list_products_operator(p_company_id uuid, p_only_active boolean); Type: ACL; Schema: tenant; Owner: postgres
--

GRANT ALL ON FUNCTION tenant.list_products_operator(p_company_id uuid, p_only_active boolean) TO tenant_app;


--
-- Name: FUNCTION list_products_operator_full(p_company_id uuid, p_only_active boolean); Type: ACL; Schema: tenant; Owner: postgres
--

GRANT ALL ON FUNCTION tenant.list_products_operator_full(p_company_id uuid, p_only_active boolean) TO tenant_app;


--
-- Name: FUNCTION list_sales(p_company_id uuid); Type: ACL; Schema: tenant; Owner: postgres
--

GRANT ALL ON FUNCTION tenant.list_sales(p_company_id uuid) TO tenant_app;


--
-- Name: FUNCTION list_stock_movements(p_company_id uuid, p_product_id uuid); Type: ACL; Schema: tenant; Owner: postgres
--

GRANT ALL ON FUNCTION tenant.list_stock_movements(p_company_id uuid, p_product_id uuid) TO tenant_app;


--
-- Name: FUNCTION login_universal(p_email text, p_password text); Type: ACL; Schema: tenant; Owner: postgres
--

GRANT ALL ON FUNCTION tenant.login_universal(p_email text, p_password text) TO tenant_app;


--
-- Name: FUNCTION login_user(p_company_slug text, p_email text); Type: ACL; Schema: tenant; Owner: postgres
--

GRANT ALL ON FUNCTION tenant.login_user(p_company_slug text, p_email text) TO tenant_app;


--
-- Name: FUNCTION order_set_item(p_company_id uuid, p_order_id uuid, p_product_id uuid, p_quantity integer); Type: ACL; Schema: tenant; Owner: postgres
--

GRANT ALL ON FUNCTION tenant.order_set_item(p_company_id uuid, p_order_id uuid, p_product_id uuid, p_quantity integer) TO tenant_app;


--
-- Name: FUNCTION recalculate_stock(p_company_id uuid, p_product_id uuid); Type: ACL; Schema: tenant; Owner: postgres
--

GRANT ALL ON FUNCTION tenant.recalculate_stock(p_company_id uuid, p_product_id uuid) TO tenant_app;


--
-- Name: FUNCTION register_purchase(p_company_id uuid, p_items jsonb, p_supplier text, p_notes text); Type: ACL; Schema: tenant; Owner: postgres
--

GRANT ALL ON FUNCTION tenant.register_purchase(p_company_id uuid, p_items jsonb, p_supplier text, p_notes text) TO tenant_app;


--
-- Name: FUNCTION return_sale(p_company_id uuid, p_sale_id uuid, p_reason text); Type: ACL; Schema: tenant; Owner: postgres
--

GRANT ALL ON FUNCTION tenant.return_sale(p_company_id uuid, p_sale_id uuid, p_reason text) TO tenant_app;


--
-- Name: FUNCTION seed_demo_company(p_company_id uuid); Type: ACL; Schema: tenant; Owner: postgres
--

GRANT ALL ON FUNCTION tenant.seed_demo_company(p_company_id uuid) TO tenant_app;


--
-- Name: FUNCTION set_product_image(p_product_id uuid, p_image_url text); Type: ACL; Schema: tenant; Owner: postgres
--

GRANT ALL ON FUNCTION tenant.set_product_image(p_product_id uuid, p_image_url text) TO tenant_app;


--
-- Name: FUNCTION set_product_image(p_company_id uuid, p_product_id uuid, p_image_url text); Type: ACL; Schema: tenant; Owner: postgres
--

GRANT ALL ON FUNCTION tenant.set_product_image(p_company_id uuid, p_product_id uuid, p_image_url text) TO tenant_app;


--
-- Name: FUNCTION touch_updated_at(); Type: ACL; Schema: tenant; Owner: postgres
--

GRANT ALL ON FUNCTION tenant.touch_updated_at() TO tenant_app;


--
-- Name: FUNCTION update_combo_stock(); Type: ACL; Schema: tenant; Owner: postgres
--

GRANT ALL ON FUNCTION tenant.update_combo_stock() TO tenant_app;


--
-- Name: FUNCTION update_company_profile(p_company_id uuid, p_profile_data jsonb, p_profile_stage integer, p_profile_completed boolean); Type: ACL; Schema: tenant; Owner: postgres
--

GRANT ALL ON FUNCTION tenant.update_company_profile(p_company_id uuid, p_profile_data jsonb, p_profile_stage integer, p_profile_completed boolean) TO tenant_app;


--
-- Name: FUNCTION update_product_admin(p_company_id uuid, p_product_id uuid, p_name text, p_price numeric, p_stock integer); Type: ACL; Schema: tenant; Owner: postgres
--

GRANT ALL ON FUNCTION tenant.update_product_admin(p_company_id uuid, p_product_id uuid, p_name text, p_price numeric, p_stock integer) TO tenant_app;


--
-- Name: TABLE product_metadata; Type: ACL; Schema: tenant; Owner: postgres
--

GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE tenant.product_metadata TO tenant_app;


--
-- Name: FUNCTION update_product_metadata(p_product_id uuid, p_metadata jsonb); Type: ACL; Schema: tenant; Owner: postgres
--

GRANT ALL ON FUNCTION tenant.update_product_metadata(p_product_id uuid, p_metadata jsonb) TO tenant_app;


--
-- Name: FUNCTION update_product_metadata(p_company_id uuid, p_product_id uuid, p_metadata jsonb); Type: ACL; Schema: tenant; Owner: postgres
--

GRANT ALL ON FUNCTION tenant.update_product_metadata(p_company_id uuid, p_product_id uuid, p_metadata jsonb) TO tenant_app;


--
-- Name: FUNCTION users_create(p_nombre text, p_password text); Type: ACL; Schema: tenant; Owner: postgres
--

GRANT ALL ON FUNCTION tenant.users_create(p_nombre text, p_password text) TO tenant_app;


--
-- Name: FUNCTION users_create(p_nombre text, p_password text, p_tipo_usuario text); Type: ACL; Schema: tenant; Owner: postgres
--

GRANT ALL ON FUNCTION tenant.users_create(p_nombre text, p_password text, p_tipo_usuario text) TO tenant_app;


--
-- Name: FUNCTION users_list(); Type: ACL; Schema: tenant; Owner: postgres
--

GRANT ALL ON FUNCTION tenant.users_list() TO tenant_app;


--
-- Name: FUNCTION users_update(p_user_id uuid, p_nombre text, p_password text, p_tipo_usuario text); Type: ACL; Schema: tenant; Owner: postgres
--

GRANT ALL ON FUNCTION tenant.users_update(p_user_id uuid, p_nombre text, p_password text, p_tipo_usuario text) TO tenant_app;


--
-- Name: TABLE ai_jobs; Type: ACL; Schema: tenant; Owner: postgres
--

GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE tenant.ai_jobs TO tenant_app;


--
-- Name: TABLE categories; Type: ACL; Schema: tenant; Owner: postgres
--

GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE tenant.categories TO tenant_app;


--
-- Name: TABLE companies; Type: ACL; Schema: tenant; Owner: postgres
--

GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE tenant.companies TO tenant_app;


--
-- Name: TABLE company_profile2; Type: ACL; Schema: tenant; Owner: postgres
--

GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE tenant.company_profile2 TO tenant_app;


--
-- Name: TABLE order_items; Type: ACL; Schema: tenant; Owner: postgres
--

GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE tenant.order_items TO tenant_app;


--
-- Name: TABLE purchase_items; Type: ACL; Schema: tenant; Owner: postgres
--

GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE tenant.purchase_items TO tenant_app;


--
-- Name: TABLE purchase_receipt_items; Type: ACL; Schema: tenant; Owner: postgres
--

GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE tenant.purchase_receipt_items TO tenant_app;


--
-- Name: TABLE purchase_receipts; Type: ACL; Schema: tenant; Owner: postgres
--

GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE tenant.purchase_receipts TO tenant_app;


--
-- Name: TABLE purchases; Type: ACL; Schema: tenant; Owner: postgres
--

GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE tenant.purchases TO tenant_app;


--
-- Name: TABLE sale_items; Type: ACL; Schema: tenant; Owner: postgres
--

GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE tenant.sale_items TO tenant_app;


--
-- Name: TABLE sale_returns; Type: ACL; Schema: tenant; Owner: postgres
--

GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE tenant.sale_returns TO tenant_app;


--
-- Name: TABLE sales; Type: ACL; Schema: tenant; Owner: postgres
--

GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE tenant.sales TO tenant_app;


--
-- Name: TABLE stock_movements; Type: ACL; Schema: tenant; Owner: postgres
--

GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE tenant.stock_movements TO tenant_app;


--
-- Name: TABLE subcategories; Type: ACL; Schema: tenant; Owner: postgres
--

GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE tenant.subcategories TO tenant_app;


--
-- Name: TABLE suppliers; Type: ACL; Schema: tenant; Owner: postgres
--

GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE tenant.suppliers TO tenant_app;


--
-- Name: DEFAULT PRIVILEGES FOR FUNCTIONS; Type: DEFAULT ACL; Schema: tenant; Owner: postgres
--

ALTER DEFAULT PRIVILEGES FOR ROLE postgres IN SCHEMA tenant GRANT ALL ON FUNCTIONS  TO tenant_app;


--
-- Name: DEFAULT PRIVILEGES FOR TABLES; Type: DEFAULT ACL; Schema: tenant; Owner: postgres
--

ALTER DEFAULT PRIVILEGES FOR ROLE postgres IN SCHEMA tenant GRANT SELECT,INSERT,DELETE,UPDATE ON TABLES  TO tenant_app;


--
-- PostgreSQL database dump complete
--

\unrestrict wjux4o4QpJQEK2meZPJAZ4irG4UtOjbqImNiuopGj2Mg9LuHHyll9lZ8lyWlUdJ

