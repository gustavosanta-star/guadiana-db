-- 03_verificacoes.sql — confirma a carga do esquema "rotura".
-- Cada linha compara o valor obtido com o esperado (valores do projeto rotura-alqueva).

\pset pager off

\echo '--- 1. Contagem de linhas'
SELECT t.tabela, t.esperado, t.obtido, (t.esperado = t.obtido) AS ok
FROM (VALUES
  ('limite_modelo',      1,      (SELECT count(*) FROM rotura.limite_modelo)),
  ('celulas_malha',      125380, (SELECT count(*) FROM rotura.celulas_malha)),
  ('area_inundada',      3,      (SELECT count(*) FROM rotura.area_inundada)),
  ('isocronas',          32355,  (SELECT count(*) FROM rotura.isocronas)),
  ('bgri2021',           3323,   (SELECT count(*) FROM rotura.bgri2021)),
  ('censos2021',         3323,   (SELECT count(*) FROM rotura.censos2021)),
  ('jrc_pop2021',        14883,  (SELECT count(*) FROM rotura.jrc_pop2021)),
  ('catastro_edificios', 11001,  (SELECT count(*) FROM rotura.catastro_edificios)),
  ('localidades',        11,     (SELECT count(*) FROM rotura.localidades)),
  ('peext_perfis',       11,     (SELECT count(*) FROM rotura.peext_perfis))
) AS t(tabela, esperado, obtido);

\echo '--- 2. SRID e tipo de geometria registados'
SELECT f_table_name AS tabela, type AS tipo, srid
FROM geometry_columns WHERE f_table_schema = 'rotura' ORDER BY 1;

\echo '--- 3. Geometrias inválidas depois da correção (tem de ser 0 em todas)'
SELECT 'isocronas' AS tabela, count(*) FILTER (WHERE NOT ST_IsValid(geom)) AS invalidas FROM rotura.isocronas
UNION ALL SELECT 'area_inundada', count(*) FILTER (WHERE NOT ST_IsValid(geom)) FROM rotura.area_inundada
UNION ALL SELECT 'bgri2021',      count(*) FILTER (WHERE NOT ST_IsValid(geom)) FROM rotura.bgri2021
UNION ALL SELECT 'catastro',      count(*) FILTER (WHERE NOT ST_IsValid(geom)) FROM rotura.catastro_edificios;

\echo '--- 4. Áreas inundadas (ha) — primeira comparação com o projeto'
SELECT a.tipo, e.esperado_ha, a.area_ha AS obtido_ha,
       abs(a.area_ha - e.esperado_ha) <= 1 AS ok
FROM rotura.area_inundada a
JOIN (VALUES ('envolvente_max', 53876), ('agua_antes', 31577), ('rotura', 22631)) AS e(tipo, esperado_ha)
  USING (tipo)
ORDER BY a.area_ha DESC;

\echo '--- 5. Totais de população carregados (antes de qualquer cruzamento)'
SELECT 'Censos 2021 (subsecções do corredor)' AS fonte, sum(n_individuos) AS residentes FROM rotura.censos2021
UNION ALL
SELECT 'JRC 2021 ' || pais, sum(pop) FROM rotura.jrc_pop2021 GROUP BY pais;
