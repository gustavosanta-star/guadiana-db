-- queries/04_analises_espaciais.sql — base Guadiana, esquema "rotura"
-- Três tipos de pergunta espacial que ainda não usámos:
--   A) ponto-em-polígono  — em que isócrona cai cada localidade?
--   B) vizinho mais próximo (KNN, operador <->) — o que está mais perto de quê?
--   C) o índice GiST em números — a mesma query com e sem índice
-- Correr bloco a bloco no Query Tool (seleciona e F5), começando pelas duas linhas SET.

SET ROLE gustavo;
SET search_path = rotura, public;

-- ======================================================================================
-- A1. Em que classe de isócrona cai cada localidade?
-- --------------------------------------------------------------------------------------
-- ST_Within(ponto, polígono) = o ponto está dentro do polígono.
-- LEFT JOIN para as localidades que não caem em nenhuma isócrona também aparecerem (com NULL).
-- Compara duas leituras do mesmo raster de chegada:
--   chegada_h  = MÍNIMO num raio de 300 m à volta do ponto (15_layouts_b1.py, FocalStatistics),
--                ou seja, a primeira vez que a água chega PERTO da localidade (normalmente no rio);
--   classe     = a isócrona NO PRÓPRIO PONTO (o centro da localidade, muitas vezes em terra mais alta).
-- Não concordarem é esperado onde o centro fica afastado do rio: a água chega primeiro à margem.
-- ======================================================================================
SELECT l.nome,
       round(l.chegada_h, 2)                        AS chegada_h_atributo,
       k.rotulo                                     AS classe_no_ponto,
       CASE WHEN l.chegada_h IS NULL OR k.classe IS NULL THEN NULL
            ELSE l.chegada_h >  coalesce(k.h_min, -1)
             AND l.chegada_h <= coalesce(k.h_max, 1e9) END AS concorda
FROM localidades l
LEFT JOIN isocronas i       ON ST_Within(l.geom, i.geom)
LEFT JOIN classe_isocrona k ON k.classe = i.classe
ORDER BY l.chegada_h NULLS LAST;

-- A2. Quantas pessoas vivem em cada classe de tempo de chegada? (o tempo para evacuar)
-- --------------------------------------------------------------------------------------
-- Cruza as células JRC expostas com as isócronas e reparte a população pela área
-- (as isócronas só existem onde a água chega e sobe pelo menos 0,3 m).
-- O total (~29 300) fica um pouco acima dos 28 831: as isócronas também cobrem zonas que já tinham
-- água antes da rotura (rio, albufeiras), que a área "rotura" exclui. As percentagens contam mais
-- do que o total.
-- É o mesmo método da ponderação, agora por classe de tempo em vez de por subsecção.
WITH partes AS (
  SELECT i.classe,
         j.residentes * ST_Area(ST_Intersection(j.geom, i.geom)) / ST_Area(j.geom) AS pessoas
  FROM mv_exposicao_jrc j
  JOIN isocronas i ON ST_Intersects(j.geom, i.geom)
)
SELECT k.rotulo AS chegada_da_onda,
       round(sum(p.pessoas)::numeric) AS residentes,
       round((100 * sum(p.pessoas) / sum(sum(p.pessoas)) OVER ())::numeric, 1) AS pct
FROM partes p
JOIN classe_isocrona k USING (classe)
GROUP BY k.classe, k.rotulo
ORDER BY k.classe;

-- ======================================================================================
-- B1. Vizinho mais próximo: as 3 localidades mais perto de cada localidade
-- --------------------------------------------------------------------------------------
-- O operador <-> devolve a distância entre geometrias e, num ORDER BY ... LIMIT,
-- usa o índice GiST para encontrar os mais próximos sem calcular a distância a todos.
-- JOIN LATERAL = "para cada linha da esquerda, corre esta subquery" (aqui: os 3 vizinhos).
-- ======================================================================================
SELECT a.nome AS localidade,
       v.nome AS vizinha,
       round((v.dist / 1000)::numeric, 1) AS distancia_km
FROM localidades a
CROSS JOIN LATERAL (
  SELECT b.nome, a.geom <-> b.geom AS dist
  FROM localidades b
  WHERE b.id <> a.id
  ORDER BY a.geom <-> b.geom
  LIMIT 3
) v
ORDER BY a.nome, v.dist;

-- B2. Distância (em linha reta) de cada localidade à barragem de Alqueva,
--     ao lado do tempo de chegada da onda: a "velocidade média" aparente da onda
SELECT l.nome,
       round((ST_Distance(l.geom, b.geom) / 1000)::numeric, 1)            AS km_da_barragem,
       round(l.chegada_h, 2)                                               AS chegada_h,
       round((ST_Distance(l.geom, b.geom) / 1000 / l.chegada_h)::numeric, 1) AS km_por_hora
FROM localidades l
CROSS JOIN (SELECT geom FROM localidades WHERE nome = 'Barragem de Alqueva') b
WHERE l.chegada_h > 0
ORDER BY km_da_barragem;
-- Nota: é distância em linha reta; o rio serpenteia, por isso a onda real percorre mais.

-- B3. Para cada localidade, a subsecção BGRI mais próxima e os seus residentes
SELECT l.nome, s.subseccao, s.concelho, s.residentes,
       round(s.dist::numeric) AS distancia_m
FROM localidades l
CROSS JOIN LATERAL (
  SELECT b.subseccao, c.municipio_dsg AS concelho, c.n_individuos AS residentes,
         l.geom <-> b.geom AS dist
  FROM bgri2021 b JOIN censos2021 c USING (subseccao)
  ORDER BY l.geom <-> b.geom
  LIMIT 1
) s
ORDER BY l.nome;
-- Localidades espanholas aparecem a quilómetros: a BGRI só cobre Portugal.

-- ======================================================================================
-- C. O índice GiST em números — células da malha a menos de 2 km de cada localidade
-- --------------------------------------------------------------------------------------
-- ST_DWithin(a, b, d) = "a e b estão a menos de d metros". Usa o índice (expande a caixa em d).
-- C1 corre com o índice. C2 apaga o índice DENTRO de uma transação, mede, e desfaz tudo
-- com ROLLBACK — o índice volta como estava. Compara o "Execution Time" no fim de cada um.
-- ======================================================================================

-- C1. Com índice
EXPLAIN (ANALYZE, BUFFERS)
SELECT l.nome, count(*) AS celulas
FROM localidades l
JOIN celulas_malha c ON ST_DWithin(l.geom, c.geom, 2000)
GROUP BY l.nome;

-- C2. Sem índice — seleciona as QUATRO linhas seguintes juntas (BEGIN até ROLLBACK) e F5
BEGIN;
DROP INDEX celulas_malha_geom_idx;
EXPLAIN (ANALYZE, BUFFERS) SELECT l.nome, count(*) FROM localidades l JOIN celulas_malha c ON ST_DWithin(l.geom, c.geom, 2000) GROUP BY l.nome;
ROLLBACK;

-- C3. Confirmar que o índice continua lá depois do ROLLBACK
SELECT indexname FROM pg_indexes WHERE schemaname = 'rotura' AND tablename = 'celulas_malha';

RESET ROLE;
