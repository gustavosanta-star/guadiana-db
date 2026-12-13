-- 05_transferir_observatorio.sql — staging → observatorio
-- Converte tipos, lê os GeoJSON/JSON (guardados linha a linha em staging.obs_json), reprojeta de
-- WGS84 (EPSG:4326) para ETRS89 / UTM 29N (EPSG:25829) e aplica as chaves. Tudo numa transação.

\set ON_ERROR_STOP on
SET client_min_messages = warning;
BEGIN;

TRUNCATE observatorio.qualidade_nucleo, observatorio.area_agua, observatorio.imagem_s2,
         observatorio.validacao_cota, observatorio.snirh_diario, observatorio.controlo_pipeline,
         observatorio.albufeira;

CREATE OR REPLACE FUNCTION observatorio.multipoligono_valido(g geometry)
RETURNS geometry LANGUAGE sql IMMUTABLE STRICT PARALLEL SAFE AS $$
  SELECT ST_Multi(ST_CollectionExtract(
           CASE WHEN ST_IsValid(g) THEN g ELSE ST_MakeValid(g) END, 3))
$$;

-- Os ficheiros JSON foram carregados linha a linha; voltam a juntar-se pela ordem de leitura (n)
CREATE TEMP TABLE docs ON COMMIT DROP AS
SELECT albufeira, tipo, string_agg(linha, E'\n' ORDER BY n)::jsonb AS doc
FROM staging.obs_json
GROUP BY albufeira, tipo;

-- ---------------------------------------------------------------- albufeiras
INSERT INTO observatorio.albufeira (id, nome, codigo_snirh, site_snirh, tem_volume, area_envolvente_ha,
                                    estacao, envolvente, nucleo, nucleo_periodo, nucleo_erosao_m)
SELECT a->>'id', a->>'nome', a->>'codigo', a->>'site', (a->>'volume')::boolean,
       e.area_envolvente_ha::numeric,
       ST_Transform(ST_SetSRID(ST_MakePoint((a->>'lon')::float8, (a->>'lat')::float8), 4326), 25829),
       observatorio.multipoligono_valido(
         ST_Transform(ST_SetSRID(ST_GeomFromGeoJSON(env.doc->'features'->0->'geometry'), 4326), 25829)),
       observatorio.multipoligono_valido(
         ST_Transform(ST_SetSRID(ST_GeomFromGeoJSON(nuc.doc->'features'->0->'geometry'), 4326), 25829)),
       nuc.doc->'features'->0->'properties'->>'periodo',
       (nuc.doc->'features'->0->'properties'->>'erosao_m')::int
FROM docs cfg
CROSS JOIN LATERAL jsonb_array_elements(cfg.doc->'albufeiras') AS a
JOIN docs env ON env.albufeira = a->>'id' AND env.tipo = 'envolvente'
LEFT JOIN docs nuc ON nuc.albufeira = a->>'id' AND nuc.tipo = 'nucleo'
LEFT JOIN staging.obs_envolventes e ON e.id = a->>'id'
WHERE cfg.tipo = 'albufeiras';

-- ---------------------------------------------------------------- SNIRH
INSERT INTO observatorio.snirh_diario
SELECT albufeira, data::date, NULLIF(cota_m, '')::numeric,
       NULLIF(volume_dam3, '')::numeric / 1000,          -- dam³ (mil m³) → hm³ (milhões de m³)
       NULLIF(n_registos_cota, '')::int
FROM staging.obs_snirh;

INSERT INTO observatorio.validacao_cota
SELECT albufeira, data::date,
       CASE cota_coerente WHEN 'sim' THEN true WHEN 'nao' THEN false END,
       NULLIF(verificada_por, '')
FROM staging.obs_validacao
WHERE (albufeira, data::date) IN (SELECT albufeira, data FROM observatorio.snirh_diario);

-- ---------------------------------------------------------------- Sentinel-2
INSERT INTO observatorio.imagem_s2
SELECT albufeira, data::date, n_granulos::int FROM staging.obs_area;

INSERT INTO observatorio.area_agua
SELECT albufeira, data::date, 'mndwi20', agua_ha::numeric, valido_ha::numeric, lacuna_ha::numeric
FROM staging.obs_area
UNION ALL
SELECT albufeira, data::date, 'ndwi10', agua_ha::numeric, valido_ha::numeric, lacuna_ha::numeric
FROM staging.obs_area10;

INSERT INTO observatorio.qualidade_nucleo
SELECT albufeira, data::date, 'jrc', nucleo_ha::numeric, nucleo_valido_pct::numeric, NULLIF(nucleo_agua_pct, '')::numeric
FROM staging.obs_qualidade
UNION ALL
SELECT albufeira, data::date, 's2', nucleo_ha::numeric, nucleo_valido_pct::numeric, NULLIF(nucleo_agua_pct, '')::numeric
FROM staging.obs_qualidade_s2;

-- ---------------------------------------------------------------- controlo (resumo.json do pipeline)
INSERT INTO observatorio.controlo_pipeline
SELECT albufeira,
       (doc->>'datas_total')::int, (doc->>'datas_utilizaveis')::int, (doc->>'datas_anomalas')::int,
       (doc->>'r_todas')::numeric, (doc->>'r_sem_anomalas')::numeric, (doc->>'r2_quadratico')::numeric,
       (doc->>'dispersao_ha')::numeric,
       (doc->'curva'->>'h0')::numeric,
       (doc->'curva'->'c'->>0)::numeric, (doc->'curva'->'c'->>1)::numeric, (doc->'curva'->'c'->>2)::numeric,
       (doc->>'razao_area_satelite_oficial')::numeric,
       (doc->>'curva_oficial_consistente')::boolean,
       (doc->>'serie_referencia')::date,
       (doc->>'serie_rmse_hm3')::numeric,
       (doc->>'serie_rmse_pct_volume_medio')::numeric
FROM docs WHERE tipo = 'resumo';

UPDATE observatorio.controlo_pipeline c
SET ndwi10_datas_apos_filtro  = NULLIF(t.ndwi10_datas_apos_filtro, '')::int,
    ndwi10_filtro_nucleo      = NULLIF(t.ndwi10_filtro_nucleo, '')::boolean,
    ndwi10_r_apos_filtro      = NULLIF(t.ndwi10_r_apos_filtro, '')::numeric,
    ndwi10_r_sem_anomalas     = NULLIF(t.ndwi10_r_sem_anomalas, '')::numeric,
    ndwi10_anomalas_restantes = NULLIF(t.ndwi10_anomalas_restantes, '')::int,
    ndwi10_razao_area_satelite_oficial = NULLIF(t.ndwi10_razao_area_satelite_oficial, '')::numeric,
    ndwi10_vol_rmse_pct_medio = NULLIF(t.ndwi10_vol_rmse_pct_medio, '')::numeric
FROM staging.obs_controlo10 t
WHERE t.id = c.albufeira;

COMMIT;

ANALYZE observatorio.albufeira, observatorio.snirh_diario, observatorio.validacao_cota,
        observatorio.imagem_s2, observatorio.area_agua, observatorio.qualidade_nucleo;

-- staging já não é precisa
DO $$
DECLARE t record;
BEGIN
  FOR t IN SELECT tablename FROM pg_tables WHERE schemaname = 'staging' AND tablename LIKE 'obs\_%' LOOP
    EXECUTE format('DROP TABLE staging.%I CASCADE', t.tablename);
  END LOOP;
END $$;

\echo '05_transferir_observatorio: dados no esquema observatorio (staging limpo)'
