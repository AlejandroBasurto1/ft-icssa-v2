-- ============================================================================
-- FT ICSSA v2.0 - Esquema de Base de Datos y Seguridad (Supabase PostgreSQL)
-- Proyecto: Mexcobre (6,500+ activos) | Autor: Alejandro Basurto (2026)
-- ============================================================================

CREATE EXTENSION IF NOT EXISTS pgcrypto;

-- 1. Tabla de catálogos de Áreas y Subáreas / Centros de Costos
CREATE TABLE IF NOT EXISTS public.ubicaciones_icssa (
    id SERIAL PRIMARY KEY,
    area_codigo TEXT NOT NULL,
    area_nombre TEXT NOT NULL,
    subarea_codigo TEXT NOT NULL UNIQUE, -- Ej: 'CC', 'PF', 'PA'
    subarea_nombre TEXT NOT NULL,        -- Ej: 'Colonia La Caridad', 'Planta Fundición', 'Planta Alambrón'
    activo BOOLEAN DEFAULT TRUE
);

INSERT INTO public.ubicaciones_icssa (area_codigo, area_nombre, subarea_codigo, subarea_nombre)
VALUES
    ('01', 'Mexcobre', 'CC', 'Colonia La Caridad'),
    ('01', 'Mexcobre', 'PF', 'Planta Fundición'),
    ('01', 'Mexcobre', 'PA', 'Planta Alambrón')
ON CONFLICT (subarea_codigo) DO NOTHING;

-- 2. Tabla de contadores para folios SNA (Sin Número de Activo) por Subárea / Centro de Costos
CREATE TABLE IF NOT EXISTS public.secuencias_sna (
    subarea_codigo TEXT PRIMARY KEY REFERENCES public.ubicaciones_icssa(subarea_codigo),
    ultimo_consecutivo INTEGER NOT NULL DEFAULT 0
);

INSERT INTO public.secuencias_sna (subarea_codigo, ultimo_consecutivo)
VALUES ('CC', 0), ('PF', 0), ('PA', 0)
ON CONFLICT (subarea_codigo) DO NOTHING;

-- Función atómica para generar el siguiente folio SNA sin duplicados (ej. PF-SNA-0001)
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
        RAISE EXCEPTION 'La subárea / centro de costos es obligatoria para generar folio SNA';
    END IF;

    INSERT INTO public.secuencias_sna (subarea_codigo, ultimo_consecutivo)
    VALUES (v_prefijo, 1)
    ON CONFLICT (subarea_codigo)
    DO UPDATE SET ultimo_consecutivo = public.secuencias_sna.ultimo_consecutivo + 1
    RETURNING ultimo_consecutivo INTO v_nuevo;

    RETURN v_prefijo || '-SNA-' || LPAD(v_nuevo::TEXT, 4, '0');
END;
$$;

-- 3. Tabla principal de Activos (6,500+ registros)
CREATE TABLE IF NOT EXISTS public.activos_icssa (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    numero_activo TEXT NOT NULL UNIQUE, -- Ej: '01-11000833' o 'PF-SNA-0001'
    es_sna BOOLEAN NOT NULL DEFAULT FALSE,
    area TEXT NOT NULL,                 -- Obligatorio
    subarea TEXT NOT NULL,              -- Obligatorio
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
    fotos JSONB NOT NULL DEFAULT '{}'::jsonb, -- Mapa { "ACT": "url", "FTE": "url", ... }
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

-- Trigger para actualizar fecha y calcular estatus automáticamente
CREATE OR REPLACE FUNCTION public.fn_actualizar_estatus_activo()
RETURNS TRIGGER
LANGUAGE plpgsql
AS $$
DECLARE
    v_total_fotos INTEGER;
BEGIN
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
EXECUTE FUNCTION public.fn_actualizar_estatus_activo();

-- 4. Control de Perfiles y Roles (Usuario 1-10 y Supervisor)
CREATE TABLE IF NOT EXISTS public.perfiles_icssa (
    user_id UUID PRIMARY KEY REFERENCES auth.users(id) ON DELETE CASCADE,
    nombre_usuario TEXT NOT NULL UNIQUE, -- 'Usuario 1' .. 'Usuario 10', 'Supervisor'
    rol TEXT NOT NULL CHECK (rol IN ('usuario', 'supervisor')),
    activo BOOLEAN NOT NULL DEFAULT TRUE
);

-- 5. Seguridad Row Level Security (RLS) - Cerrada al público
ALTER TABLE public.ubicaciones_icssa ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.secuencias_sna ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.activos_icssa ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.perfiles_icssa ENABLE ROW LEVEL SECURITY;

-- Solo usuarios autenticados pueden leer ubicaciones y activos
CREATE POLICY "Lectura autenticada ubicaciones"
ON public.ubicaciones_icssa FOR SELECT
TO authenticated
USING (true);

CREATE POLICY "Lectura autenticada activos"
ON public.activos_icssa FOR SELECT
TO authenticated
USING (true);

CREATE POLICY "Insercion autenticada activos"
ON public.activos_icssa FOR INSERT
TO authenticated
WITH CHECK (true);

CREATE POLICY "Actualizacion autenticada activos"
ON public.activos_icssa FOR UPDATE
TO authenticated
USING (true)
WITH CHECK (true);

-- Solo el rol Supervisor puede eliminar activos
CREATE POLICY "Eliminacion solo supervisor"
ON public.activos_icssa FOR DELETE
TO authenticated
USING (
    EXISTS (
        SELECT 1 FROM public.perfiles_icssa p
        WHERE p.user_id = auth.uid() AND p.rol = 'supervisor' AND p.activo = true
    )
);

CREATE POLICY "Lectura perfil propio"
ON public.perfiles_icssa FOR SELECT
TO authenticated
USING (user_id = auth.uid());

-- 6. Bucket de Storage para fotografías ('fotos-icssa')
INSERT INTO storage.buckets (id, name, public)
VALUES ('fotos-icssa', 'fotos-icssa', true)
ON CONFLICT (id) DO NOTHING;

CREATE POLICY "Subida fotos autenticados"
ON storage.objects FOR INSERT
TO authenticated
WITH CHECK (bucket_id = 'fotos-icssa');

CREATE POLICY "Actualizacion fotos autenticados"
ON storage.objects FOR UPDATE
TO authenticated
USING (bucket_id = 'fotos-icssa');

CREATE POLICY "Lectura fotos publico controlado"
ON storage.objects FOR SELECT
TO public
USING (bucket_id = 'fotos-icssa');
