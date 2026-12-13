-- 06_verificacoes_observatorio.sql — confirma a carga do esquema "observatorio".
\pset pager off

\echo '--- 1. Linhas por albufeira (imagens, áreas por índice, dias SNIRH)'
SELECT a.id AS albufeira,
       (SELECT count(*) FROM observatorio.imagem_s2 i WHERE i.albufeira = a.id)                          AS imagens,
       (SELECT count(*) FROM observatorio.area_agua w WHERE w.albufeira = a.id AND indice = 'mndwi20')   AS mndwi20,
       (SELECT count(*) FROM observatorio.area_agua w WHERE w.albufeira = a.id AND indice = 'ndwi10')    AS ndwi10,
       (SELECT count(*) FROM observatorio.snirh_diario s WHERE s.albufeira = a.id)                       AS dias_snirh,
       (SELECT count(*) FROM observatorio.snirh_diario s WHERE s.albufeira = a.id AND volume_hm3 IS NOT NULL) AS dias_volume,
       c.datas_total AS imagens_esperadas,
       (SELECT count(*) FROM observatorio.imagem_s2 i WHERE i.albufeira = a.id) = c.datas_total AS ok
FROM observatorio.albufeira a
JOIN observatorio.controlo_pipeline c ON c.albufeira = a.id
ORDER BY a.id;

\echo '--- 2. Geometrias: SRID, validade, área da envolvente (SQL vs Earth Engine) e margem'
SELECT id AS albufeira,
       ST_SRID(envolvente) AS srid,
       ST_IsValid(envolvente) AND coalesce(ST_IsValid(nucleo), true) AS validas,
       round((ST_Area(envolvente) / 10000)::numeric, 1) AS envolvente_ha_sql,
       area_envolvente_ha AS envolvente_ha_ee,
       round((ST_Area(nucleo) / 10000)::numeric, 1) AS nucleo_ha,
       round((ST_Perimeter(envolvente) / 1000 / (ST_Area(envolvente) / 1e6))::numeric, 2) AS margem_km_por_km2,
       ST_Within(estacao, ST_Buffer(envolvente, 1000)) AS estacao_junto_da_albufeira
FROM observatorio.albufeira
ORDER BY id;

\echo '--- 3. Período coberto'
SELECT 'SNIRH' AS fonte, min(data), max(data), count(*) FROM observatorio.snirh_diario
UNION ALL
SELECT 'Sentinel-2', min(data), max(data), count(*) FROM observatorio.imagem_s2;
