-- 01_esquema_rotura.sql — base Guadiana, esquema "rotura"
-- Cria (ou recria, vazias) as tabelas do cenário B1 da rotura hipotética de Alqueva.
-- Corre como utilizador gustavo (o script carga\01_carregar_rotura.ps1 já o faz).
-- Todas as geometrias em EPSG:25829 (ETRS89 / UTM 29N), tipadas e com índice GiST.
-- Tabelas espaciais: "id" inteiro (o ArcGIS Pro usa-o como ObjectID) + chave natural UNIQUE.

\set ON_ERROR_STOP on
SET client_min_messages = warning;

-- ---------------------------------------------------------------- limpeza
DROP TABLE IF EXISTS rotura.censos2021, rotura.bgri2021, rotura.jrc_pop2021,
                     rotura.catastro_edificios, rotura.isocronas, rotura.classe_isocrona,
                     rotura.area_inundada, rotura.celulas_malha, rotura.limite_modelo,
                     rotura.localidades, rotura.peext_perfis, rotura.area_inundada_sub CASCADE;
DROP TABLE IF EXISTS staging.fs2021, staging.peext CASCADE;

-- ---------------------------------------------------------------- função auxiliar
-- Garante MultiPolygon válido (OGC). Os polígonos exportados do ArcGIS podem ter anéis
-- que se tocam a si próprios: válidos para a Esri, inválidos para o GEOS/PostGIS.
CREATE OR REPLACE FUNCTION rotura.multipoligono_valido(g geometry)
RETURNS geometry LANGUAGE sql IMMUTABLE STRICT PARALLEL SAFE AS $$
  SELECT ST_Multi(ST_CollectionExtract(
           CASE WHEN ST_IsValid(g) THEN g ELSE ST_MakeValid(g) END, 3))
$$;

-- ---------------------------------------------------------------- modelo e perigosidade
CREATE TABLE rotura.limite_modelo (
  id   integer GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  geom geometry(MultiPolygon, 25829) NOT NULL
);
COMMENT ON TABLE rotura.limite_modelo IS 'Contorno da malha HEC-RAS 2D (Perimeter 1 + Albufeira)';

CREATE TABLE rotura.celulas_malha (
  cid  integer PRIMARY KEY,
  geom geometry(MultiPolygon, 25829) NOT NULL
);
COMMENT ON TABLE rotura.celulas_malha IS 'Células da malha 2D do HEC-RAS (cid = índice da célula)';

CREATE TABLE rotura.area_inundada (
  id      integer GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  tipo    text NOT NULL UNIQUE CHECK (tipo IN ('envolvente_max', 'agua_antes', 'rotura')),
  geom    geometry(MultiPolygon, 25829) NOT NULL,
  area_ha numeric GENERATED ALWAYS AS (round((ST_Area(geom) / 10000)::numeric, 1)) STORED
);
COMMENT ON TABLE rotura.area_inundada IS
  'envolvente_max = profundidade máx. > 0; agua_antes = água às 09:00 (antes da rotura); rotura = diferença';

CREATE TABLE rotura.classe_isocrona (
  classe smallint PRIMARY KEY,
  rotulo text NOT NULL,
  h_min  numeric,          -- horas depois da rotura de Alqueva (NULL = sem limite)
  h_max  numeric
);
INSERT INTO rotura.classe_isocrona VALUES
  (1, '<=0.5 h', NULL, 0.5), (2, '0.5-1 h', 0.5, 1), (3, '1-2 h', 1, 2), (4, '2-4 h', 2, 4),
  (5, '4-8 h', 4, 8), (6, '8-12 h', 8, 12), (7, '12-24 h', 12, 24), (8, '>24 h', 24, NULL);

CREATE TABLE rotura.isocronas (
  id     integer GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  classe smallint NOT NULL REFERENCES rotura.classe_isocrona,
  geom   geometry(MultiPolygon, 25829) NOT NULL
);
COMMENT ON TABLE rotura.isocronas IS 'Tempo de chegada da onda (subida >= 0,3 m), polígonos por classe';

-- ---------------------------------------------------------------- exposição
CREATE TABLE rotura.bgri2021 (
  id        integer GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  subseccao text NOT NULL UNIQUE,
  dtmn21    text,
  dtmnfr21  text,
  geom      geometry(MultiPolygon, 25829) NOT NULL
);
COMMENT ON TABLE rotura.bgri2021 IS 'Subsecções estatísticas BGRI 2021 (INE) do corredor do Guadiana';

CREATE TABLE rotura.censos2021 (
  subseccao               text PRIMARY KEY REFERENCES rotura.bgri2021 (subseccao),
  municipio               text,
  municipio_dsg           text,
  freguesia_dsg           text,
  n_edificios_classicos   integer,
  n_alojamentos_total     integer,
  n_agregados             integer,
  n_individuos            integer,
  n_individuos_0_14       integer,
  n_individuos_65_ou_mais integer
);
COMMENT ON TABLE rotura.censos2021 IS 'Censos 2021, ficheiro síntese do INE por subsecção (sem geometria)';

CREATE TABLE rotura.jrc_pop2021 (
  id   integer GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  pop  integer NOT NULL,
  pais char(2) NOT NULL CHECK (pais IN ('PT', 'ES')),
  geom geometry(MultiPolygon, 25829) NOT NULL
);
COMMENT ON TABLE rotura.jrc_pop2021 IS 'JRC-ESTAT Census Population Grid 2021, células de 100 m (PT + ES)';

CREATE TABLE rotura.catastro_edificios (
  id      integer GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  refcat  text NOT NULL UNIQUE,
  mun     text,
  uso     text,
  n_viv   integer,
  n_unid  integer,
  ano     smallint,
  area_m2 integer,
  geom    geometry(MultiPolygon, 25829) NOT NULL
);
COMMENT ON TABLE rotura.catastro_edificios IS 'Edifícios do Catastro INSPIRE (Huelva, margem espanhola)';

-- ---------------------------------------------------------------- pontos e validação
CREATE TABLE rotura.localidades (
  id         integer GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  nome       text NOT NULL UNIQUE,
  chegada_h  numeric,
  prof_max_m numeric,
  geom       geometry(Point, 25829) NOT NULL
);

CREATE TABLE rotura.peext_perfis (
  perfil      text PRIMARY KEY,
  local       text NOT NULL,
  km_origem   numeric,
  qmax_m3s    numeric,
  vmax_ms     numeric,
  nmax_m      numeric,
  t_nmax_h    numeric,
  t_chegada_h numeric,
  hmax_m      numeric
);
COMMENT ON TABLE rotura.peext_perfis IS 'Valores de referência do PEExt da barragem de Alqueva (validação)';

-- ---------------------------------------------------------------- índices espaciais
CREATE INDEX ON rotura.limite_modelo      USING gist (geom);
CREATE INDEX ON rotura.celulas_malha      USING gist (geom);
CREATE INDEX ON rotura.area_inundada      USING gist (geom);
CREATE INDEX ON rotura.isocronas          USING gist (geom);
CREATE INDEX ON rotura.bgri2021           USING gist (geom);
CREATE INDEX ON rotura.jrc_pop2021        USING gist (geom);
CREATE INDEX ON rotura.catastro_edificios USING gist (geom);
CREATE INDEX ON rotura.localidades        USING gist (geom);
CREATE INDEX ON rotura.isocronas (classe);

-- ---------------------------------------------------------------- staging dos CSV (tudo texto)
CREATE TABLE staging.fs2021 (
  subseccao text, municipio text, municipio_dsg text, freguesia_dsg text,
  n_edificios_classicos text, n_alojamentos_total text, n_agregados_domesticos_privados text,
  n_individuos text, n_individuos_0_14 text, n_individuos_65_ou_mais text
);
CREATE TABLE staging.peext (
  perfil text, local text, km_origem text, qmax_m3s text, vmax_ms text,
  nmax_m text, t_nmax_h text, t_chegada_h text, hmax_m text
);

\echo '01_esquema_rotura: tabelas criadas'
