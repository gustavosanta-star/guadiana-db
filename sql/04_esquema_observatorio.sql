-- 04_esquema_observatorio.sql — base Guadiana, esquema "observatorio"
-- Observatório de armazenamento das albufeiras: área de água por satélite (Sentinel-2) + cota e
-- volume oficiais (SNIRH). Dados do projeto monsaraz-agua-alqueva, 10 albufeiras, 2017–2025.
-- Cria (ou recria, vazias) as tabelas. Corre como gustavo (o script carga\02 já o faz).
--
-- Princípio (o mesmo do esquema rotura): carregam-se OBSERVAÇÕES; o que é calculado a partir
-- delas (cota do dia de cada imagem, curvas área–cota, anomalias, volume por satélite) é
-- recalculado em SQL (queries/05) e comparado com os resultados do pipeline (controlo_pipeline).

\set ON_ERROR_STOP on
SET client_min_messages = warning;

DROP TABLE IF EXISTS observatorio.qualidade_nucleo, observatorio.area_agua, observatorio.imagem_s2,
                     observatorio.validacao_cota, observatorio.snirh_diario, observatorio.albufeira,
                     observatorio.controlo_pipeline CASCADE;
DROP TABLE IF EXISTS staging.obs_json, staging.obs_snirh, staging.obs_area, staging.obs_area10,
                     staging.obs_validacao, staging.obs_qualidade, staging.obs_qualidade_s2,
                     staging.obs_envolventes, staging.obs_controlo10 CASCADE;

-- ---------------------------------------------------------------- albufeiras
CREATE TABLE observatorio.albufeira (
  id              text PRIMARY KEY,                  -- 'alqueva', 'monte_novo', ...
  nome            text NOT NULL,
  codigo_snirh    text,                              -- código da estação, ex. 24M/07A
  site_snirh      text,                              -- id interno do SNIRH
  tem_volume      boolean NOT NULL,                  -- o SNIRH publica volume para esta albufeira?
  area_envolvente_ha numeric,                        -- área da envolvente medida no Earth Engine (píxeis 20 m):
                                                     -- é a usada pelo pipeline nos critérios de lacuna
  estacao         geometry(Point, 25829),            -- localização da estação (na barragem)
  envolvente      geometry(MultiPolygon, 25829) NOT NULL,  -- extensão máxima de água (JRC) + margem
  nucleo          geometry(MultiPolygon, 25829),     -- água permanente no nível mais baixo (Sentinel-2)
  nucleo_periodo  text,
  nucleo_erosao_m integer
);
COMMENT ON TABLE observatorio.albufeira IS 'Albufeiras observadas: estação SNIRH, envolvente e núcleo de água';

-- ---------------------------------------------------------------- SNIRH (oficial)
CREATE TABLE observatorio.snirh_diario (
  albufeira       text REFERENCES observatorio.albufeira,
  data            date,
  cota_m          numeric,                           -- nível da água (m)
  volume_hm3      numeric,                           -- volume armazenado (hm³ = milhões de m³)
  n_registos_cota integer,                           -- registos do dia usados na média
  PRIMARY KEY (albufeira, data)
);
COMMENT ON TABLE observatorio.snirh_diario IS 'Cota e volume diários oficiais (SNIRH, APA I.P.)';

-- Validação da cota feita pelo pipeline (passo 20): os sensores têm derivas e saltos.
-- É um resultado derivado; fica numa tabela à parte para não se confundir com a observação.
CREATE TABLE observatorio.validacao_cota (
  albufeira      text,
  data           date,
  coerente       boolean,                            -- NULL = não foi possível verificar
  verificada_por text,                               -- 'volume', 'vizinhos', 'sem verificação'
  PRIMARY KEY (albufeira, data),
  FOREIGN KEY (albufeira, data) REFERENCES observatorio.snirh_diario
);

-- ---------------------------------------------------------------- Sentinel-2
CREATE TABLE observatorio.imagem_s2 (
  albufeira  text REFERENCES observatorio.albufeira,
  data       date,
  n_granulos integer,                                -- quadrículas S2 no mosaico do dia
  PRIMARY KEY (albufeira, data)
);
COMMENT ON TABLE observatorio.imagem_s2 IS 'Datas Sentinel-2 L2A analisadas (mosaico do dia, < 40 % de nuvens)';

CREATE TABLE observatorio.area_agua (
  albufeira text,
  data      date,
  indice    text CHECK (indice IN ('mndwi20', 'ndwi10')),
  agua_ha   numeric NOT NULL,                        -- área classificada como água
  valido_ha numeric NOT NULL,                        -- área da envolvente com dados válidos
  lacuna_ha numeric NOT NULL,                        -- área sem dados (nuvens, sombras, falhas)
  PRIMARY KEY (albufeira, data, indice),
  FOREIGN KEY (albufeira, data) REFERENCES observatorio.imagem_s2
);
COMMENT ON TABLE observatorio.area_agua IS
  'Área de água por imagem e índice: mndwi20 = MNDWI(B3,B11)>0 a 20 m (todas as datas); ndwi10 = NDWI(B3,B8)>-0,1 a 10 m (datas sem lacunas)';

CREATE TABLE observatorio.qualidade_nucleo (
  albufeira         text,
  data              date,
  fonte             text CHECK (fonte IN ('jrc', 's2')),  -- núcleo JRC (passo 17) ou Sentinel-2 (passo 17b)
  nucleo_ha         numeric,
  nucleo_valido_pct numeric,
  nucleo_agua_pct   numeric,                           -- % do núcleo vista como água: < 98 % = imagem suspeita
  PRIMARY KEY (albufeira, data, fonte),
  FOREIGN KEY (albufeira, data) REFERENCES observatorio.imagem_s2
);

-- ---------------------------------------------------------------- controlo
-- Resultados do pipeline Python (passo 16, resumo.json de cada albufeira): NÃO são usados nos
-- cálculos. Servem só para confirmar que o SQL dá o mesmo (como os 17 968 da rotura).
CREATE TABLE observatorio.controlo_pipeline (
  albufeira                   text PRIMARY KEY REFERENCES observatorio.albufeira,
  datas_total                 integer,
  datas_utilizaveis           integer,
  datas_anomalas              integer,
  r_todas                     numeric,
  r_sem_anomalas              numeric,
  r2_quadratico               numeric,
  dispersao_ha                numeric,
  curva_h0                    numeric,
  curva_c0                    numeric,
  curva_c1                    numeric,
  curva_c2                    numeric,
  razao_area_satelite_oficial numeric,
  curva_oficial_consistente   boolean,
  serie_referencia            date,
  serie_rmse_hm3              numeric,
  serie_rmse_pct_volume_medio numeric,
  -- passo 20 (NDWI a 10 m + filtro do núcleo), de resumo_fase3_ndwi10.csv
  ndwi10_datas_apos_filtro    integer,
  ndwi10_filtro_nucleo        boolean,
  ndwi10_r_apos_filtro        numeric,
  ndwi10_r_sem_anomalas       numeric,
  ndwi10_anomalas_restantes   integer,
  ndwi10_razao_area_satelite_oficial numeric,
  ndwi10_vol_rmse_pct_medio   numeric
);

-- ---------------------------------------------------------------- índices
CREATE INDEX ON observatorio.albufeira USING gist (envolvente);
CREATE INDEX ON observatorio.albufeira USING gist (nucleo);
CREATE INDEX ON observatorio.albufeira USING gist (estacao);
CREATE INDEX ON observatorio.area_agua (indice);

-- ---------------------------------------------------------------- staging (tudo texto)
CREATE TABLE staging.obs_json (n bigint GENERATED ALWAYS AS IDENTITY, albufeira text, tipo text, linha text);
CREATE TABLE staging.obs_snirh (data text, cota_m text, n_registos_cota text, volume_dam3 text, albufeira text);
CREATE TABLE staging.obs_area (data text, agua_ha text, valido_ha text, lacuna_ha text, lacuna_pct text,
                               n_granulos text, cota_m text, dif_dias text, albufeira text);
CREATE TABLE staging.obs_area10 (data text, agua_ha text, valido_ha text, lacuna_ha text, lacuna_pct text,
                                 n_granulos text, cota_m text, dif_dias text, agua_mndwi20_ha text,
                                 nucleo_agua_pct text, albufeira text);
CREATE TABLE staging.obs_validacao (data text, cota_coerente text, verificada_por text, albufeira text);
CREATE TABLE staging.obs_qualidade (data text, nucleo_ha text, nucleo_valido_pct text, nucleo_agua_pct text,
                                    mndwi_nucleo text, albufeira text);
CREATE TABLE staging.obs_qualidade_s2 (data text, nucleo_ha text, erosao_m text, nucleo_valido_pct text,
                                       nucleo_agua_pct text, nucleo_ndwi_pct text, mndwi_nucleo text, albufeira text);
CREATE TABLE staging.obs_envolventes (id text, nome text, area_envolvente_ha text, perimetro_km text,
                                      margem_km_por_km2 text);

-- resumo do passo 20 (uma coluna por campo do CSV, tudo texto)
CREATE TABLE staging.obs_controlo10 (id text, nome text, envolvente_ha text, margem_km_por_km2 text, mndwi20_anomalas_restantes text, mndwi20_cota_min_apos_filtro_m text, mndwi20_cota_min_todas_m text, mndwi20_curva_oficial_consistente text, mndwi20_datas text, mndwi20_datas_apos_filtro text, mndwi20_datas_cota_rejeitada text, mndwi20_dispersao_pct text, mndwi20_filtro_nucleo text, mndwi20_fonte_nucleo text, mndwi20_nucleo_ha text, mndwi20_r_apos_filtro text, mndwi20_r_sem_anomalas text, mndwi20_razao_area_satelite_oficial text, mndwi20_tolerancia_cota_m text, mndwi20_vol_erro_mediano_pct_medio text, mndwi20_vol_rmse_hm3 text, mndwi20_vol_rmse_pct_medio text, mndwi20_vol_rmse_pct_medio_com_mad text, mndwi20_vol_rmse_pct_variacao text, mndwi20_vol_vies_hm3 text, mndwi20_volume_medio_hm3 text, ndwi10_anomalas_restantes text, ndwi10_cota_min_apos_filtro_m text, ndwi10_cota_min_todas_m text, ndwi10_curva_oficial_consistente text, ndwi10_datas text, ndwi10_datas_apos_filtro text, ndwi10_datas_cota_rejeitada text, ndwi10_dispersao_pct text, ndwi10_filtro_nucleo text, ndwi10_fonte_nucleo text, ndwi10_nucleo_ha text, ndwi10_r_apos_filtro text, ndwi10_r_sem_anomalas text, ndwi10_razao_area_satelite_oficial text, ndwi10_tolerancia_cota_m text, ndwi10_vol_erro_mediano_pct_medio text, ndwi10_vol_rmse_hm3 text, ndwi10_vol_rmse_pct_medio text, ndwi10_vol_rmse_pct_medio_com_mad text, ndwi10_vol_rmse_pct_variacao text, ndwi10_vol_vies_hm3 text, ndwi10_volume_medio_hm3
 text);

\echo '04_esquema_observatorio: tabelas criadas'
