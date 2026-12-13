-- queries/01_exposicao.sql — base Guadiana, esquema "rotura"
-- Recalcula em SQL a exposição do cenário B1 e compara-a com os valores do projeto rotura-alqueva.
-- Abrir no Query Tool do pgAdmin (base guadiana) e correr bloco a bloco: seleciona um bloco e F5.
--
-- Valores esperados:
--   BGRI 2021 (PT): 602 subsecções | 17 968 residentes (ponderação de área) | 20 121 (limite superior)
--   JRC 2021:       PT 17 626 (até 18 824) | ES 11 205 (até 13 309)  → total ≈ 28 800
--   Catastro (ES):  2 303 edifícios | 10 762 habitações

SET ROLE gustavo;                        -- se estiveres ligado como postgres, trabalha como gustavo
SET search_path = rotura, public;

-- ======================================================================================
-- 1. Versão simples (LENTA: mais de 1 minuto)
-- --------------------------------------------------------------------------------------
-- Cruza cada subsecção com a área inundada pela rotura e reparte os residentes pela
-- fração da área da subsecção que fica inundada (população uniforme dentro da subsecção).
-- É lenta porque a área inundada é UM só polígono com milhares de vértices, ao longo de 150 km:
-- o índice GiST não ajuda (a caixa envolvente toca tudo) e cada ST_Intersection
-- tem de percorrer o polígono inteiro.
-- ======================================================================================
WITH rotura AS (
  SELECT geom FROM area_inundada WHERE tipo = 'rotura'
),
partes AS (
  SELECT b.subseccao,
         ST_Area(ST_Intersection(b.geom, r.geom)) / ST_Area(b.geom) AS fracao
  FROM bgri2021 b
  JOIN rotura r ON ST_Intersects(b.geom, r.geom)
)
SELECT count(*)                                         AS subseccoes_tocadas,
       round(sum(least(p.fracao, 1) * c.n_individuos))  AS residentes_ponderado,
       sum(c.n_individuos)                              AS residentes_limite_sup
FROM partes p
JOIN censos2021 c USING (subseccao);

-- ======================================================================================
-- 2. Preparar uma versão rápida: partir os polígonos grandes em pedaços
-- --------------------------------------------------------------------------------------
-- ST_Subdivide corta cada polígono em pedaços com no máximo 256 vértices. Os pedaços não se
-- sobrepõem, por isso a soma das interseções com os pedaços é igual à interseção com o todo.
-- Com pedaços pequenos, cada um tem uma caixa envolvente pequena e o índice GiST passa a
-- escolher só os pedaços que interessam.
-- ======================================================================================
DROP TABLE IF EXISTS area_inundada_sub CASCADE;   -- CASCADE apaga também as vistas de 02_vistas.sql (voltar a corrê-lo)
CREATE TABLE area_inundada_sub (
  id   integer GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  tipo text NOT NULL REFERENCES area_inundada (tipo),
  geom geometry(Polygon, 25829) NOT NULL
);
INSERT INTO area_inundada_sub (tipo, geom)
SELECT tipo, ST_Subdivide(geom, 256) FROM area_inundada;
CREATE INDEX ON area_inundada_sub USING gist (geom);
CREATE INDEX ON area_inundada_sub (tipo);
ANALYZE area_inundada_sub;
COMMENT ON TABLE area_inundada_sub IS 'area_inundada partida com ST_Subdivide(256) para cruzamentos rápidos';

-- Confirmação: o número de pedaços e a área total têm de ser iguais à tabela original
SELECT s.tipo, count(*) AS pedacos,
       round((sum(ST_Area(s.geom)) / 10000)::numeric, 1) AS area_ha_pedacos,
       a.area_ha AS area_ha_original
FROM area_inundada_sub s JOIN area_inundada a USING (tipo)
GROUP BY s.tipo, a.area_ha
ORDER BY a.area_ha DESC;

-- ======================================================================================
-- 3. BGRI 2021 — versão rápida (menos de 1 segundo)
-- ======================================================================================
WITH partes AS (
  SELECT b.subseccao,
         sum(ST_Area(ST_Intersection(b.geom, s.geom))) / ST_Area(b.geom) AS fracao
  FROM bgri2021 b
  JOIN area_inundada_sub s ON s.tipo = 'rotura' AND ST_Intersects(b.geom, s.geom)
  GROUP BY b.subseccao, b.geom
)
SELECT count(*)                                                     AS subseccoes_tocadas,
       round(sum(least(p.fracao, 1) * c.n_individuos))              AS residentes_ponderado,
       sum(c.n_individuos)                                          AS residentes_limite_sup,
       round(sum(least(p.fracao, 1) * c.n_individuos_65_ou_mais))   AS idosos_65_ponderado,
       round(sum(least(p.fracao, 1) * c.n_edificios_classicos))     AS edificios_ponderado
FROM partes p
JOIN censos2021 c USING (subseccao);

-- 3b. O mesmo, por concelho
WITH partes AS (
  SELECT b.subseccao,
         sum(ST_Area(ST_Intersection(b.geom, s.geom))) / ST_Area(b.geom) AS fracao
  FROM bgri2021 b
  JOIN area_inundada_sub s ON s.tipo = 'rotura' AND ST_Intersects(b.geom, s.geom)
  GROUP BY b.subseccao, b.geom
)
SELECT c.municipio_dsg                                   AS concelho,
       round(sum(least(p.fracao, 1) * c.n_individuos))   AS residentes_ponderado,
       sum(c.n_individuos)                               AS residentes_limite_sup
FROM partes p
JOIN censos2021 c USING (subseccao)
GROUP BY c.municipio_dsg
ORDER BY residentes_ponderado DESC;

-- ======================================================================================
-- 4. JRC 2021 (células de 100 m) — as duas margens
-- ======================================================================================
WITH partes AS (
  SELECT j.id, j.pais, j.pop,
         sum(ST_Area(ST_Intersection(j.geom, s.geom))) / ST_Area(j.geom) AS fracao
  FROM jrc_pop2021 j
  JOIN area_inundada_sub s ON s.tipo = 'rotura' AND ST_Intersects(j.geom, s.geom)
  GROUP BY j.id
)
SELECT coalesce(pais, 'TOTAL')                     AS pais,
       round(sum(least(fracao, 1) * pop))          AS residentes_ponderado,
       sum(pop)                                    AS residentes_limite_sup
FROM partes
GROUP BY ROLLUP (pais)
ORDER BY pais DESC;

-- ======================================================================================
-- 5. Catastro (Espanha) — edifícios cuja planta toca a área inundada
-- --------------------------------------------------------------------------------------
-- EXISTS para cada edifício contar uma só vez, mesmo que toque vários pedaços.
-- ======================================================================================
SELECT coalesce(e.mun, 'TOTAL') AS municipio,
       count(*)                 AS edificios,
       sum(e.n_viv)             AS habitacoes
FROM catastro_edificios e
WHERE EXISTS (SELECT 1 FROM area_inundada_sub s
              WHERE s.tipo = 'rotura' AND ST_Intersects(e.geom, s.geom))
GROUP BY ROLLUP (e.mun)
ORDER BY edificios DESC;

-- ======================================================================================
-- 6. Porque é que ficou rápido? Ver o plano de execução
-- --------------------------------------------------------------------------------------
-- Procura no resultado "Index Scan using area_inundada_sub_geom_idx": é o índice GiST a
-- escolher os pedaços. Compara o "Execution Time" no fim com o tempo da versão simples.
-- ======================================================================================
EXPLAIN (ANALYZE, BUFFERS)
SELECT b.subseccao, sum(ST_Area(ST_Intersection(b.geom, s.geom)))
FROM bgri2021 b
JOIN area_inundada_sub s ON s.tipo = 'rotura' AND ST_Intersects(b.geom, s.geom)
GROUP BY b.subseccao;

RESET ROLE;
