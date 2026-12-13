-- queries/05_observatorio.sql — base Guadiana, esquema "observatorio"
-- Refaz em SQL a análise do pipeline monsaraz-agua-alqueva e constrói o produto do observatório:
--   1. funções de polinómios (ajuste, integral, derivada, inversão) e ajuste robusto
--   2. cada imagem com a cota oficial do dia mais próximo (até 3 dias)
--   3. curvas área–cota por albufeira, por dois métodos (passo 16 e passo 20 do pipeline)
--   4. curva oficial volume–cota (SNIRH) e comparação de áreas satélite vs oficial
--   5. série de volume a partir de UMA referência (passo 16) e erro contra o volume oficial
--   6. o produto: cota e volume estimados só a partir da área de água de cada imagem
--   7. resumo de validação: SQL vs pipeline
-- Correr TUDO de uma vez (F5 sem seleção) ou bloco a bloco. Demora ~1 minuto (as funções
-- PL/pgSQL correm o ajuste robusto para 10 albufeiras × 2 métodos).

SET ROLE gustavo;
SET search_path = observatorio, public;

-- ======================================================================================
-- 1. Funções
-- --------------------------------------------------------------------------------------
-- Um polinómio guarda-se como array de coeficientes c = {c0, c1, c2, ...} = c0 + c1·x + c2·x² + ...
-- (no PostgreSQL os arrays começam no índice 1, por isso c[i] multiplica x^(i−1)).
-- PL/pgSQL é a linguagem procedimental do PostgreSQL: ciclos, variáveis e IF dentro da base.
-- "SET search_path" na própria função: desde o PostgreSQL 17, ao criar ou atualizar uma vista
-- materializada as funções correm com um search_path "seguro" (só pg_catalog), por segurança;
-- sem isto, dentro do ajuste_robusto o PostgreSQL deixaria de encontrar a polyfit e a polyval.
-- ======================================================================================
CREATE OR REPLACE FUNCTION polyval(c float8[], x float8) RETURNS float8
LANGUAGE sql IMMUTABLE STRICT PARALLEL SAFE AS $$
  SELECT sum(c[i] * x ^ (i - 1)) FROM generate_subscripts(c, 1) AS i
$$;

CREATE OR REPLACE FUNCTION polyint(c float8[], a float8, b float8) RETURNS float8   -- ∫ de a até b
LANGUAGE sql IMMUTABLE STRICT PARALLEL SAFE AS $$
  SELECT sum(c[i] / i * (b ^ i - a ^ i)) FROM generate_subscripts(c, 1) AS i
$$;

CREATE OR REPLACE FUNCTION polyder(c float8[]) RETURNS float8[]                     -- derivada
LANGUAGE sql IMMUTABLE STRICT PARALLEL SAFE AS $$
  SELECT array_agg((i - 1) * c[i] ORDER BY i) FROM generate_subscripts(c, 1) AS i WHERE i > 1
$$;

-- Mínimos quadrados: monta as equações normais (Σx^(i+j)·c = Σy·x^i) e resolve-as por
-- eliminação de Gauss-Jordan com pivô parcial. É exatamente o polyfit do pipeline em Python.
CREATE OR REPLACE FUNCTION polyfit(x float8[], y float8[], grau int) RETURNS float8[]
LANGUAGE plpgsql IMMUTABLE STRICT SET search_path = observatorio, public AS $$
DECLARE
  n int := grau + 1;
  m float8[][];
  res float8[] := ARRAY[]::float8[];
  i int; j int; c int; r int; p int; f float8; tmp float8;
BEGIN
  m := array_fill(0::float8, ARRAY[n, n + 1]);
  FOR i IN 1..n LOOP
    FOR j IN 1..n LOOP
      m[i][j] := (SELECT sum(xx ^ (i + j - 2)) FROM unnest(x) AS xx);
    END LOOP;
    m[i][n + 1] := (SELECT sum(yy * xx ^ (i - 1)) FROM unnest(x, y) AS t(xx, yy));
  END LOOP;
  FOR c IN 1..n LOOP
    p := c;                                              -- pivô: maior valor absoluto da coluna
    FOR r IN c + 1..n LOOP
      IF abs(m[r][c]) > abs(m[p][c]) THEN p := r; END IF;
    END LOOP;
    IF p <> c THEN
      FOR j IN 1..n + 1 LOOP tmp := m[c][j]; m[c][j] := m[p][j]; m[p][j] := tmp; END LOOP;
    END IF;
    FOR r IN 1..n LOOP
      IF r <> c THEN
        f := m[r][c] / m[c][c];
        FOR j IN 1..n + 1 LOOP m[r][j] := m[r][j] - f * m[c][j]; END LOOP;
      END IF;
    END LOOP;
  END LOOP;
  FOR i IN 1..n LOOP res := res || (m[i][n + 1] / m[i][i]); END LOOP;
  RETURN res;
END $$;

-- Ajuste robusto: ajusta → calcula resíduos → rejeita os que se afastam da mediana mais de
-- k × MAD (desvio absoluto mediano, × 1,4826 para equivaler a um desvio-padrão) → volta a ajustar
-- só com os restantes, até o conjunto rejeitado deixar de mudar (máx. 20 voltas).
-- Devolve os coeficientes, todos os resíduos e, para cada ponto, se ficou (ok) ou foi rejeitado.
-- mad_min: valor mínimo do MAD. Se os dados caem exatamente sobre uma curva (MAD ≈ 0), o critério
-- de rejeição passa a depender de erros de arredondamento e o ajuste oscila sem sentido; um mínimo
-- físico (ex.: 0,001 hm³ = 1000 m³ no volume) torna o resultado estável. 0 = sem mínimo.
CREATE OR REPLACE FUNCTION ajuste_robusto(x float8[], y float8[], grau int, x0 float8, k_mad float8 DEFAULT 3.5,
                                          mad_min float8 DEFAULT 0,
                                          OUT coef float8[], OUT residuo float8[], OUT ok boolean[])
LANGUAGE plpgsql IMMUTABLE STRICT SET search_path = observatorio, public AS $$
DECLARE
  novo boolean[]; med float8; mad float8; it int;
BEGIN
  ok := array_fill(true, ARRAY[cardinality(x)]);
  FOR it IN 1..20 LOOP
    SELECT polyfit(array_agg(xx - x0), array_agg(yy), grau) INTO coef
    FROM unnest(x, y, ok) AS t(xx, yy, kk) WHERE kk;
    SELECT array_agg(yy - polyval(coef, xx - x0) ORDER BY i) INTO residuo
    FROM unnest(x, y) WITH ORDINALITY AS t(xx, yy, i);
    SELECT percentile_cont(0.5) WITHIN GROUP (ORDER BY rr) INTO med
    FROM unnest(residuo, ok) AS t(rr, kk) WHERE kk;
    SELECT greatest(1.4826 * percentile_cont(0.5) WITHIN GROUP (ORDER BY abs(rr - med)), mad_min) INTO mad
    FROM unnest(residuo, ok) AS t(rr, kk) WHERE kk;
    SELECT array_agg(abs(rr - med) <= k_mad * mad ORDER BY i) INTO novo
    FROM unnest(residuo) WITH ORDINALITY AS t(rr, i);
    EXIT WHEN novo = ok;
    ok := novo;
  END LOOP;
END $$;

-- Inverte uma curva crescente por bisseção: que x dá polyval(c, x − x0) = alvo, entre lo e hi?
CREATE OR REPLACE FUNCTION inverter(c float8[], x0 float8, alvo float8, lo float8, hi float8) RETURNS float8
LANGUAGE plpgsql IMMUTABLE STRICT SET search_path = observatorio, public AS $$
DECLARE m float8; k int;
BEGIN
  FOR k IN 1..60 LOOP
    m := (lo + hi) / 2;
    IF polyval(c, m - x0) < alvo THEN lo := m; ELSE hi := m; END IF;
  END LOOP;
  RETURN (lo + hi) / 2;
END $$;

-- Quantil "à Python": elemento de índice int(p·(n−1)) da lista ordenada (o que o pipeline usa)
CREATE OR REPLACE FUNCTION quantil(v float8[], p float8) RETURNS float8
LANGUAGE sql IMMUTABLE STRICT AS $$
  SELECT (array_agg(x ORDER BY x))[floor(p * (count(*) - 1))::int + 1] FROM unnest(v) AS x
$$;

-- ======================================================================================
-- 2. Cada imagem com a cota oficial do dia mais próximo
-- --------------------------------------------------------------------------------------
-- Procura a cota do próprio dia; se não houver, a de ±1 dia (primeiro o dia anterior), ±2, ±3.
-- O LATERAL corre a subquery para cada imagem; ORDER BY |diferença|, diferença dá essa prioridade.
-- Junta também a validação dessa cota e a qualidade do núcleo (fonte S2 se existir; senão JRC).
-- ======================================================================================
CREATE OR REPLACE VIEW v_imagem_cota AS
WITH fonte AS (           -- núcleo a usar por albufeira: Sentinel-2 (passo 17b) se existir, senão JRC
  SELECT a.id AS albufeira,
         CASE WHEN EXISTS (SELECT 1 FROM qualidade_nucleo q WHERE q.albufeira = a.id AND q.fonte = 's2')
              THEN 's2' ELSE 'jrc' END AS fonte
  FROM albufeira a
),
nucleo AS (               -- área do núcleo (1.ª data) e se é grande o bastante para servir de filtro
  SELECT DISTINCT ON (q.albufeira) q.albufeira, f.fonte, q.nucleo_ha,
         q.nucleo_ha >= CASE f.fonte WHEN 's2' THEN 2 ELSE 5 END AS filtra
  FROM qualidade_nucleo q JOIN fonte f ON f.albufeira = q.albufeira AND f.fonte = q.fonte
  ORDER BY q.albufeira, q.data
)
SELECT w.albufeira, w.data, w.indice, w.agua_ha, w.valido_ha, w.lacuna_ha,
       c.data AS data_cota, c.data - w.data AS dif_dias, c.cota_m,
       v.coerente AS cota_coerente,
       n.fonte AS nucleo_fonte, n.filtra AS nucleo_filtra, q.nucleo_agua_pct
FROM area_agua w
LEFT JOIN LATERAL (
  SELECT s.data, s.cota_m FROM snirh_diario s
  WHERE s.albufeira = w.albufeira AND s.cota_m IS NOT NULL AND abs(s.data - w.data) <= 3
  ORDER BY abs(s.data - w.data), s.data - w.data
  LIMIT 1
) c ON true
LEFT JOIN validacao_cota v ON v.albufeira = w.albufeira AND v.data = c.data
LEFT JOIN nucleo n ON n.albufeira = w.albufeira
LEFT JOIN qualidade_nucleo q ON q.albufeira = w.albufeira AND q.data = w.data AND q.fonte = n.fonte;

-- ======================================================================================
-- 3. Curvas área–cota A(h) = c0 + c1·(h−h0) + c2·(h−h0)²
-- --------------------------------------------------------------------------------------
-- Dois métodos do pipeline, lado a lado:
--   'p16_mndwi20' (passo 16): MNDWI a 20 m; datas com lacuna < 0,2 % da envolvente e com cota.
--   'p20_ndwi10'  (passo 20): NDWI a 10 m; só cotas não rejeitadas pela validação; e só imagens em
--                 que o núcleo de água aparece como água em ≥ 98 % (quando há núcleo para filtrar).
-- Os arrays (datas, cotas, áreas, ok) ficam guardados para a vista por data (v_ajuste_area_cota).
-- ======================================================================================
DROP MATERIALIZED VIEW IF EXISTS mv_curva_area_cota CASCADE;
CREATE MATERIALIZED VIEW mv_curva_area_cota AS
WITH pontos AS (
  SELECT i.albufeira, 'p16_mndwi20'::text AS metodo, i.data, i.cota_m::float8 AS h, i.agua_ha::float8 AS a
  FROM v_imagem_cota i JOIN albufeira b ON b.id = i.albufeira
  WHERE i.indice = 'mndwi20' AND i.cota_m IS NOT NULL
    AND i.lacuna_ha < 50.0 / 24596 * b.area_envolvente_ha      -- critério do pipeline: 50 ha no Alqueva
  UNION ALL
  SELECT albufeira, 'p20_ndwi10', data, cota_m, agua_ha
  FROM v_imagem_cota
  WHERE indice = 'ndwi10' AND cota_m IS NOT NULL
    AND cota_coerente IS DISTINCT FROM false                     -- cota não rejeitada
    AND (NOT nucleo_filtra OR nucleo_agua_pct >= 98)             -- filtro do núcleo
),
series AS (
  SELECT albufeira, metodo,
         array_agg(data ORDER BY data) AS datas,
         array_agg(h ORDER BY data) AS h,
         array_agg(a ORDER BY data) AS a,
         round(avg(h)::numeric, 2)::float8 AS h0
  FROM pontos GROUP BY albufeira, metodo
)
SELECT s.albufeira, s.metodo, s.h0, f.coef,
       cardinality(s.h) AS n_datas,
       (SELECT count(*) FILTER (WHERE NOT k) FROM unnest(f.ok) AS k) AS n_anomalas,
       (SELECT corr(hh, aa) FROM unnest(s.h, s.a) AS t(hh, aa)) AS r_todas,
       (SELECT corr(hh, aa) FROM unnest(s.h, s.a, f.ok) AS t(hh, aa, k) WHERE k) AS r_sem_anomalas,
       (SELECT 1 - sum(rr * rr) / sum((aa - avg_a) ^ 2)
          FROM unnest(s.a, f.residuo, f.ok) AS t(aa, rr, k),
               LATERAL (SELECT avg(a2) AS avg_a FROM unnest(s.a, f.ok) AS u(a2, k2) WHERE k2) m
         WHERE k) AS r2,
       (SELECT stddev_pop(rr) FROM unnest(f.residuo, f.ok) AS t(rr, k) WHERE k) AS dispersao_ha,
       (SELECT 100 * stddev_pop(rr) / avg(aa) FROM unnest(f.residuo, s.a, f.ok) AS t(rr, aa, k) WHERE k) AS dispersao_pct,
       (SELECT min(hh) FROM unnest(s.h, f.ok) AS t(hh, k) WHERE k) AS cota_min,
       (SELECT max(hh) FROM unnest(s.h, f.ok) AS t(hh, k) WHERE k) AS cota_max,
       s.datas, s.h, s.a, f.residuo, f.ok
FROM series s
CROSS JOIN LATERAL ajuste_robusto(s.h, s.a, 2, s.h0) AS f;

CREATE UNIQUE INDEX ON mv_curva_area_cota (albufeira, metodo);

-- Uma linha por data usada em cada curva: área observada, prevista, resíduo e se é anómala
CREATE OR REPLACE VIEW v_ajuste_area_cota AS
SELECT c.albufeira, c.metodo, t.data, t.h AS cota_m, t.a AS agua_ha,
       t.a - t.residuo AS prevista_ha, t.residuo AS residuo_ha, NOT t.ok AS anomala
FROM mv_curva_area_cota c
CROSS JOIN LATERAL unnest(c.datas, c.h, c.a, c.residuo, c.ok) AS t(data, h, a, residuo, ok);

-- ======================================================================================
-- 4. Curva oficial volume–cota V(h) do SNIRH (3.º grau, ajuste robusto)
-- --------------------------------------------------------------------------------------
-- A derivada dV/dh é a área da superfície da água: 1 hm³ por metro = 100 ha.
-- Atenção: o volume do SNIRH é calculado a partir da cota por uma tabela oficial, por isso em
-- algumas albufeiras os pontos caem quase exatamente numa curva (MAD ≈ 0). Daí o MAD mínimo.
-- Comparando A(h) do satélite com dV/dh oficial vê-se quanto o satélite subestima a área.
--   'todas'    : todos os registos com cota e volume (passo 16)
--   'validadas': sem as cotas rejeitadas pela validação (passo 20)
-- ======================================================================================
DROP MATERIALIZED VIEW IF EXISTS mv_curva_volume CASCADE;
CREATE MATERIALIZED VIEW mv_curva_volume AS
WITH pontos AS (
  SELECT s.albufeira, 'todas'::text AS registos, s.data, s.cota_m::float8 AS h, s.volume_hm3::float8 AS v
  FROM snirh_diario s JOIN albufeira a ON a.id = s.albufeira
  WHERE a.tem_volume AND s.cota_m IS NOT NULL AND s.volume_hm3 IS NOT NULL
  UNION ALL
  SELECT s.albufeira, 'validadas', s.data, s.cota_m, s.volume_hm3
  FROM snirh_diario s JOIN albufeira a ON a.id = s.albufeira
  LEFT JOIN validacao_cota v USING (albufeira, data)
  WHERE a.tem_volume AND s.cota_m IS NOT NULL AND s.volume_hm3 IS NOT NULL
    AND v.coerente IS DISTINCT FROM false
),
series AS (
  SELECT albufeira, registos,
         array_agg(data ORDER BY data) AS datas, array_agg(h ORDER BY data) AS h, array_agg(v ORDER BY data) AS v,
         round((percentile_cont(0.5) WITHIN GROUP (ORDER BY h))::numeric, 2)::float8 AS hv0
  FROM pontos GROUP BY albufeira, registos
  HAVING count(*) >= 15
)
SELECT s.albufeira, s.registos, s.hv0, f.coef,
       cardinality(s.h) AS n_registos,
       (SELECT count(*) FILTER (WHERE NOT k) FROM unnest(f.ok) AS k) AS n_anomalos,
       (SELECT min(hh) FROM unnest(s.h, f.ok) AS t(hh, k) WHERE k) AS cota_min_ok,
       (SELECT max(hh) FROM unnest(s.h, f.ok) AS t(hh, k) WHERE k) AS cota_max_ok,
       s.datas, s.h, s.v, f.ok
FROM series s
CROSS JOIN LATERAL ajuste_robusto(s.h, s.v, 3, s.hv0, 3.5, 0.001) AS f;   -- MAD mínimo 0,001 hm³

CREATE UNIQUE INDEX ON mv_curva_volume (albufeira, registos);

-- Área satélite / área oficial, na gama de cotas comum (percentis 10–90 do satélite, 2–98 oficial)
--   passo 16: média das razões em 8 cotas igualmente espaçadas; a curva oficial só é coerente
--             se a área implícita (dV/dh) crescer com a cota em todas essas 8 cotas.
CREATE OR REPLACE VIEW v_comparacao_areas AS
WITH gama AS (
  SELECT a.albufeira, a.metodo, a.coef AS ca, a.h0, v.coef AS cv, v.hv0,
         greatest(quantil((SELECT array_agg(hh) FROM unnest(a.h, a.ok) t(hh, k) WHERE k), 0.10),
                  quantil((SELECT array_agg(hh) FROM unnest(v.h, v.ok) t(hh, k) WHERE k), 0.02)) AS lo,
         least(quantil((SELECT array_agg(hh) FROM unnest(a.h, a.ok) t(hh, k) WHERE k), 0.90),
               quantil((SELECT array_agg(hh) FROM unnest(v.h, v.ok) t(hh, k) WHERE k), 0.98)) AS hi
  FROM mv_curva_area_cota a
  JOIN mv_curva_volume v ON v.albufeira = a.albufeira
   AND v.registos = CASE a.metodo WHEN 'p16_mndwi20' THEN 'todas' ELSE 'validadas' END
),
pontos AS (
  SELECT g.*, k, g.lo + (g.hi - g.lo) * k / 7.0 AS h
  FROM gama g CROSS JOIN generate_series(0, 7) AS k
  WHERE g.hi > g.lo
),
areas AS (
  SELECT albufeira, metodo, k, h,
         polyval(ca, h - h0) AS area_satelite_ha,
         polyval(polyder(cv), h - hv0) * 100 AS area_oficial_ha
  FROM pontos
)
SELECT albufeira, metodo,
       round(min(h)::numeric, 2) AS cota_de, round(max(h)::numeric, 2) AS cota_ate,
       avg(round((area_satelite_ha / area_oficial_ha)::numeric, 3)) FILTER (WHERE area_oficial_ha > 0)
         AS razao_area_satelite_oficial,     -- como o pipeline: média das razões arredondadas a 3 casas
       bool_and(area_oficial_ha > anterior) FILTER (WHERE anterior IS NOT NULL) AS curva_oficial_consistente
FROM (SELECT *, lag(area_oficial_ha) OVER (PARTITION BY albufeira, metodo ORDER BY k) AS anterior FROM areas) x
GROUP BY albufeira, metodo;

-- ======================================================================================
-- 5. Série de volume a partir de UMA referência (método do passo 16)
-- --------------------------------------------------------------------------------------
-- V(h) = V_ref + ∫ A(z) dz entre h_ref e h  (÷100: ha·m → hm³)
-- A referência é o registo oficial (não anómalo, dentro da gama de cotas da curva) com a cota mais
-- próxima da mediana das cotas da curva. Depois compara-se com o volume oficial de cada dia.
-- ======================================================================================
CREATE OR REPLACE VIEW v_serie_volume_referencia AS
WITH base AS (
  SELECT a.albufeira, a.coef AS ca, a.h0, a.cota_min, a.cota_max,
         (SELECT percentile_cont(0.5) WITHIN GROUP (ORDER BY hh) FROM unnest(a.h, a.ok) t(hh, k) WHERE k) AS h_med,
         v.datas, v.h, v.v, v.ok
  FROM mv_curva_area_cota a
  JOIN mv_curva_volume v ON v.albufeira = a.albufeira AND v.registos = 'todas'
  WHERE a.metodo = 'p16_mndwi20'
),
registos AS (
  SELECT b.albufeira, b.ca, b.h0, b.h_med, t.i, t.data, t.h, t.v,
         t.ok AND t.h BETWEEN b.cota_min AND b.cota_max AS dentro
  FROM base b CROSS JOIN LATERAL unnest(b.datas, b.h, b.v, b.ok) WITH ORDINALITY AS t(data, h, v, ok, i)
),
referencia AS (
  SELECT DISTINCT ON (albufeira) albufeira, data AS data_ref, h AS h_ref, v AS v_ref
  FROM registos WHERE dentro
  ORDER BY albufeira, abs(h - h_med), i
)
SELECT r.albufeira, r.data, r.h AS cota_m, r.v AS volume_oficial_hm3,
       f.v_ref + polyint(r.ca, f.h_ref - r.h0, r.h - r.h0) / 100 AS volume_satelite_hm3,
       r.dentro, f.data_ref
FROM registos r JOIN referencia f USING (albufeira);

-- ======================================================================================
-- 6. O PRODUTO DO OBSERVATÓRIO: cota e volume a partir só da área de água
-- --------------------------------------------------------------------------------------
-- É o que o observatório faz quando chega uma imagem nova e ainda não se sabe a cota:
--   área da imagem (NDWI10, que passou o filtro do núcleo)
--     → cota, invertendo a curva área–cota (método p20)
--     → volume, pela curva oficial V(h) do SNIRH.
-- A cota e o volume oficiais desse dia ficam ao lado, para medir o erro.
-- Nota: aqui a curva foi ajustada com TODAS as datas (erro "dentro da amostra"). O pipeline
-- mede também o erro deixando um ano de fora, que é mais exigente (controlo_pipeline).
-- ======================================================================================
DROP MATERIALIZED VIEW IF EXISTS mv_volume_satelite CASCADE;
CREATE MATERIALIZED VIEW mv_volume_satelite AS
WITH img AS (
  SELECT i.albufeira, i.data, i.agua_ha, i.cota_m AS cota_oficial_m, i.data_cota
  FROM v_imagem_cota i
  WHERE i.indice = 'ndwi10' AND (NOT i.nucleo_filtra OR i.nucleo_agua_pct >= 98)
),
est AS (
  SELECT g.albufeira, g.data, g.agua_ha, g.cota_oficial_m, g.data_cota,
         inverter(c.coef, c.h0, g.agua_ha,
                  coalesce(v.cota_min_ok, c.cota_min) - 1, coalesce(v.cota_max_ok, c.cota_max) + 1) AS cota_estimada_m,
         v.coef AS cv, v.hv0
  FROM img g
  JOIN mv_curva_area_cota c ON c.albufeira = g.albufeira AND c.metodo = 'p20_ndwi10'
  LEFT JOIN mv_curva_volume v ON v.albufeira = g.albufeira AND v.registos = 'validadas'
)
SELECT e.albufeira, e.data, e.agua_ha,
       e.cota_estimada_m, e.cota_oficial_m,
       polyval(e.cv, e.cota_estimada_m - e.hv0) AS volume_estimado_hm3,
       s.volume_hm3 AS volume_oficial_hm3,
       -- o volume oficial também tem erros (ex.: Alqueva, 2021-07-18: 25 hm³ num dia com ~3500):
       -- só conta para medir o erro se não foi rejeitado no ajuste da curva oficial V(h)
       s.volume_hm3 IS NOT NULL AND coalesce(o.ok, false) AS volume_oficial_valido
FROM est e
LEFT JOIN snirh_diario s ON s.albufeira = e.albufeira AND s.data = e.data_cota
LEFT JOIN (SELECT v.albufeira, t.data, t.ok
           FROM mv_curva_volume v CROSS JOIN LATERAL unnest(v.datas, v.ok) AS t(data, ok)
           WHERE v.registos = 'todas') o ON o.albufeira = e.albufeira AND o.data = e.data_cota;

CREATE UNIQUE INDEX ON mv_volume_satelite (albufeira, data);

-- Erro do produto por albufeira: cota estimada vs oficial, volume estimado vs oficial (válido)
CREATE OR REPLACE VIEW v_erro_volume_satelite AS
SELECT albufeira,
       count(*)                                                          AS imagens,
       round(avg(abs(cota_estimada_m - cota_oficial_m))::numeric, 2)     AS erro_medio_cota_m,
       count(*) FILTER (WHERE volume_oficial_valido)                     AS imagens_com_volume,
       round(sqrt(avg((volume_estimado_hm3 - volume_oficial_hm3) ^ 2)
                  FILTER (WHERE volume_oficial_valido))::numeric, 2)      AS rmse_volume_hm3,
       round((100 * sqrt(avg((volume_estimado_hm3 - volume_oficial_hm3) ^ 2) FILTER (WHERE volume_oficial_valido))
              / avg(volume_oficial_hm3) FILTER (WHERE volume_oficial_valido))::numeric, 1) AS rmse_pct_volume_medio
FROM mv_volume_satelite
GROUP BY albufeira;

-- Estado mais recente de cada albufeira, com a geometria (para o mapa no ArcGIS Pro)
DROP MATERIALIZED VIEW IF EXISTS mv_estado_albufeiras CASCADE;
CREATE MATERIALIZED VIEW mv_estado_albufeiras AS
SELECT row_number() OVER (ORDER BY a.id)::int AS id,
       a.id AS albufeira, a.nome, u.data AS ultima_imagem, round(u.agua_ha::numeric, 1) AS agua_ha,
       round(u.cota_estimada_m::numeric, 2) AS cota_estimada_m,
       round(u.volume_estimado_hm3::numeric, 1) AS volume_estimado_hm3,
       round(u.volume_oficial_hm3::numeric, 1) AS volume_oficial_hm3,
       round(u.cota_oficial_m::numeric, 2) AS cota_oficial_m,
       round((100 * u.agua_ha / a.area_envolvente_ha)::numeric, 1) AS pct_envolvente_com_agua,
       a.envolvente AS geom
FROM albufeira a
LEFT JOIN LATERAL (SELECT * FROM mv_volume_satelite v WHERE v.albufeira = a.id ORDER BY v.data DESC LIMIT 1) u ON true;

CREATE UNIQUE INDEX ON mv_estado_albufeiras (id);
CREATE INDEX ON mv_estado_albufeiras USING gist (geom);

-- ======================================================================================
-- 7. Resumo de validação: SQL vs pipeline Python
-- ======================================================================================
CREATE OR REPLACE VIEW v_resumo_observatorio AS
SELECT c.albufeira,
       -- passo 16 (MNDWI20)
       p.n_datas                                AS p16_datas,         k.datas_utilizaveis  AS p16_datas_pipeline,
       p.n_anomalas                             AS p16_anomalas,      k.datas_anomalas     AS p16_anomalas_pipeline,
       round(p.r_sem_anomalas::numeric, 3)      AS p16_r,             k.r_sem_anomalas     AS p16_r_pipeline,
       round(p.coef[1]::numeric, 4)             AS p16_c0,            k.curva_c0           AS p16_c0_pipeline,
       round(ca.razao_area_satelite_oficial::numeric, 3) AS p16_razao, k.razao_area_satelite_oficial AS p16_razao_pipeline,
       round(sv.rmse::numeric, 2)               AS p16_rmse_hm3,      k.serie_rmse_hm3     AS p16_rmse_pipeline,
       -- passo 20 (NDWI10 + núcleo)
       q.n_datas                                AS p20_datas,         k.ndwi10_datas_apos_filtro AS p20_datas_pipeline,
       round(q.r_todas::numeric, 3)             AS p20_r,             k.ndwi10_r_apos_filtro     AS p20_r_pipeline,
       (p.n_datas = k.datas_utilizaveis AND p.n_anomalas = k.datas_anomalas
        AND round(p.r_sem_anomalas::numeric, 3) = k.r_sem_anomalas
        AND round(p.coef[1]::numeric, 4) = k.curva_c0
        AND (k.razao_area_satelite_oficial IS NULL OR round(ca.razao_area_satelite_oficial::numeric, 3) = k.razao_area_satelite_oficial)
        AND (k.serie_rmse_hm3 IS NULL OR round(sv.rmse::numeric, 2) = k.serie_rmse_hm3)
        AND q.n_datas = k.ndwi10_datas_apos_filtro
        AND round(q.r_todas::numeric, 3) = k.ndwi10_r_apos_filtro) AS confere
FROM controlo_pipeline c
JOIN controlo_pipeline k USING (albufeira)
JOIN mv_curva_area_cota p ON p.albufeira = c.albufeira AND p.metodo = 'p16_mndwi20'
JOIN mv_curva_area_cota q ON q.albufeira = c.albufeira AND q.metodo = 'p20_ndwi10'
LEFT JOIN v_comparacao_areas ca ON ca.albufeira = c.albufeira AND ca.metodo = 'p16_mndwi20'
LEFT JOIN (SELECT albufeira, sqrt(avg((volume_satelite_hm3 - volume_oficial_hm3) ^ 2)) AS rmse
           FROM v_serie_volume_referencia WHERE dentro GROUP BY albufeira) sv ON sv.albufeira = c.albufeira;


-- '--- Validação: SQL vs pipeline (confere = true quando tudo bate)'
SELECT * FROM v_resumo_observatorio ORDER BY albufeira;
-- '--- Produto: erro da cota e do volume estimados só a partir da área de água'
SELECT * FROM v_erro_volume_satelite ORDER BY albufeira;

RESET ROLE;
