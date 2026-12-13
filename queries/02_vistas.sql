-- queries/02_vistas.sql — base Guadiana, esquema "rotura"
-- Guarda os cálculos de exposição como VISTAS, para o ArcGIS Pro os desenhar diretamente da base.
-- Correr bloco a bloco no Query Tool do pgAdmin (seleciona o bloco e F5).
-- Precisa da tabela area_inundada_sub, criada no bloco 2 de queries/01_exposicao.sql.
--
-- VISTA (VIEW)              = uma query guardada com nome. Não guarda dados: cada vez que alguém a lê,
--                             o PostgreSQL volta a correr a query. Sempre atualizada, mas recalcula sempre.
-- VISTA MATERIALIZADA (MV)  = uma query cujo RESULTADO fica guardado em disco, como uma tabela.
--                             Ler é instantâneo; só muda quando se manda "REFRESH MATERIALIZED VIEW".
-- Para o Pro, que volta a ler a camada sempre que fazes zoom ou pan, a MV é a escolha certa:
-- o cálculo de 1,3 s faz-se uma vez, e não a cada movimento do mapa.
--
-- O que o Pro exige a uma camada vinda do PostgreSQL:
--   1) uma coluna inteira, única e sem nulos (aqui "id"), que ele usa como ObjectID;
--   2) uma só coluna de geometria, com um só tipo e um só SRID (aqui MultiPolygon, 25829).

SET ROLE gustavo;
SET search_path = rotura, public;

-- ======================================================================================
-- 1. Exposição por subsecção BGRI (Portugal) — vista materializada
-- --------------------------------------------------------------------------------------
-- Uma linha por subsecção tocada pela área inundada (602). A geometria é a subsecção inteira;
-- os números já vêm ponderados pela fração inundada. Ficam com todas as casas decimais:
-- arredondar linha a linha e depois somar faz o total fugir 1 ou 2 unidades. Arredonda-se no fim.
-- ======================================================================================
DROP MATERIALIZED VIEW IF EXISTS mv_exposicao_bgri CASCADE;
CREATE MATERIALIZED VIEW mv_exposicao_bgri AS
WITH partes AS (
  SELECT b.id,
         least(sum(ST_Area(ST_Intersection(b.geom, s.geom))) / ST_Area(b.geom), 1) AS fracao
  FROM bgri2021 b
  JOIN area_inundada_sub s ON s.tipo = 'rotura' AND ST_Intersects(b.geom, s.geom)
  GROUP BY b.id, b.geom
)
SELECT b.id,
       b.subseccao,
       c.municipio_dsg                                        AS concelho,
       c.freguesia_dsg                                        AS freguesia,
       round(p.fracao::numeric, 3)                            AS fracao_inundada,
       c.n_individuos                                         AS residentes,
       p.fracao * c.n_individuos                              AS residentes_expostos,
       p.fracao * c.n_individuos_65_ou_mais                   AS idosos_expostos,
       p.fracao * c.n_individuos_0_14                         AS criancas_expostas,
       p.fracao * c.n_edificios_classicos                     AS edificios_expostos,
       b.geom
FROM partes p
JOIN bgri2021   b USING (id)
JOIN censos2021 c USING (subseccao);

CREATE UNIQUE INDEX ON mv_exposicao_bgri (id);          -- o "ObjectID" para o Pro
CREATE INDEX ON mv_exposicao_bgri USING gist (geom);    -- desenho rápido no mapa
COMMENT ON MATERIALIZED VIEW mv_exposicao_bgri IS
  'Cenário B1: residentes, idosos, crianças e edifícios expostos por subsecção BGRI 2021 (ponderação de área)';

-- Verificação: tem de dar 602 subsecções e 17 968 residentes
SELECT count(*) AS subseccoes, round(sum(residentes_expostos)) AS residentes_expostos
FROM mv_exposicao_bgri;

-- ======================================================================================
-- 2. Exposição por concelho (Portugal) — vista materializada
-- --------------------------------------------------------------------------------------
-- Junta (ST_Union) as subsecções do corredor de cada concelho num só polígono.
-- Atenção: é a parte do concelho que está no corredor, não o concelho inteiro.
-- ST_Union devolve uma geometria "genérica", por isso força-se o tipo com ::geometry(MultiPolygon, 25829).
-- ======================================================================================
DROP MATERIALIZED VIEW IF EXISTS mv_exposicao_concelho CASCADE;
CREATE MATERIALIZED VIEW mv_exposicao_concelho AS
WITH concelhos AS (
  SELECT c.municipio, c.municipio_dsg,
         ST_Multi(ST_Union(b.geom))::geometry(MultiPolygon, 25829) AS geom
  FROM bgri2021 b
  JOIN censos2021 c USING (subseccao)
  GROUP BY c.municipio, c.municipio_dsg
),
expo AS (
  SELECT concelho,
         sum(residentes_expostos) AS residentes_expostos,
         sum(residentes)          AS residentes_limite_sup,
         sum(idosos_expostos)     AS idosos_expostos,
         sum(edificios_expostos)  AS edificios_expostos
  FROM mv_exposicao_bgri
  GROUP BY concelho
)
SELECT row_number() OVER (ORDER BY k.municipio)::int     AS id,
       k.municipio_dsg                                   AS concelho,
       coalesce(round(e.residentes_expostos), 0)         AS residentes_expostos,
       coalesce(e.residentes_limite_sup, 0)              AS residentes_limite_sup,
       coalesce(round(e.idosos_expostos), 0)             AS idosos_expostos,
       coalesce(round(e.edificios_expostos), 0)          AS edificios_expostos,
       k.geom
FROM concelhos k
LEFT JOIN expo e ON e.concelho = k.municipio_dsg;

CREATE UNIQUE INDEX ON mv_exposicao_concelho (id);
CREATE INDEX ON mv_exposicao_concelho USING gist (geom);
COMMENT ON MATERIALIZED VIEW mv_exposicao_concelho IS
  'Cenário B1: residentes expostos por concelho (parte do concelho dentro do corredor do Guadiana)';

SELECT concelho, residentes_expostos, residentes_limite_sup
FROM mv_exposicao_concelho ORDER BY residentes_expostos DESC;

-- ======================================================================================
-- 3. Exposição por célula JRC de 100 m (Portugal + Espanha) — vista materializada
-- ======================================================================================
DROP MATERIALIZED VIEW IF EXISTS mv_exposicao_jrc CASCADE;
CREATE MATERIALIZED VIEW mv_exposicao_jrc AS
WITH partes AS (
  SELECT j.id,
         least(sum(ST_Area(ST_Intersection(j.geom, s.geom))) / ST_Area(j.geom), 1) AS fracao
  FROM jrc_pop2021 j
  JOIN area_inundada_sub s ON s.tipo = 'rotura' AND ST_Intersects(j.geom, s.geom)
  GROUP BY j.id, j.geom
)
SELECT j.id,
       j.pais,
       j.pop                                          AS residentes,
       round(p.fracao::numeric, 3)                    AS fracao_inundada,
       p.fracao * j.pop                               AS residentes_expostos,
       j.geom
FROM partes p
JOIN jrc_pop2021 j USING (id);

CREATE UNIQUE INDEX ON mv_exposicao_jrc (id);
CREATE INDEX ON mv_exposicao_jrc USING gist (geom);
COMMENT ON MATERIALIZED VIEW mv_exposicao_jrc IS
  'Cenário B1: residentes expostos por célula JRC 2021 de 100 m, nas duas margens';

SELECT pais, count(*) AS celulas, round(sum(residentes_expostos)) AS residentes_expostos
FROM mv_exposicao_jrc GROUP BY pais ORDER BY pais DESC;

-- ======================================================================================
-- 4. Resumo do cenário — vista NORMAL (sem geometria)
-- --------------------------------------------------------------------------------------
-- Aqui uma vista normal chega: lê das MV (já calculadas), por isso é instantânea.
-- Compara cada número com o valor do projeto rotura-alqueva.
-- ======================================================================================
CREATE OR REPLACE VIEW v_resumo_exposicao AS
SELECT x.ordem, x.indicador, x.valor_sql, x.valor_projeto, (x.valor_sql = x.valor_projeto) AS confere
FROM (
  SELECT 1 AS ordem, 'Área inundada pela rotura (ha)' AS indicador,
         round((SELECT area_ha FROM area_inundada WHERE tipo = 'rotura')) AS valor_sql, 22631 AS valor_projeto
  UNION ALL
  SELECT 2, 'Subsecções BGRI tocadas', (SELECT count(*) FROM mv_exposicao_bgri), 602
  UNION ALL
  SELECT 3, 'Residentes expostos PT (BGRI)', (SELECT round(sum(residentes_expostos)) FROM mv_exposicao_bgri), 17968
  UNION ALL
  SELECT 4, 'Residentes expostos PT (JRC)',
         (SELECT round(sum(residentes_expostos)) FROM mv_exposicao_jrc WHERE pais = 'PT'), 17626
  UNION ALL
  SELECT 5, 'Residentes expostos ES (JRC)',
         (SELECT round(sum(residentes_expostos)) FROM mv_exposicao_jrc WHERE pais = 'ES'), 11205
  UNION ALL
  SELECT 6, 'Edifícios expostos ES (Catastro)',
         (SELECT count(*) FROM catastro_edificios e
          WHERE EXISTS (SELECT 1 FROM area_inundada_sub s
                        WHERE s.tipo = 'rotura' AND ST_Intersects(e.geom, s.geom))), 2303
) AS x;

SELECT indicador, valor_sql, valor_projeto, confere FROM v_resumo_exposicao ORDER BY ordem;

-- ======================================================================================
-- 5. Quando os dados mudarem (por ex., nova corrida do modelo e nova carga)
-- --------------------------------------------------------------------------------------
-- As MV não se atualizam sozinhas. Depois de nova carga, voltar a calcular por esta ordem
-- (a de concelho lê da de BGRI). Não é preciso correr agora.
-- ======================================================================================
-- REFRESH MATERIALIZED VIEW mv_exposicao_bgri;
-- REFRESH MATERIALIZED VIEW mv_exposicao_concelho;
-- REFRESH MATERIALIZED VIEW mv_exposicao_jrc;

RESET ROLE;
