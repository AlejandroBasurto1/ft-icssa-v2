-- ============================================================================
-- FT ICSSA v2.0 - Esquema de Base de Datos y Seguridad Blindada (Supabase)
-- Proyecto: Mexcobre (6,852+ activos) | Autor: Alejandro Basurto (2026)
-- ============================================================================

CREATE EXTENSION IF NOT EXISTS pgcrypto;

-- 1. Catálogo de Áreas y Subáreas / Centros de Costos
CREATE TABLE IF NOT EXISTS public.ubicaciones_icssa (
    id SERIAL PRIMARY KEY,
    area_codigo TEXT NOT NULL,
    area_nombre TEXT NOT NULL,
    subarea_codigo TEXT NOT NULL UNIQUE,
    subarea_nombre TEXT NOT NULL,
    activo BOOLEAN DEFAULT TRUE
);

INSERT INTO public.ubicaciones_icssa (area_codigo, area_nombre, subarea_codigo, subarea_nombre)
VALUES
    ('01', 'Mexcobre', 'CC', 'Colonia La Caridad'),
    ('01', 'Mexcobre', 'PF', 'Planta Fundición'),
    ('01', 'Mexcobre', 'PA', 'Planta Alambrón'),
    ('01', 'Mexcobre', 'AB', 'Colonia El Abanico')
ON CONFLICT (subarea_codigo) DO NOTHING;

-- 2. Contadores atómicos para folios SNA (CC-SNA-0001, PF-SNA-0001, PA-SNA-0001)
CREATE TABLE IF NOT EXISTS public.secuencias_sna (
    subarea_codigo TEXT PRIMARY KEY REFERENCES public.ubicaciones_icssa(subarea_codigo),
    ultimo_consecutivo INTEGER NOT NULL DEFAULT 0
);

INSERT INTO public.secuencias_sna (subarea_codigo, ultimo_consecutivo)
VALUES ('CC', 0), ('PF', 0), ('PA', 0), ('AB', 0)
ON CONFLICT (subarea_codigo) DO NOTHING;

CREATE OR REPLACE FUNCTION public.generar_folio_sna(p_subarea_codigo TEXT)
RETURNS TEXT
LANGUAGE plpgsql
SECURITY DEFINER
AS $$
DECLARE
    v_nuevo INTEGER;
    v_prefijo TEXT;
BEGIN
    v_prefijo := UPPER(TRIM(p_subarea_codigo));
    IF v_prefijo IS NULL OR v_prefijo = '' THEN
        RAISE EXCEPTION 'El Centro de Costos / Subárea es obligatorio para generar folio SNA';
    END IF;

    INSERT INTO public.secuencias_sna (subarea_codigo, ultimo_consecutivo)
    VALUES (v_prefijo, 1)
    ON CONFLICT (subarea_codigo)
    DO UPDATE SET ultimo_consecutivo = public.secuencias_sna.ultimo_consecutivo + 1
    RETURNING ultimo_consecutivo INTO v_nuevo;

    RETURN v_prefijo || '-SNA-' || LPAD(v_nuevo::TEXT, 4, '0');
END;
$$;

-- 3. Perfiles y Roles reales vinculados a Supabase Auth
CREATE TABLE IF NOT EXISTS public.perfiles_icssa (
    user_id UUID PRIMARY KEY REFERENCES auth.users(id) ON DELETE CASCADE,
    nombre_usuario TEXT NOT NULL UNIQUE,
    rol TEXT NOT NULL CHECK (rol IN ('usuario', 'supervisor')),
    activo BOOLEAN NOT NULL DEFAULT TRUE
);

-- 4. Tabla principal de Activos
CREATE TABLE IF NOT EXISTS public.activos_icssa (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    numero_activo TEXT NOT NULL UNIQUE,
    es_sna BOOLEAN NOT NULL DEFAULT FALSE,
    area TEXT NOT NULL,
    subarea TEXT NOT NULL,
    tipo_catalogo TEXT,
    tipo_real_sitio TEXT NOT NULL DEFAULT 'Equipo Industrial',
    descripcion TEXT,
    calle TEXT,
    num_ext_int TEXT,
    mz_lote TEXT,
    estado_operativo TEXT NOT NULL DEFAULT 'Bueno'
        CHECK (estado_operativo IN ('Nuevo', 'Bueno', 'Regular', 'Malo', 'Baja')),
    latitud DOUBLE PRECISION,
    longitud DOUBLE PRECISION,
    estatus_levantamiento TEXT NOT NULL DEFAULT 'PENDIENTE'
        CHECK (estatus_levantamiento IN ('PENDIENTE', 'INCOMPLETO', 'COMPLETADO')),
    fotos JSONB NOT NULL DEFAULT '{}'::jsonb,
    levantado_por TEXT,
    rol_usuario TEXT,
    fecha_levantamiento TIMESTAMPTZ,
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    CONSTRAINT chk_area_no_vacia CHECK (LENGTH(TRIM(area)) > 0),
    CONSTRAINT chk_subarea_no_vacia CHECK (LENGTH(TRIM(subarea)) > 0)
);

CREATE INDEX IF NOT EXISTS idx_activos_numero ON public.activos_icssa (numero_activo);
CREATE INDEX IF NOT EXISTS idx_activos_subarea ON public.activos_icssa (subarea);
CREATE INDEX IF NOT EXISTS idx_activos_estatus ON public.activos_icssa (estatus_levantamiento);

CREATE OR REPLACE FUNCTION public.fn_proteger_y_actualizar_activo()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
AS $$
DECLARE
    v_total_fotos INTEGER;
    v_es_supervisor BOOLEAN := FALSE;
BEGIN
    SELECT EXISTS (
        SELECT 1 FROM public.perfiles_icssa p
        WHERE p.user_id = auth.uid() AND p.rol = 'supervisor' AND p.activo = true
    ) INTO v_es_supervisor;

    IF TG_OP = 'UPDATE' AND OLD.estatus_levantamiento = 'COMPLETADO' AND NOT v_es_supervisor THEN
        RAISE EXCEPTION 'Este activo ya está COMPLETADO y bloqueado. Solo el Supervisor puede modificarlo.';
    END IF;

    IF TG_OP = 'UPDATE' AND OLD.levantado_por IS NOT NULL AND NOT v_es_supervisor THEN
        NEW.levantado_por := OLD.levantado_por;
        NEW.fecha_levantamiento := OLD.fecha_levantamiento;
    END IF;

    NEW.updated_at := NOW();
    SELECT COUNT(*) INTO v_total_fotos FROM jsonb_object_keys(COALESCE(NEW.fotos, '{}'::jsonb));

    IF v_total_fotos >= 4 AND (NEW.fotos ? 'ACT') THEN
        NEW.estatus_levantamiento := 'COMPLETADO';
    ELSIF v_total_fotos > 0 OR NEW.levantado_por IS NOT NULL THEN
        NEW.estatus_levantamiento := 'INCOMPLETO';
    ELSE
        NEW.estatus_levantamiento := 'PENDIENTE';
    END IF;

    RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_activos_estatus ON public.activos_icssa;
CREATE TRIGGER trg_activos_estatus
BEFORE INSERT OR UPDATE ON public.activos_icssa
FOR EACH ROW
EXECUTE FUNCTION public.fn_proteger_y_actualizar_activo();

-- 5. Políticas Row Level Security (RLS)
ALTER TABLE public.ubicaciones_icssa ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.secuencias_sna ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.activos_icssa ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.perfiles_icssa ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Lectura autenticada ubicaciones" ON public.ubicaciones_icssa;
CREATE POLICY "Lectura autenticada ubicaciones"
ON public.ubicaciones_icssa FOR SELECT TO authenticated USING (true);

DROP POLICY IF EXISTS "Lectura autenticada activos" ON public.activos_icssa;
CREATE POLICY "Lectura autenticada activos"
ON public.activos_icssa FOR SELECT TO authenticated USING (true);

DROP POLICY IF EXISTS "Insercion autenticada activos" ON public.activos_icssa;
CREATE POLICY "Insercion autenticada activos"
ON public.activos_icssa FOR INSERT TO authenticated WITH CHECK (true);

DROP POLICY IF EXISTS "Actualizacion autenticada activos" ON public.activos_icssa;
CREATE POLICY "Actualizacion autenticada activos"
ON public.activos_icssa FOR UPDATE TO authenticated USING (true) WITH CHECK (true);

DROP POLICY IF EXISTS "Eliminacion solo supervisor" ON public.activos_icssa;
CREATE POLICY "Eliminacion solo supervisor"
ON public.activos_icssa FOR DELETE TO authenticated
USING (
    EXISTS (
        SELECT 1 FROM public.perfiles_icssa p
        WHERE p.user_id = auth.uid() AND p.rol = 'supervisor' AND p.activo = true
    )
);

DROP POLICY IF EXISTS "Lectura perfil propio" ON public.perfiles_icssa;
CREATE POLICY "Lectura perfil propio"
ON public.perfiles_icssa FOR SELECT TO authenticated USING (user_id = auth.uid());

-- 6. Storage inmutable ('fotos-icssa')
INSERT INTO storage.buckets (id, name, public)
VALUES ('fotos-icssa', 'fotos-icssa', true)
ON CONFLICT (id) DO NOTHING;

DROP POLICY IF EXISTS "Subida fotos autenticados" ON storage.objects;
CREATE POLICY "Subida fotos autenticados"
ON storage.objects FOR INSERT TO authenticated
WITH CHECK (bucket_id = 'fotos-icssa');

DROP POLICY IF EXISTS "Lectura fotos publico controlado" ON storage.objects;
CREATE POLICY "Lectura fotos publico controlado"
ON storage.objects FOR SELECT TO public
USING (bucket_id = 'fotos-icssa');

-- 7. Creación de cuentas reales en Supabase Auth
DO $$
DECLARE
    i INTEGER;
    v_uid UUID;
    v_email TEXT;
    v_nombre TEXT;
BEGIN
    FOR i IN 1..10 LOOP
        v_email := 'usuario' || i || '@icssa.mx';
        v_nombre := 'Usuario ' || i;
        SELECT id INTO v_uid FROM auth.users WHERE email = v_email;
        IF v_uid IS NULL THEN
            v_uid := gen_random_uuid();
            INSERT INTO auth.users (
                id, instance_id, email, encrypted_password, email_confirmed_at,
                raw_app_meta_data, raw_user_meta_data, created_at, updated_at, role, aud
            ) VALUES (
                v_uid, '00000000-0000-0000-0000-000000000000', v_email,
                crypt('12345', gen_salt('bf')), NOW(),
                '{"provider":"email","providers":["email"]}'::jsonb,
                jsonb_build_object('nombre', v_nombre, 'rol', 'usuario'),
                NOW(), NOW(), 'authenticated', 'authenticated'
            );
        END IF;
        INSERT INTO public.perfiles_icssa (user_id, nombre_usuario, rol, activo)
        VALUES (v_uid, v_nombre, 'usuario', true)
        ON CONFLICT (user_id) DO NOTHING;
    END LOOP;

    v_email := 'supervisor@icssa.mx';
    SELECT id INTO v_uid FROM auth.users WHERE email = v_email;
    IF v_uid IS NULL THEN
        v_uid := gen_random_uuid();
        INSERT INTO auth.users (
            id, instance_id, email, encrypted_password, email_confirmed_at,
            raw_app_meta_data, raw_user_meta_data, created_at, updated_at, role, aud
        ) VALUES (
            v_uid, '00000000-0000-0000-0000-000000000000', v_email,
            crypt('A290280B', gen_salt('bf')), NOW(),
            '{"provider":"email","providers":["email"]}'::jsonb,
            '{"nombre":"Supervisor","rol":"supervisor"}'::jsonb,
            NOW(), NOW(), 'authenticated', 'authenticated'
        );
    END IF;
    INSERT INTO public.perfiles_icssa (user_id, nombre_usuario, rol, activo)
    VALUES (v_uid, 'Supervisor', 'supervisor', true)
    ON CONFLICT (user_id) DO NOTHING;
END;
$$;
