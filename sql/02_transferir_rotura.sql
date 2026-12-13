-- 02_transferir_rotura.sql — passa os dados de "staging" (como vieram da gdb/CSV)
-- para as tabelas tipadas do esquema "rotura": converte tipos, corrige geometrias
-- inválidas e aplica as chaves. Tudo numa transação: ou entra tudo, ou nada.

\set ON_ERROR_STOP on
SET client_min_messages = warning;   -- ST_IsValid avisa cada anel inválido; aqui só interessa o resultado
BEGIN;

TRUNCATE rotura.censos2021, rotura.bgri2021, rotura.jrc_pop2021, rotura.catastro_edificios,
         rotura.isocronas, rotura.area_inundada, rotura.celulas_malha, rotura.limite_modelo,
         rotura.localidades, rotura.peext_perfis RESTART IDENTITY;

INSERT INTO rotura.limite_modelo (geom)
SELECT rotura.multipoligono_valido(geom) FROM staging.limite_modelo;

INSERT INTO rotura.celulas_malha (cid, geom)
SELECT cid, rotura.multipoligono_valido(geom) FROM staging.celulas_malha;

INSERT INTO rotura.area_inundada (tipo, geom)
SELECT 'envolvente_max', rotura.multipoligono_valido(ST_Collect(geom)) FROM staging.inundacao_max
UNION ALL
SELECT 'agua_antes',     rotura.multipoligono_valido(ST_Collect(geom)) FROM staging.agua_antes_rotura
UNION ALL
SELECT 'rotura',         rotura.multipoligono_valido(ST_Collect(geom)) FROM staging.area_inundada_rotura;

INSERT INTO rotura.isocronas (classe, geom)
SELECT gridcode, rotura.multipoligono_valido(geom) FROM staging.isocronas;

INSERT INTO rotura.bgri2021 (subseccao, dtmn21, dtmnfr21, geom)
SELECT bgri2021, dtmn21, dtmnfr21, rotura.multipoligono_valido(geom) FROM staging.bgri2021;

INSERT INTO rotura.censos2021
SELECT subseccao, municipio, municipio_dsg, freguesia_dsg,
       n_edificios_classicos::int, n_alojamentos_total::int, n_agregados_domesticos_privados::int,
       n_individuos::int, n_individuos_0_14::int, n_individuos_65_ou_mais::int
FROM staging.fs2021;

INSERT INTO rotura.jrc_pop2021 (pop, pais, geom)
SELECT pop, pais, rotura.multipoligono_valido(geom) FROM staging.jrc_pop2021;

INSERT INTO rotura.catastro_edificios (refcat, mun, uso, n_viv, n_unid, ano, area_m2, geom)
SELECT refcat, mun, NULLIF(trim(uso), ''), n_viv, n_unid,
       CASE WHEN ano ~ '^\d{4}$' THEN ano::smallint END, area_m2,
       rotura.multipoligono_valido(geom)
FROM staging.catastro_huelva;

INSERT INTO rotura.localidades (nome, chegada_h, prof_max_m, geom)
SELECT nome, chegada_h, prof_max, geom FROM staging.localidades;

INSERT INTO rotura.peext_perfis
SELECT perfil, local,
       NULLIF(km_origem, '')::numeric, NULLIF(qmax_m3s, '')::numeric, NULLIF(vmax_ms, '')::numeric,
       NULLIF(nmax_m, '')::numeric, NULLIF(t_nmax_h, '')::numeric, NULLIF(t_chegada_h, '')::numeric,
       NULLIF(hmax_m, '')::numeric
FROM staging.peext;

COMMIT;

ANALYZE rotura.limite_modelo, rotura.celulas_malha, rotura.area_inundada, rotura.isocronas,
        rotura.bgri2021, rotura.censos2021, rotura.jrc_pop2021, rotura.catastro_edificios,
        rotura.localidades, rotura.peext_perfis;

-- staging já não é precisa: os ficheiros em carga\dump guardam o que veio da gdb
DO $$
DECLARE t record;
BEGIN
  FOR t IN SELECT tablename FROM pg_tables WHERE schemaname = 'staging' LOOP
    EXECUTE format('DROP TABLE staging.%I CASCADE', t.tablename);
  END LOOP;
END $$;

\echo '02_transferir_rotura: dados no esquema rotura (staging limpo)'
