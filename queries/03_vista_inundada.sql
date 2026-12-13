-- queries/03_vista_inundada.sql — base Guadiana, esquema "rotura"
-- Exposição por subsecção, desenhada só na PARTE INUNDADA e com densidade (expostos por hectare).
-- Corrige o problema do mapa de contagens: subsecções rurais grandes e quase vazias dominavam a imagem.
-- Precisa de: area_inundada_sub (01_exposicao.sql) e mv_exposicao_bgri (02_vistas.sql).
-- Correr bloco a bloco no Query Tool (seleciona e F5), começando pelas duas linhas SET.

SET ROLE gustavo;
SET search_path = rotura, public;

-- ======================================================================================
-- 1. Vista materializada com a geometria recortada
-- ======================================================================================
DROP MATERIALIZED VIEW IF EXISTS mv_exposicao_bgri_inundada;
CREATE MATERIALIZED VIEW mv_exposicao_bgri_inundada AS
WITH recortes AS (
  -- (a) para cada par subsecção × pedaço da área inundada que se tocam,
  --     calcula o pedaço da subsecção que fica debaixo de água
  SELECT b.id,
         ST_Intersection(b.geom, s.geom) AS geom
  FROM bgri2021 b
  JOIN area_inundada_sub s ON s.tipo = 'rotura' AND ST_Intersects(b.geom, s.geom)
),
juntos AS (
  -- (b) junta os pedaços de cada subsecção num só polígono.
  --     ST_CollectionExtract(..., 3) fica só com as superfícies: quando duas geometrias se
  --     tocam só numa linha ou num ponto, a interseção devolve linhas/pontos, que não interessam.
  SELECT id,
         ST_Multi(ST_CollectionExtract(ST_Union(geom), 3)) AS geom
  FROM recortes
  GROUP BY id
)
-- (c) junta os números já calculados em mv_exposicao_bgri e calcula a densidade
SELECT m.id,
       m.subseccao,
       m.concelho,
       m.freguesia,
       m.fracao_inundada,
       m.residentes,
       m.residentes_expostos,
       m.idosos_expostos,
       round((ST_Area(j.geom) / 10000)::numeric, 2)                 AS area_inundada_ha,
       m.residentes_expostos / nullif(ST_Area(j.geom) / 10000, 0)    AS expostos_por_ha,
       j.geom::geometry(MultiPolygon, 25829)                         AS geom
FROM juntos j
JOIN mv_exposicao_bgri m USING (id)
WHERE NOT ST_IsEmpty(j.geom);

CREATE UNIQUE INDEX ON mv_exposicao_bgri_inundada (id);
CREATE INDEX ON mv_exposicao_bgri_inundada USING gist (geom);
COMMENT ON MATERIALIZED VIEW mv_exposicao_bgri_inundada IS
  'Cenário B1: parte inundada de cada subsecção BGRI, com residentes expostos e densidade (expostos/ha)';

-- ======================================================================================
-- 2. Verificações
-- --------------------------------------------------------------------------------------
-- A soma das áreas recortadas tem de dar ~22 631 ha MENOS a parte da inundação que fica fora
-- das subsecções portuguesas (margem espanhola e o próprio leito do rio): por isso fica abaixo.
-- Os residentes têm de continuar a dar 17 968 (vêm da mesma mv_exposicao_bgri).
-- ======================================================================================
SELECT count(*)                          AS subseccoes,
       round(sum(area_inundada_ha))      AS area_inundada_ha_pt,
       round(sum(residentes_expostos))   AS residentes_expostos,
       count(*) FILTER (WHERE NOT ST_IsValid(geom)) AS geometrias_invalidas
FROM mv_exposicao_bgri_inundada;

-- As 10 subsecções com maior densidade de expostos
SELECT subseccao, concelho, freguesia,
       area_inundada_ha,
       round(residentes_expostos) AS expostos,
       round(expostos_por_ha)     AS expostos_por_ha
FROM mv_exposicao_bgri_inundada
ORDER BY expostos_por_ha DESC
LIMIT 10;

RESET ROLE;
