-- 00_utilizador.sql — base Guadiana
-- Correr UMA vez no pgAdmin, ligado à base "guadiana" como utilizador postgres.
-- Cria o utilizador de trabalho "gustavo" e entrega-lhe os esquemas do projeto.
-- A password NÃO fica aqui: define-a depois no pgAdmin
--   (Login/Group Roles → gustavo → Properties → Definition → Password).

DO $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'gustavo') THEN
    CREATE ROLE gustavo LOGIN;
  END IF;
END $$;

GRANT CONNECT, TEMPORARY ON DATABASE guadiana TO gustavo;

CREATE SCHEMA IF NOT EXISTS rotura;
CREATE SCHEMA IF NOT EXISTS observatorio;
CREATE SCHEMA IF NOT EXISTS staging;   -- tabelas temporárias da carga

ALTER SCHEMA rotura       OWNER TO gustavo;
ALTER SCHEMA observatorio OWNER TO gustavo;
ALTER SCHEMA staging      OWNER TO gustavo;

-- o gustavo usa as funções do PostGIS (esquema public) mas não cria lá nada
GRANT USAGE ON SCHEMA public TO gustavo;

-- por omissão, procura primeiro nos esquemas do projeto
ALTER ROLE gustavo IN DATABASE guadiana SET search_path = rotura, observatorio, public;

SELECT rolname, rolcanlogin FROM pg_roles WHERE rolname = 'gustavo';
