# Guadiana — geospatial database (PostgreSQL + PostGIS)

A PostGIS database for the Guadiana basin (Portugal/Spain) with two schemas:

- **`rotura`** — part 2 of the [rotura-alqueva](https://github.com/gustavosanta-star/rotura-alqueva) project: the results of a hypothetical failure of the Alqueva and Pedrógão dams, with the entire exposure analysis **recomputed in SQL** and checked against the values of the original project.
- **`observatorio`** — a reservoir storage observatory built on [monsaraz-agua-alqueva](https://github.com/gustavosanta-star/monsaraz-agua-alqueva): Sentinel-2 water area and official SNIRH stage and volume for 10 reservoirs (2017–2025), with area–stage curves fitted **inside the database** and volume estimated from satellite imagery alone.

> ⚠️ **Hypothetical scenario, for study and portfolio purposes.** It does not replace the official External Emergency Plan (PEExt) of the Alqueva dam. See the limitations in the [part 1 technical report](https://github.com/gustavosanta-star/rotura-alqueva/blob/main/docs/relatorio_tecnico.md).

## Data provenance

All data come from scenario B1 of **[rotura-alqueva@v1.0-b1](https://github.com/gustavosanta-star/rotura-alqueva/releases/tag/v1.0-b1)** (HEC-RAS model frozen at plan P12): model boundary and 2D mesh, flooded area, arrival-time isochrones, BGRI census blocks and 2021 Census (INE, Portugal), JRC 2021 population grid (100 m), Spanish Cadastre buildings (INSPIRE) and the PEExt reference values.

**Principle:** only base data are loaded. Results (exposure, areas, overlays) are **not imported**: they are recomputed in SQL and compared with the original project. If they match, the database is right.

## Validation

| Indicator | rotura-alqueva | SQL (this database) |
|---|---|---|
| Area flooded by the dam break | 22,631 ha | 22,631 ha |
| BGRI census blocks reached | 602 | 602 |
| Exposed residents, Portugal (BGRI 2021) | 17,968 | 17,968 |
| Exposed residents PT / ES (JRC 2021, 100 m) | 17,626 / 11,205 | 17,626 / 11,205 |
| Exposed buildings, Spain (Cadastre) | 2,303 | 2,303 |

The view `rotura.v_resumo_exposicao` runs this comparison inside the database.

**Performance:** the flooded area is a single 150 km polygon with thousands of vertices whose bounding box covers the whole valley, so the spatial index filters nothing. Split with `ST_Subdivide` (15,149 pieces of ≤ 256 vertices), the exposure by census block dropped from **51 s to ~1.3 s** with the same result (`queries/01_exposicao.sql`, verifiable with `EXPLAIN ANALYZE`).

## Reservoir observatory (`observatorio`)

Observations only are loaded (SNIRH daily stage and volume, Sentinel-2 water area for two water indices, image
quality checks, reservoir envelopes and water cores). Everything else is computed in SQL, with PL/pgSQL functions for
least-squares polynomial fitting, robust outlier rejection (3.5 × MAD), integration and curve inversion.

**Validation against the original Python pipeline:** 9 of 10 reservoirs match exactly (dates used, outliers, curve
coefficients, correlation, satellite/official area ratio, volume RMSE). Abrilongo differs only in the volume RMSE
(1.44 vs 1.56 hm³), a numerically unstable case explained in [`docs/esquema_observatorio.md`](docs/esquema_observatorio.md).

**Product — volume from the water area alone** (area → stage by inverting the area–stage curve → volume by the official curve):

| Reservoir | Mean stage error | Volume RMSE |
|---|---|---|
| Alqueva | 0.26 m | 2.2 % |
| Abrilongo, Odeleite, Caia, Beliche, Enxoé, Monte Novo | 0.14–0.86 m | 3.7–5.4 % |
| Lucefécit | 0.73 m | 8.5 % |
| Vigia | 1.38 m | 15.1 % |

Errors grow with shoreline length per unit area (mixed pixels at the margin weigh more in small, indented reservoirs).
Cross-checking also exposed an error in the official data: SNIRH reports 25 hm³ for Alqueva on 2021-07-18, on a day with ~3,500 hm³.

<p align="center"><img src="docs/estado_albufeiras.png" width="560" alt="Latest state of the ten reservoirs"></p>

*Latest state of each reservoir (`mv_estado_albufeiras`, last Sentinel-2 image of December 2025), drawn in ArcGIS Pro
straight from PostGIS: colour = share of the full-supply envelope covered by water (< 60 %, 60–75 %, 75–90 %, > 90 %);
labels = volume estimated from the satellite water area and that share. Pedrógão has no volume curve in the
observatory, so no volume is shown. The map is produced by [`mapa_estado_albufeiras.py`](mapa_estado_albufeiras.py).*

## Structure

```
sql/
  00_utilizador.sql          working role and schemas (run as postgres)
  01_esquema_rotura.sql      typed tables (EPSG:25829), keys and GiST indexes
  02_transferir_rotura.sql   staging → rotura: type casts, ST_MakeValid, in one transaction
  03_verificacoes.sql        row counts, SRID, validity, areas
  04_esquema_observatorio.sql  observatory tables
  05_transferir_observatorio.sql  staging → observatorio (GeoJSON parsed in SQL, WGS84 → EPSG:25829)
  06_verificacoes_observatorio.sql
carga/
  01_carregar_rotura.ps1     full load (ogr2ogr/PGDump + psql) and checks
  02_carregar_observatorio.ps1  observatory load (psql \copy of CSV and GeoJSON)
queries/
  01_exposicao.sql           BGRI, JRC and Cadastre exposure; naive vs ST_Subdivide
  02_vistas.sql              materialized views for ArcGIS Pro + validation summary
  03_vista_inundada.sql      flooded part of each census block and density (exposed/ha)
  04_analises_espaciais.sql  point-in-polygon, nearest neighbour (<->), index on/off
  05_observatorio.sql        curve fitting in PL/pgSQL, validation, satellite volume, latest state
docs/
  esquema_rotura.md          schema design and decisions
  esquema_observatorio.md    observatory schema, validation notes
  estado_albufeiras.png      map of the latest reservoir state
mapa_estado_albufeiras.py    ArcGIS Pro (arcpy) script: symbology, labels and export of that map
```

Schemas: `rotura` (dam-break scenario B1), `observatorio` (reservoir storage, 10 reservoirs) and `staging` (load landing zone, emptied at the end). Table and column names are in Portuguese, matching the source data.

## How to reproduce

**Requirements:** PostgreSQL 17 and **PostGIS 3.5.2** (Windows: EDB installer + PostGIS bundle). ArcGIS Pro 3.6 supports PostGIS up to 3.5.2; with 3.5.3+ writing from Pro fails. Source data are those of rotura-alqueva, obtained from the sources listed in its report.

> Windows note: with EDB PostgreSQL 17.12, PostGIS 3.5.2 may fail with `could not load library ... postgis-3.dll` because `libwinpthread-1.dll` (mingw-w64 runtime) is missing. Fix: copy it from the official MSYS2 package (`mingw-w64-x86_64-libwinpthread`) into `C:\Program Files\PostgreSQL\17\bin`.

1. pgAdmin, as `postgres`, in database `guadiana`: run `sql/00_utilizador.sql` and set the password of role `gustavo`.
2. PowerShell, in the repository folder (set `$ORIGEM` in the script to your rotura-alqueva folder):
   ```powershell
   powershell -ExecutionPolicy Bypass -File .\carga\01_carregar_rotura.ps1
   ```
3. Run `queries/01` → `02` → `03` → `04` block by block, always starting with the `SET ROLE` / `SET search_path` lines.
4. In ArcGIS Pro: connect to the database (PostgreSQL, `localhost`, `guadiana`) and add the `mv_exposicao_*` views (unique identifier: `id`).
5. Observatory: run `carga/02_carregar_observatorio.ps1` (set `$ORIGEM` to the monsaraz-agua-alqueva folder), then run `queries/05_observatorio.sql` as a whole (~15 s). The `mv_estado_albufeiras` view gives the latest state of each reservoir for mapping.

## Notes

- **Geometry validity:** 201 isochrones and the flooded-area polygons are valid for Esri but not for GEOS (self-touching rings). They are fixed with `ST_MakeValid` during the load, with no change in area.
- **Three definitions of "wave arrival"** exist in the project, made visible by cross-checking in the database: (1) reference lines in the river, rise ≥ 0.3 m (technical report); (2) minimum within a 300 m radius of each town (attribute `chegada_h`); (3) the isochrone at the point itself. They differ where the town centre lies away from the river, since water reaches the riverbank first.
- **Exposure:** population assumed uniform within each census block or grid cell (residents, not present population). Totals are rounded only at the end; rounding row by row makes the total drift.

## License
- SQL code and scripts: [MIT](LICENSE).
- Text and figures: CC BY 4.0, attribution to Gustavo Santa.
- Source data: each source has its own license and attribution terms (see rotura-alqueva).

---
**Gustavo Santa** · Geospatial engineering · [gustavosanta-star.github.io](https://gustavosanta-star.github.io) · ORCID [0009-0008-4266-0732](https://orcid.org/0009-0008-4266-0732)

<sub>Personal project, carried out outside professional duties, using open data only.</sub>
