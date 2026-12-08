# FT ICSSA v2.0 — Despliegue Rápido (GitHub + Vercel + Supabase)

1. **Subir a tu repositorio `ft-icssa-v2` en GitHub:**
   - Copia `index.html`, `manifest.json`, `sw.js` y tu archivo de logo renombrado como `logo-icssa.jpeg`.
2. **Configurar Supabase:**
   - Ejecuta `supabase_schema_rls.sql` en el **SQL Editor** de tu proyecto Supabase para crear las tablas (`activos_icssa`, `ubicaciones_icssa`, `secuencias_sna`, `perfiles_icssa`), el generador automático de folios `SNA` (`CC-SNA-0001`, `PF-SNA-0001`, `PA-SNA-0001`), el bucket `fotos-icssa` y las políticas **RLS**.
   - Reemplaza `SUPABASE_URL` y `SUPABASE_ANON_KEY` en `index.html` (o inyéctalos en el build de Vercel).
3. **Publicar en Vercel / GitHub Pages:**
   - Conecta el repositorio en Vercel o activa GitHub Pages y abre la URL desde **Windows, Android, Huawei, iPhone o iPad** para instalar como PWA.
