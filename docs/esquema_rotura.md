# Guadiana database — `rotura` schema (v1, approved 12 Dec 2026)

Database: `guadiana` (PostgreSQL 17.12 + PostGIS 3.5.2).
SRID of all geometries: **25829** (ETRS89 / UTM 29N), typed geometry columns and GiST indexes.
Polygons always stored as **MultiPolygon**. Every spatial table has an integer `id` (used by ArcGIS Pro as ObjectID);
the natural key (census block code, cadastral reference…) is kept as UNIQUE.
Source (rotura-alqueva project): `resultados\p13\mapas\b1.gdb`, `dados\vetor`, `dados\espanha`, `data\`.
Table and column names are in Portuguese, matching the source data.

## Principle

Only **base data** are loaded. **Results** (exposure, areas, overlays) are **recomputed in SQL**
and compared with the known project values. The "_inundada" layers of the source geodatabase
(`bgri_inundada`, `jrc_pop2021_inundada`, `catastro_inundado`, `urbano_inundado`) are therefore **not** loaded.

## Tables

### Model and hazard

| Table | Geometry | Rows | Columns | Source |
|---|---|---|---|---|
| `limite_modelo` | MultiPolygon | 1 | id | b1.gdb/limite_modelo |
| `celulas_malha` | MultiPolygon | 125,380 | cid (PK) | b1.gdb/celulas_malha |
| `area_inundada` | MultiPolygon | 3 | tipo (`envolvente_max`, `agua_antes`, `rotura`), area_ha (generated) | 3 gdb layers merged |
| `classe_isocrona` | — | 8 | classe (PK), rotulo, h_min, h_max | lookup table |
| `isocronas` | MultiPolygon | 32,355 | id, classe (FK) | b1.gdb/isocronas |

`celulas_malha` (HEC-RAS 2D mesh cells) is the large table of the project, used for the index tests (`EXPLAIN ANALYZE` with and without GiST).

### Exposure

| Table | Geometry | Rows | Columns | Source |
|---|---|---|---|---|
| `bgri2021` | MultiPolygon | 3,323 | id, subseccao (UNIQUE), dtmn21, dtmnfr21 | b1.gdb/bgri2021 |
| `censos2021` | — | 3,323 | subseccao (PK, FK→bgri2021), municipio, municipio_dsg, freguesia_dsg, n_edificios_classicos, n_alojamentos_total, n_agregados, n_individuos, n_individuos_0_14, n_individuos_65_ou_mais | fs2021_corredor.csv |
| `jrc_pop2021` | MultiPolygon | 14,883 | id, pop, pais (`PT`/`ES`) | b1.gdb/jrc_pop2021 |
| `catastro_edificios` | MultiPolygon | 11,001 | id, refcat (UNIQUE), mun, uso, n_viv, n_unid, ano, area_m2 | b1.gdb/catastro_huelva |

Census block geometry (`bgri2021`) and census figures (`censos2021`) are kept in separate tables, linked by the block code,
with a foreign key.

### Points and validation

| Table | Geometry | Rows | Columns | Source |
|---|---|---|---|---|
| `localidades` | Point | 11 | id, nome, chegada_h, prof_max_m | b1.gdb/localidades |
| `peext_perfis` | — | 11 | perfil (PK), local, km_origem, qmax_m3s, vmax_ms, nmax_m, t_nmax_h, t_chegada_h, hmax_m | data/referencia_peext.csv |

### Phase 2 (planned)

- `hidrogramas` (long format: reference line, time, discharge, stage) from the P13 `Reference_Lines__*` CSV files.
- Rasters `chegada_h` and `profundidade_max` via `raster2pgsql` (256×256 tiles), to query arrival time anywhere with `ST_Value`.
- Geometry of the 17 reference lines (from the HEC-RAS geometry).
- COS 2025 land cover (class 1.x polygons) to recompute the flooded urban area.

## Control values (queries must match these)

| Indicator | Known value | Source |
|---|---|---|
| Area flooded by the dam break | 22,631 ha | b1.gdb/area_inundada_rotura |
| Maximum envelope / water before the break | 53,876 / 31,577 ha | b1.gdb |
| BGRI census blocks reached | 602 | exposicao_b1.csv |
| Residents PT (BGRI, area weighting) | 17,968 (upper bound 20,121) | exposicao_b1.csv |
| Residents PT / ES (JRC 100 m, area weighting) | 17,626 / 11,205 → **~28,800** | exposicao_iberica_b1.csv |
| Buildings / dwellings ES (Cadastre) | 2,303 / 10,762 | exposicao_iberica_b1.csv |
| Isochrone ≤ 0.5 h within the flooded area | 1,319 ha | exposicao_b1.csv |

## Load method

- **Vectors:** the `ogr2ogr` shipped with the PostGIS bundle (GDAL 3.9.2) has no direct PostgreSQL driver, only **PGDump**:
  layers are exported to SQL files and loaded with `psql`. Each load therefore leaves an SQL record.
- **CSV:** `psql` `\copy`.
- **Order:** 1) `sql/01_esquema_rotura.sql` creates empty typed tables, keys and indexes;
  2) the load fills the `staging` schema; 3) `sql/02_transferir_rotura.sql` moves data into `rotura` in one transaction;
  4) `sql/03_verificacoes.sql` checks row counts, SRID, validity and areas.
- Passwords are never written in scripts: the load script asks for it and keeps it only while running.

## Decisions

1. Mesh cells loaded from the start (needed for the index tests).
2. Lower-case column names, in Portuguese.
3. Working role `gustavo`, owner of schemas `rotura`, `observatorio` and `staging`; `postgres` is kept for administration.

## Data inspection notes

- 201 isochrones and the 3 flooded-area polygons are valid for Esri but not for GEOS (self-touching rings).
  They are fixed with `ST_MakeValid` when moved to `rotura`; the area does not change (tested: 22,631.3 ha before and after).
